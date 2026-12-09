# PaypalClient：PayPal REST 轻量客户端（Orders API v2 + Webhook 验签），不引 SDK
# 环境变量：
# - PAYPAL_CLIENT_ID / PAYPAL_CLIENT_SECRET：开发者后台 REST App 凭证
# - PAYPAL_ENV：sandbox | live（缺省 sandbox）
# - PAYPAL_WEBHOOK_ID：Webhook ID（验签用，live 配置 webhook 后获得）
#
# 接口对应关系（与微信/支付宝对照）：
# - create_order   ≈ 统一下单 / alipay.trade.page.pay（服务端创建，拿 approval_url 跳收银台）
# - capture_order  ≈ 用户付款后的收款确认（幂等：PayPal-Request-Id 固定为订单号）
# - verify_webhook?≈ 支付宝 notify 验签（走 PayPal 验签 API，不手搓证书链）
require "json"
require "net/http"
require "uri"

class PaypalClient
  class Error < StandardError; end

  API_BASES = {
    "sandbox" => "https://api-m.sandbox.paypal.com",
    "live"    => "https://api-m.paypal.com"
  }.freeze

  def initialize(client_id:, client_secret:, env: "sandbox", webhook_id: nil)
    @client_id = client_id
    @client_secret = client_secret
    @base_url = API_BASES.fetch(env.to_s, API_BASES["sandbox"])
    @webhook_id = webhook_id
    @token = nil
    @token_expires_at = 0
  end

  def configured?
    @client_id.present? && @client_secret.present?
  end

  # 创建 PayPal 订单，返回 { "id" => 订单号, "approval_url" => 收银台跳转地址 }
  def create_order(order:, return_url:, cancel_url:)
    body = {
      intent: "CAPTURE",
      purchase_units: [{
        reference_id: order.order_no,
        description: order.title.to_s[0, 127], # PayPal description 上限 127 字符
        amount: { currency_code: "USD", value: format("%.2f", order.amount_cents / 100.0) }
      }],
      application_context: {
        brand_name: "HOLD LE",
        user_action: "PAY_NOW",
        return_url: return_url,
        cancel_url: cancel_url
      }
    }
    resp = api_request(:post, "/v2/checkout/orders", body: body)
    approval_url = resp["links"]&.find { |l| l["rel"] == "approve" }&.dig("href")
    raise Error, "PayPal 订单创建失败：响应缺少 approve 链接" unless approval_url

    { "id" => resp["id"], "approval_url" => approval_url }
  end

  def get_order(paypal_order_id)
    api_request(:get, "/v2/checkout/orders/#{paypal_order_id}")
  end

  # 扣款。PayPal-Request-Id 固定为订单号：回跳/webhook/重试重复调用返回同一 capture，不会重复扣款
  def capture_order(paypal_order_id)
    api_request(:post, "/v2/checkout/orders/#{paypal_order_id}/capture",
                body: {}, request_id: paypal_order_id)
  end

  # Webhook 验签，headers 传小写化的 PayPal-* 请求头，raw_body 为原始请求体
  def verify_webhook?(headers:, raw_body:)
    raise Error, "PAYPAL_WEBHOOK_ID 未配置" if @webhook_id.blank?

    body = {
      auth_algo: headers["paypal-auth-algo"],
      cert_url: headers["paypal-cert-url"],
      transmission_id: headers["paypal-transmission-id"],
      transmission_sig: headers["paypal-transmission-sig"],
      transmission_time: headers["paypal-transmission-time"],
      webhook_id: @webhook_id,
      webhook_event: JSON.parse(raw_body)
    }
    resp = api_request(:post, "/v1/notifications/verify-webhook-signature", body: body)
    resp["verification_status"] == "SUCCESS"
  rescue JSON::ParserError
    false
  end

  private

  def api_request(method, path, body: nil, request_id: nil)
    uri = URI.join(@base_url, path)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.open_timeout = 5
    http.read_timeout = 15

    req = method == :get ? Net::HTTP::Get.new(uri) : Net::HTTP::Post.new(uri)
    req["Authorization"] = "Bearer #{access_token}"
    req["Content-Type"] = "application/json"
    req["PayPal-Request-Id"] = request_id if request_id
    req.body = JSON.generate(body) if body

    resp = http.request(req)
    parsed = resp.body.to_s.empty? ? {} : JSON.parse(resp.body)
    unless resp.is_a?(Net::HTTPSuccess)
      msg = parsed["message"] || parsed["error_description"] || resp.body.to_s[0, 200]
      raise Error, "PayPal API #{path} #{resp.code}: #{msg}"
    end
    parsed
  rescue JSON::ParserError => e
    raise Error, "PayPal API 响应解析失败: #{e.message}"
  end

  # OAuth token 内存缓存（提前 60 秒过期刷新）
  def access_token
    return @token if @token && Time.current < @token_expires_at

    uri = URI.join(@base_url, "/v1/oauth2/token")
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.open_timeout = 5
    http.read_timeout = 15

    req = Net::HTTP::Post.new(uri)
    req.basic_auth(@client_id, @client_secret)
    req.set_form_data(grant_type: "client_credentials")

    resp = http.request(req)
    data = JSON.parse(resp.body)
    unless resp.is_a?(Net::HTTPSuccess)
      raise Error, "PayPal OAuth 失败: #{data['error_description'] || resp.body.to_s[0, 200]}"
    end

    @token = data["access_token"]
    @token_expires_at = Time.current + data["expires_in"].to_i - 60
    @token
  rescue JSON::ParserError => e
    raise Error, "PayPal OAuth 响应解析失败: #{e.message}"
  end
end
