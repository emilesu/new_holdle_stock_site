require "test_helper"

class Api::V1::McpControllerTest < ActionDispatch::IntegrationTest
  setup do
    ENV["MCP_SERVICE_TOKEN"] = "test-token"
    @auth = { "Authorization" => "Bearer test-token" }
  end

  # 构造一个可用的 api_key，返回明文（仅测试内使用）
  # quota 作用于 key 的 quota_remaining（plan 的 quota 保持正数以通过校验）
  def build_api_key(quota: 500, status: "active", plan_code: "standard")
    Plan.create!(plan_code: plan_code, name: "标准包", price_cents: 10_000, quota: 500)
    plain = "hl_" + SecureRandom.hex(8)
    ApiKey.create!(
      key_hash: Digest::SHA256.hexdigest(plain),
      key_prefix: plain[0, 11],
      user: users(:one),
      plan_code: plan_code,
      status: status,
      quota_remaining: quota,
      quota_total: quota
    )
    plain
  end

  test "无 token 返回 401" do
    post api_v1_mcp_precheck_path, params: { api_key: "hl_x", request_id: SecureRandom.uuid }
    assert_response 401
    assert_equal false, response.parsed_body["ok"]
  end

  test "错误 token 返回 401" do
    post api_v1_mcp_precheck_path, params: { api_key: "hl_x", request_id: SecureRandom.uuid },
                                   headers: { "Authorization" => "Bearer wrong-token" }
    assert_response 401
  end

  test "precheck 合法 key 返回 200 且带 remaining" do
    plain = build_api_key(quota: 500)

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: SecureRandom.uuid }, headers: @auth

    assert_response 200
    body = response.parsed_body
    assert_equal true, body["ok"]
    assert_equal "standard", body["plan"]
    assert_equal 500, body["remaining"]
  end

  test "precheck 非法 key 返回 401" do
    post api_v1_mcp_precheck_path, params: { api_key: "hl_deadbeef00000000", request_id: SecureRandom.uuid }, headers: @auth
    assert_response 401
    assert_equal "key 无效", response.parsed_body["error"]
  end

  test "precheck 次数用完返回 402" do
    plain = build_api_key(quota: 0)

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: SecureRandom.uuid }, headers: @auth

    assert_response 402
    assert_equal "免费体验次数已用完，可升级会员长期使用", response.parsed_body["error"]
  end

  test "precheck 停用 key 返回 403" do
    plain = build_api_key(status: "disabled")

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: SecureRandom.uuid }, headers: @auth

    assert_response 403
    assert_equal "key 已停用", response.parsed_body["error"]
  end

  test "confirm 幂等：同 request_id 只扣一次" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200

    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal 9, response.parsed_body["remaining"]

    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200
    assert_equal true, response.parsed_body["already_processed"]

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
  end

  test "confirm 未先 precheck 返回 404" do
    post api_v1_mcp_confirm_path, params: { api_key: "hl_x", request_id: SecureRandom.uuid }, headers: @auth
    assert_response 404
    assert_equal "request 不存在", response.parsed_body["error"]
  end

  test "release 不扣次且幂等" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200

    post api_v1_mcp_release_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200
    assert_equal true, response.parsed_body["released"]

    # 重复 release 仍 200
    post api_v1_mcp_release_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200

    assert_equal 10, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal "released", UsageLog.find_by(request_id: request_id).status
  end

  test "release 未先 precheck 仍返回 200（幂等）" do
    post api_v1_mcp_release_path, params: { api_key: "hl_x", request_id: SecureRandom.uuid }, headers: @auth
    assert_response 200
    assert_equal true, response.parsed_body["released"]
  end

  test "precheck 缺 request_id 返回 400" do
    plain = build_api_key(quota: 10)

    post api_v1_mcp_precheck_path, params: { api_key: plain }, headers: @auth
    assert_response 400
    assert_equal "request_id 缺失", response.parsed_body["error"]
  end

  test "precheck 无限次 key 返回 200 且 remaining 为 nil" do
    plain = build_api_key(quota: nil, plan_code: "member_permanent")

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: SecureRandom.uuid }, headers: @auth

    assert_response 200
    body = response.parsed_body
    assert_equal true, body["ok"]
    assert_equal "member_permanent", body["plan"]
    assert_nil body["remaining"]
  end

  test "confirm 已释放的 request 返回 400 且不扣次" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    post api_v1_mcp_release_path, params: { api_key: plain, request_id: request_id }, headers: @auth

    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 400
    assert_equal "request 已释放", response.parsed_body["error"]

    assert_equal 10, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
  end

  test "confirm key 与预占不一致返回 400 且不扣次" do
    plain_a = build_api_key(quota: 10)
    plain_b = build_api_key(quota: 10, plan_code: "light")
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain_a, request_id: request_id }, headers: @auth
    assert_response 200

    post api_v1_mcp_confirm_path, params: { api_key: plain_b, request_id: request_id }, headers: @auth
    assert_response 400
    assert_equal "key 与预占不一致", response.parsed_body["error"]

    assert_equal 10, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain_a)).quota_remaining
  end

  test "precheck 记录 usage_log 且 request_id 幂等" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth

    assert_equal 1, UsageLog.where(request_id: request_id).count
    assert_equal "precheck", UsageLog.find_by(request_id: request_id).status
  end

  test "precheck 保存 question 与 tool_name（提问分析数据源）" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: {
      api_key: plain, request_id: request_id,
      question: "如何看待突破买入时机", tool_name: "holdle_ask"
    }, headers: @auth

    assert_response 200
    log = UsageLog.find_by(request_id: request_id)
    assert_equal "如何看待突破买入时机", log.question
    assert_equal "holdle_ask", log.tool_name
  end

  test "precheck 不传 question/tool_name 时兼容存 nil" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth

    assert_response 200
    log = UsageLog.find_by(request_id: request_id)
    assert_nil log.question
    assert_nil log.tool_name
  end

  test "confirm 兜底补写 question：precheck 未传时用 confirm 携带的 question" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_nil UsageLog.find_by(request_id: request_id).question

    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id, question: "如何看待突破买入时机" }, headers: @auth
    assert_response 200
    log = UsageLog.find_by(request_id: request_id)
    assert_equal "confirmed", log.status
    assert_equal "如何看待突破买入时机", log.question
  end

  test "confirm 不覆盖 precheck 已保存的 question" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id, question: "precheck问题" }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id, question: "confirm问题" }, headers: @auth
    assert_response 200

    assert_equal "precheck问题", UsageLog.find_by(request_id: request_id).question
  end

  test "confirm 兜底补写 question：merged 分支（同 round 二次请求）也补写" do
    plain = build_api_key(quota: 10)
    round = SecureRandom.uuid
    travel_to Time.current

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    # 同 round 二次请求 → merged 分支；precheck 不带 question，confirm 携带 → 补写（后台回填数据源）
    travel 30.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round, question: "补充检索问题" }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal "补充检索问题", UsageLog.find_by(request_id: r2).question
  ensure
    travel_back
  end

  # === 扣次粒度修复（90s 滑动窗口）测试 ===

  # 单次 precheck+confirm（供 confirm_sequence 复用）
  def post_confirm(plain)
    request_id = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    assert_response 200
  end

  # 按间隔序列（秒）连续 precheck+confirm：第一个请求在基准时间点，之后每个间隔后发一次请求
  def confirm_sequence(plain, intervals)
    travel_to Time.current
    post_confirm(plain)
    intervals.each do |secs|
      travel secs.seconds
      post_confirm(plain)
    end
  ensure
    travel_back
  end

  test "90 秒窗口内连续 confirm 合并为一次扣费" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal 9, response.parsed_body["remaining"]
    round1 = response.parsed_body["round_id"]
    assert_not_nil round1

    travel 30.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal 9, response.parsed_body["remaining"]
    assert_equal round1, response.parsed_body["round_id"] # 合并沿用第一回合 round_id

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 1, UsageLog.where(status: "merged").count
  ensure
    travel_back
  end

  test "间隔超过 90 秒断开为新回合各扣一次" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_equal 9, response.parsed_body["remaining"]
    round1 = response.parsed_body["round_id"]

    travel 100.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal 8, response.parsed_body["remaining"]
    assert_not_equal round1, response.parsed_body["round_id"] # 新回合

    assert_equal 8, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 2, UsageLog.where(status: "confirmed").count
  ensure
    travel_back
  end

  test "merged 记录重复 confirm 返回 already_processed 幂等" do
    plain = build_api_key(quota: 10)

    travel_to Time.current do
      r1 = SecureRandom.uuid
      post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1 }, headers: @auth
      post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth

      r2 = SecureRandom.uuid
      post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2 }, headers: @auth
      post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
      assert_equal true, response.parsed_body["merged"]

      post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
      assert_equal true, response.parsed_body["already_processed"]
    end

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 1, UsageLog.where(status: "merged").count
  end

  test "precheck 透传 round_id 落库，confirm 沿用" do
    plain = build_api_key(quota: 10)
    round_id = SecureRandom.uuid
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id, round_id: round_id }, headers: @auth
    assert_response 200
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth

    assert_equal round_id, response.parsed_body["round_id"]
    assert_equal round_id, UsageLog.find_by(request_id: request_id).round_id
  end

  test "confirm 不传 round_id 时 Rails 生成兜底" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth

    assert_not_nil response.parsed_body["round_id"]
    assert_not_nil UsageLog.find_by(request_id: request_id).round_id
  end

  test "release 不改动 confirmed 终态记录" do
    plain = build_api_key(quota: 10)
    request_id = SecureRandom.uuid

    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: request_id }, headers: @auth
    post api_v1_mcp_release_path, params: { api_key: plain, request_id: request_id }, headers: @auth

    assert_equal "confirmed", UsageLog.find_by(request_id: request_id).status
  end

  test "需求验证样例：间隔全部 ≤90s（20,80,40,40,85,70）只扣 1 次" do
    plain = build_api_key(quota: 10)

    confirm_sequence(plain, [20, 80, 40, 40, 85, 70])

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 6, UsageLog.where(status: "merged").count
    assert_equal 7, UsageLog.count
  end

  test "需求验证样例：两处断开（20,80,100,40,20,70,120,20）扣 3 次" do
    plain = build_api_key(quota: 10)

    confirm_sequence(plain, [20, 80, 100, 40, 20, 70, 120, 20])

    assert_equal 7, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 3, UsageLog.where(status: "confirmed").count
    assert_equal 6, UsageLog.where(status: "merged").count
    assert_equal 9, UsageLog.count
  end

  # === round_id 优先判定（v1.36.2，MCP 端实测补丁）测试 ===

  test "round_id 优先：同 round_id 间隔超过 90 秒仍合并（复盘长链不误拆）" do
    plain = build_api_key(quota: 10)
    travel_to Time.current
    round = SecureRandom.uuid

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal round, response.parsed_body["round_id"]

    # 100 秒后再检索，同一 round_id → 合并不扣费（验收用例 2 反例）
    travel 100.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal round, response.parsed_body["round_id"]

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 1, UsageLog.where(status: "merged").count
  ensure
    travel_back
  end

  test "round_id 优先：换 round_id 90 秒内连问拆为新回合各扣一次（防白嫖）" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    round_a = SecureRandom.uuid
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round_a }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round_a }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    # 30 秒后问问题 B（新 round_id）→ 必须新回合扣费（验收用例 3 反例）
    travel 30.seconds
    round_b = SecureRandom.uuid
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round_b }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round_b }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_nil response.parsed_body["merged"] # 新回合响应无 merged 标记
    assert_equal round_b, response.parsed_body["round_id"]

    assert_equal 8, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 2, UsageLog.where(status: "confirmed").count
  ensure
    travel_back
  end

  test "round_id 优先：同 round_id 90 秒内合并" do
    plain = build_api_key(quota: 10)
    travel_to Time.current
    round = SecureRandom.uuid

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    travel 30.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal round, response.parsed_body["round_id"]

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
  ensure
    travel_back
  end

  test "round_id 优先：换 round_id 且间隔超 90 秒拆新回合" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    round_a = SecureRandom.uuid
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round_a }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round_a }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    travel 120.seconds
    round_b = SecureRandom.uuid
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round_b }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round_b }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_nil response.parsed_body["merged"] # 新回合响应无 merged 标记
    assert_equal round_b, response.parsed_body["round_id"]

    assert_equal 8, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 2, UsageLog.where(status: "confirmed").count
  ensure
    travel_back
  end

  test "round_id 优先：同 round_id 连续 3 次调用只扣 1 次（last 为 merged 仍合并）" do
    plain = build_api_key(quota: 10)
    travel_to Time.current
    round = SecureRandom.uuid

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    travel 30.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round }, headers: @auth
    assert_equal true, response.parsed_body["merged"]

    # 第 3 次：last 为同 round 的 merged 记录，仍合并（契约验收用例 1：1 confirmed + 2 merged）
    travel 30.seconds
    r3 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r3, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r3, round_id: round }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal round, response.parsed_body["round_id"]

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 2, UsageLog.where(status: "merged").count
  ensure
    travel_back
  end

  test "round_id 优先：上一条为老数据 round_id=nil 时传新 round_id 开新回合" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    # 模拟迁移前老数据：confirmed 记录无 round_id
    api_key = ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain))
    UsageLog.create!(api_key_id: api_key.id, user_id: api_key.user_id, request_id: SecureRandom.uuid,
                     tool_name: "holdle_ask", question: "老问题", status: "confirmed",
                     consumed: 1, confirmed_at: 5.minutes.ago)

    round = SecureRandom.uuid
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal round, response.parsed_body["round_id"]

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 2, UsageLog.where(status: "confirmed").count
  ensure
    travel_back
  end

  # === 方案③：confirm 合并判定优化（round_id 多扣次兜底，转 Trae 落地）测试 ===

  test "方案③场景A：上一条 Rails 兜底生成 round_id，90s 内本请求带新 round_id → 并入不重复扣次" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    # 1) get_rules 未传 round_id → 分支④ confirmed（Rails 生成 UUID，source=generated）
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, tool_name: "holdle_get_rules" }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, tool_name: "holdle_get_rules" }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal 9, response.parsed_body["remaining"]
    round1 = response.parsed_body["round_id"]
    assert_equal "generated", UsageLog.find_by(request_id: r1).round_id_source

    # 2) ask 传了新 UUID（#262/#263 场景）→ 应并入上一条 merged，不再扣次
    travel 30.seconds
    r2 = SecureRandom.uuid
    new_round = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: new_round,
                                             tool_name: "holdle_ask", question: "帮我分析 300308 是否处于状态A" }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: new_round, tool_name: "holdle_ask" }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal round1, response.parsed_body["round_id"] # 并入 get_rules 的回合，沿用其 round_id
    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 1, UsageLog.where(status: "merged").count
    merged = UsageLog.find_by(request_id: r2)
    assert_equal round1, merged.round_id
    assert_equal "generated", merged.round_id_source # 继承来源，报表回填可关联 confirmed 的问题文本
  ensure
    travel_back
  end

  test "方案③边界：上一条 generated 但超过 90 秒 → 本请求带新 round_id 仍扣次开新回合" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    travel 120.seconds
    r2 = SecureRandom.uuid
    new_round = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: new_round }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: new_round }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal 8, response.parsed_body["remaining"]
    assert_equal new_round, response.parsed_body["round_id"]
    assert_equal "caller", UsageLog.find_by(request_id: r2).round_id_source
    assert_equal 2, UsageLog.where(status: "confirmed").count
  ensure
    travel_back
  end

  test "方案③不回归：双方显式传不同 round_id（跨轮提问）90s 内仍各自扣次" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    round_a = SecureRandom.uuid
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round_a }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1, round_id: round_a }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal "caller", UsageLog.find_by(request_id: r1).round_id_source

    travel 30.seconds
    round_b = SecureRandom.uuid
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round_b }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round_b }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    assert_nil response.parsed_body["merged"]
    assert_equal round_b, response.parsed_body["round_id"]
    assert_equal "caller", UsageLog.find_by(request_id: r2).round_id_source
    assert_equal 8, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 2, UsageLog.where(status: "confirmed").count
  ensure
    travel_back
  end

  test "方案③场景B回归：本请求未传 round_id 且 90s 内 → 并入上一条（分支③/场景A兜底，不额外扣次）" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]

    travel 30.seconds
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal "generated", UsageLog.find_by(request_id: r2).round_id_source
  ensure
    travel_back
  end

  test "方案③链式：generated→merged（继承 generated）→90s 内显式新 round_id 仍并入（整窗一扣）" do
    plain = build_api_key(quota: 10)
    travel_to Time.current

    # 1) 首请求未传 round_id → 分支④ confirmed（generated）
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_equal 1, response.parsed_body["consumed"]
    round1 = response.parsed_body["round_id"]

    # 2) 显式新 round_id → 场景 A 并入（merged 记录继承 generated 来源）
    travel 30.seconds
    r2 = SecureRandom.uuid
    round2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round2 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2, round_id: round2 }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal "generated", UsageLog.find_by(request_id: r2).round_id_source

    # 3) 再显式新 round_id（last 为 merged，来源仍 generated）→ 场景 A 继续并入，整窗只扣 1 次
    travel 30.seconds
    r3 = SecureRandom.uuid
    round3 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r3, round_id: round3 }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r3, round_id: round3 }, headers: @auth
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal round1, response.parsed_body["round_id"] # 第三条仍并入首条回合

    assert_equal 9, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
    assert_equal 1, UsageLog.where(status: "confirmed").count
    assert_equal 2, UsageLog.where(status: "merged").count
  ensure
    travel_back
  end
  test "历史模拟最后一次额度同内容重试不重复扣，新回合拒绝" do
    plain = build_api_key(quota: 1, plan_code: "welcome")
    round = SecureRandom.uuid
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: round, tool_name: "holdle_history_replay" }, headers: @auth
    assert_response 200
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_response 200
    assert_equal 0, response.parsed_body["remaining"]
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: round, tool_name: "holdle_history_replay" }, headers: @auth
    assert_response 200
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    assert_response 200
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal true, response.parsed_body["merged"]
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: SecureRandom.uuid, round_id: SecureRandom.uuid, tool_name: "holdle_history_replay" }, headers: @auth
    assert_response 402
  end

  test "两个独立回合并发预检最后一次，第二个确认不得免费放行" do
    plain = build_api_key(quota: 1, plan_code: "welcome")
    r1 = SecureRandom.uuid
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, round_id: SecureRandom.uuid, tool_name: "holdle_history_replay" }, headers: @auth
    assert_response 200
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: SecureRandom.uuid, tool_name: "holdle_ask" }, headers: @auth
    assert_response 200
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_response 200
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    assert_response 402
    assert_equal true, response.parsed_body["quota_exhausted"]
    assert_equal "released", UsageLog.find_by(request_id: r2).status
    assert_equal 0, ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain)).quota_remaining
  end

  test "历史模拟不合并到刚才没有round_id的普通问答" do
    plain = build_api_key(quota: 3, plan_code: "welcome")
    r1 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r1, tool_name: "holdle_ask" }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r1 }, headers: @auth
    assert_equal 2, response.parsed_body["remaining"]
    r2 = SecureRandom.uuid
    post api_v1_mcp_precheck_path, params: { api_key: plain, request_id: r2, round_id: SecureRandom.uuid, tool_name: "holdle_history_replay" }, headers: @auth
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: r2 }, headers: @auth
    assert_response 200
    assert_equal 1, response.parsed_body["consumed"]
    assert_equal 1, response.parsed_body["remaining"]
  end

  def last_round_precheck(plain, rid:, req: SecureRandom.uuid, tool: "holdle_ask", digest: "a" * 64,
                          question: "同一完整问题", explicit: true)
    post api_v1_mcp_precheck_path, params: {
      api_key: plain, request_id: req, round_id: rid, tool_name: tool, question: question,
      billing_question_digest: digest, billing_round_explicit: explicit
    }, headers: @auth, as: :json
    req
  end

  def last_round_confirm(plain, req)
    post api_v1_mcp_confirm_path, params: { api_key: plain, request_id: req }, headers: @auth, as: :json
  end

  test "最后一次完整原问题由规则到问答正常续接不重扣" do
    key = build_api_key(quota: 1, plan_code: "welcome")
    round_id = SecureRandom.uuid
    r1 = last_round_precheck(key, rid: round_id, tool: "holdle_get_rules")
    assert_response 200
    last_round_confirm(key, r1)
    assert_response 200
    assert_equal 0, response.parsed_body["remaining"]
    r2 = last_round_precheck(key, rid: round_id)
    assert_response 200
    last_round_confirm(key, r2)
    assert_response 200
    assert_equal true, response.parsed_body["merged"]
    assert_equal 0, response.parsed_body["remaining"]
    assert_equal 0, response.parsed_body["consumed"]
    assert_equal "caller", UsageLog.find_by!(request_id: r2).round_id_source
    assert_equal 1, UsageLog.where(request_id: [r1, r2]).sum(:consumed)
    last_round_confirm(key, r2)
    assert_response 200
    assert_equal true, response.parsed_body["already_processed"]
    last_round_precheck(key, rid: SecureRandom.uuid)
    assert_response 402
  end

  test "相同UUID但完整问题摘要不同或客户端未明确传入UUID不得续接" do
    key = build_api_key(quota: 1, plan_code: "welcome")
    rid = SecureRandom.uuid
    r1 = last_round_precheck(key, rid: rid, tool: "holdle_get_rules", question: "问" * 500)
    last_round_confirm(key, r1)
    assert_response 200
    [ { digest: "b" * 64, question: "问" * 500 }, { explicit: false },
      { digest: nil }, { question: "" }, { tool: "unknown" }, { tool: "holdle_history_replay" } ].each do |attrs|
      req = last_round_precheck(key, rid: rid, **attrs)
      assert_response 402
      assert_nil UsageLog.find_by(request_id: req)
    end
  end

  test "60分钟从首次扣次起算且续接不能延期，确认时重新检查" do
    key = build_api_key(quota: 1, plan_code: "welcome")
    rid = SecureRandom.uuid
    travel_to Time.current.change(usec: 0) do
      t0 = Time.current
      r1 = last_round_precheck(key, rid: rid, tool: "holdle_get_rules")
      last_round_confirm(key, r1)
      assert_response 200
      travel_to t0 + 59.minutes
      r2 = last_round_precheck(key, rid: rid)
      assert_response 200
      last_round_confirm(key, r2)
      assert_response 200
      travel_to t0 + 60.minutes
      r3 = last_round_precheck(key, rid: rid)
      assert_response 200
      travel_to t0 + 60.minutes + 1.second
      last_round_precheck(key, rid: rid)
      assert_response 402
      last_round_confirm(key, r3)
      assert_response 402
      assert_equal true, response.parsed_body["quota_exhausted"]
      assert_equal "released", UsageLog.find_by!(request_id: r3).status
    end
  end

  test "最后一次重叠预检的同UUID不同问题确认必须被拒，同题正常续接" do
    key = build_api_key(quota: 1, plan_code: "welcome")
    rid = SecureRandom.uuid
    a = last_round_precheck(key, rid: rid, tool: "holdle_get_rules")
    assert_response 200
    b = last_round_precheck(key, rid: rid, digest: "b" * 64)
    assert_response 200
    c = last_round_precheck(key, rid: rid)
    assert_response 200
    d = last_round_precheck(key, rid: rid, explicit: false)
    assert_response 200
    last_round_confirm(key, a)
    assert_response 200
    last_round_confirm(key, b)
    assert_response 402
    assert_equal true,response.parsed_body["quota_exhausted"]
    assert_equal "released", UsageLog.find_by!(request_id: b).status
    last_round_confirm(key, d)
    assert_response 402
    last_round_confirm(key, c)
    assert_response 200
    assert_equal 0,response.parsed_body["consumed"]
    assert_equal 1, UsageLog.where(request_id: [a,b,c,d]).sum(:consumed)
  end

  test "旧版无完整摘要的扣费锚点不能被伪造续接" do
    key = build_api_key(quota: 1, plan_code: "welcome")
    rid = SecureRandom.uuid
    a = last_round_precheck(key, rid: rid, tool: "holdle_get_rules", explicit: false)
    last_round_confirm(key, a)
    assert_response 200
    last_round_precheck(key, rid: rid)
    assert_response 402
  end

  test "另一已收费回合后不得复活旧回合且会员正常" do
    key = build_api_key(quota: 2, plan_code: "welcome")
    rid1, rid2 = SecureRandom.uuid, SecureRandom.uuid
    a = last_round_precheck(key, rid: rid1)
    last_round_confirm(key, a)
    assert_response 200
    b = last_round_precheck(key, rid: rid2)
    last_round_confirm(key, b)
    assert_response 200
    last_round_precheck(key, rid: rid1)
    assert_response 402
    last_round_precheck(key, rid: rid2)
    assert_response 200
    member = build_api_key(quota: nil, plan_code: "member_permanent")
    c = last_round_precheck(member, rid: SecureRandom.uuid, explicit: false, digest: nil)
    last_round_confirm(member, c)
    assert_response 200
    assert_nil response.parsed_body["remaining"]
  end

  test "零额度续接不能利用其他key的request_id" do
    key = build_api_key(quota: 1, plan_code: "welcome")
    other = build_api_key(quota: 10, plan_code: "standard")
    rid = SecureRandom.uuid
    a = last_round_precheck(key, rid: rid)
    last_round_confirm(key, a)
    assert_response 200
    b = last_round_precheck(other, rid: rid)
    last_round_confirm(other, b)
    assert_response 200
    last_round_precheck(key, rid: rid, req: b)
    assert_response 402
    last_round_confirm(key, b)
    assert_response 400
  end

end
