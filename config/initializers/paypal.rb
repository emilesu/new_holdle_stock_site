# PaypalClient：PayPal REST 轻量客户端（Orders API v2），轻量封装见 app/services/paypal_client.rb
# 注意：app/services 的类在 initializer 阶段尚未被加载，必须显式 require
# （ALIPAY_CLIENT 无此问题，因为 alipay gem 随 Gemfile 预加载）
require_relative "../../app/services/paypal_client"

# 未配置凭证时 PAYPAL_CLIENT 为 nil，PayPal 支付入口会友好提示（与 ALIPAY_CLIENT 同策略）
PAYPAL_CLIENT = if ENV["PAYPAL_CLIENT_ID"].present? && ENV["PAYPAL_CLIENT_SECRET"].present?
  PaypalClient.new(
    client_id: ENV["PAYPAL_CLIENT_ID"],
    client_secret: ENV["PAYPAL_CLIENT_SECRET"],
    env: ENV["PAYPAL_ENV"] || "sandbox",
    webhook_id: ENV["PAYPAL_WEBHOOK_ID"].presence
  )
end
