require "test_helper"

class HomeControllerTest < ActionDispatch::IntegrationTest
  test "should get index successfully" do
    get root_url
    assert_response :success
  end

  test "index renders two probability layers and text" do
    get root_url
    assert_select "h3", text: "第一层面：分析企业"
    assert_select "h3", text: "第二层面：分析价格"
    assert_includes response.body, "长期上涨的潜力"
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
    assert_select "a[href='/courses#course-directory']", text: "从免费课程开始"
  end

  test "index renders all sections" do
    get root_url
    assert_match "AI RESEARCH ASSISTANT", @response.body
    assert_match "THE TWO PROBABILITIES", @response.body
    assert_match "HISTORICAL CASES", @response.body
    assert_match "WHAT YOU GET", @response.body
    assert_match "ABOUT THE AUTHOR", @response.body
    assert_match "FAQ", @response.body
  end

  # 2026-12-06 首页改版已移除独立hero播放器；验证现行首屏与视频导航。
  test "index hero presents the current HOLDLE introduction" do
    get root_url
    assert_select "h1", text: /正确价值观/
    assert_select "p", text: "HOLD LE 投资交易课"
  end

  test "index offers a video history navigation link" do
    get root_url
    assert_select "a[href='/video']", minimum: 1
  end

  test "historical case captions distinguish manual legacy display from verified replay" do
    get root_url
    assert_response :success
    assert_select "h2", text: "在规则中寻找上涨阶梯"
    assert_select "a.hl-card p", text: "历年案例 · 原展示口径", count: 7
    assert_select "a.hl-card p", text: "现行历史交易实验 · 教学模拟", count: 1
    assert_not_includes response.body, "历年案例采用当时的展示价格口径"
    assert_not_includes response.body, "其他旧例尚未按现行实验逐笔复验"
    refute_includes response.body, "绝不会错过这些大机会"
    refute_includes response.body, "我几乎不间断"
    assert_select "a.hl-card[href=?]", stock_path("SZ300394") do
      assert_select "p", text: /模拟净收益：\s*\+146\.49 %/
    end
    assert_select "a.hl-card[href=?]", stock_path("SZ300015") do
      assert_select "p", text: /历史价差：\s*440\.3 %/
    end
  end

end
