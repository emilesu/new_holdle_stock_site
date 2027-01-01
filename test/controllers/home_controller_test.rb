require "test_helper"

class HomeControllerTest < ActionDispatch::IntegrationTest
  test "should get index successfully" do
    get root_url
    assert_response :success
  end

  test "index renders case data with Chinese quotes correctly" do
    get root_url
    assert_match "等状态A再买", @response.body
    assert_match "长潜", @response.body
  end

  test "Tianfu historical case uses verified replay prices and net simulated return" do
    get root_url
    assert_response :success

    assert_select "a.hl-card[href=?]", stock_path("SZ300394"), count: 1 do
      assert_select "h3", text: /天孚通信/
      assert_select "p", text: /模拟入场：\s*2025-08-13/
      assert_select "p", text: /模拟入场价：\s*79\.96 ￥\(前复权\)/
      assert_select "p", text: /模拟出场：\s*2026-07-21/
      assert_select "p", text: /模拟出场价：\s*197\.28 ￥\(前复权\)/
      assert_select "p", text: /模拟净收益：\s*\+146\.49 %/
      assert_select "p", text: /历史交易实验第三笔（截至2026年11月30日）/
      assert_select "p", text: /单股历史模拟，非实盘或组合收益，历史结果不代表未来/
      assert_select "p", text: /79\.11|216\.86|174\.1 %/, count: 0
    end

    # Other cards are unaffected.
    assert_select "a.hl-card[href=?]", stock_path("SZ300015"), count: 1
  end

  test "index hero links point to ai-assistant and courses" do
    get root_url
    assert_select "a[href='/ai-assistant']", text: "了解 AI 助手"
    assert_select "a[href='/courses']", text: "从免费课程开始"
  end

  test "index renders all sections" do
    get root_url
    assert_match "AI RESEARCH ASSISTANT", @response.body
    assert_match "THE METHOD BEHIND AI", @response.body
    assert_match "CASE CLOSED", @response.body
    assert_match "ABOUT THE AUTHOR", @response.body
    assert_match "FAQ", @response.body
  end

  # hero 右栏简介视频区块：用 data-* 稳定钩子断言，不耦合 Tailwind 类名
  test "index hero renders intro video player block" do
    get root_url
    assert_select "[data-controller='video-player']"
    assert_select "[data-video-player-target='cover']"
    assert_select "[data-video-player-target='player']"
    assert_select "[data-video-player-title-value='HOLDLE 网站简介视频']"
  end

  # 外链按钮随 HomeHelper 常量状态自适应：常量填入真实链接后此测试无需修改
  test "index hero video links follow helper config" do
    get root_url
    if HomeHelper::HOME_VIDEO_BVID.blank?
      assert_select "button[disabled]", text: "在 B站观看"
    else
      assert_select "a[href*='bilibili.com']", text: "在 B站观看"
    end
    if HomeHelper::HOME_VIDEO_YOUTUBE_URL.blank?
      assert_select "button[disabled]", text: "在 YouTube 观看"
    else
      assert_select "a[href=?]", HomeHelper::HOME_VIDEO_YOUTUBE_URL, text: "在 YouTube 观看"
    end
  end
end
