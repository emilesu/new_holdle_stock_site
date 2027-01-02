require "test_helper"

class VideoAttributionReportTest < ActiveSupport::TestCase
  setup do
    @prior_flag = ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"]
    @prior_start = ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"]
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = "1"
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = "2026-10-01T00:00:00+08:00"
    @now = Time.zone.parse("2027-01-02 09:00:00")
  end

  teardown do
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] = @prior_flag
    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = @prior_start
  end

  test "同队列确认AI工具、问答实验、首单与激活后复购、时间相等和币种独立去重" do
    registered = @now - 2.days
    first = make_signup("first", registered)
    use(first, "holdle_get_rules", "confirmed", registered + 1.hour)
    use(first, "holdle_ask", "merged", registered + 2.hours)
    use(first, "holdle_ask", "confirmed", registered + 3.hours)
    payment(first, registered + 30.minutes, currency: "cny")
    payment(first, registered + 4.hours, currency: "usd")
    payment(first, registered + 5.hours, currency: "cny")

    tied = make_signup("tied", registered)
    use(tied, "holdle_history_replay", "confirmed", registered + 1.hour)
    payment(tied, registered + 1.hour, currency: "cny")

    after = make_signup("after", registered, source: "youtube")
    use(after, "holdle_get_rules", "merged", registered + 1.hour)
    payment(after, registered + 2.hours, currency: "usd")

    failed = make_signup("failed", registered, source: nil)
    use(failed, "holdle_ask", "released", registered + 1.hour)
    use(failed, "holdle_ask", "precheck", registered + 1.hour)
    use(failed, "holdle_ask", "confirmed", nil)
    use(failed, "holdle_ask", "confirmed", registered - 1.second)
    use(failed, "holdle_ask", "confirmed", @now)
    use(failed, "unknown_tool", "confirmed", registered + 1.hour)
    payment(failed, registered + 1.hour, status: "pending")
    payment(failed, nil)
    payment(failed, registered - 1.second)
    payment(failed, @now)

    # Payer without AI is not assumed to have activated; direct unknown can pay.
    payer = make_signup("payer", registered, source: nil)
    payment(payer, registered + 2.hours)

    report = VideoAttributionReport.call(days: 7, now: @now)
    b = report.rows.find { |r| r["source"] == "bilibili" }
    assert_equal [2, 2, 2, 2, 0, 1, 2, 1], VideoAttributionReport::METRICS.map { |m| b.fetch(m).to_i }
    y = report.rows.find { |r| r["source"] == "youtube" }
    assert_equal [1, 1, 0, 1, 1, 1, 0, 1], VideoAttributionReport::METRICS.map { |m| y.fetch(m).to_i }
    unknown = report.rows.find { |r| r["source"].nil? }
    assert_equal [2, 0, 0, 1, 0, 0, 1, 0], VideoAttributionReport::METRICS.map { |m| unknown.fetch(m).to_i }
    assert_equal [5, 3, 2, 4, 1, 2, 3, 2], VideoAttributionReport::METRICS.map { |m| report.totals.fetch(m) }
    assert_equal 0, report.excluded
  end

  test "上海自然日开始边界、截止不含、启动前和非真实注册不进队列" do
    midnight = @now.beginning_of_day - 6.days
    make_signup("exact_start", midnight)
    make_signup("just_before", midnight - 1.second)
    make_signup("older_30", @now - 20.days)
    make_signup("older_90", @now - 70.days)
    make_signup("exact_end", @now)
    make_user("admin_only", @now - 1.day) # no registration row: imported/admin-created
    make_signup("before_launch", Time.zone.parse("2026-09-30 23:59:59"))
    assert_equal 1, VideoAttributionReport.call(days: 7, now: @now).totals["registrations"]
    assert_equal 3, VideoAttributionReport.call(days: 30, now: @now).totals["registrations"]
    assert_equal 4, VideoAttributionReport.call(days: 90, now: @now).totals["registrations"]

    ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"] = (@now - 3.hours).iso8601
    report = VideoAttributionReport.call(days: 7, now: @now)
    assert_equal @now - 3.hours, report.effective_start
    assert_equal 0, report.totals["registrations"]
    refute_equal report.requested_start, report.effective_start
  end

  test "实际归并服务移动旧及新流水时，归并源和目标整体排除，重复归并不计假转化" do
    registered = @now - 2.days
    old = make_user("old_source", @now - 120.days)
    target = make_signup("new_target", registered)
    new_source = make_signup("new_source", registered)
    old_target = make_user("old_target", @now - 120.days)
    next_target = make_signup("next_target", registered)
    archived = make_signup("archived", registered)
    remaining = make_signup("remaining", registered)

    use(old, "holdle_ask", "confirmed", registered + 1.hour)
    payment(old, registered + 2.hours)
    use(new_source, "holdle_history_replay", "confirmed", registered + 1.hour)
    payment(new_source, registered + 2.hours)
    use(archived, "holdle_ask", "confirmed", registered + 1.hour)
    payment(archived, registered + 2.hours)
    archived.update_columns(archived_at: @now - 1.second)

    UserMergeService.new(source: old, target: target, channel: "admin").call
    UserMergeService.new(source: new_source, target: old_target, channel: "claim").call
    UserMergeService.new(source: target, target: next_target, channel: "admin").call
    assert_equal 1, UsageLog.where(user_id: next_target.id).count
    assert_equal 1, Order.where(user_id: next_target.id, status: "paid").count
    assert_equal 1, VideoRegistration.where(user_id: next_target.id).count

    use(remaining, "holdle_get_rules", "confirmed", registered + 1.hour)
    report = VideoAttributionReport.call(days: 7, now: @now)
    assert_equal 4, report.excluded
    assert_equal [1, 1, 0, 0, 0, 0, 0, 0], VideoAttributionReport::METRICS.map { |m| report.totals.fetch(m) }
  end

  private

  def make_user(label, created)
    User.create!(email: "#{label}_report@test.com", password: "password123", nickname: "报表测试",
                 created_at: created, confirmed_at: created, onboarded_at: created)
  end

  def make_signup(label, created, source: "bilibili")
    user = make_user(label, created)
    attrs = source ? { source: source, medium: "video", campaign: "investment_lab_01", captured_at: created - 1.minute } : {}
    VideoRegistration.create!(user: user, created_at: created, **attrs)
    user
  end

  def fake_key(user)
    user.api_keys.first || ApiKey.create!(user: user, key_hash: SecureRandom.hex(32), key_prefix: "hl_synthetic",
                                          plan_code: "welcome", quota_remaining: 15)
  end

  def use(user, tool, status, confirmed_at)
    UsageLog.create!(user: user, api_key: fake_key(user), request_id: SecureRandom.uuid,
                     tool_name: tool, status: status, confirmed_at: confirmed_at,
                     created_at: confirmed_at || user.created_at, question: "SYNTHETIC_NOT_DISPLAYED")
  end

  def payment(user, paid_at, currency: "cny", status: "paid")
    # Direct fixture row: never call mark_as_paid!/payment provider, never charge.
    Order.create!(user: user, status: status, amount_cents: 100, currency: currency,
                  paid_at: paid_at, created_at: paid_at || user.created_at,
                  payment_method: currency == "usd" ? "paypal" : "wechat")
  end
end
