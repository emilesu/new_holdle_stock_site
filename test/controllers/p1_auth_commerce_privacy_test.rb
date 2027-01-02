require "test_helper"
require "minitest/mock"
class P1AuthCommercePrivacyTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @analytics_env = ENV.values_at("BAIDU_ANALYTICS_SITE_ID", "CLARITY_PROJECT_ID")
    ENV["BAIDU_ANALYTICS_SITE_ID"] = "synthetic_analytics"
    ENV["CLARITY_PROJECT_ID"] = "synthetic_clarity"
    Plan.create!(plan_code: "member_permanent", name: "会员", price_cents: 39_800, quota: nil, is_member_upgrade: true)
    Plan.create!(plan_code: "student_course", name: "学员", price_cents: 26_800, quota: 15, is_student_upgrade: true)
    Plan.create!(plan_code: "member_from_student", name: "学员补差价", price_cents: 13_000, quota: nil, is_member_upgrade: true)
  end

  teardown do
    %w[BAIDU_ANALYTICS_SITE_ID CLARITY_PROJECT_ID].zip(@analytics_env).each { |k,v| ENV[k]=v }
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:wechat_mobile] = nil
  end

  test "匿名公开营销页面保留统计，但仅允许营销参数并保护Turbo跨边界" do
    get ai_assistant_path(utm_source: "bilibili", utm_medium: "video", utm_campaign: "investment_lab_01")
    assert_response :success
    assert_includes response.body, "hm.baidu.com/hm.js"
    assert_includes response.body, "www.clarity.ms/tag/"
    assert_includes response.body, "turbo:before-visit"
    assert_select 'meta[name="holdle-analytics-context"][content="public"]'
    assert_select 'meta[name="holdle-analytics-context"][data-turbo-track="reload"]'
    get ai_assistant_path(reset_password_token: "synthetic-secret-token")
    assert_response :success
    assert_no_external_tracking
    refute_includes response.body, "cdn.jsdelivr.net/npm/chart.js"
    assert_equal "strict-origin", response.headers["Referrer-Policy"]
    assert_select 'meta[name="turbo-visit-control"][content="reload"]'
  end

  test "登录注册账户及购买页面不加载分析脚本或不必要图表外链" do
    [new_user_session_path, new_user_registration_path].each do |url|
      get url
      assert_response :success
      assert_no_external_tracking
      refute_includes response.body, "cdn.jsdelivr.net/npm/chart.js"
      assert_select 'meta[name="turbo-visit-control"][content="reload"]'
      assert_select 'meta[name="turbo-cache-control"][content="no-cache"]'
      assert_equal "strict-origin", response.headers["Referrer-Policy"]
      assert_select 'meta[name="referrer"][content="strict-origin"]'
      assert_select 'meta[name="referrer"][content="no-referrer"]', count: 0
    end
    sign_in users(:one)
    [users_profile_path, new_order_path(plan: "student_course")].each do |url|
      get url
      assert_response :success
      assert_no_external_tracking
      refute_includes response.body, "cdn.jsdelivr.net/npm/chart.js"
      assert_select 'meta[name="turbo-visit-control"][content="reload"]'
    end
    get ai_assistant_path
    assert_response :success
    assert_no_external_tracking
  end

  test "JSON非HTML接口保留no-referrer且未授权不放行" do
    post api_v1_mcp_precheck_path, params: { api_key: "synthetic-invalid", request_id: "synthetic-invalid" }, as: :json
    assert_response :unauthorized
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_includes response.headers["Cache-Control"], "no-store"
  end

  test "登录安装入口保留精确个人中心锚点，注册链接继续传递" do
    target=users_profile_path(anchor:"ai-install")
    get new_user_session_path(return_to: target)
    assert_response :success
    assert_select "a[href=?]", new_user_registration_path(return_to: target)
    post user_session_path, params: {user:{email:users(:one).email,password:"password123"}}
    assert_redirected_to target
    follow_redirect!
    assert_response :success
  end

  test "注册安装入口保留精确个人中心锚点、额度不重新发放" do
    target=users_profile_path(anchor:"ai-install")
    get new_user_registration_path(return_to:target)
    assert_response :success
    post user_registration_path, params: {user:{email:"p1-install-test@invalid.local",password:"password123",password_confirmation:"password123",nickname:"安装测试者"}}
    assert_redirected_to target
    follow_redirect!
    assert_response :success
    assert_no_external_tracking
  end

  test "同站账号登录注册循环、编码斜线及外域不会被放行" do
    ["//evil.test/","/users/sign_in","http://www.example.com/users/sign_up","/users/profile?unexpected=1","/users/%73ign_in","/users/../users/sign_in"].each do |target|
      get new_user_session_path(return_to:target)
      post user_session_path, params:{user:{email:users(:one).email,password:"password123"}}
      assert_redirected_to root_path
      delete destroy_user_session_path
    end
  end

  test "学员访问全价或缺省会员入口只跳补差确认页 不创建订单" do
    users(:one).update!(role:"student")
    sign_in users(:one)
    get new_order_path(plan:"member_permanent")
    assert_redirected_to new_order_path(plan:"member_from_student")
    get new_order_path
    assert_redirected_to new_order_path(plan:"member_from_student")
    assert_no_difference "Order.count" do
      post orders_path, params:{plan:"member_permanent",payment_method:"alipay"}
    end
    assert_redirected_to new_order_path(plan:"member_from_student")
    follow_redirect!
    assert_response :success
    assert_includes response.body, "学员补差价"
    assert_includes response.body, "130"
    get new_order_path(plan:"student_course")
    assert_redirected_to root_path
    assert_includes flash[:notice], "130"
    refute_includes flash[:notice], "200"
  end

  test "补差停售时学员不得回退全价或直接创建订单" do
    users(:one).update!(role:"student")
    Plan.find_by!(plan_code:"member_from_student").update!(active:false)
    sign_in users(:one)
    assert_no_difference "Order.count" do
      post orders_path, params:{plan:"member_permanent"}
    end
    assert_redirected_to join_path
    assert_includes flash[:alert],"勿重复购买全价会员"
  end

  test "微信首次授权返回原268元学员套餐 不自动创建订单" do
    user=users(:one);user.update!(weixin_unionid:"p1_checkout_union_a",weixin_app_openid:nil,weixin_web_openid:nil,onboarded_at:nil)
    sign_in user
    assert_no_difference "Order.count" do
      post orders_path,params:{plan:"student_course"},headers:{"User-Agent"=>"MicroMessenger"}
      assert_response :success
      assert_includes response.body,"正在跳转微信授权"
      OmniAuth.config.test_mode=true
      OmniAuth.config.mock_auth[:wechat_mobile]=wechat_auth("p1_checkout_union_a","p1_checkout_open_a")
      get user_wechat_mobile_omniauth_callback_path
      assert_redirected_to new_order_path(plan:"student_course")
    end
    follow_redirect!
    assert_response :success
    assert_includes response.body,"学员"
    assert_includes response.body,"268"
  end

  test "微信首次授权返回130元补差套餐 不自动创建订单" do
    user=users(:one);user.update!(role:"student",weixin_unionid:"p1_checkout_union_b",weixin_app_openid:nil,weixin_web_openid:nil)
    sign_in user
    assert_no_difference "Order.count" do
      post orders_path,params:{plan:"member_from_student"},headers:{"User-Agent"=>"MicroMessenger"}
      assert_response :success
      OmniAuth.config.test_mode=true
      OmniAuth.config.mock_auth[:wechat_mobile]=wechat_auth("p1_checkout_union_b","p1_checkout_open_b")
      get user_wechat_mobile_omniauth_callback_path
      assert_redirected_to new_order_path(plan:"member_from_student")
    end
    follow_redirect!
    assert_response :success
    assert_includes response.body,"130"
  end

  test "微信授权匹配不同账号时要求重新选择 不继承原账号套餐" do
    user=users(:one);user.update!(weixin_unionid:"p1_checkout_union_c",weixin_app_openid:nil,weixin_web_openid:nil)
    users(:two).update!(weixin_unionid:"p1_other_union")
    sign_in user
    assert_no_difference "Order.count" do
      post orders_path,params:{plan:"student_course"},headers:{"User-Agent"=>"MicroMessenger"}
      assert_response :success
      OmniAuth.config.test_mode=true
      OmniAuth.config.mock_auth[:wechat_mobile]=wechat_auth("p1_other_union","p1_other_open")
      get user_wechat_mobile_omniauth_callback_path
      assert_redirected_to plans_path
    end
    assert_includes flash[:alert],"确认登录账号"
  end

  test "微信授权取消失败后清理套餐意向 后续普通登录不复活旧订单" do
    user=users(:one); user.update!(weixin_unionid:"p1_checkout_cancel_union",weixin_app_openid:nil,weixin_web_openid:nil,onboarded_at:nil)
    sign_in user
    assert_no_difference "Order.count" do
      post orders_path,params:{plan:"student_course"},headers:{"User-Agent"=>"MicroMessenger"}
      assert_response :success
      OmniAuth.config.test_mode=true
      OmniAuth.config.mock_auth[:wechat_mobile]=:invalid_credentials
      get user_wechat_mobile_omniauth_callback_path
      assert_redirected_to oauth_failure_path
      follow_redirect!
      assert_redirected_to new_user_session_path
      assert_includes flash[:alert], "授权中断"
      OmniAuth.config.mock_auth[:wechat_mobile]=wechat_auth("p1_checkout_cancel_union","p1_checkout_cancel_open")
      get user_wechat_mobile_omniauth_callback_path
      assert_redirected_to root_path
    end
  end

  private
  def assert_no_external_tracking
    refute_includes response.body,"hm.baidu.com/hm.js"
    refute_includes response.body,"www.clarity.ms/tag/"
    assert_select 'meta[name="holdle-analytics-context"][content="private"]'
  end

  def wechat_auth(unionid,openid)
    OmniAuth::AuthHash.new(provider:"wechat_mobile",uid:openid,info:{nickname:"合成测试用户",image:nil},extra:{raw_info:{unionid:unionid}})
  end
end
