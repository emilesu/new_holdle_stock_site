require "test_helper"

class AnnualDividendMetricsServiceTest < ActiveSupport::TestCase
  setup { travel_to Time.zone.local(2027, 1, 2, 12) }
  teardown { travel_back }

  test "三市场同年股息率独立使用12月最后不复权价格，无年报亦可计算" do
    [["CN", "SH_TEST_DIV", "CNY", "53.62423", "1568", "3.42"],
     ["HK", "00099.HK", "HKD", "5.3", "349", "1.52"],
     ["US", "DIV_US", "USD", "1.07", "337.33", "0.32"]].each do |market, symbol, currency, dps, close, expected|
      stock = new_stock(market, symbol)
      dividend(stock, "2026-06-01", dps, currency)
      dividend(stock, "2026-12-20", "999", currency, implemented: false)
      dividend(stock, "2027-01-01", "999", currency)
      price(stock, "2026-11-30", 1)
      price(stock, "2026-12-01", 2)
      price(stock, "2026-12-31", close)
      price(stock, "2027-01-31", 1)
      annual(stock, "2025-12-31", 1)
      quarter = annual(stock, "2026-09-30", 99, period: "q3")
      result = StockDividendHistoryService.call(stock)
      assert_equal [2026], result[:years]
      assert_equal BigDecimal(dps), result[:dps][2026]
      assert_equal BigDecimal(expected), result[:indicators][2026][:dividend_yield]
      assert_nil result[:indicators][2026][:payout_ratio]
      assert_match "当年年报尚未披露", result[:indicators][2026][:payout_reason]
      assert_equal BigDecimal("999"), result[:current_year][:dps]
      assert_equal BigDecimal("999"), result[:pending][:dps]
      assert_equal 1, result[:count][2026]
      assert_equal 0, DataSources::DividendBackfillService.backfill_stock(stock)
      assert_equal BigDecimal("99"), quarter.reload.basic_eps
    end
  end

  test "派息率独立不依赖年末价，错币种、缺失、亏损与未来披露不冒用" do
    stock = new_stock("HK", "00123.HK")
    (2020..2026).each { |year| dividend(stock, "#{year}-06-01", "2", "HKD") }
    price(stock, "2026-11-30", 100)  # 11月不能冒充年末
    price(stock, "2025-12-31", 0)
    price(stock, "2024-12-31", nil)
    annual(stock, "2020-12-31", 2, currency: "USD")
    annual(stock, "2021-12-31", nil)
    annual(stock, "2022-12-31", -1)
    annual(stock, "2023-12-31", 0)
    annual(stock, "2024-12-31", 5, disclosed_at: Date.new(2028, 1, 1))
    annual(stock, "2025-12-31", 5, currency: nil)
    good = annual(stock, "2026-12-31", 4, currency: "HKD")
    results = AnnualDividendMetricsService.call(stock)
    assert_match "币种", results[2020][:payout_reason]
    assert_match "每股收益未披露", results[2021][:payout_reason]
    assert_match "不大于0", results[2022][:payout_reason]
    assert_match "不大于0", results[2023][:payout_reason]
    assert_match "尚未披露或入库", results[2024][:payout_reason]
    assert_equal BigDecimal("40"), results[2025][:payout_ratio]
    assert_equal BigDecimal("50"), results[2026][:payout_ratio]
    results.each_value { |row| assert_nil row[:dividend_yield]; assert_match "12月不复权收盘价", row[:yield_reason] }
    report_count = FinancialReport.count
    DataSources::DividendBackfillService.backfill_stock(stock)
    assert_nil good.reload.dividend_yield
    assert_equal BigDecimal("50"), good.payout_ratio
    assert_equal report_count, FinancialReport.count
  end

  test "跨币种与未解析事件不造零、混币种只计已知同币种、真实断档保持DPS零但率留空" do
    stock = new_stock("HK", "00456.HK")
    dividend(stock, "2022-04-01", "0.8", "USD")
    dividend(stock, "2023-04-01", nil, "HKD")
    # 2024 无任何事件
    dividend(stock, "2025-04-01", "2", "HKD")
    dividend(stock, "2025-06-01", "0.8", "USD")
    dividend(stock, "2025-07-01", nil, "HKD")
    dividend(stock, "2026-04-01", "0", "HKD")
    (2022..2026).each { |year| price(stock, "#{year}-12-31", "100"); annual(stock, "#{year}-12-31", "4") }
    result = StockDividendHistoryService.call(stock)
    assert_equal [2022, 2023, 2024, 2025, 2026], result[:years]
    assert_nil result[:dps][2022]
    assert_nil result[:dps][2023]
    assert_equal BigDecimal("0"), result[:dps][2024]
    [2022, 2023, 2024].each do |year|
      assert_nil result[:indicators][year][:dividend_yield]
      assert_nil result[:indicators][year][:payout_ratio]
      assert result[:indicators][year][:yield_reason].present?
    end
    assert_equal 2, result[:count][2025]
    assert_equal BigDecimal("2"), result[:dps][2025]
    assert_equal BigDecimal("2"), result[:indicators][2025][:dividend_yield]
    assert_equal BigDecimal("50"), result[:indicators][2025][:payout_ratio]
    assert_equal BigDecimal("0"), result[:indicators][2026][:dividend_yield]
  end

  test "跨年切换、重新入库、旧回填不影响实时；只有实际链接的年报才回填" do
    stock = new_stock("US", "DIVA")
    dividend(stock, "2025-06-01", "0.5", "USD")
    dividend(stock, "2026-06-01", "1.07", "USD")
    bar = price(stock, "2026-12-31", "337.33")
    indicator = annual(stock, "2026-09-30", "9", currency: nil) # legacy all-empty US metadata
    indicator.update!(dividend_yield: "0.31", payout_ratio: "999")
    travel_to Time.zone.local(2026, 12, 31, 12)
    assert_equal [2025], StockDividendHistoryService.call(stock)[:years]
    travel_to Time.zone.local(2027, 1, 1, 1)
    metrics = StockDividendHistoryService.call(stock)[:indicators][2026]
    assert_equal BigDecimal("0.32"), metrics[:dividend_yield]
    assert_equal BigDecimal("11.89"), metrics[:payout_ratio]
    assert_equal BigDecimal("0.31"), indicator.reload.dividend_yield
    assert_equal 1, DataSources::DividendBackfillService.backfill_stock(stock)
    assert_equal BigDecimal("0.32"), indicator.reload.dividend_yield
    assert_equal BigDecimal("11.89"), indicator.payout_ratio
    bar.update!(close: 100)
    assert_equal BigDecimal("1.07"), StockDividendHistoryService.call(stock)[:indicators][2026][:dividend_yield]
    assert_equal BigDecimal("0.32"), indicator.reload.dividend_yield
    bar.destroy!
    assert_equal 1, DataSources::DividendBackfillService.backfill_stock(stock)
    assert_nil indicator.reload.dividend_yield
    assert_equal BigDecimal("11.89"), indicator.payout_ratio
  end

  test "关闭币种来源时20年US分红查询数量恒定，不忽略独立子表原币种" do
    stock = new_stock("US", "DIV_QUERY_US")
    (2007..2026).each do |year|
      dividend(stock, "#{year}-06-01", "2", "USD")
      price(stock, "#{year}-12-31", "100")
      indicator = annual(stock, "#{year}-12-31", "4")
      attrs = {stock: stock, financial_report: indicator.financial_report, market: "US",
               report_date: indicator.report_date, period_type: "annual"}
      IncomeStatement.create!(**attrs, total_revenue: 100)
      BalanceSheet.create!(**attrs, total_assets: 200)
      CashFlow.create!(**attrs, operating_cash_flow: 50, currency: year == 2010 ? "CNY" : nil)
    end
    queries = []
    [ [2026], (2007..2026).to_a ].each do |years|
      count = 0
      result = nil
      callback = ->(*args) do
        payload = args.last
        count += 1 if payload[:sql].match?(/\ASELECT\b/i) && !payload[:cached] && payload[:name] != "SCHEMA"
      end
      ActiveRecord::Base.uncached do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          result = AnnualDividendMetricsService.call(stock.reload, years: years)
        end
      end
      queries << count
      assert_equal years, result.keys
      assert_equal BigDecimal("50"), result[2026][:payout_ratio]
      assert_equal BigDecimal("2"), result[2026][:dividend_yield]
      if years.include?(2010)
        assert_nil result[2010][:payout_ratio]
        assert_match "币种未核验", result[2010][:payout_reason]
        assert_equal BigDecimal("2"), result[2010][:dividend_yield]
      end
    end
    assert_equal queries.first, queries.last, "one-year vs twenty-year uncached SELECT counts: #{queries.inspect}"
    assert_operator queries.last, :<=, 12
  end

  private

  def new_stock(market, symbol)
    Stock.create!(symbol: symbol, name: "合成分红测试", market: market, exchange: market == "US" ? "NASDAQ" : (market == "CN" ? "SH" : "HK"), status: "listed")
  end

  def dividend(stock, date, amount, currency, implemented: true)
    StockDividend.create!(stock: stock, ex_date: Date.parse(date), cash_per_share: amount, currency: currency,
                          implemented: implemented, source: {"CN"=>"eastmoney_cn", "HK"=>"eastmoney_hk", "US"=>"yahoo"}.fetch(stock.market))
  end

  def price(stock, date, close)
    stock.stock_monthly_bars.create!(market: stock.market, trade_date: Date.parse(date), close: close,
                                    qfq_close: 1, hfq_close: 9999)
  end

  def annual(stock, date, eps, currency: nil, period: "annual", disclosed_at: nil)
    date = Date.parse(date)
    report = FinancialReport.create!(stock: stock, market: stock.market, report_date: date, currency: currency,
                                    status: "success", report_type: period, period_type: period)
    FinancialIndicator.create!(stock: stock, financial_report: report, market: stock.market, report_date: date,
                                period_type: period, basic_eps: eps, disclosed_at: disclosed_at)
  end
end
