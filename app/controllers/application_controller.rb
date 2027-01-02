class ApplicationController < ActionController::Base
    # app/controllers/application_controller.rb
    include Pundit::Authorization
    rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized

    before_action :set_private_cache_headers
    after_action :protect_non_html_referrer
    before_action :clear_video_tag_for_authenticated_user
    before_action :redirect_to_onboarding_if_needed
    after_action :capture_public_video_tag

    # 全站动态 HTML 共享同一套含账号状态、未读消息、CSRF 的布局。
    # 默认禁止共享缓存；避免新增会员页面遗漏白名单、串账号及错误 302 回放。
    # Nginx 同步透传 Set-Cookie，并禁止缓存动态响应；带指纹静态资源继续缓存。
    # 生产环境 Nginx 处理 SSL 终结，内部 Puma 始终使用 HTTP
    # HSTS（Strict-Transport-Security）统一由 CDN 层配置，Rails 不输出该头

    def user_not_authorized
        flash[:alert] = "您暂无权限访问该页面"
        redirect_to request.referer || root_path
    end

    # 当前用户未读的站长回复数（悬浮按钮红点 / 导航栏「我的留言」红圈共用，单请求 memo 避免重复查询）
    helper_method :unread_messages_count, :safe_return_to_location, :public_analytics_request?, :sensitive_frontend_page?

    def unread_messages_count
        return 0 unless user_signed_in?

        @unread_messages_count ||= current_user.messages.unread_for_user.count
    end

    private

    # First-party signup attribution: authenticated visitors never carry an anonymous tag.
    def clear_video_tag_for_authenticated_user
        VideoAttribution.clear(session) if user_signed_in?
    end

    def capture_public_video_tag
        # Also clean after authentication (e.g. password reset/confirmation), not just
        # on the next request: no anonymous tag should remain on an authenticated session.
        if user_signed_in? || !VideoAttribution.enabled?
          clear_video_tag
          return
        end

        public_article = controller_name == "articles" && action_name == "show" &&
                         @article&.published? && @article.public?
        VideoAttribution.capture(request: request, response: response, session: session, public_article: public_article)
    end

    def record_video_signup(user)
        VideoAttribution.record_signup(user: user, session: session, signed_in_before: user_signed_in?)
    end

    def clear_video_tag
        VideoAttribution.clear(session)
    end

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
    # 只新增安装区这一精确允许的账号内目标。其他 /users/ 路径仍拦截，避免登录循环。
    def safe_return_to_location(location = params[:return_to])
        raw = Array(location).first
        return nil unless raw.is_a?(String)
        trusted = url_from(raw)
        return nil if trusted.blank?
        uri = URI.parse(trusted)
        path = uri.path.to_s
        decoded = URI::DEFAULT_PARSER.unescape(path)
        return nil unless decoded.start_with?("/") && !decoded.start_with?("//")
        return nil if decoded.include?("\\") || decoded.match?(/[[:cntrl:]]/) || decoded.split("/").any? { |p| %w[. ..].include?(p) }
        if decoded == "/users" || decoded.start_with?("/users/")
          return nil unless path == "/users/profile" && uri.query.nil? && [nil, "ai-install"].include?(uri.fragment)
        end
        [path, uri.query && "?#{uri.query}", uri.fragment && "##{uri.fragment}"].compact.join
    rescue URI::InvalidURIError, ArgumentError
        nil
    end

    def store_return_to_location(location = params[:return_to])
        location = safe_return_to_location(location)
        return if location.blank?

        store_location_for(:user, location)
        # 未完成引导的新用户：放行本次目的页（引导延后一次），避免刚登录就被守卫拉去引导页
        session[:skip_onboarding_once] = true
    end

    # 所有应用动态响应（含登录态、公网页、会员内容及重定向）默认禁止共享缓存。
    def set_private_cache_headers
        response.headers["Cache-Control"] = "private, no-store"
        # Interactive HTML must allow the browser to send its real same-origin
        # Origin on native POSTs (including OAuth, login, binding and payment).
        # no-referrer causes Chrome Origin:null, which Rails correctly rejects.
        # strict-origin exposes at most the site's origin; never the path/query.
        unless public_analytics_request?
          api_or_json = request.path.start_with?("/api/") || request.format.json?
          response.headers["Referrer-Policy"] = api_or_json ? "no-referrer" : "strict-origin"
        end
    end

    # Do not needlessly relax referrer on actual non-HTML responses, e.g. APIs.
    # HTML and redirect/auto-submit forms keep strict-origin.
    def protect_non_html_referrer
        if response.headers["Referrer-Policy"] == "strict-origin" &&
           response.media_type.present? &&
           !%w[text/html application/xhtml+xml text/vnd.turbo-stream.html].include?(response.media_type)
          response.headers["Referrer-Policy"] = "no-referrer"
        end
    end

    # 仅无登录、明确公开的网站内容页加载第三方访问分析；不采集登录、私有 Key、
    # 订单、支付回调、未公开课程/文章、带任意非营销参数的 URL。
    ANALYTICS_PUBLIC_PATH = %r{\A(?:/|/ai-assistant|/courses|/join|/plans|/articles|/video|/about|/terms|/privacy|/pyramid|/window-watch|/(?:courses|articles|lessons)/[0-9]+|/stocks/[A-Za-z0-9._-]+)\z}.freeze
    ANALYTICS_UTM_KEYS = %w[utm_source utm_medium utm_campaign utm_content utm_term].freeze

    def public_analytics_request?
        return false if user_signed_in? || !request.get? || !ANALYTICS_PUBLIC_PATH.match?(request.path)
        request.query_parameters.all? do |key, value|
            ANALYTICS_UTM_KEYS.include?(key) && value.is_a?(String) && value.match?(/\A[A-Za-z0-9._-]{1,80}\z/)
        end
    end

    def sensitive_frontend_page?
        request.path.match?(%r{\A/(?:users|orders|onboarding|admin|wechat|alipay|paypal|messages|oauth)(?:/|$)}) ||
          request.query_parameters.keys.any? { |key| key.match?(/token|secret|password|api[_-]?key|email|openid|^code$|^state$/i) }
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
          flash.now[:notice] = "15 次 AI 投研助手免费体验已到账，可在个人中心复制安装提示词" unless controller_name == "onboardings"
          return
        end
        return if controller_name == "onboardings"
        # 守卫的 302 发生在 set_private_cache_headers 之前（redirect 会中止回调链），
        # 必须单独打 no-store，避免跳转被 CDN 公共缓存后反复回放（同 2026-09-05 事故）
        response.headers["Cache-Control"] = "private, no-store"
        redirect_to onboarding_path
    end
end
