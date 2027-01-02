require "test_helper"

class StocksDividendHistoryTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2027, 1, 2, 12)
    @stock = Stock.create!(symbol: "SHDIV_TEST", name: "合成分红股", market: "CN", exchange: "SH", status: "listed", sector: "测试行业")
    StockDividend.create!(stock: @stock, ex_date: Date.new(2026, 6, 1), currency: "CNY",
                          cash_per_share: "1.2", source: "eastmoney_cn", implemented: true)
    @bar = @stock.stock_monthly_bars.create!(market: "CN", trade_date: Date.new(2026, 12, 31), close: "126.57", qfq_close: 1, hfq_close: 9999)
  end
  teardown { travel_back }

  test "真实股票详情与弹窗同口径；新年无需等年报，补报及价格变化即时反映而不回填" do
    get stock_path(@stock)
    assert_response :success
    assert_select "#dividend-history th", text: "2026", count: 1
    assert_select "#dividend-history th", text: "2027已实施", count: 1
    assert_select "#dividend-history tr[data-indicator='dividend_yield'] td[data-scope]", text: "0.95", count: 1
    assert_select "#dividend-history tr[data-indicator='dividend_payout'] td[title*='尚未披露或入库']", text: "-", count: 1
    assert_select "#dividend-history", text: /混币种只计可比部分/
    original_report_count = FinancialReport.count
    assert_equal 0.95, trend("dividend_yield")["value"]
    assert_nil trend("dividend_payout")["value"]
    assert_match "尚未披露或入库", trend("dividend_payout")["reason"]
    assert_equal original_report_count, FinancialReport.count

    # Simulated subsequently available annual report, without touching stock or old stored rates.
    report = FinancialReport.create!(stock: @stock, market: "CN", report_date: Date.new(2026,12,31), report_type: "CN_ANNUAL", period_type: "annual", status: "success")
    fi = FinancialIndicator.create!(stock: @stock, financial_report: report, market: "CN", report_date: report.report_date,
                                     period_type: "annual", basic_eps: "4", dividend_yield: "99", payout_ratio: "99")
    assert_equal 30.0, trend("dividend_payout")["value"]
    @bar.update!(close: "120")
    assert_equal 1.0, trend("dividend_yield")["value"]
    get stock_path(@stock)
    assert_response :success
    assert_select "#dividend-history tr[data-indicator='dividend_yield'] td[data-scope]", text: "1", count: 1
    assert_select "#dividend-history tr[data-indicator='dividend_payout'] td[data-scope]", text: "30", count: 1
    assert_equal BigDecimal("99"), fi.reload.dividend_yield
    assert_equal BigDecimal("99"), fi.payout_ratio
    assert_includes response.body, 'const DIVIDEND_INDICATORS = new Set(["dividend_dps", "dividend_count", "dividend_yield", "dividend_payout"])'
    assert_includes response.body, 'if (DIVIDEND_INDICATORS.has(indicatorKey)) return null'
  end

  test "不读取旧6小时缓存，其他指标仍保留既有缓存路径" do
    prior_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    key = [@stock, :indicator_detail, :v5, "dividend_yield", "annual", @stock.updated_at.to_i]
    Rails.cache.write(key, { data_points: [{ label: "2026", value: 99 }] }, expires_in: 6.hours)
    assert_equal 99, Rails.cache.read(key)[:data_points].sole[:value]
    assert_equal 0.95, trend("dividend_yield")["value"]
    @bar.update!(close: "100")
    assert_equal 1.2, trend("dividend_yield")["value"]
    assert_equal 99, Rails.cache.read(key)[:data_points].sole[:value]

    normal_key = [@stock, :indicator_detail, :v5, "roe", "annual", @stock.updated_at.to_i]
    Rails.cache.write(normal_key, { data_points: [{ label: "2026", value: 88 }] }, expires_in: 6.hours)
    get indicator_detail_stock_path(@stock), params: { scope: "annual", indicator_key: "roe" }
    assert_response :success
    assert_equal 88, response.parsed_body.fetch("data").fetch("data_points").sole.fetch("value")
  ensure
    Rails.cache = prior_cache
  end

  private

  def trend(key)
    get indicator_detail_stock_path(@stock), params: {scope: "annual", indicator_key: key}
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    result = response.parsed_body.fetch("data").fetch("data_points")
    assert_equal ["2026"], result.map { |point| point["label"] }
    result.sole
  end
end
