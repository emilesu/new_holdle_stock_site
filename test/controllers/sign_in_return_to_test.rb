require "test_helper"

# 登录/注册后回到来源页（return_to）的跳转链路
class SignInReturnToTest < ActionDispatch::IntegrationTest
  setup do
    @credentials = { user: { email: users(:one).email, password: "password123" } }
  end

  test "带 return_to 从登录页登录后跳回原页面" do
    get new_user_session_path(return_to: about_path)
    assert_response :success

    post user_session_path, params: @credentials
    assert_redirected_to about_path
  end

  test "未带 return_to 登录后仍回首页" do
    get new_user_session_path

    post user_session_path, params: @credentials
    assert_redirected_to root_path
  end

  test "外域 return_to 被拒绝，登录后回首页" do
    get new_user_session_path(return_to: "http://evil.com/phish")

    post user_session_path, params: @credentials
    assert_redirected_to root_path
  end

  test "协议相对地址 return_to 被拒绝，登录后回首页" do
    get new_user_session_path(return_to: "//evil.com/phish")

    post user_session_path, params: @credentials
    assert_redirected_to root_path
  end

  test "指向登录页自身的 return_to 被拒绝，避免跳转循环" do
    get new_user_session_path(return_to: new_user_session_path)

    post user_session_path, params: @credentials
    assert_redirected_to root_path
  end

  test "同站绝对 URL 的 return_to 只保留路径" do
    get new_user_session_path(return_to: "http://www.example.com#{about_path}")

    post user_session_path, params: @credentials
    assert_redirected_to about_path
  end

  test "新用户带 return_to 注册后回原页面，引导只延后一次" do
    # 目标页用 courses：about 页改版期间临时下线重定向首页，follow_redirect! 拿不到 200
    get new_user_registration_path(return_to: courses_path)
    assert_response :success

    post user_registration_path, params: {
      user: {
        email: "return_to_signup@test.com",
        password: "password123",
        password_confirmation: "password123",
        nickname: "回源用户"
      }
    }
    assert_redirected_to courses_path

    follow_redirect! # 消耗一次性放行标记
    assert_response :success

    get root_path
    assert_redirected_to onboarding_path
  end
end

# 登录/注册互跳链接的 return_to 清洗（2026-12-08 事故回归测试：
# AI 客户端在两页间死循环时，互跳链接把当前 URL 再包一层，URL 指数膨胀）
class CleanReturnToLinkTest < ActionDispatch::IntegrationTest
  test "互跳链接剥出嵌套 return_to 的最内层目标，URL 不再膨胀" do
    deep = 20.times.inject("/stocks/SH688188") { |acc, _| "/users/sign_up?return_to=#{Rack::Utils.escape(acc)}" }
    get new_user_session_path(return_to: deep)
    assert_response :success
    # 注册链接的 return_to 应直接是股票页，而不是再嵌套一层登录页 URL
    assert_includes response.body, "return_to=%2Fstocks%2FSH688188"
    assert_not_includes response.body, "return_to=%2Fusers%2Fsign_up%3F"
  end

  test "互跳链接对指向登录注册自身的 return_to 不再传播" do
    get new_user_session_path(return_to: new_user_session_path)
    assert_response :success
    assert_includes response.body, 'href="/users/sign_up"'
    assert_not_includes response.body, 'href="/users/sign_up?'
  end

  test "正常站内目标原样透传，保留登录后跳回原页" do
    get new_user_session_path(return_to: "/join")
    assert_response :success
    assert_includes response.body, "return_to=%2Fjoin"
  end
end

# 第三方登录（微信 / Google）回调同样要回到来源页
class OAuthReturnToTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:one)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:wechat] = nil
    OmniAuth.config.mock_auth[:google_oauth2] = nil
  end

  test "微信老用户授权后回到来源页" do
    @user.update!(weixin_unionid: "return_to_union_existing")
    get new_user_session_path(return_to: about_path)
    OmniAuth.config.mock_auth[:wechat] = wechat_auth(union_id: "return_to_union_existing", openid: "return_to_openid_existing")

    get user_wechat_omniauth_callback_path
    assert_redirected_to about_path
  end

  test "微信新用户授权后回到来源页（引导延后）" do
    get new_user_session_path(return_to: about_path)
    OmniAuth.config.mock_auth[:wechat] = wechat_auth(
      union_id: "return_to_union_new",
      openid: "return_to_openid_new",
      nickname: "回归用例微信新用户"
    )

    assert_difference "User.count", 1 do
      get user_wechat_omniauth_callback_path
    end
    assert_redirected_to about_path
  end

  test "微信老用户未带来源页时仍回首页" do
    @user.update!(weixin_unionid: "return_to_union_plain")
    get new_user_session_path
    OmniAuth.config.mock_auth[:wechat] = wechat_auth(union_id: "return_to_union_plain", openid: "return_to_openid_plain")

    get user_wechat_omniauth_callback_path
    assert_redirected_to root_path
  end

  # PR-1 止血守卫：昵称/头像启发式合并已退役。
  # 同名无凭据老账号（含会员/管理员）绝不能再被自动合并或凭据转移，只能新建账号 + 日志预警。
  test "微信登录同名无凭据老账号不合并而是新建" do
    legacy = users(:two) # admin 身份：旧逻辑会走 destroy! 会员转移路径
    legacy.update!(nickname: "同名回归老账号", weixin_unionid: nil, weixin_web_openid: nil, weixin_app_openid: nil)

    get new_user_session_path
    OmniAuth.config.mock_auth[:wechat] = wechat_auth(
      union_id: "pr1_union_no_match",
      openid: "pr1_openid_no_match",
      nickname: "同名回归老账号"
    )

    assert_difference "User.count", 1 do
      get user_wechat_omniauth_callback_path
    end
    assert_redirected_to onboarding_path

    assert_not_nil User.find_by(weixin_unionid: "pr1_union_no_match"), "新凭据应挂在新建账号上"
    legacy.reload
    assert_equal "admin", legacy.role
    assert_nil legacy.weixin_unionid
    assert_nil legacy.weixin_web_openid
    assert_nil legacy.weixin_app_openid
  end

  test "Google 老用户授权后回到来源页" do
    get new_user_session_path(return_to: about_path)
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2",
      uid: "return_to_google_uid",
      info: { email: @user.email, name: "回归用例Google用户", image: "https://example.com/g.png" }
    )

    get user_google_oauth2_omniauth_callback_path
    assert_redirected_to about_path
  end

  private

  def wechat_auth(union_id:, openid:, nickname: "回归用例微信用户")
    OmniAuth::AuthHash.new(
      provider: "wechat",
      uid: openid,
      info: { nickname: nickname, image: "https://example.com/wx.png" },
      extra: { raw_info: { "unionid" => union_id } }
    )
  end
end