require "test_helper"

class Users::AiInstallJourneyTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  QUESTION = "我刚开始学习 HOLDLE，请用一个简单例子解释为什么好公司也要等入场时机，以及什么是状态A。".freeze
  RELEASE_COMMIT = "da1d3fbb406e6f7fcb47593052524d13ffd53cc9".freeze

  setup do
    Plan.create!(plan_code: "welcome", name: "新用户体验", price_cents: 0, quota: 15, active: true)
  end

  test "真实注册入口直达安装区，只生成初始有效Key，浏览和复制区域不计次" do
    get new_user_registration_path(return_to: users_profile_path(anchor: "ai-install"))
    assert_response :success
    assert_no_difference "UsageLog.count" do
      post user_registration_path, params: { user: {
        email: "ai_first_use@test.com", password: "password123", password_confirmation: "password123", nickname: "首次学习"
      } }
      assert_redirected_to users_profile_path(anchor: "ai-install")
      follow_redirect!
      assert_response :success
    end
    user = User.find_by!(email: "ai_first_use@test.com")
    key = user.api_keys.active.sole
    assert_equal 15, key.quota_remaining
    assert_predicate key.key_plaintext, :present?
    assert_select "#ai-install", count: 1
    assert_select "#ai-install [data-ai-install-prompt] > button", text: "复制安装提示词", count: 1
    assert_select "#ai-install [data-ai-install-prompt] details:not([open]) textarea", text: /#{Regexp.escape(key.key_plaintext)}/
    assert_select "#ai-install [data-ai-technical-key] details:not([open]) textarea", text: key.key_plaintext
    assert_select "#ai-install [data-ai-first-question] > p", text: QUESTION
    assert_select "#ai-install [data-ai-first-question] details:not([open]) textarea", text: QUESTION
    assert_select "#ai-install form[action=?][data-turbo-confirm]", users_regenerate_api_key_path, count: 1
    assert_match "安装检查不扣次数", response.body
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "strict-origin", response.headers["Referrer-Policy"]
    assert_select "script[src*='clarity'], script[src*='hm.baidu']", count: 0
    assert_operator response.body.index('id="ai-install"'), :<, response.body.index("我的收藏</span>")
    original_hash = key.key_hash
    # Existing onboarding guard intentionally lets the direct registration destination
    # through once. Completing the actual onboarding action makes subsequent visits normal.
    post onboarding_complete_path, params: { target: "profile" }
    assert_redirected_to users_profile_path(anchor: "ai-install")
    follow_redirect!
    assert_response :success
    assert_equal original_hash, key.reload.key_hash
    assert_equal 15, key.quota_remaining
  end

  test "active无明文或明文与哈希不匹配时不伪装可复制，不自动再生Key" do
    user = users(:one)
    key = create_key(user, plaintext: nil)
    original_hash = key.key_hash
    sign_in user
    [nil, "incorrect_secret_should_not_render"].each do |plain|
      key.update!(key_plaintext: plain)
      get users_profile_path
      assert_response :success
      assert_select "#ai-install [data-ai-install-prompt]", count: 0
      assert_select "#ai-install [data-ai-technical-key]", count: 0
      assert_select "#ai-install button", text: "复制安装提示词", count: 0
      assert_select "#ai-install button", text: "复制 Key", count: 0
      assert_select "#ai-install button", text: "重新生成", count: 1
      assert_includes response.body, "旧 Key 可能仍可在已配置的客户端正常使用"
      refute_includes response.body, "hl_prefix_not"
      refute_includes response.body, "incorrect_secret_should_not_render"
      assert_equal original_hash, key.reload.key_hash
      plain.nil? ? assert_nil(key.key_plaintext) : assert_equal(plain, key.key_plaintext)
      assert_equal 15, key.quota_remaining
    end
  end

  test "已停用和已吊销Key保留状态额度，无明文前缀、提示词或再生入口" do
    user = users(:one)
    disabled = create_key(user, plaintext: "synthetic_disabled_plain", status: "disabled")
    revoked = create_key(user, plaintext: "synthetic_revoked_plain", status: "revoked")
    sign_in user
    get users_profile_path
    assert_response :success
    assert_select "#ai-install [data-ai-key-state=disabled]", text: /已停用/
    assert_select "#ai-install [data-ai-key-state=revoked]", text: /已吊销/
    assert_select "#ai-install [data-ai-install-prompt], #ai-install [data-ai-technical-key]", count: 0
    assert_select "#ai-install button", text: "重新生成", count: 0
    refute_includes response.body, disabled.key_plaintext
    refute_includes response.body, revoked.key_plaintext
    refute_includes response.body, disabled.key_prefix
    post users_regenerate_api_key_path
    assert_redirected_to users_profile_path
    assert_equal "disabled", disabled.reload.status
    assert_equal "revoked", revoked.reload.status
  end

  test "无Key状态和余额耗尽状态都不自动生成或消耗额度" do
    user = users(:one)
    sign_in user
    assert_no_difference ["ApiKey.count", "UsageLog.count"] do
      get users_profile_path
    end
    assert_response :success
    assert_select "#ai-install [data-ai-key-state=missing]", text: /暂无 API Key/
    assert_select "#ai-install [data-ai-install-prompt]", count: 0
    assert_select "#ai-install form[action=?]", users_regenerate_api_key_path, count: 0
    key = create_key(user, plaintext: "synthetic_zero_credit", remaining: 0)
    assert_no_difference "UsageLog.count" do
      get users_profile_path
    end
    assert_response :success
    assert_select "#ai-install [data-ai-key-state=active]", text: /剩余 0 次/
    assert_select "#ai-install [data-ai-install-prompt]", count: 1
    assert_equal 0, key.reload.quota_remaining
    assert_select "#ai-install [data-ai-first-question]", count: 0
    assert_select "#ai-install [data-ai-quota-exhausted]", text: /当前不能开始新的问答/
    assert_select "#ai-install [data-ai-quota-exhausted] a[href=?]", plans_path, count: 1

    key.update!(quota_remaining: nil, quota_total: nil)
    get users_profile_path
    assert_response :success
    assert_select "#ai-install [data-ai-first-question] > p", text: QUESTION
    assert_select "#ai-install [data-ai-quota-exhausted]", count: 0
  end

  test "基础安装提示词固定官方完整发布版本，明确仅检查连接且两普通工具共用完整问题和UUID" do
    user = users(:one)
    create_key(user, plaintext: "synthetic_valid_plain")
    sign_in user
    prior = ENV["HOLDLE_HISTORY_REPLAY_ENABLED"]
    ENV["HOLDLE_HISTORY_REPLAY_ENABLED"] = "0"
    get users_profile_path
    assert_response :success
    prompt = css_select("#ai-install [data-ai-install-prompt] textarea").sole.text
    assert_includes prompt, "git clone https://github.com/emilesu/holdle-data-skill.git"
    assert_includes prompt, RELEASE_COMMIT
    assert_includes prompt, "https://cdn.jsdelivr.net/gh/emilesu/holdle-data-skill@#{RELEASE_COMMIT}/<文件名>"
    %w[holdle_data.py datasource.py judge.py requirements.txt version.json SKILL.md README.md].each { |file| assert_includes prompt, file }
    assert_includes prompt, "pip install -r requirements.txt"
    assert_includes prompt, "initialize / list_tools"
    assert_includes prompt, "不调用 holdle_get_rules、holdle_ask 或任何计次工具"
    assert_includes prompt, "同一个 round_id 和同一完整原始问题"
    assert_includes prompt, "不要打印、复述、记录在日志或命令行"
    refute_includes prompt, "@master"
    refute_includes prompt, "@v1.3.0"
    refute_includes prompt, "ghproxy"
    refute_includes prompt, "tickflow"
    refute_includes prompt, "history_replay.py"
    refute_includes prompt, "requirements-replay.txt"

    ENV["HOLDLE_HISTORY_REPLAY_ENABLED"] = "1"
    get users_profile_path
    assert_response :success
    prompt = css_select("#ai-install [data-ai-install-prompt] textarea").sole.text
    assert_includes prompt, "历史交易实验可选组件"
    assert_includes prompt, "history_replay.py"
    assert_includes prompt, "requirements-replay.txt"
    assert_includes prompt, "HOLDLE_API_KEY"
    assert_includes prompt, "不要在它前面或后面额外调用 get_rules/ask 消费次数"
    assert_includes prompt, "不得编造结果或自动反复提交"
  ensure
    ENV["HOLDLE_HISTORY_REPLAY_ENABLED"] = prior
  end

  test "公开五步均使用本地原创示意图，保留教程和宣传视频且不展示Key或自动调用" do
    get ai_assistant_path
    assert_response :success
    assert_select "#install [data-controller='carousel'], #install [data-carousel-card], #install [data-carousel-target]", count: 0
    assert_select "#install [data-install-phase]", count: 2
    assert_select "#install [data-install-phase='install'] h3", text: "先安装 · 检查不扣次", count: 1
    assert_select "#install [data-install-phase='use'] h3", text: "开始使用 · 按问答回合计次", count: 1
    assert_select "#install [data-install-phase='install'] ol[start='1'] > li[data-install-step]", count: 3
    assert_select "#install [data-install-phase='use'] ol[start='4'] > li[data-install-step]", count: 2
    assert_equal %w[1 2 3 4 5], css_select("#install [data-install-step]").map { |step| step["data-install-step"] }
    assert_select "#install [data-install-step] img", count: 5
    titles = ["找到个人中心的 AI 安装区", "复制「安装提示词」", "在兼容客户端安装", "主动提交第一个学习问题", "AI 生成回答"]
    css_select("#install [data-install-step] img").each_with_index do |image, i|
      filename = format("installation-%02d", i + 1)
      assert_match(%r{\A/assets/ai-assistant/#{filename}-[a-f0-9]+\.svg\z}, image["src"])
      assert_equal "步骤 #{i + 1}：#{titles[i]}", image["alt"]
      assert_equal "960", image["width"]
      assert_equal "540", image["height"]
      svg = Rails.root.join("app/assets/images/ai-assistant/#{filename}.svg").read
      assert_match(/width="960"/, svg)
      assert_match(/height="540"/, svg)
      refute_match(/\bhl_[0-9a-f]{16}\b/i, svg)
      refute_match(/<script\b|\son\w+=|(?:xlink:)?href=["']https?:/i, svg)
    end
    fifth_svg = Rails.root.join("app/assets/images/ai-assistant/installation-05.svg").read
    assert_includes fifth_svg, "市场调研"
    refute_includes fifth_svg, "不预判市场"
    %w[8D2890EF768740C7AC3A8FCCCF80FA6B 853F8F7E3A174E8B8ED7E7E5393E4811 F1203A6EBFDB4C6CA2EBCBDAD8E5EF98 EC6F98955CB44FA28EFAD228976CF1CE BEAFD8880C3645AF9C54563C16D3B47C].each do |old_image|
      refute_includes response.body, old_image
    end
    assert_select "a[href='https://www.bilibili.com/video/BV1ZF8o6eE8P']", count: 1
    assert_select "a[href='https://youtu.be/Ff4kyVRO7RI']", count: 1
    assert_select "img[src='https://video.holdle.com/image/default/95B29629FC6E4D00B3C4C42B5BF6C327-6-2.jpg']", count: 1
    refute_match(/\bhl_[0-9a-f]{16}\b/i, response.body)
    assert_includes response.body, "下方为操作示意，实际界面与按钮位置以当前个人中心及客户端为准。安装检查不扣次数，确认安装后再主动提交问题。"
    assert_includes response.body, QUESTION
    assert_includes response.body, "实际界面与按钮位置以当前个人中心及客户端为准"
    assert_includes response.body, "安装检查不扣次数"
    assert_includes response.body, "确认安装后再主动提交问题"
  end

  private

  def create_key(user, plaintext:, remaining: 15, status: "active")
    actual = plaintext == "incorrect_secret_should_not_render" ? "another_synthetic_secret" : (plaintext || SecureRandom.hex(12))
    ApiKey.create!(user: user, key_hash: Digest::SHA256.hexdigest(actual), key_prefix: "hl_prefix_not",
                   key_plaintext: plaintext, plan_code: "welcome", status: status,
                   quota_remaining: remaining, quota_total: 15)
  end
end
