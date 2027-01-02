require "test_helper"

class Api::V1::ArchiveFinancialsV2Test < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2027, 1, 2, 12)
    @prior_token = ENV["HOLDLE_ARCHIVE_TOKEN"]
    ENV["HOLDLE_ARCHIVE_TOKEN"] = "synthetic-archive-only"
    @auth = { "Authorization" => "Bearer synthetic-archive-only" }
  end

  teardown do
    ENV["HOLDLE_ARCHIVE_TOKEN"] = @prior_token
    travel_back
  end

  test "默认V1与显式V1完全同响应，V2鉴权不拓展且拒绝畸形参数" do
    stock = create_stock("CN", "SH611111")
    create_annual(stock, "2025-12-31", disclosed_at: "2026-03-30")
    get "/api/v1/archive/financials", params: { code: stock.symbol, period: "2025" }, headers: @auth
    assert_response :success
    original = response.parsed_body
    refute original["data"].key?("schema_version")
    assert_equal %w[code period report_date disclosed_at fields history].sort, original["data"].keys.sort
    get "/api/v1/archive/financials", params: { code: stock.symbol, period: "2025", version: "1" }, headers: @auth
    assert_equal original, response.parsed_body

    get "/api/v1/archive/financials", params: { code: stock.symbol, version: "2" }
    assert_response :unauthorized
    get "/api/v1/archive/financials", params: { code: stock.symbol, version: "2" }, headers: { "Authorization" => "Bearer wrong" }
    assert_response :unauthorized
    [{version: "3"}, {version: ["2"]}, {version: "2", period: "2025-02-31"},
     {version: "2", period: ["2025"]}, {version: "2", history: ["5"]}, {version: "2", history: "abc"}].each do |params|
      get "/api/v1/archive/financials", params: params.merge(code: stock.symbol), headers: @auth
      assert_response :bad_request
    end
    get "/api/v1/archive/financials", params: { code: stock.symbol, version: "2", period: "2025-09-30" }, headers: @auth
    assert_response :not_found
  end

  test "V2同实际报告链接及期间、三表与站内比率，返回真实单位币种和精确数值" do
    stock = create_stock("CN", "SH611112")
    indicator = create_annual(stock, "2025-12-31", disclosed_at: "2026-03-31", currency: "CNY",
      indicator: { roe_avg: "18.12", deducted_roe_weighted: "17.03", deducted_net_profit: "180", unlevered_roe: "13.24",
                   unlevered_roe_flag: 4, gross_margin: "40.3", net_sales_rate: "19.5", asset_liab_ratio: "35.27", basic_eps: "2.25" },
      income: { total_revenue: "1000.01", net_income_to_shareholders: "200" },
      balance: { total_assets: "500", cash_and_cash_equivalents: "100", accounts_receivable: "50",
                 property_plant_equipment: "200", total_liabilities: "175", parent_equity: "310", total_equity: "325",
                 short_term_debt: "30", long_term_debt: "55", bond_payable: "12", noncurrent_liab_1year: "7",
                 current_assets: "250", current_liabilities: "77" },
      cash: { operating_cash_flow: "220" })
    data = request_v2(stock, period: "2025年报")
    assert_equal 2, data["schema_version"]
    assert_equal "2025-12-31", data["report_date"]
    assert_equal "2026-03-31", data["disclosed_at"]
    assert_equal "CNY", data["report_currency"]
    assert_equal "CNY", data["trade_currency"]
    assert_equal true, data["fiscal_year_end_is_calendar_year_end"]
    fields = data["fields"]
    assert_equal "1000.01", fields["revenue"]["value"]
    assert_equal "currency", fields["revenue"]["unit"]
    assert_equal "CNY", fields["revenue"]["currency"]
    assert_equal "200.0", fields["parent_net_profit"]["value"]
    assert_equal fields["net_income"], fields["parent_net_profit"]
    assert_equal "20.0", fields["non_recurring_net"]["value"]
    assert_equal "18.12", fields["roe"]["value"]
    assert_equal "percent", fields["roe"]["unit"]
    assert_equal "percent", fields["parent_net_margin"]["unit"]
    assert_equal "20.0", fields["parent_net_margin"]["value"]
    assert_equal "18.12", fields["roe_weighted"]["value"]
    assert_equal "17.03", fields["deducted_roe_weighted"]["value"]
    assert_equal "13.24", fields["unlevered_roe"]["value"]
    assert_equal 4, fields["unlevered_roe"]["flag"]
    assert_match "可能偏低", fields["unlevered_roe"]["flag_reason"]
    assert_equal "40.3", fields["gross_margin"]["value"]
    assert_equal "19.5", fields["net_profit_margin"]["value"] # stored site rate, not independently rounded margin
    assert_equal "20.0", fields["cash_to_assets_ratio"]["value"]
    assert_equal "multiple", fields["cash_flow_ratio"]["unit"]
    assert_equal "1.1", fields["cash_flow_ratio"]["value"]
    assert_equal "days", fields["avg_collection_days"]["unit"]
    assert_nil fields["cash_flow_ratio"]["currency"]
    assert_equal "currency_per_share", fields["eps_basic"]["unit"]
    assert_equal "30.0", fields["short_term_debt"]["value"]
    assert_equal "55.0", fields["long_term_debt"]["value"]
    assert_equal "77.0", fields["current_liabilities"]["value"]
    assert_equal "310.0", fields["parent_equity"]["value"]
    assert_equal "325.0", fields["total_equity"]["value"]
    assert_equal fields, data["history"].first["fields"]

    website = stock.get_financial_data_by_period("annual", indicator.report_date)
    %w[asset_turnover_ratio cash_to_assets_ratio receivable_turnover avg_collection_days fixed_asset_turnover fixed_asset_turnover_days cash_flow_ratio].each do |name|
      assert_in_delta website[name.to_sym], fields[name]["value"].to_f, 0.000001, name
    end
  end

  test "非自然财年历史严格按精确报告日期，分红日历独立且不纳入报告期后自然年" do
    stock = create_stock("US", "V2_US_SYNTH")
    (2022..2026).each do |year|
      create_annual(stock, "#{year}-09-30", disclosed_at: "#{year}-11-20", currency: nil,
        indicator: { roe_avg: 16 + year - 2022, basic_eps: 4 })
      dividend(stock, "#{year}-03-01", 1.2, "USD")
      dividend(stock, "#{year}-12-01", 0.8, "USD")
      monthly(stock, "#{year}-12-31", 100)
    end
    # Explicitly after selected disclosure: must not appear in history or same-calendar EPS.
    late = stock.financial_indicators.find_by!(report_date: Date.new(2023, 9, 30))
    late.update!(disclosed_at: Date.new(2026, 1, 1))
    data = request_v2(stock, period: "2025-09-30", history: "5")
    assert_equal false, data["fiscal_year_end_is_calendar_year_end"]
    assert_equal ["2025-09-30", "2024-09-30", "2022-09-30"], data["history"].map { |r| r["report_date"] }
    calendar = data["dividend_calendar"]
    assert_equal "completed_calendar_year", calendar["basis"]
    assert_equal "2025-09-30", calendar["cutoff_report_date"]
    assert_equal [2024, 2023, 2022, 2021, 2020], calendar["years"].map { |r| r["year"] }
    current = calendar["years"].first
    assert_equal "2.0", current["fields"]["dps"]["value"]
    assert_equal "2.0", current["fields"]["dividend_yield"]["value"]
    assert_equal "percent", current["fields"]["dividend_yield"]["unit"]
    assert_equal "percent", current["fields"]["payout_ratio"]["unit"]
    assert_equal "50.0", current["fields"]["payout_ratio"]["value"]
    assert_equal "2024-09-30", current["eps_report_date"]
    assert_equal "2024-11-20", current["eps_disclosed_at"]
    assert_nil current["eps_report_currency"] # legacy all-empty US metadata remains unknown
    assert_nil calendar["years"][1]["fields"]["payout_ratio"]["value"]
    assert_nil calendar["years"][1]["eps_report_date"]
    assert_nil calendar["years"].last["fields"]["dps"]["value"]
    assert_match "暂无", calendar["years"].last["fields"]["dps"]["reason"]
    refute data["fields"].key?("dividend_yield")
  end

  test "缺字段、亏损、无权益、极端净现比和无杠杆flag明确留空；未知币种与披露日不猜测" do
    stock = create_stock("HK", "00198.HK")
    create_annual(stock, "2025-12-31", currency: nil,
      indicator: { unlevered_roe: 999, unlevered_roe_flag: 6 },
      income: { total_revenue: 100, net_income_to_shareholders: -5 },
      balance: { parent_equity: 0, total_equity: nil, total_assets: 0, accounts_receivable: 0 },
      cash: { operating_cash_flow: 40 })
    create_annual(stock, "2024-12-31", currency: nil, disclosed_at: nil,
      indicator: { unlevered_roe: 999, unlevered_roe_flag: 2 },
      income: { total_revenue: 200, net_income_to_shareholders: 1 },
      balance: { parent_equity: -5, total_equity: -20 },
      cash: { operating_cash_flow: 51 })
    data = request_v2(stock)
    assert_nil data["report_currency"]
    assert_nil data["disclosed_at"]
    fields = data["fields"]
    assert_nil fields["revenue"]["currency"]
    assert_equal "-5.0", fields["net_income"]["value"]
    assert_nil fields["cash_flow_ratio"]["value"]
    assert_match "不大于0", fields["cash_flow_ratio"]["reason"]
    assert_nil fields["roe"]["value"]
    assert_match "净资产", fields["roe"]["reason"]
    assert_nil fields["cash_to_assets_ratio"]["value"]
    assert_nil fields["receivable_turnover"]["value"]
    assert_nil fields["unlevered_roe"]["value"]
    assert_equal 6, fields["unlevered_roe"]["flag"]
    assert_match "极端", fields["unlevered_roe"]["reason"]
    assert_nil fields["short_term_debt"]["value"]
    assert_nil fields["non_recurring_net"]["value"]
    prior = data["history"][1]["fields"]
    assert_nil prior["roe"]["value"]
    assert_nil prior["cash_flow_ratio"]["value"]
    assert_match "大于50", prior["cash_flow_ratio"]["reason"]
    assert_nil prior["unlevered_roe"]["value"]
    assert_equal 2, prior["unlevered_roe"]["flag"]
  end

  test "币种明确异同不瞎算，报告不匹配的季报子表不借用，同年度分红EPS独立复用" do
    stock = create_stock("HK", "00199.HK")
    indicator = create_annual(stock, "2025-12-31", currency: "CNY", disclosed_at: "2026-03-31",
      indicator: { basic_eps: 2 },
      income: { total_revenue: 200, net_income_to_shareholders: 50, currency: "USD" },
      balance: { total_assets: 100, cash_and_cash_equivalents: 20, currency: "HKD" },
      cash: { operating_cash_flow: 40 })
    other = FinancialReport.create!(stock: stock, period_type: "q3", report_type: "Q3", report_date: indicator.report_date, market: stock.market)
    indicator.financial_report.cash_flows.sole.update!(financial_report: other, period_type: "q3")
    dividend(stock, "2025-06-01", 1.25, "HKD")
    dividend(stock, "2025-07-01", 9, "USD")
    dividend(stock, "2025-10-01", 5, "HKD", false)
    monthly(stock, "2025-12-31", 25)
    data = request_v2(stock)
    fields = data["fields"]
    assert_equal "USD", fields["revenue"]["currency"]
    assert_equal "HKD", fields["total_assets"]["currency"]
    assert_nil fields["asset_turnover_ratio"]["value"]
    assert_match "币种", fields["asset_turnover_ratio"]["reason"]
    assert_nil fields["operating_cash_flow"]["value"]
    assert_equal "1.25", data["dividend_calendar"]["years"].first["fields"]["dps"]["value"]
    assert_equal "5.0", data["dividend_calendar"]["years"].first["fields"]["dividend_yield"]["value"]
    assert_nil data["dividend_calendar"]["years"].first["fields"]["payout_ratio"]["value"]
    assert_match "币种", data["dividend_calendar"]["years"].first["fields"]["payout_ratio"]["reason"]
  end

  test "默认5期、范围夹紧、ROE回退仅用真实上期年度同口径权益，不补季度或未来披露" do
    stock = create_stock("CN", "SH611113")
    (2019..2025).each do |year|
      create_annual(stock, "#{year}-12-31", disclosed_at: "#{year + 1}-03-31", currency: "CNY",
        income: { net_income_to_shareholders: 10 }, balance: { parent_equity: 40 + year - 2019, total_equity: 100 })
    end
    create_annual(stock, "2026-12-31", disclosed_at: "2027-03-31")
    data = request_v2(stock)
    assert_equal 5, data["history"].length
    assert_equal "2025-12-31", data["report_date"]
    assert_in_delta 10.0 / 45.5 * 100, data["fields"]["roe"]["value"].to_f, 0.000001
    assert_match "两期平均", data["fields"]["roe"]["caliber"]
    assert_equal 3, request_v2(stock, history: "1")["history"].length
    assert_equal 5, request_v2(stock, history: "10")["history"].length
  end

  test "US V2历史和独立分红日历均批量加载四个币种核验关联" do
    stock = create_stock("US", "V2_QUERY_US")
    (2007..2026).each do |year|
      create_annual(stock, "#{year}-12-31", disclosed_at: "#{year + 1}-01-01",
        indicator: { basic_eps: 4 }, income: { total_revenue: 100, net_income_to_shareholders: 20 },
        balance: { total_assets: 200, parent_equity: 100 },
        cash: { operating_cash_flow: 30, currency: year == 2024 ? "CNY" : nil })
      dividend(stock, "#{year}-06-01", 2, "USD")
      monthly(stock, "#{year}-12-31", 100)
    end
    counts = Hash.new(0)
    data = nil
    callback = ->(*args) do
      payload = args.last
      match = payload[:sql].match(/\ASELECT.*? FROM "(income_statements|balance_sheets|cash_flows|financial_indicators)"/i)
      counts[match[1]] += 1 if match && !payload[:cached] && payload[:name] != "SCHEMA"
    end
    ActiveRecord::Base.uncached do
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        data = request_v2(stock, history: "5")
      end
    end
    assert_equal 5, data["history"].length
    assert_equal 5, data["dividend_calendar"]["years"].length
    %w[income_statements balance_sheets cash_flows].each do |table|
      assert_equal 2, counts[table], "expected one SELECT per history/calendar batch: #{counts.inspect}"
    end
    assert_operator counts["financial_indicators"], :<=, 5, counts.inspect
    assert_equal "unverified", data["history"].find { |row| row["report_date"] == "2024-12-31" }["fields"]["operating_cash_flow"]["currency_state"]
    assert_nil data["dividend_calendar"]["years"].find { |row| row["year"] == 2024 }["fields"]["payout_ratio"]["value"]
  end

  private

  def request_v2(stock, **params)
    get "/api/v1/archive/financials", params: { code: stock.symbol, version: "2" }.merge(params), headers: @auth
    assert_response :success
    response.parsed_body.fetch("data")
  end

  def create_stock(market, symbol)
    Stock.create!(symbol: symbol, name: "合成企业质量档案", market: market, exchange: "SYNTHETIC", status: "listed")
  end

  def create_annual(stock, date, disclosed_at: nil, currency: nil, indicator: {}, income: {}, balance: {}, cash: {})
    date = Date.iso8601(date)
    report = FinancialReport.create!(stock: stock, report_date: date, report_type: "#{stock.market}_ANNUAL",
                                     period_type: "annual", market: stock.market, currency: currency, status: "success")
    meta = { financial_report: report, stock: stock, report_date: date, period_type: "annual", market: stock.market }
    IncomeStatement.create!(**meta, **income) if income.present?
    BalanceSheet.create!(**meta, **balance) if balance.present?
    CashFlow.create!(**meta, **cash) if cash.present?
    FinancialIndicator.create!(**meta, **indicator, disclosed_at: disclosed_at)
  end

  def dividend(stock, date, value, currency, implemented = true)
    StockDividend.create!(stock: stock, ex_date: date, cash_per_share: value, currency: currency,
                          implemented: implemented, source: {"CN"=>"eastmoney_cn", "HK"=>"eastmoney_hk", "US"=>"yahoo"}.fetch(stock.market))
  end

  def monthly(stock, date, close)
    stock.stock_monthly_bars.create!(market: stock.market, trade_date: date, close: close, qfq_close: 1)
  end
end
