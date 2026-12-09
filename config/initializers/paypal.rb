# PayPal 客户端（Orders API v2），轻量封装见 app/services/paypal_client.rb
# 未配置凭证时 PAYPAL_CLIENT 为 nil，PayPal 支付入口会友好提示（与 ALIPAY_CLIENT 同策略）
PAYPAL_CLIENT = if ENV["PAYPAL_CLIENT_ID"].present? && ENV["PAYPAL_CLIENT_SECRET"].present?
  PaypalClient.new(
    client_id: ENV["PAYPAL_CLIENT_ID"],
    client_secret: ENV["PAYPAL_CLIENT_SECRET"],
    env: ENV["PAYPAL_ENV"] || "sandbox",
    webhook_id: ENV["PAYPAL_WEBHOOK_ID"].presence
  )
end
