require "test_helper"

class Admin::VideoAttributionControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "普通用户、会员、匿名均无法读取聚合报表" do
    get admin_video_attribution_path
    assert_redirected_to new_user_session_path
    ordinary = users(:one)
    sign_in ordinary
    get admin_video_attribution_path
    assert_redirected_to new_user_session_path
    sign_out ordinary
    ordinary.update_columns(role: "member", member_expire_at: 1.year.from_now)
    sign_in ordinary
    get admin_video_attribution_path
    assert_redirected_to new_user_session_path
  end

  test "仅管理员可见站内聚合、无实名字段数据、无第三方分析，起始未覆盖明确说明" do
    prior_flag = ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"]
    prior_start = ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"]
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = "1"
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = 2.days.ago.iso8601

    user = User.create!(email: "sensitive_cohort_user@test.com", nickname: "敏感测试名", password: "password123",
                        created_at: 1.day.ago, confirmed_at: 1.day.ago)
    VideoRegistration.create!(user: user, source: "bilibili", medium: "video", campaign: "investment_lab_01",
                              captured_at: 1.day.ago, created_at: 1.day.ago)
    key = ApiKey.create!(user: user, key_hash: SecureRandom.hex(32), key_prefix: "hl_hidden",
                        plan_code: "welcome", quota_remaining: 15)
    UsageLog.create!(user: user, api_key: key, request_id: SecureRandom.uuid, status: "confirmed",
                     tool_name: "holdle_ask", question: "SECRET_TEST_QUESTION", confirmed_at: 1.hour.ago)

    sign_in users(:two)
    get admin_video_attribution_path(days: 90)
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "strict-origin", response.headers["Referrer-Policy"]
    assert_includes response.body, "investment_lab_01"
    assert_includes response.body, "选定区间"
    assert_includes response.body, "未采集，不视为零"
    assert_includes response.body, "没有匿名访问量分母"
    assert_includes response.body, "AI 工具成功调用"
    assert_includes response.body, "无法观察外部客户端是否完成全部本地实验"
    assert_includes response.body, "不能推断最初来自哪个视频平台"
    assert_select "#video-attribution-report [role=region].overflow-x-auto[tabindex=0]", count: 1
    refute_includes response.body, user.email
    refute_includes response.body, user.nickname
    refute_includes response.body, "SECRET_TEST_QUESTION"
    assert_select "script[src*='clarity'], script[src*='hm.baidu']", count: 0

    get admin_video_attribution_path, params: { days: ["30"] }
    assert_response :success
    assert_includes response.body, "近 7 个自然日"
  ensure
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = prior_flag
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = prior_start
  end
end
