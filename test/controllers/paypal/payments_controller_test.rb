require "test_helper"

class Paypal::PaymentsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    Plan.create!(plan_code: "starter", name: "尝鲜包", price_cents: 500, quota: 20)
    Plan.create!(plan_code: "member_permanent", name: "永久会员", price_cents: 39_800,
                 quota: nil, is_member_upgrade: true, price_cents_usd: 7800)
    @original_client = PAYPAL_CLIENT
  end

  teardown do
    Object.send(:remove_const, :PAYPAL_CLIENT) if Object.const_defined?(:PAYPAL_CLIENT, false)
    Object.const_set(:PAYPAL_CLIENT, @original_client)
  end

  def stub_client(verify_result: true, capture_response: nil, create_response: nil, configured: true)
    stub = Object.new
    stub.define_singleton_method(:configured?) { configured }
    stub.define_singleton_method(:verify_webhook?) { |headers:, raw_body:| verify_result }
    stub.define_singleton_method(:capture_order) { |_| capture_response }
    stub.define_singleton_method(:create_order) { |**_| create_response }
    Object.send(:remove_const, :PAYPAL_CLIENT) if Object.const_defined?(:PAYPAL_CLIENT, false)
    Object.const_set(:PAYPAL_CLIENT, stub)
  end

  def capture_response(amount: "78.00")
    {
      "purchase_units" => [{
        "payments" => {
          "captures" => [{
            "id" => "cap-789",
            "status" => "COMPLETED",
            "amount" => { "value" => amount, "currency_code" => "USD" }
          }]
        }
      }]
    }
  end

  def paypal_order(user, plan_code: "member_permanent")
    user.orders.create!(
      title: "永久会员", amount_cents: 7800, currency: "usd",
      plan_code: plan_code, payment_method: "paypal", paypal_order_id: "PY-1"
    )
  end

  def webhook_payload(event_type: "PAYMENT.CAPTURE.COMPLETED", order_no: "HL20261209000001", capture_id: "cap-wh-1", amount: "78.00", resource_id: nil)
    {
      "id" => "evt-1", "event_type" => event_type,
      "resource" => {
        "id" => resource_id || capture_id,
        "reference_id" => order_no,
        "amount" => { "value" => amount, "currency_code" => "USD" },
        "supplementary_data" => { "related_ids" => { "order_id" => "PY-1" } }
      }
    }.to_json
  end

  test "webhook 验签通过且 capture completed 标记到账" do
    stub_client
    order = paypal_order(users(:one))
    payload = webhook_payload(order_no: order.order_no)

    post paypal_webhook_path, params: payload,
         headers: { "Content-Type" => "application/json", "PayPal-Auth-Algo" => "SHA256withRSA",
                    "PayPal-Cert-Url" => "https://api-m.paypal.com/v1/notifications/cert",
                    "PayPal-Transmission-Id" => "tid", "PayPal-Transmission-Sig" => "sig",
                    "PayPal-Transmission-Time" => "2026-12-09T00:00:00Z" }

    assert_response :ok
    assert order.reload.paid?
    assert_equal "cap-wh-1", order.paypal_capture_id
  end

  test "webhook 重复推送幂等，不重复发放" do
    stub_client
    order = paypal_order(users(:one))
    payload = webhook_payload(order_no: order.order_no)
    headers = { "Content-Type" => "application/json" }

    post paypal_webhook_path, params: payload, headers: headers
    post paypal_webhook_path, params: payload, headers: headers

    assert_equal 1, users(:one).api_keys.active.count
  end

  test "webhook 金额不匹配拒绝到账" do
    stub_client
    order = paypal_order(users(:one))

    post paypal_webhook_path, params: webhook_payload(order_no: order.order_no, amount: "9.99"),
         headers: { "Content-Type" => "application/json" }

    assert_response :ok
    assert_not order.reload.paid?
  end

  test "webhook 验签失败返回 401 不到账" do
    stub_client(verify_result: false)
    order = paypal_order(users(:one))

    post paypal_webhook_path, params: webhook_payload(order_no: order.order_no),
         headers: { "Content-Type" => "application/json" }

    assert_response :unauthorized
    assert_not order.reload.paid?
  end

  test "webhook CHECKOUT.ORDER.APPROVED 补 capture 到账" do
    stub_client(capture_response: capture_response)
    order = paypal_order(users(:one))

    post paypal_webhook_path, params: webhook_payload(event_type: "CHECKOUT.ORDER.APPROVED", resource_id: "PY-1"),
         headers: { "Content-Type" => "application/json" }

    assert_response :ok
    assert order.reload.paid?
    assert_equal "cap-789", order.paypal_capture_id
  end

  test "return 回跳 capture 成功跳订单页并到账" do
    stub_client(capture_response: capture_response)
    order = paypal_order(users(:one))
    sign_in users(:one)

    get paypal_return_path, params: { token: "PY-1" }

    assert_redirected_to order_path(order)
    assert order.reload.paid?
  end

  test "return 已支付订单直接跳订单页，不重复 capture" do
    captured = false
    stub = Object.new
    stub.define_singleton_method(:configured?) { true }
    stub.define_singleton_method(:capture_order) { |_| captured = true; capture_response }
    Object.send(:remove_const, :PAYPAL_CLIENT) if Object.const_defined?(:PAYPAL_CLIENT, false)
    Object.const_set(:PAYPAL_CLIENT, stub)

    order = paypal_order(users(:one))
    order.mark_as_paid!(transaction_id: "cap-already", notify_data: {})
    sign_in users(:one)

    get paypal_return_path, params: { token: "PY-1" }

    assert_redirected_to order_path(order)
    assert_not captured
    assert_equal "cap-already", order.reload.paypal_capture_id
  end

  test "return 订单不存在跳套餐页" do
    stub_client
    sign_in users(:one)

    get paypal_return_path, params: { token: "PY-NONE" }

    assert_redirected_to plans_path
  end

  test "cancel 回下单页" do
    stub_client
    order = paypal_order(users(:one))
    sign_in users(:one)

    get paypal_cancel_path, params: { token: "PY-1" }

    assert_redirected_to new_order_path(plan: order.plan_code)
  end

  test "下单创建 USD 订单并跳转 approval_url" do
    stub_client(create_response: { "id" => "PY-9", "approval_url" => "https://www.sandbox.paypal.com/checkoutnow?token=PY-9" })
    sign_in users(:one)

    assert_difference -> { users(:one).orders.count }, 1 do
      post orders_path, params: { plan: "member_permanent", payment_method: "paypal" }
    end

    assert_redirected_to "https://www.sandbox.paypal.com/checkoutnow?token=PY-9"
    order = users(:one).orders.last
    assert_equal "usd", order.currency
    assert_equal 7800, order.amount_cents
    assert_equal "PY-9", order.paypal_order_id
  end

  test "下单无美元价套餐拒绝" do
    stub_client
    sign_in users(:one)

    post orders_path, params: { plan: "starter", payment_method: "paypal" }

    assert_redirected_to new_order_path(plan: "starter")
    assert_match "暂不支持", flash[:alert]
  end

  test "下单 PayPal 未配置友好提示" do
    stub_client(configured: false)
    sign_in users(:one)

    post orders_path, params: { plan: "member_permanent", payment_method: "paypal" }

    assert_redirected_to new_order_path(plan: "member_permanent")
    assert_match "暂未开通", flash[:alert]
  end
end
