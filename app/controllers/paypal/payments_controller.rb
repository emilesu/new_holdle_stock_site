class Paypal::PaymentsController < ApplicationController
  # webhook 为 PayPal 服务端调用，无 CSRF token
  skip_before_action :verify_authenticity_token, only: [:webhook]

  # PayPal 同步回跳（用户付完款跳回；?token=<PayPal 订单号>）。
  # 到账主通道：立即 capture → mark_as_paid!；webhook 兜底（用户回跳失败/浏览器中断）。
  def return_url
    order = Order.find_by(paypal_order_id: params[:token])

    # 查不到订单（页面过期/手动访问）→ 跳套餐页，杜绝回退高价下单页
    unless order
      return redirect_to plans_path, alert: "支付结果确认中，请稍后在订单页查看"
    end

    capture_paypal_order(order) unless order.paid?
    redirect_to order_path(order)
  end

  # 用户在 PayPal 取消支付 → 回下单页重新发起
  def cancel
    order = Order.find_by(paypal_order_id: params[:token])
    return redirect_to plans_path unless order

    redirect_to new_order_path(plan: order.plan_code), alert: "PayPal 支付已取消"
  end

  # PayPal 异步通知。验签通过才处理；处理不了的事件也返回 200，避免 PayPal 无限重试
  def webhook
    unless PAYPAL_CLIENT&.configured?
      Rails.logger.error "[PayPal] webhook: PAYPAL_CLIENT 未配置"
      return head :unauthorized
    end

    pp_headers = {
      "paypal-auth-algo" => request.headers["PayPal-Auth-Algo"],
      "paypal-cert-url" => request.headers["PayPal-Cert-Url"],
      "paypal-transmission-id" => request.headers["PayPal-Transmission-Id"],
      "paypal-transmission-sig" => request.headers["PayPal-Transmission-Sig"],
      "paypal-transmission-time" => request.headers["PayPal-Transmission-Time"]
    }

    unless PAYPAL_CLIENT.verify_webhook?(headers: pp_headers, raw_body: request.raw_post)
      Rails.logger.error "[PayPal] webhook 验签失败"
      return head :unauthorized
    end

    event = JSON.parse(request.raw_post)
    case event["event_type"]
    when "PAYMENT.CAPTURE.COMPLETED"
      handle_capture_completed(event)
    when "CHECKOUT.ORDER.APPROVED"
      # 用户在 PayPal 完成授权但回跳中断（浏览器崩溃/断网）：webhook 侧补 capture，钱不丢单不漏
      order = Order.find_by(paypal_order_id: event.dig("resource", "id"))
      capture_paypal_order(order) if order && !order.paid?
    end

    head :ok
  end

  private

  # CHECKOUT.ORDER.APPROVED 补 capture 成功后，PayPal 会再推 PAYMENT.CAPTURE.COMPLETED，两路幂等
  def handle_capture_completed(event)
    resource = event["resource"]
    order = Order.find_by(order_no: resource["reference_id"]) ||
            Order.find_by(paypal_order_id: resource.dig("supplementary_data", "related_ids", "order_id"))

    unless order
      Rails.logger.error "[PayPal] webhook: 找不到订单 reference_id=#{resource["reference_id"]}"
      return
    end

    return if order.paid?

    # 金额 + 币种校验（与支付宝 notify 同策略：不符直接拒绝到账）
    expected = format("%.2f", order.amount_cents / 100.0)
    if resource.dig("amount", "value") != expected || resource.dig("amount", "currency_code") != "USD"
      Rails.logger.error "[PayPal] webhook 金额/币种不匹配 order=#{order.order_no} 回调=#{resource.dig("amount", "value")} #{resource.dig("amount", "currency_code")} 期望=#{expected} USD"
      return
    end

    order.mark_as_paid!(transaction_id: resource["id"], notify_data: event)
    Rails.logger.info "[PayPal] Order #{order.order_no} paid successfully (webhook)"
  end

  # capture 幂等：PayPal-Request-Id 固定为订单号，重复调用返回同一 capture；mark_as_paid! 自身幂等
  def capture_paypal_order(order)
    resp = PAYPAL_CLIENT.capture_order(order.paypal_order_id)
    capture = resp.dig("purchase_units", 0, "payments", "captures", 0)

    unless capture && capture["status"] == "COMPLETED"
      Rails.logger.error "[PayPal] capture 未完成 order=#{order.order_no} status=#{capture&.dig("status")}"
      return
    end

    # 金额 + 币种校验（与支付宝 notify 同策略）
    expected = format("%.2f", order.amount_cents / 100.0)
    if capture.dig("amount", "value") != expected || capture.dig("amount", "currency_code") != "USD"
      Rails.logger.error "[PayPal] capture 金额/币种不匹配 order=#{order.order_no} capture=#{capture.dig("amount", "value")} #{capture.dig("amount", "currency_code")} 期望=#{expected} USD"
      return
    end

    order.mark_as_paid!(transaction_id: capture["id"], notify_data: resp)
    Rails.logger.info "[PayPal] Order #{order.order_no} paid successfully (capture)"
  rescue PaypalClient::Error => e
    Rails.logger.error "[PayPal] capture failed order=#{order.order_no}: #{e.message}"
  end
end
