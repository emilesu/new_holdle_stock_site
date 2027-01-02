require "test_helper"
require "minitest/mock"

class VideoAttributionTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  FIRST = "utm_source=bilibili&utm_medium=video&utm_campaign=investment_lab_01"
  SECOND = "utm_source=youtube&utm_medium=video&utm_campaign=ai_research_system"

  setup do
    @old_enabled = ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"]
    @old_start = ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"]
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = "1"
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = "2026-12-01T00:00:00+08:00"
    travel_to Time.zone.parse("2027-01-02 09:00:00")
    @old_omniauth_mode = OmniAuth.config.test_mode
    OmniAuth.config.test_mode = true
  end

  teardown do
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = @old_enabled
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = @old_start
    OmniAuth.config.test_mode = @old_omniauth_mode
    %i[google_oauth2 wechat wechat_mobile].each { |provider| OmniAuth.config.mock_auth[provider] = nil }
    travel_back
  end

  test "首次合法落地标签固定，邮箱注册成功消费，未验证邮箱也是真正新账号" do
    land(FIRST)
    land(SECOND)
    assert_difference "VideoRegistration.count", 1 do
      signup("email_new@test.com")
    end
    user = User.find_by!(email: "email_new@test.com")
    assert_nil user.confirmed_at
    tag = VideoRegistration.find_by!(user: user)
    assert_equal ["bilibili", "video", "investment_lab_01", Time.current],
                 [tag.source, tag.medium, tag.campaign, tag.captured_at]
    # Signed-in link must not replace the registration or carry a tag into another account.
    land(SECOND, expected: nil)
    assert_equal "bilibili", tag.reload.source
    delete destroy_user_session_path
    signup("email_second@test.com")
    assert_nil signup_row("email_second@test.com").source
  end

  test "直接注册记未知，而后台代建、已有账号登录、重复注册不新增归因" do
    signup("untagged@test.com")
    assert_unknown signup_row("untagged@test.com")
    delete destroy_user_session_path
    land(FIRST)
    assert_no_difference "VideoRegistration.count" do
      post user_registration_path, params: signup_payload("untagged@test.com")
    end
    # Existing user successful password login consumes the marker; failed signup above
    # doesn't overwrite the existing row.
    post user_session_path, params: { user: { email: "untagged@test.com", password: "password123" } }
    delete destroy_user_session_path
    signup("next_untagged@test.com")
    assert_unknown signup_row("next_untagged@test.com")

    sign_out User.find_by!(email: "next_untagged@test.com")
    sign_in users(:two)
    assert_no_difference "VideoRegistration.count" do
      post admin_users_path, params: { user: { email: "admin_created@test.com", nickname: "后台测试", role: "user" } }
    end
    assert User.exists?(email: "admin_created@test.com")
  end

  test "失败注册不产生记录，可重试成功取得首次有效标记" do
    land(FIRST)
    assert_no_difference ["User.count", "VideoRegistration.count"] do
      post user_registration_path, params: signup_payload("retry@test.com", nickname: "")
    end
    land(SECOND)
    signup("retry@test.com")
    assert_equal "bilibili", signup_row("retry@test.com").source
  end

  test "无完整标签、重复、数组、嵌套、未知参数、来源不符、预取和非法路径均不捕获" do
    invalid = [
      "utm_source=bilibili&utm_medium=video",
      "#{FIRST}&utm_source=youtube",
      "#{FIRST}&utm_content=x",
      "#{FIRST}&api_key=fake_secret",
      "utm_source%5B%5D=bilibili&utm_medium=video&utm_campaign=investment_lab_01",
      "utm_source%5Ba%5D=bilibili&utm_medium=video&utm_campaign=investment_lab_01",
      "utm_source=bilibili&utm_medium=article&utm_campaign=investment_lab_01",
      "utm_source=evil&utm_medium=video&utm_campaign=investment_lab_01",
      "utm_source=youtube&utm_medium=video&utm_campaign=unknown",
      "utm_source=youtube&utm_medium=video&utm_campaign=investment_lab_999999",
      "utm_source=YouTube&utm_medium=video&utm_campaign=investment_lab_01",
      "utm_source=wechat&utm_medium=video&utm_campaign=investment_lab_01"
    ]
    invalid.each { |query| land(query, expected: nil) }
    %w[Purpose Sec-Purpose X-Purpose X-Sec-Purpose X-Moz].each do |header|
      land(FIRST, headers: { header => "prefetch" })
    end
    land(FIRST, headers: { "Sec-Purpose" => "prerender" })
    land(FIRST, path: "/users/sign_up")
    get "/articles/99999999?#{FIRST}"
    assert_response :not_found
    get "/users/profile?#{FIRST}"
    assert_response :redirect
    get new_user_registration_path(return_to: "/ai-assistant?#{FIRST}")
    # Query and POST/body/referrer cannot supply a source at signup.
    signup("invalid_tags@test.com", extra: { utm_source: "bilibili", utm_medium: "video", utm_campaign: "investment_lab_01" },
           headers: { "Referer" => "https://www.holdle.com/ai-assistant?#{FIRST}" })
    assert_unknown signup_row("invalid_tags@test.com")
  end

  test "文章仅公开已发布且实际200可捕获，未公开和未发文章不捕获" do
    member = Article.create!(title: "仅会员", is_published: true, access_level: 2)
    draft = Article.create!(title: "草稿", is_published: false, access_level: 0)
    public_article = Article.create!(title: "公开文章", is_published: true, access_level: 0)

    get article_path(member) + "?#{FIRST}"
    assert_response :redirect
    get article_path(draft) + "?#{FIRST}"
    assert_response :redirect
    signup("private_landing@test.com")
    assert_unknown signup_row("private_landing@test.com")
    delete destroy_user_session_path

    land("utm_source=wechat&utm_medium=article&utm_campaign=investment_lab_02", path: article_path(public_article))
    signup("wechat_article@test.com")
    assert_equal ["wechat", "article", "investment_lab_02"],
                 signup_row("wechat_article@test.com").attributes.values_at("source", "medium", "campaign")
  end

  test "超过七日过期标记作未知，重新进入合法落地可获新标记" do
    land(FIRST)
    assert request.session[VideoAttribution::SESSION_KEY].present?
    travel 7.days + 1.second
    get ai_assistant_path
    assert_response :success
    refute request.session.key?(VideoAttribution::SESSION_KEY), "ordinary non-UTM visit must clear expired tag"
    signup("expired_tag@test.com")
    assert_unknown signup_row("expired_tag@test.com")
    delete destroy_user_session_path

    land(FIRST)
    travel 7.days + 1.second
    land(SECOND)
    signup("fresh_after_expiry@test.com")
    assert_equal "youtube", signup_row("fresh_after_expiry@test.com").source
  end

  test "Google新建账号通过实际授权入口及回调保留标签" do
    land(SECOND)
    mock_google(uid: "g_new_video", email: "g_video@test.com")
    assert_difference ["User.count", "VideoRegistration.count"], 1 do
      post user_google_oauth2_omniauth_authorize_path
      assert_response :redirect
      follow_redirect!
    end
    assert_equal "youtube", signup_row("g_video@test.com").source
    assert_redirected_to onboarding_path
  end

  test "微信扫码及手机端新建账号回调记录合法标签一次" do
    land(FIRST)
    mock_wechat(:wechat, "wx_video_new", "wx_video_union")
    assert_difference ["User.count", "VideoRegistration.count"], 1 do
      get user_wechat_omniauth_callback_path
    end
    row = VideoRegistration.find_by!(user: User.find_by!(weixin_unionid: "wx_video_union"))
    assert_equal "bilibili", row.source
    assert_redirected_to onboarding_path
    delete destroy_user_session_path

    land(SECOND)
    mock_wechat(:wechat_mobile, "wx_mobile_video", "wx_mobile_union")
    assert_difference ["User.count", "VideoRegistration.count"], 1 do
      get user_wechat_mobile_omniauth_callback_path
    end
    assert_equal "youtube", VideoRegistration.find_by!(user: User.find_by!(weixin_unionid: "wx_mobile_union")).source
  end

  test "Google旧UID及旧邮箱自愈登录消除旧标记，后续新账号不继承" do
    user = users(:one)
    user.identities.create!(provider: "google_oauth2", uid: "old_video_uid", email: user.email)
    land(FIRST)
    mock_google(uid: "old_video_uid", email: "new_old_email@test.com")
    assert_no_difference "VideoRegistration.count" do
      get user_google_oauth2_omniauth_callback_path
    end
    delete destroy_user_session_path
    signup("after_google_uid@test.com")
    assert_unknown signup_row("after_google_uid@test.com")
    delete destroy_user_session_path

    user.identities.destroy_all
    land(SECOND)
    mock_google(uid: "old_email_self_heal", email: user.email)
    assert_no_difference "VideoRegistration.count" do
      get user_google_oauth2_omniauth_callback_path
    end
    delete destroy_user_session_path
    signup("after_google_email@test.com")
    assert_unknown signup_row("after_google_email@test.com")
  end

  test "微信旧UnionID或旧OpenID登录和绑定清理标记、不产生注册归因" do
    user = users(:one)
    user.update!(weixin_unionid: "old_video_union", weixin_web_openid: "old_video_openid")
    land(FIRST)
    mock_wechat(:wechat, "old_video_openid_new", "old_video_union")
    assert_no_difference "VideoRegistration.count" do
      get user_wechat_omniauth_callback_path
    end
    delete destroy_user_session_path
    signup("after_wx_union@test.com")
    assert_unknown signup_row("after_wx_union@test.com")
    delete destroy_user_session_path

    land(SECOND)
    mock_wechat(:wechat, "old_video_openid_new", nil)
    assert_no_difference "VideoRegistration.count" do
      get user_wechat_omniauth_callback_path
    end
    # Actual authenticated binding route must not create a row.
    get users_link_identity_path("google_oauth2")
    mock_google(uid: "bound_video_only", email: "bound_video_only@test.com")
    assert_no_difference ["VideoRegistration.count", "User.count"] do
      get user_google_oauth2_omniauth_callback_path
    end
    delete destroy_user_session_path
    signup("after_wx_binding@test.com")
    assert_unknown signup_row("after_wx_binding@test.com")
  end

  test "未启用、无有效开始时间不创建记录；归因失败不影响新账号事务" do
    land(FIRST)
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = "0"
    assert_no_difference "VideoRegistration.count" do
      signup("disabled_video@test.com")
    end
    delete destroy_user_session_path
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = "1"
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = "bad"
    assert_no_difference "VideoRegistration.count" do
      signup("bad_start@test.com")
    end
    delete destroy_user_session_path
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = "2026-12-01T00:00:00+08:00"
    land(FIRST)
    # Real PostgreSQL statement error inside the attribution savepoint: this must
    # never poison the outer transaction or roll back the successfully created account.
    fail_insert = ->(**_args) { VideoRegistration.connection.execute("SELECT 1/0") }
    VideoRegistration.stub(:create!, fail_insert) do
      assert_no_difference "VideoRegistration.count" do
        signup("attribution_failure@test.com")
      end
    end
    assert User.exists?(email: "attribution_failure@test.com")
  end

  test "新注册记录由数据库唯一性保护，删除账号时级联清除" do
    land(FIRST)
    signup("cascade_video@test.com")
    user = User.find_by!(email: "cascade_video@test.com")
    assert_raises ActiveRecord::RecordNotUnique do
      VideoRegistration.transaction(requires_new: true) { VideoRegistration.create!(user: user) }
    end
    user.destroy!
    refute VideoRegistration.exists?(user_id: user.id)
  end

  private

  def land(query, path: ai_assistant_path, headers: {}, expected: :success)
    get "#{path}?#{query}", headers: headers
    assert_response expected if expected
  end

  def signup_payload(email, nickname: "新注册测试")
    { user: { email: email, password: "password123", password_confirmation: "password123", nickname: nickname } }
  end

  def signup(email, extra: {}, headers: {})
    post user_registration_path, params: signup_payload(email).merge(extra), headers: headers
    assert_response :redirect
    assert User.exists?(email: email)
  end

  def signup_row(email)
    VideoRegistration.find_by!(user: User.find_by!(email: email))
  end

  def assert_unknown(row)
    assert_equal [nil, nil, nil, nil], row.attributes.values_at("source", "medium", "campaign", "captured_at")
  end

  def mock_google(uid:, email:)
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid: uid,
      info: { email: email, name: "Google新用户", image: "https://example.test/g.png" })
  end

  def mock_wechat(provider, openid, unionid)
    OmniAuth.config.mock_auth[provider] = OmniAuth::AuthHash.new(
      provider: provider.to_s, uid: openid,
      info: { nickname: "微信新用户", image: "https://example.test/wx.png" },
      extra: { raw_info: { "unionid" => unionid } })
  end
end
