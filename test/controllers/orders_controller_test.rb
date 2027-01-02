require "test_helper"
require "minitest/mock"

class OrdersControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:one)
    Plan.create!(plan_code: "starter", name: "尝鲜包", price_cents: 500, quota: 20)
    Plan.create!(plan_code: "member_permanent", name: "永久会员", price_cents: 39_800, quota: nil, is_member_upgrade: true)
    Plan.create!(plan_code: "student_course", name: "HOLDLE-课程学员", price_cents: 26_800, quota: 15, is_student_upgrade: true)
    Plan.create!(plan_code: "member_from_student", name: "HOLDLE-会员（学员补差价）", price_cents: 13_000, quota: nil, is_member_upgrade: true)
  end

  # 应用初始化定义的 ALIPAY_CLIENT 是顶层常量（Object::ALIPAY_CLIENT）。个别用例会把
  # const_set 到 OrdersController 命名空间以遮蔽它。teardown 必须清除该遮蔽常量，让后续
  # 测试回落回顶层真实值，防止污染同 worker 进程。顶层常量本身从不被测试改动，无需恢复。
  teardown do
    OrdersController.send(:remove_const, :ALIPAY_CLIENT) if OrdersController.const_defined?(:ALIPAY_CLIENT, false)
  end

  test "合法 plan 渲染下单页" do
    get new_order_path(plan: "starter")
    assert_response :success
    assert_match "尝鲜包", response.body
  end

  test "缺省 plan 走 398 永久会员（主推入口）" do
    get new_order_path
    assert_response :success
    assert_match "永久会员", response.body
  end

  test "非法 plan 明确报错跳回 join，不再静默回退高价" do
    get new_order_path(plan: "nonexistent_plan")
    assert_redirected_to join_path
    assert_equal "套餐不存在或已下架，请重新选择", flash[:alert]
  end

  # ===== 课程学员档位（v1.78.0）=====

  test "非学员访问补差档下单页：按套餐不存在拦截" do
    get new_order_path(plan: "member_from_student")
    assert_redirected_to join_path
    assert_equal "套餐不存在或已下架，请重新选择", flash[:alert]
  end

  test "学员重复购买 268 学员档被拦截：避免履约 no-op 白花冤枉钱" do
    users(:one).update!(role: :student)
    get new_order_path(plan: "student_course")
    assert_redirected_to root_path
    assert_match(/无需重复购买/, flash[:notice])
  end

  test "学员可访问补差档下单页并显示 130" do
    users(:one).update!(role: :student)
    get new_order_path(plan: "member_from_student")
    assert_response :success
    assert_match "HOLDLE-会员（学员补差价）", response.body
  end

  test "未登录访问下单页重定向登录" do
    sign_out users(:one)
    get new_order_path
    assert_redirected_to new_user_session_path
  end

  # ===== 支付成功落地页（T7 支付流程改造） =====

  def build_active_key(user, plan_code: "starter", quota: 20)
    plain = "hl_" + SecureRandom.hex(8)
    ApiKey.create!(
      key_hash: Digest::SHA256.hexdigest(plain),
      key_prefix: plain[0, 11],
      key_plaintext: plain, # 加密列明文，落地页展示与安装提示词依赖
      user: user,
      plan_code: plan_code,
      quota_remaining: quota,
      quota_total: quota
    )
    plain
  end

  test "支付成功订单渲染落地页：普通用户可见 Key、复制按钮与安装提示词（v1.39.0 起开放）" do
    plain = build_active_key(users(:one))
    order = users(:one).orders.create!(title: "尝鲜包", amount_cents: 500, plan_code: "starter", quota: 20, status: "paid")

    get order_path(order)

    assert_response :success
    assert_match "支付成功，已自动开通", response.body
    assert_match plain, response.body
    assert_match "复制 Key", response.body
    assert_match "安装提示词", response.body
    assert_match "ai.holdle.com/mcp", response.body
    assert_match "使用规则（必须遵守）", response.body
    assert_select "[data-ai-install-prompt] > button", text: "复制安装提示词", count: 1
    assert_select "[data-ai-install-prompt] details:not([open]) textarea", text: /#{Regexp.escape(plain)}/
    assert_select "[data-ai-technical-key] details:not([open]) textarea", text: plain
    assert_select "[data-ai-install-prompt] details[open], [data-ai-technical-key] details[open]", count: 0
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "strict-origin", response.headers["Referrer-Policy"]
    assert_select "script[src*='clarity'], script[src*='hm.baidu']", count: 0
  end

  test "支付成功落地页：admin 可见安装提示词（含服务地址）" do
    sign_in users(:two) # admin
    plain = build_active_key(users(:two))
    order = users(:two).orders.create!(title: "尝鲜包", amount_cents: 500, plan_code: "starter", quota: 20, status: "paid")

    get order_path(order)

    assert_response :success
    assert_match "安装提示词", response.body
    assert_match "ai.holdle.com/mcp", response.body
    assert_match "使用规则（必须遵守）", response.body
    assert_match "holdle_get_rules", response.body
  end

  test "支付成功落地页：无 Key 时提示前往个人中心查看" do
    order = users(:one).orders.create!(title: "尝鲜包", amount_cents: 500, plan_code: "starter", quota: 20, status: "paid")

    get order_path(order)

    assert_response :success
    assert_match "支付成功，已自动开通", response.body
    assert_match "请前往个人中心查看你的 Key", response.body
  end

  test "支付成功落地页：缺失明文、错误明文、不可解密明文不替换有效旧Key" do
    key = ApiKey.create!(
      key_hash: Digest::SHA256.hexdigest("hl_old_plain"),
      key_prefix: "hl_oldxxx",
      user: users(:one),
      plan_code: "starter",
      quota_remaining: 20,
      quota_total: 20
    )
    order = users(:one).orders.create!(title: "尝鲜包", amount_cents: 500, plan_code: "starter", quota: 20, status: "paid")
    original_hash = key.key_hash

    [nil, "incorrect_synthetic_plaintext", :corrupt].each do |plain|
      if plain == :corrupt
        # Write invalid encrypted storage directly; do not let Rails encrypt it anew.
        ApiKey.connection.execute(%Q{UPDATE api_keys SET key_plaintext = '{"p":"!!!!","h":{}}' WHERE id = #{key.id.to_i}})
        assert_raises(ActiveRecord::Encryption::Errors::Decryption) { key.reload.key_plaintext }
      else
        key.update!(key_plaintext: plain)
      end
      assert_no_difference ["ApiKey.count", "UsageLog.count"] do
        get order_path(order)
      end
      assert_response :success
      assert_match "支付成功，已自动开通", response.body
      assert_match "旧 Key 可能仍可在已配置的客户端正常使用", response.body
      assert_select "a[href=?]", users_profile_path(anchor: "ai-install"), count: 1
      assert_select "[data-ai-install-prompt], [data-ai-technical-key]", count: 0
      assert_select "button", text: "复制 Key", count: 0
      assert_select "button", text: "复制安装提示词", count: 0
      refute_includes response.body, "hl_old"
      refute_includes response.body, "incorrect_synthetic_plaintext"
      assert_equal original_hash, key.reload.key_hash
      assert_equal 20, key.quota_remaining
      assert_equal "active", key.status
      assert_equal "paid", order.reload.status
      assert_equal 500, order.amount_cents
    end
  end

  test "未支付订单仍渲染支付页（回归）" do
    order = users(:one).orders.create!(title: "尝鲜包", amount_cents: 500, plan_code: "starter", quota: 20)

    get order_path(order)

    assert_response :success
    assert_no_match "支付成功，已自动开通", response.body
  end

  # ===== 支付宝下单 =====

  def stub_alipay_client(active: true)
    ENV["ALIPAY_APP_ID"] = "test-alipay-app" if active
    if active
      stub_client = Class.new do
        def page_execute_url(**); "https://openapi.alipay.com/gateway.do?app_id=wap"; end
      end.new
      # 在控制器自身命名空间内遮蔽顶层 ALIPAY_CLIENT（false 不查祖先，避免命中顶层 nil）
      OrdersController.send(:remove_const, :ALIPAY_CLIENT) if OrdersController.const_defined?(:ALIPAY_CLIENT, false)
      OrdersController.const_set(:ALIPAY_CLIENT, stub_client)
    end
  end

  test "支付宝下单（手机 UA）生成 wap 订单并直接跳转支付宝 H5 收银台" do
    stub_alipay_client
    sign_in users(:one)
    cashier = "https://mclient.alipay.com/h5pay/h5RouteAppSenior/index.html?cookieToken=xx"
    AlipayWapResolver.stub(:resolve, cashier) do
      post orders_path, params: {
        plan: "starter",
        payment_method: "alipay",
        authenticity_token: "x"
      }, headers: { "User-Agent" => "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) Safari" }
    end

    order = users(:one).orders.order(:created_at).last
    assert_response :redirect
    assert_redirected_to "https://mclient.alipay.com/h5pay/h5RouteAppSenior/index.html?cookieToken=xx"
    assert_equal "alipay_wap", order.payment_method
    # 数据库仍保存原始网关 URL，收银台地址仅作为跳转临场使用
    assert_equal "https://openapi.alipay.com/gateway.do?app_id=wap", order.code_url
  end

  test "支付宝下单（桌面 UA）生成电脑网站支付订单并跳转" do
    stub_alipay_client
    sign_in users(:one)
    post orders_path, params: {
      plan: "starter",
      payment_method: "alipay",
      authenticity_token: "x"
    }, headers: { "User-Agent" => "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120" }

    order = users(:one).orders.order(:created_at).last
    assert_response :redirect
    assert_redirected_to order_path(order)
    assert_equal "alipay_page", order.payment_method
    assert_equal "https://openapi.alipay.com/gateway.do?app_id=wap", order.code_url
  end

  test "支付宝未配置（ALIPAY_CLIENT 为 nil）时提交，重定向回带 plan 的下单页而非回退高价（回归）" do
    # 在控制器命名空间内显式遮蔽 ALIPAY_CLIENT 为 nil（与 stub_alipay_client 同模式），
    # 使 unless ALIPAY_CLIENT 触发「未配置」分支
    OrdersController.send(:remove_const, :ALIPAY_CLIENT) if OrdersController.const_defined?(:ALIPAY_CLIENT, false)
    OrdersController.const_set(:ALIPAY_CLIENT, nil)
    sign_in users(:one)
    post orders_path, params: {
      plan: "starter",
      payment_method: "alipay",
      authenticity_token: "x"
    }, headers: { "User-Agent" => "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120" }

    # 不应创建订单（未配置直接返回）
    assert_equal 0, users(:one).orders.where(payment_method: "alipay_page").count
    # 重定向到带 plan=starter 的下单页（而非回退高价 / 无参罕见页）
    assert_redirected_to new_order_path(plan: "starter")
  end
end
