class ApplicationController < ActionController::Base
    # app/controllers/application_controller.rb
    include Pundit::Authorization
    rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized

    before_action :redirect_to_onboarding_if_needed
    before_action :set_private_cache_headers

    # 鉴权/个性化页面：禁止 CDN 公共缓存（2026-09-05 事故根因：Nginx 强制 public max-age=600
    # 导致会员小节 URL 的 302 重定向响应被 CDN 缓存，会员点击被弹走；反向也会泄露会员内容）。
    # 需与 Nginx 对这些路径透传源站 Cache-Control 配合，否则该头会被 proxy_hide_header 剥除。
    PRIVATE_CACHE_CONTROLLERS = %w[lessons courses orders pyramids stocks messages onboardings profiles screeners].freeze
    PRIVATE_CACHE_ACTIONS = { "pages" => %w[join plans] }.freeze

    # 生产环境 Nginx 处理 SSL 终结，内部 Puma 始终使用 HTTP
    # HSTS（Strict-Transport-Security）统一由 CDN 层配置，Rails 不输出该头

    def user_not_authorized
        flash[:alert] = "您暂无权限访问该页面"
        redirect_to request.referer || root_path
    end

    # 当前用户未读的站长回复数（悬浮按钮红点 / 导航栏「我的留言」红圈共用，单请求 memo 避免重复查询）
    helper_method :unread_messages_count

    def unread_messages_count
        return 0 unless user_signed_in?

        @unread_messages_count ||= current_user.messages.unread_for_user.count
    end

    private

    # OmniAuth 2.x 授权入口默认仅接受 POST（CVE-2015-9284 收紧），服务端 302 重定向是 GET，
    # 直跳 authorize_path 必然 RoutingError 404。统一用「自动提交的 POST 表单页」发起授权，
    # 下单 JSAPI 静默授权与个人中心第三方绑定共用（原 OrdersController 私有实现上移）。
    def auto_auth_form(auth_url, label: "正在跳转授权页面...")
      <<~HTML.html_safe
        <!DOCTYPE html>
        <html>
        <head><meta charset="utf-8"><title>授权中...</title></head>
        <body>
          <p style="text-align:center;margin-top:40px;font-size:16px;color:#555;">#{label}</p>
          <form id="auth-form" action="#{auth_url}" method="post">
            <input type="hidden" name="authenticity_token" value="#{form_authenticity_token}">
          </form>
          <script>document.getElementById('auth-form').submit();</script>
        </body>
        </html>
      HTML
    end

    # 当前用户在本批股票中的已收藏 id 集合（单次查询，供结果列表显示「已收藏」小图标）
    # 筛选结果页与金字塔排行页共用
    def favorite_stock_ids(stocks)
        return [] unless user_signed_in?

        ids = stocks.map(&:id)
        return [] if ids.empty?

        current_user.user_favorites.where(stock_id: ids).pluck(:stock_id)
    end

    # 登录/注册后要跳回的页面：入口链接带 return_to（导航栏「登录」等），登录页/注册页渲染时暂存进 session，
    # Devise 默认的 after_sign_in_path_for 会读取（stored_location_for）并跳回，读取后自动清除。
    # 只接受站内路径（url_from 拒绝外域与 // 协议相对地址），并排除登录注册自身，避免跳转循环。
    RETURN_TO_EXCLUDED_PREFIXES = %w[/users/].freeze

    def store_return_to_location(location = params[:return_to])
        location = url_from(location)
        return if location.blank?
        return if RETURN_TO_EXCLUDED_PREFIXES.any? { |prefix| location.start_with?(prefix) }

        store_location_for(:user, location)
        # 未完成引导的新用户：放行本次目的页（引导延后一次），避免刚登录就被守卫拉去引导页
        session[:skip_onboarding_once] = true
    end

    # 鉴权/个性化页面输出 private, no-store：CDN 收到后不缓存，避免会员内容/302 响应被公共缓存。
    # 注意：Nginx 必须透传该头（不能 proxy_hide_header Cache-Control 覆盖成 public），否则不生效。
    def set_private_cache_headers
        return unless private_cache_request?
        response.headers["Cache-Control"] = "private, no-store"
    end

    def private_cache_request?
        return true if controller_name.in?(PRIVATE_CACHE_CONTROLLERS)
        (PRIVATE_CACHE_ACTIONS[controller_name] || []).include?(action_name)
    end

    # 注册引导兜底：新注册用户（onboarded_at 为空）除引导页外，一律先进引导页
    # 仅拦截 GET：POST 等写操作放行，避免新用户收藏/留言等动作被 302 静默丢弃
    # 注：Devise 控制器继承本类（config.parent_controller 未改），登录/注册等 GET 页同样受此守卫约束
    def redirect_to_onboarding_if_needed
        return unless user_signed_in?
        return if current_user.is_admin?
        return if current_user.onboarded_at.present?
        # 付费用户（会员/课程学员）不强制注册引导：后台开通会员、订单升级都只改 role，
        # 不写 onboarded_at，若不豁免会被守卫永久拉回引导页（2026-11 工单）。
        # 首次豁免即落库，避免会员到期/降级后重新被守卫拦截；残留的一次性放行标记一并清除
        if current_user.is_member? || current_user.is_student?
          current_user.update_column(:onboarded_at, Time.current)
          session.delete(:skip_onboarding_once)
          return
        end
        return unless request.get?
        # 带了来源页登录/注册的新用户：放行本次目的页（一次性），引导延后到下次导航
        # 标记在此处即被消费，避免跨多次导航残留；此处能走到说明用户尚未完成引导，
        # 顺带补一条免费额度提示，弥补被跳过的引导页告知
        if session.delete(:skip_onboarding_once)
          flash.now[:notice] = "15 次 AI 投研助手免费体验已到账，可在个人中心查看你的 Key" unless controller_name == "onboardings"
          return
        end
        return if controller_name == "onboardings"
        # 守卫的 302 发生在 set_private_cache_headers 之前（redirect 会中止回调链），
        # 必须单独打 no-store，避免跳转被 CDN 公共缓存后反复回放（同 2026-09-05 事故）
        response.headers["Cache-Control"] = "private, no-store"
        redirect_to onboarding_path
    end
end
