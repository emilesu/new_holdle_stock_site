require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot. This eager loads most of Rails and
  # your application in memory, allowing both threaded web servers
  # and those relying on copy on write to perform better.
  # Rake tasks automatically ignore this option for performance.
  config.eager_load = true

  # Full error reports are disabled and caching is turned on.
  config.consider_all_requests_local = false
  config.action_controller.perform_caching = true

  # Ensures that a master key has been made available in ENV["RAILS_MASTER_KEY"], config/master.key, or an environment
  # key such as config/credentials/production.key. This key is used to decrypt credentials (and other encrypted files).
  # config.require_master_key = true

  # Disable serving static files from `public/`, relying on NGINX/Apache to do so instead.
  # config.public_file_server.enabled = false

  # Compress CSS using a preprocessor.
  # config.assets.css_compressor = :sass

  # Do not fall back to assets pipeline if a precompiled asset is missed.
  config.assets.compile = false

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Specifies the header that your server uses for sending files.
  # config.action_dispatch.x_sendfile_header = "X-Sendfile" # for Apache
  # config.action_dispatch.x_sendfile_header = "X-Accel-Redirect" # for NGINX

  # Store uploaded files on the local file system (see config/storage.yml for options).
  config.active_storage.service = :local

  # Mount Action Cable outside main process or domain.
  # config.action_cable.mount_path = nil
  # config.action_cable.url = "wss://example.com/cable"
  # config.action_cable.allowed_request_origins = [ "http://example.com", /http:\/\/example.*/ ]

  # Nginx 处理 SSL 终结，内部 Puma 始终通过 HTTP 接收请求
  # 启用后 Rails 会认为所有请求都是 HTTPS（secure cookie、HSTS 等行为正确）
  config.assume_ssl = true

  # 由 Nginx 处理 HTTPS 强制跳转，不依赖 Rails 的 force_ssl
  config.force_ssl = false
  # force_ssl 未启用，因此会话 Cookie 必须明确标记 Secure。
  # 保持现有 cookie 名、SameSite=Lax 与加密密钥兼容，避免影响已登录会话。
  config.session_store :cookie_store, key: "_stock_website_session",
    secure: true, httponly: true, same_site: :lax


  # Log to STDOUT by default
  config.logger = ActiveSupport::Logger.new(STDOUT)
    .tap  { |logger| logger.formatter = ::Logger::Formatter.new }
    .then { |logger| ActiveSupport::TaggedLogging.new(logger) }

  # Prepend all log lines with the following tags.
  config.log_tags = [ :request_id ]

  # "info" includes generic and useful information about system operation, but avoids logging too much
  # information to avoid inadvertent exposure of personally identifiable information (PII). If you
  # want to log everything, set the level to "debug".
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Use a different cache store in production.
  # config.cache_store = :mem_cache_store

  # Use a real queuing backend for Active Job (and separate queues per environment).
  config.active_job.queue_adapter = :solid_queue
  config.active_job.queue_name_prefix = "stock_website_production"

  config.action_mailer.perform_caching = false

  # PR-2 邮件通道：重置密码/改邮等 Devise 邮件的链接域名
  config.action_mailer.default_url_options = { host: "www.holdle.com", protocol: "https" }

  # SMTP 凭据从 .env.production 读取（腾讯云 SES / 阿里云 DirectMail 等均可）。
  # 465 端口走隐式 SSL，其余端口（25/587）走 STARTTLS。
  # 未配置 SMTP_ADDRESS 时保持默认 localhost 投递——配合 raise_delivery_errors=true
  # 会立即报错暴露问题，而不是静默失败让用户永远收不到重置邮件。
  if ENV["SMTP_ADDRESS"].present?
    smtp_port = ENV.fetch("SMTP_PORT", "465").to_i
    config.action_mailer.delivery_method = :smtp
    config.action_mailer.smtp_settings = {
      address: ENV.fetch("SMTP_ADDRESS"),
      port: smtp_port,
      domain: ENV.fetch("SMTP_DOMAIN", "holdle.com"),
      user_name: ENV.fetch("SMTP_USER_NAME"),
      password: ENV.fetch("SMTP_PASSWORD"),
      authentication: :plain,
      ssl: smtp_port == 465,
      enable_starttls_auto: smtp_port != 465,
      open_timeout: 10,
      read_timeout: 30
    }
  end
  config.action_mailer.raise_delivery_errors = true

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Enable DNS rebinding protection and other `Host` header attacks.
  config.hosts = [
    "test.holdle.com",                  # 测试域名
    /.*\.holdle\.com/,                  # 所有 holdle.com 子域名（www.holdle.com 等）
    "localhost",                        # 本地健康检查
    "127.0.0.1"                         # MCP 服务同机直连 Rails（T7 计费接口）
  ]
  # Skip DNS rebinding protection for the default health check endpoint.
  config.host_authorization = { exclude: ->(request) { request.path == "/up" } }

  # T7 Phase3：Active Record 加密（api_keys.key_plaintext）密钥从 .env.production 读取（缺失即报错）
  config.active_record.encryption.primary_key = ENV.fetch("AR_ENCRYPTION_PRIMARY_KEY")
  config.active_record.encryption.deterministic_key = ENV.fetch("AR_ENCRYPTION_DETERMINISTIC_KEY")
  config.active_record.encryption.key_derivation_salt = ENV.fetch("AR_ENCRYPTION_KEY_DERIVATION_SALT")
end
