# Rails 路由动态响应：包括未进入控制器的 Warden 认证失败。
# 置于 Flash 后、认证前；由 Rails Static/Nginx 直接提供的静态文件不经此处。
module Middleware
  class HoldleNoStore
    def initialize(app)
      @app = app
    end

    def call(env)
      status, headers, body = @app.call(env)
      headers = headers.dup
      headers.keys.each { |key| headers.delete(key) if key.downcase == "cache-control" }
      headers["cache-control"] = "private, no-store"
      [status, headers, body]
    end
  end
end
