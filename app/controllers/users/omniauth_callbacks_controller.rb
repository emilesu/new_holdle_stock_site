class Users::OmniauthCallbacksController < Devise::OmniauthCallbacksController
  # 跳过 CSRF 验证（OAuth 回调由外部服务发起，无法携带 CSRF token）
  skip_before_action :verify_authenticity_token, only: [:google_oauth2, :wechat, :wechat_mobile]
  # 授权回调必须先处理身份与原订单，不能被未完成引导的GET守卫截走。
  skip_before_action :redirect_to_onboarding_if_needed, only: [:google_oauth2, :wechat, :wechat_mobile, :failure]

  def wechat
    process_wechat_oauth(:web)
  end

  def wechat_mobile
    process_wechat_oauth(:app)
  end

  private

  def clear_pending_wechat_order
    marker = session.delete(:after_wechat_auth)
    plan = session.delete(:after_wechat_order_plan)
    user_id = session.delete(:after_wechat_order_user_id)
    started_at = session.delete(:after_wechat_order_started_at)
    [marker, plan, user_id, started_at]
  end

  def process_wechat_oauth(platform)
    auth = request.env["omniauth.auth"]
    unless auth
      clear_pending_wechat_order
      Rails.logger.error "[OmniAuth WeChat] auth hash is nil"
      redirect_to new_user_session_path, alert: "微信授权失败：未获取到认证信息"
      return
    end

    # PR-4 绑定分支：登录态下从 profile 发起的绑定，把微信凭据挂到当前账号而非走登录匹配。
    # 标记无论是否用上都必须删除，避免残留 session 劫持后续正常登录
    link_mode = session.delete(:identity_link_provider)
    if %w[wechat wechat_mobile].include?(link_mode) && user_signed_in?
      clear_pending_wechat_order
      link_wechat_identity(auth, platform)
      return
    end

    open_id = auth.uid
    union_id = auth.extra.raw_info["unionid"]
    wx_nickname = normalized_wechat_nickname(auth.info.nickname)
    wx_avatar = normalized_wechat_avatar(auth.info.image)

    openid_field = (platform == :app) ? :weixin_app_openid : :weixin_web_openid

    Rails.logger.info "[OmniAuth WeChat] platform=#{platform} open_id=#{open_id} union_id=#{union_id}"

    # 1. 优先用 unionid 匹配（跨平台统一识别，公众号+开放平台共享同一 unionid）
    if union_id.present?
      user = User.find_by(weixin_unionid: union_id)
      if user.present?
        # 如果 openid 已被其他用户占用，先释放（兼容同一人分别在扫码和公众号各有一个账号的情况）
        other = User.find_by(openid_field => open_id)
        if other && other.id != user.id
          other.update(openid_field => nil)
          Rails.logger.info "[OmniAuth WeChat] released #{openid_field}=#{open_id} from user #{other.id} to user #{user.id}"
        end
        credentials = { openid_field => open_id }
        profile = {}
        profile[:nickname] = wx_nickname if wx_nickname.present? && user.nickname_placeholder?
        profile[:avatar] = wx_avatar if wx_avatar.present?
        sync_wechat_profile(user, credentials: credentials, profile: profile, open_id: open_id, platform: platform)
        clear_video_tag
        sign_in user
        redirect_after_wechat_auth("微信登录成功", authenticated_user: user)
        return
      end
    end

    # 2. 用对应平台的 openid 匹配（兼容已有用户）
    user = User.find_by(openid_field => open_id)

    if user.present?
      # 如果 unionid 已被其他用户占用，先释放
      if union_id.present?
        other = User.find_by(weixin_unionid: union_id)
        if other && other.id != user.id
          other.update(weixin_unionid: nil)
          Rails.logger.info "[OmniAuth WeChat] released unionid=#{union_id} from user #{other.id} to user #{user.id}"
        end
      end
      credentials = {}
      credentials[:weixin_unionid] = union_id if union_id.present?
      profile = {}
      profile[:nickname] = wx_nickname if wx_nickname.present? && user.nickname_placeholder?
      profile[:avatar] = wx_avatar if wx_avatar.present?
      sync_wechat_profile(user, credentials: credentials, profile: profile, open_id: open_id, platform: platform)
      clear_video_tag
      sign_in user
      redirect_after_wechat_auth("微信登录成功，已同步账号信息", authenticated_user: user)
      return
    end

    # 2.5 启发式合并已于 2026-11 退役（PR-1 止血）：
    #     旧站迁移遗留的「按昵称/头像猜同一人」自动合并曾可能误并他人账号，
    #     且会员转移路径会 destroy! 旧账号、级联删除订单/收藏/消息。
    #     现在只做 unionid/openid 精确匹配；疑似同一人仅记日志，
    #     由 admin「合并用户」工具（PR-5）人工核实处理。
    if union_id.present? && wx_nickname.present?
      suspects = User.where(archived_at: nil, weixin_unionid: nil, weixin_app_openid: nil, weixin_web_openid: nil)
                     .where("nickname = ?", wx_nickname)
      if suspects.exists?
        Rails.logger.warn "[WeChat Suspect] 同名无凭据老账号待人工核实 ids=#{suspects.limit(5).pluck(:id).join(',')} nickname=#{wx_nickname} unionid=#{union_id}"
      end
    end

    # 3. 无匹配 → 新建微信账号
    temp_email = "wx_#{open_id}@wechat-auto.local"
    random_pw = Devise.friendly_token(20)
    create_attrs = {
      email: temp_email,
      password: random_pw,
      nickname: wx_nickname.to_s.length >= 2 ? wx_nickname : User::WECHAT_PLACEHOLDER_NICKNAME,
      role: "user",
      avatar: wx_avatar,
      confirmed_at: Time.current, # 第三方登录已验证身份，无需邮箱确认（PR-6）
      openid_field => open_id,
      weixin_unionid: union_id
    }
    create_attrs[:weixin_app_openid] = nil if platform == :web
    create_attrs[:weixin_web_openid] = nil if platform == :app

    user = User.create(create_attrs)

    unless user.persisted?
      clear_pending_wechat_order
      Rails.logger.error "[OmniAuth WeChat] user creation failed: #{user.errors.full_messages}"
      redirect_to new_user_session_path, alert: "微信注册失败：#{user.errors.full_messages.first}"
      return
    end

    # Payment authorization is not a public signup attribution path.
    if session[:after_wechat_auth] == "new_order"
      clear_video_tag
    else
      record_video_signup(user)
    end
    sign_in user
    Rails.logger.info "[WeChat New] 新建微信账号 id=#{user.id} platform=#{platform} unionid=#{union_id}"
    redirect_after_wechat_auth("微信注册并登录成功", authenticated_user: user, new_user: true)
  end

  def redirect_after_wechat_auth(notice, authenticated_user:, new_user: false)
    if session[:after_wechat_auth] == "new_order"
      _, plan_code, initiating_user_id, started_at = clear_pending_wechat_order
      # 回调必须与发起订单的账号一致，原套餐存在；不要把旧会话或不同账号带到默认398元。
      # OrdersController 在新的确认页再次严格校验套餐在售及身份。
      fresh = started_at.is_a?(Integer) && (0..10.minutes.to_i).cover?(Time.current.to_i - started_at)
      if fresh && plan_code.present? && initiating_user_id == authenticated_user.id
        session[:skip_onboarding_once] = true if authenticated_user.onboarded_at.blank?
        redirect_to new_order_path(plan: plan_code), notice: "已授权，请确认原套餐后再点击微信支付"
      else
        redirect_to plans_path, alert: "授权账号或原套餐信息已变化，请确认登录账号并重新选择套餐"
      end
    elsif new_user
      # 微信新注册用户：带了来源页（return_to）就回来源页，否则先进注册引导页
      redirect_to stored_location_for(:user) || onboarding_path, notice: notice
    else
      # 回到登录前所在页面（无来源页则回首页）
      redirect_to stored_location_for(:user) || root_path, notice: notice
    end
  end

  # PR-4 绑定分支：把 Google 凭据挂到当前登录账号（Users::IdentitiesController#link 发起）
  def link_google_identity(auth)
    me = current_user
    uid = auth.uid.to_s
    email = auth.info.email

    existing = Identity.find_by(provider: "google_oauth2", uid: uid)
    owner = email.present? ? User.where.not(id: me.id).find_by(email: email) : nil

    if existing&.user_id == me.id
      redirect_to users_profile_path, notice: "该 Google 账号已绑定"
    elsif existing || owner
      # 凭据或邮箱已归属他人：直接挂过来会顶掉对方的 Google 登录入口，必须人工处理
      Rails.logger.warn "[Identity Link] google uid=#{uid} email=#{email} 已被占用 existing=#{existing&.user_id} owner=#{owner&.id} by=#{me.id}"
      redirect_to users_profile_path, alert: "该 Google 账号已归属另一个 HOLDLE 账号，如需处理请联系站长"
    elsif me.identities.exists?(provider: "google_oauth2")
      redirect_to users_profile_path, alert: "您已绑定过 Google 账号，如需换绑请先解绑"
    else
      me.identities.create!(provider: "google_oauth2", uid: uid, email: email)
      redirect_to users_profile_path, notice: "Google 账号绑定成功"
    end
  end

  # PR-4 绑定分支：把微信凭据挂到当前登录账号
  def link_wechat_identity(auth, platform)
    me = current_user
    open_id = auth.uid
    union_id = auth.extra.raw_info["unionid"]
    openid_field = (platform == :app) ? :weixin_app_openid : :weixin_web_openid

    taken = User.where.not(id: me.id).exists?(openid_field => open_id) ||
            (union_id.present? && User.where.not(id: me.id).exists?(weixin_unionid: union_id))
    if taken
      Rails.logger.warn "[Identity Link] wechat openid=#{open_id} unionid=#{union_id} 已被占用 by=#{me.id}"
      redirect_to users_profile_path, alert: "该微信已绑定另一个 HOLDLE 账号，如需处理请联系站长"
    elsif me.send(openid_field) == open_id
      redirect_to users_profile_path, notice: "该微信已绑定"
    elsif me.weixin_unionid.present? && union_id.present? && me.weixin_unionid != union_id
      redirect_to users_profile_path, alert: "您已绑定过其他微信，如需换绑请先解绑"
    else
      attrs = { openid_field => open_id }
      attrs[:weixin_unionid] = union_id if union_id.present? && me.weixin_unionid.blank?
      me.update!(attrs)
      redirect_to users_profile_path, notice: "微信绑定成功"
    end
  end

  # 微信昵称回写前的规范化：空值/单字昵称一律返回 nil（=保留站点现有昵称）。
  # 旧实现直接回写，遇到「春」这类单字昵称会触发 User#nickname 的 2..20 长度校验，
  # 整条 update 静默失败，连带头像和 openid 一起不落库（线上资料长期不同步的根因）。
  def normalized_wechat_nickname(raw)
    nickname = raw.to_s.strip.truncate(20)
    nickname.length >= 2 ? nickname : nil
  end

  # 旧站/旧接口留下的头像可能是 http://，全站 HTTPS 下属于混合内容，浏览器会拦截；
  # 微信头像 CDN（thirdwx.qlogo.cn / wx.qlogo.cn）支持 https，直接升级协议即可
  def normalized_wechat_avatar(raw)
    raw.to_s.strip.presence&.sub(/\Ahttp:\/\//i, "https://")
  end

  # 凭据（openid/unionid）与展示资料（昵称/头像）分两次写入：凭据优先落库，
  # 资料同步失败绝不连累凭据，否则下次登录可能匹配不到账号
  def sync_wechat_profile(user, credentials:, profile:, open_id:, platform:)
    write_wechat_attrs(user, credentials, open_id: open_id, platform: platform)
    write_wechat_attrs(user, profile, open_id: open_id, platform: platform)
  end

  # 回写失败只记日志、不阻断登录：丢凭据比少同步一次资料严重得多，下次登录会重试
  def write_wechat_attrs(user, attrs, open_id:, platform:)
    return if attrs.empty?

    user.update!(attrs)
  rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => e
    Rails.logger.error "[OmniAuth WeChat] sync failed user=#{user.id} platform=#{platform} open_id=#{open_id} fields=#{attrs.keys.join(',')} error=#{e.message}"
  end

  public

  def google_oauth2
    clear_pending_wechat_order
    auth = request.env["omniauth.auth"]
    unless auth
      Rails.logger.error "[OmniAuth Google] auth hash is nil"
      redirect_to new_user_session_path, alert: "Google授权失败：未获取到认证信息"
      return
    end

    # PR-4 绑定分支（与微信同理：标记必删，防残留 session 劫持正常登录）
    link_mode = session.delete(:identity_link_provider)
    if link_mode == "google_oauth2" && user_signed_in?
      link_google_identity(auth)
      return
    end

    uid = auth.uid.to_s
    email = auth.info.email
    g_name = auth.info.name&.truncate(20)
    g_avatar = auth.info.image

    Rails.logger.info "[OmniAuth Google] uid=#{uid} email=#{email}"

    # 三级解析（PR-3）：
    # 1. provider+uid 精确匹配——凭据跟着账号走，站点邮箱或 Google 邮箱变化都不再产生重复空壳号
    user = Identity.find_by(provider: "google_oauth2", uid: uid)&.user

    # 2. 邮箱兜底匹配：命中老账号则回写凭据（自愈）。
    #    历史 Google 用户从未存过 uid，靠这一步在首次登录时绑定；此后改邮箱不再丢号
    if user.nil? && email.present?
      user = User.find_by(email: email)
      if user
        identity = user.identities.create(provider: "google_oauth2", uid: uid, email: email)
        Rails.logger.info "[OmniAuth Google] identity self-heal user=#{user.id} uid=#{uid} created=#{identity.persisted?}"
        # 仅补空头像，绝不覆盖用户自设昵称（旧逻辑每次登录都用 Google 昵称冲掉站点昵称）
        user.update(avatar: g_avatar) if g_avatar.present? && user.avatar.blank?
      end
    end

    # 3. 无匹配 → 新建账号 + 凭据
    if user.nil?
      user = User.create(
        email: email,
        password: Devise.friendly_token(20),
        nickname: g_name.presence || User::GOOGLE_PLACEHOLDER_NICKNAME,
        role: "user",
        avatar: g_avatar,
        confirmed_at: Time.current # Google 已验证邮箱所有权，免确认（PR-6）
      )

      unless user.persisted?
        Rails.logger.error "[OmniAuth Google] user creation failed: #{user.errors.full_messages}"
        redirect_to new_user_session_path, alert: "Google注册失败：#{user.errors.full_messages.first}"
        return
      end

      identity = user.identities.create(provider: "google_oauth2", uid: uid, email: email)
      Rails.logger.info "[OmniAuth Google] new user created id=#{user.id} identity_created=#{identity.persisted?}"
      record_video_signup(user)
      sign_in user
      redirect_to stored_location_for(:user) || onboarding_path, notice: "Google注册登录成功"
      return
    end

    clear_video_tag
    sign_in user
    redirect_to stored_location_for(:user) || root_path, notice: "Google登录成功"
  end

  def failure
    clear_pending_wechat_order
    strategy_name = request.env["omniauth.error.strategy"]&.name || "unknown"
    error_type = request.env["omniauth.error.type"]
    error_message = request.env["omniauth.error"]&.message
    Rails.logger.error "[OmniAuth Failure] strategy=#{strategy_name} type=#{error_type} error=#{error_message}"
    redirect_to new_user_session_path, alert: "授权失败（#{strategy_name}），请重试"
  end
end