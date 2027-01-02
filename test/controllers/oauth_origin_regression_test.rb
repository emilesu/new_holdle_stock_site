require "test_helper"

class OauthOriginRegressionTest < ActionDispatch::IntegrationTest
  setup do
    @prior_forgery = ActionController::Base.allow_forgery_protection
    @prior_origin = ActionController::Base.forgery_protection_origin_check
    @prior_omniauth = OmniAuth.config.test_mode
    ActionController::Base.allow_forgery_protection = true
    ActionController::Base.forgery_protection_origin_check = true
    OmniAuth.config.test_mode = false
    host! "www.example.com"
    https!
  end

  teardown do
    ActionController::Base.allow_forgery_protection = @prior_forgery
    ActionController::Base.forgery_protection_origin_check = @prior_origin
    OmniAuth.config.test_mode = @prior_omniauth
  end

  def native_oauth_post(route, origin:, token: true)
    get new_user_session_path
    assert_response :success
    assert_equal "strict-origin", response.headers["Referrer-Policy"]
    assert_select "meta[name=referrer][content=strict-origin]"
    element = Nokogiri::HTML(response.body).at_css("form[action='#{route}'] input[name='authenticity_token']")
    assert element, "real native OAuth form must exist"
    post route, params: token ? { authenticity_token: element["value"] } : {},
         headers: { "Origin" => origin }
  end

  test "真实微信和Google请求阶段同源且有CSRF令牌时跳认证提供商" do
    [[user_wechat_omniauth_authorize_path,"open.weixin.qq.com"],
     [user_google_oauth2_omniauth_authorize_path,"accounts.google.com"]].each do |route,provider|
      native_oauth_post(route,origin:"https://www.example.com")
      assert_response :redirect
      assert_equal provider, URI.parse(response.location).host
    end
  end

  test "真实OAuth仍拒绝null和跨站Origin以及缺失CSRF令牌" do
    [user_wechat_omniauth_authorize_path,user_google_oauth2_omniauth_authorize_path].each do |route|
      ["null","https://attacker.invalid"].each do |origin|
        native_oauth_post(route,origin:origin)
        assert_redirected_to "/users/oauth_failure"
      end
      native_oauth_post(route,origin:"https://www.example.com",token:false)
      assert_redirected_to "/users/oauth_failure"
    end
  end
end
