require "test_helper"
require "minitest/mock"

class UsFinancialCurrencyMetadataServiceTest < ActiveSupport::TestCase
  Service = DataSources::UsFinancialCurrencyMetadataService
  Fetcher = DataSources::Fetchers::UsFetcher

  setup do
    @old_flag = ENV[Service::ENABLE_FLAG]
    ENV.delete(Service::ENABLE_FLAG)
    @stock = Stock.create!(symbol: "CURRENCY_TEST", name: "合成币种核验", market: "US", exchange: "NASDAQ", status: "listed",
                           pyramid_total_score: 789, last_pyramid_calc_at: Time.current)
    @date = Date.new(2025, 9, 27)
    @secucode = "CURRENCY_TEST.O"
    @periods = [{report_date: @date, period_type: "annual"}]
    @report, @income, @balance, @cash, @eps = create_report(@stock, @date)
  end
  teardown { ENV[Service::ENABLE_FLAG] = @old_flag }

  test "真实期次同金额唯一币种：干跑只生成5项字段，默认不开写入" do
    rows = source_rows
    before = metadata_records.map(&:attributes)
    plan = dry(rows)
    assert_equal "dry_run", plan[:mode]
    assert_equal 5, plan[:proposed_changes]
    report = plan[:reports].sole
    assert_equal "USD", report[:verified_report_currency]
    assert_equal %w[BalanceSheet CashFlow FinancialIndicator FinancialReport IncomeStatement], report[:changes].map { |c| c[:model] }.sort
    assert report[:changes].all? { |c| c[:previous].nil? && c[:field] == "currency" && c[:currency] == "USD" }
    assert_equal before, metadata_records.map { |r| r.reload.attributes }

    assert_equal({ status: :disabled, updated: 0 }, live(rows))
    assert_equal before, metadata_records.map { |r| r.reload.attributes }
  end

  test "明确合法ISO币种与交易USD独立，未知测试代码不接受" do
    %w[TWD DKK EUR CNY GBP XCG ZWG].each do |currency|
      report = dry(source_rows(currency))[:reports].sole
      assert_equal currency, report[:verified_report_currency]
      assert_equal 5, report[:changes].size
      assert report[:differs_from_trade_currency]
    end
    %w[XXX XTS ZZZ US].each { |currency| assert_equal 0, dry(source_rows(currency))[:proposed_changes] }
  end

  test "启用实时元数据仅写5个currency字段，不动金额、关联、股票时戳或金字塔" do
    before = metadata_records.map(&:attributes)
    original_stock = @stock.attributes
    ENV[Service::ENABLE_FLAG] = "1"
    result = live(source_rows)
    assert_equal :success, result[:status]
    assert_equal 5, result[:updated]
    metadata_records.zip(before).each do |record, attrs|
      assert_equal "USD", record.reload.currency
      assert_equal attrs.except("currency","currency_evidence"), record.attributes.except("currency","currency_evidence"), record.class.name
    end
    assert_equal original_stock, @stock.reload.attributes
    assert_equal "reviewed", @report.reload.currency_evidence["state"]
    assert_equal "verified", DataSources::UsFinancialCurrencyEvidence.new(@report).status(:eps)[:state]
    Service.begin_refresh(stock:@stock,periods:@periods,source_enabled:true)
    assert_equal "unverified", DataSources::UsFinancialCurrencyEvidence.new(@report.reload).status(:eps)[:state]
    assert_equal 0, live(source_rows, new_report_ids: [])[:updated]
    assert_equal "reviewed", @report.reload.currency_evidence["state"]
    # The old save path only updates supplied financial fields; it never clears
    # a now-known metadata column when the feature is switched off.
    ENV.delete(Service::ENABLE_FLAG)
    Fetcher.new.send(:save_model_record, @stock, @report, CashFlow, @date, "US",
                     { operating_cash_flow: BigDecimal("221") }, period_type: "annual")
    assert_equal "USD", @cash.reload.currency
    assert_equal BigDecimal("221"), @cash.operating_cash_flow
    assert_equal "USD", @eps.reload.currency
    assert_equal "unverified", DataSources::UsFinancialCurrencyEvidence.new(@report.reload).status(:cash_flow)[:state]
    stale = ArchiveFinancialsV2Service.new(@stock,code:@stock.symbol,period:"2025-09-27",history:"3").call
    assert_nil stale[:fields][:operating_cash_flow][:currency]
    assert_equal "unverified", stale[:fields][:operating_cash_flow][:currency_state]
    assert_nil stale[:fields][:cash_flow_ratio][:value]
    StockDividend.create!(stock:@stock,ex_date:Date.new(2025,6,1),currency:"USD",cash_per_share:2,source:"yahoo",implemented:true)
    @stock.stock_monthly_bars.create!(market:"US",trade_date:Date.new(2025,12,31),close:100)
    assert_equal BigDecimal("50"),AnnualDividendMetricsService.call(@stock,years:[2025])[2025][:payout_ratio]
    Fetcher.new.send(:save_model_record,@stock,@report,FinancialIndicator,@date,"US",{basic_eps:BigDecimal("5")},period_type:"annual")
    assert_equal "USD",@eps.reload.currency
    assert_equal BigDecimal("5"),@eps.basic_eps
    payout=AnnualDividendMetricsService.call(@stock,years:[2025])[2025]
    assert_equal BigDecimal("2"),payout[:dividend_yield]
    assert_nil payout[:payout_ratio]
    assert_match "待人工复核",payout[:payout_reason]
  end

  test "精确金额、同日期同股票同报告类型及所有匹配币种都必须可靠" do
    rows = source_rows
    rows[Service::INCOME][0]["AMOUNT"] = "1000.001" # rounding would match, exact doesn't
    rows[Service::BALANCE][0]["SECUCODE"] = "OTHER.O"
    rows[Service::CASHFLOW][0]["REPORT_DATE"] = "2025-09-30" # do not allow date/month fallback
    rows[Service::INCOME].find { |r| r["ITEM_NAME"] == "基本每股收益-普通股" }["REPORT_TYPE"] = "单季报"
    report = dry(rows)[:reports].sole
    assert_equal 0, report[:changes].size
    assert_match "不精确相等", report[:table_evidence][:income][:anchors][:total_revenue][:reason]
    %i[balance cash_flow eps].each { |kind| assert_equal "blocked", report[:table_evidence][kind][:status] }
    assert_raises(ArgumentError) { Service.plan(stock: @stock, secucode: "OTHER.O", identity_rows: identity_rows, source_rows: source_rows) }
  end

  test "同一科目不同币种、未知币种、来源CURRENCY冲突和金额并列歧义均拒绝" do
    rows = source_rows
    rows[Service::INCOME] << rows[Service::INCOME].first.merge("CURRENCY_ABBR"=>"CNY")
    rows[Service::BALANCE][0]["CURRENCY_ABBR"] = ""
    rows[Service::CASHFLOW][0]["CURRENCY"] = "CNY"
    rows[Service::INCOME] << rows[Service::INCOME].find { |r| r["ITEM_NAME"] == "基本每股收益-普通股" }.merge("CURRENCY_ABBR"=>"ZZZ")
    report = dry(rows)[:reports].sole
    assert_equal 0, report[:changes].size
    assert_nil report[:verified_report_currency]
    assert_match "币种缺失或冲突", report[:table_evidence][:income][:anchors][:total_revenue][:reason]
    rows = source_rows
    rows[Service::INCOME] << rows[Service::INCOME][1].merge("AMOUNT"=>"-200")
    report = dry(rows)[:reports].sole
    assert_match "歧义", report[:table_evidence][:income][:anchors][:net_income_to_shareholders][:reason]
  end

  test "已知币种不一致不猜报告级：每表分别核验，已有冲突阻断全部元数据修改" do
    rows = source_rows
    rows[Service::INCOME].find { |r| r["ITEM_NAME"] == "基本每股收益-普通股" }["CURRENCY_ABBR"] = "CNY"
    report = dry(rows)[:reports].sole
    assert report[:mixed_report_currency]
    assert_nil report[:verified_report_currency]
    assert_equal 4, report[:changes].size
    assert_equal "CNY", report[:table_evidence][:eps][:currency]
    assert_match "派息率应留空", report[:payout_effect]
    @report.update!(currency: "USD")
    report = dry(rows)[:reports].sole
    assert_equal 0, report[:changes].size
    assert_match "报告币种", report[:review_reasons].join
    @report.update!(currency: nil)
    @eps.update!(currency: "HKD")
    report = dry(rows)[:reports].sole
    assert_equal 0, report[:changes].size
    assert_match "eps现有币种", report[:review_reasons].join
    assert_equal "HKD", @eps.reload.currency
  end

  test "BABA式外币交易和CNY财报、不同普通股与归母利润币种核验，不换汇派息率" do
    @income.update!(net_income_to_shareholders: 200)
    rows = source_rows("CNY")
    rows[Service::INCOME][1]["AMOUNT"] = "199"
    rows[Service::INCOME] << row("归属于普通股股东净利润", "200", "CNY")
    plan = dry(rows)
    report = plan[:reports].sole
    assert_equal 5, plan[:proposed_changes]
    assert_equal "CNY", report[:verified_report_currency]
    assert report[:differs_from_trade_currency]
    assert_match "匹配普通股股东利润", report[:table_evidence][:income][:anchors][:net_income_to_shareholders][:alias_note]
    StockDividend.create!(stock: @stock, ex_date: Date.new(2025,6,1), currency: "USD", cash_per_share: 2, source: "yahoo", implemented:true)
    @stock.stock_monthly_bars.create!(market:"US",trade_date:Date.new(2025,12,31),close:100)
    old = AnnualDividendMetricsService.call(@stock, years:[2025])[2025]
    assert_equal BigDecimal("2"), old[:dividend_yield]
    assert_equal BigDecimal("50"), old[:payout_ratio]
    ENV[Service::ENABLE_FLAG]="1"
    assert_equal 5, live(rows)[:updated]
    now = AnnualDividendMetricsService.call(@stock, years:[2025])[2025]
    assert_equal old[:dividend_yield], now[:dividend_yield]
    assert_nil now[:payout_ratio]
    assert_match "基本EPS币种", now[:payout_reason]
    # An explicitly EPS-specific currency must not relabel deducted profit.
    @report.reload.update!(currency: nil)
    @eps.reload.update!(deducted_net_profit: 150)
    data = ArchiveFinancialsV2Service.new(@stock,code:@stock.symbol,period:"2025-09-27",history:"3").call
    assert_equal "CNY", data[:fields][:eps_basic][:currency]
    assert_nil data[:fields][:deducted_net_profit][:currency]
    assert_nil data[:report_currency]
  end

  test "真实关联的报告及子表EPS，错期或不同EPS不能核验；CN及HK不允许planner" do
    @income.update!(basic_eps: "3.9")
    report = dry(source_rows)[:reports].sole
    assert_match "EPS不一致", report[:table_evidence][:eps][:reason]
    @cash.update!(period_type:"q1")
    report = dry(source_rows)[:reports].sole
    assert_match "同日同类型子表", report[:table_evidence][:cash_flow][:reason]
    other = Stock.create!(symbol:"SH600009",name:"非美股测试",market:"CN")
    assert_raises(ArgumentError) { Service.plan(stock:other,secucode:"SH600009.O",identity_rows:identity_rows,source_rows:source_rows) }
  end

  test "季度口径要求明确累计/报表类型，二季度单季不借用，日期不能按同月" do
    date = Date.new(2025, 3, 29)
    quarterly, = create_report(@stock, date,period:"h1")
    rows = source_rows
    rows.each_value do |value|
      value.each { |r| r["REPORT_DATE"] = date.iso8601; r["REPORT"] = "2025/Q2"; r["REPORT_TYPE"] = "单季报" }
    end
    plan = Service.plan(stock:@stock,secucode:@secucode,identity_rows:identity_rows,source_rows:rows,periods:[{report_date:date,period_type:"h1"}])
    assert_equal 0, plan[:proposed_changes]
    rows.each_value do |value|
      value.each { |r| r["REPORT"] = "2025/Q6"; r["REPORT_TYPE"] = "累计季报" }
    end
    plan = Service.plan(stock:@stock,secucode:@secucode,identity_rows:identity_rows,source_rows:rows,periods:[{report_date:date,period_type:"h1"}])
    assert_equal 5, plan[:proposed_changes]
    assert_equal quarterly.id, plan[:reports].sole[:report_id]
    assert_equal "h1", plan[:reports].sole[:period_type]
  end

  test "真实唯一身份证明约束suffix、多结果、非本ticker与精度" do
    assert_raises(ArgumentError) { Service.plan(stock:@stock,secucode:"CURRENCY_TEST.BAD",identity_rows:identity_rows,source_rows:source_rows) }
    ambiguous = identity_rows + identity_rows.map { |r| r.merge("SECUCODE"=>"CURRENCY_TEST.BAD") }
    assert_raises(ArgumentError) { Service.plan(stock:@stock,secucode:@secucode,identity_rows:ambiguous,source_rows:source_rows) }
    assert_raises(ArgumentError) { Service.plan(stock:@stock,secucode:@secucode,identity_rows:[{"SECURITY_CODE"=>"OTHER","SECUCODE"=>@secucode}],source_rows:source_rows) }
    rows = source_rows
    rows[Service::INCOME][0]["AMOUNT"] = 1000.0
    assert_match "未提供", dry(rows)[:reports].sole[:table_evidence][:income][:anchors][:total_revenue][:reason]
    fetcher=Fetcher.new
    fetcher.instance_variable_set(:@currency_metadata_rows,{})
    parsed=fetcher.send(:parse_http_response,'{"result":{"data":[{"AMOUNT":1000.00000000000001}]}}',{reportName:Service::INCOME,pageNumber:1})
    assert_kind_of Float, parsed["result"]["data"].sole["AMOUNT"]
    exact=fetcher.instance_variable_get(:@currency_exact_page)[:response]["result"]["data"].sole["AMOUNT"]
    assert_equal BigDecimal("1000.00000000000001"), exact
  end

  test "没有核验凭据的已有美股currency不能被原始V2或派息率视作可信" do
    @report.update!(currency:"USD")
    @eps.update!(currency:"USD")
    StockDividend.create!(stock:@stock,ex_date:Date.new(2025,6,1),currency:"USD",cash_per_share:2,source:"yahoo",implemented:true)
    @stock.stock_monthly_bars.create!(market:"US",trade_date:Date.new(2025,12,31),close:100)
    data=ArchiveFinancialsV2Service.new(@stock,code:@stock.symbol,period:"2025-09-27",history:"3").call
    assert_nil data[:report_currency]
    assert_equal "unverified",data[:report_currency_state]
    assert_nil data[:fields][:eps_basic][:currency]
    assert_equal "unverified",data[:fields][:eps_basic][:currency_state]
    metrics=AnnualDividendMetricsService.call(@stock,years:[2025])[2025]
    assert_equal BigDecimal("2"),metrics[:dividend_yield]
    assert_nil metrics[:payout_ratio]
    assert_match "待人工复核",metrics[:payout_reason]
    assert_equal "USD",@report.reload.currency
    assert_nil @report.currency_evidence
  end

  test "刷新开始即隔离旧证明；源币种变更但金额未变化也不继续信任且不改现存值" do
    StockDividend.create!(stock:@stock,ex_date:Date.new(2025,6,1),currency:"USD",cash_per_share:2,source:"yahoo",implemented:true)
    @stock.stock_monthly_bars.create!(market:"US",trade_date:Date.new(2025,12,31),close:100)
    original = AnnualDividendMetricsService.call(@stock,years:[2025])[2025]
    assert_equal BigDecimal("50"),original[:payout_ratio]
    ENV[Service::ENABLE_FLAG]="1"
    assert_equal 5,live(source_rows)[:updated]
    assert_equal BigDecimal("50"),AnnualDividendMetricsService.call(@stock,years:[2025])[2025][:payout_ratio]
    Service.begin_refresh(stock:@stock,periods:@periods,source_enabled:true)
    temporarily=AnnualDividendMetricsService.call(@stock,years:[2025])[2025]
    assert_nil temporarily[:payout_ratio]
    assert_equal original[:dividend_yield],temporarily[:dividend_yield]
    assert_match "待人工复核",temporarily[:payout_reason]
    outcome=live(source_rows("CNY"),new_report_ids:[])
    assert_equal 0,outcome[:updated]
    assert_equal 1,outcome[:quarantined]
    assert_equal "USD",@eps.reload.currency
    assert_equal BigDecimal("4"),@eps.basic_eps
    assert_equal "quarantined",@report.reload.currency_evidence["state"]
    assert_nil AnnualDividendMetricsService.call(@stock,years:[2025])[2025][:payout_ratio]
    data=ArchiveFinancialsV2Service.new(@stock,code:@stock.symbol,period:"2025-09-27",history:"3").call
    assert_equal "unverified",data[:report_currency_state]
    assert_nil data[:report_currency]
    assert_nil data[:fields][:eps_basic][:currency]
    assert_nil data[:fields][:cash_flow_ratio][:value]
    # Later normal matching evidence never automatically lifts manual quarantine.
    Service.begin_refresh(stock:@stock,periods:@periods,source_enabled:true)
    live(source_rows,new_report_ids:[])
    assert_equal "quarantined",@report.reload.currency_evidence["state"]
  end

  test "正常US fetcher默认关闭，不给旧期填币种；启用仅完整本轮新建期；关flag刷新隔离旧证明" do
    requests = exercise_actual_fetcher(complete:true)
    refute requests.any? { |q| q[:columns].include?("CURRENCY_ABBR") }
    assert metadata_records.all? { |r| r.reload.currency.nil? }
    ENV[Service::ENABLE_FLAG]="1"
    requests = exercise_actual_fetcher(complete:true)
    assert_equal 3, requests.count { |q| Service::TABLES.include?(q[:reportName]) && q[:columns].include?("CURRENCY_ABBR") }
    assert metadata_records.all? { |r| r.reload.currency.nil? }, "历史旧期不得自动填"
    @date=Date.new(2026,9,26)
    @periods=@periods+[{report_date:@date,period_type:"annual"}]
    requests = exercise_actual_fetcher(complete:false)
    incomplete=@stock.financial_reports.find_by!(report_date:@date)
    assert_nil incomplete.currency
    assert_nil incomplete.currency_evidence
    # This report now exists: even a later complete fetch must not backfill it.
    exercise_actual_fetcher(complete:true)
    assert_nil incomplete.reload.currency
    assert_nil incomplete.currency_evidence
    @date=Date.new(2026,12,31)
    @periods=@periods+[{report_date:@date,period_type:"annual"}]
    exercise_actual_fetcher(complete:true)
    newest=@stock.financial_reports.find_by!(report_date:@date)
    assert_equal "USD",newest.currency
    assert_equal "reviewed",newest.currency_evidence["state"]
    assert_equal "USD",newest.cash_flows.sole.currency
    assert_equal "USD",newest.financial_indicators.sole.currency
    assert_nil @report.reload.currency
    assert_equal 789,@stock.reload.pyramid_total_score
    # Same source refresh with feature enabled can retain unchanged verified evidence,
    # but must not fill any existing period that has no evidence.
    exercise_actual_fetcher(complete:true)
    assert_equal "reviewed",newest.reload.currency_evidence["state"]
    ENV.delete(Service::ENABLE_FLAG)
    requests=exercise_actual_fetcher(complete:true)
    refute requests.any? { |q| q[:columns].include?("CURRENCY_ABBR") }
    assert_equal "quarantined",newest.reload.currency_evidence["state"]
    assert_equal "USD",newest.currency
    assert_nil DataSources::UsFinancialCurrencyEvidence.new(newest).status(:eps)[:currency]
    ENV[Service::ENABLE_FLAG]="1"
    fetcher=Fetcher.new
    seen=[]
    attach_source_stubs(fetcher,seen,true)
    DataSources::UnleveredRoeService.stub(:call,{updated:0}) { fetcher.backfill_unlevered_roe(@stock) }
    refute seen.any? { |q| q[:columns].include?("CURRENCY_ABBR") }
  end

  private

  def metadata_records
    [@report,@income,@balance,@cash,@eps]
  end

  def dry(rows)
    Service.plan(stock:@stock, secucode:@secucode, identity_rows:identity_rows, source_rows:rows, periods:@periods)
  end

  def identity_rows
    [{"SECURITY_CODE"=>@stock.symbol,"SECUCODE"=>@secucode,"SECURITY_NAME_ABBR"=>"Synthetic"}]
  end

  def live(rows, new_report_ids: [@report.id])
    Service.apply_after_live_fetch(stock:@stock, secucode:@secucode, identity_rows:identity_rows,
                                  source_rows:rows, periods:@periods,new_report_ids:new_report_ids)
  end

  def create_report(stock,date,period:"annual")
    report=FinancialReport.create!(stock:stock,market:"US",report_date:date,report_type:"US_ANNUAL",period_type:period)
    meta={stock:stock,financial_report:report,market:"US",report_date:date,report_type:"US_ANNUAL",period_type:period}
    income=IncomeStatement.create!(**meta,total_revenue:1000,net_income_to_shareholders:200,basic_eps:4)
    balance=BalanceSheet.create!(**meta,total_assets:500)
    cash=CashFlow.create!(**meta,operating_cash_flow:220)
    eps=FinancialIndicator.create!(**meta,basic_eps:4)
    [report,income,balance,cash,eps]
  end

  def row(item,amount,currency="USD")
    { "SECUCODE"=>@secucode, "REPORT_DATE"=>@date.iso8601+" 00:00:00", "REPORT"=>"#{@date.year}/FY",
      "REPORT_TYPE"=>"年报","ITEM_NAME"=>item,"AMOUNT"=>amount,"CURRENCY_ABBR"=>currency }
  end

  def source_rows(currency="USD")
    {Service::INCOME=>[row("营业收入","1000",currency),row("归属于母公司股东净利润","200",currency),row("基本每股收益-普通股","4",currency)],
     Service::BALANCE=>[row("总资产","500",currency)],
     Service::CASHFLOW=>[row("经营活动产生的现金流量净额","220",currency)]}
  end

  def attach_source_stubs(fetcher, seen, complete)
    secucode=@secucode
    periods=@periods
    rows=source_rows.transform_values do |batch|
      periods.flat_map do |period|
        date=period[:report_date]
        batch.map { |row| row.merge("REPORT_DATE"=>date.iso8601+" 00:00:00","REPORT"=>"#{date.year}/FY") }
      end
    end
    identities=identity_rows
    fetcher.define_singleton_method(:fetch_report_periods) { |_symbol| periods }
    fetcher.define_singleton_method(:http_get) do |_url, params:|
      seen << params.dup
      table=params[:reportName]
      payload=if table=="RPT_USF10_INFO_ORGPROFILE"
        {"result"=>{"data"=>identities,"pages"=>1,"count"=>identities.length}}
      elsif rows.key?(table)
        batch=rows[table]
        if !complete && table==Service::CASHFLOW && params[:pageNumber]==2
          {"result"=>{"data"=>[], "pages"=>2, "count"=>batch.length+1}}
        else
          {"result"=>{"data"=>batch, "pages"=>(!complete && table==Service::CASHFLOW ? 2 : 1),
                         "count"=>(!complete && table==Service::CASHFLOW ? batch.length+1 : batch.length)}}
        end
      else
        indicator_rows=periods.map { |period| date=period[:report_date]; {"SECUCODE"=>secucode,"REPORT_DATE"=>date.iso8601,"DATE_TYPE"=>"年报","REPORT_TYPE"=>"#{date.year}/FY","BASIC_EPS"=>4} }
        {"result"=>{"data"=>indicator_rows,"pages"=>1,"count"=>indicator_rows.length}}
      end
      parse_http_response(JSON.generate(payload),params)
    end
  end

  def exercise_actual_fetcher(complete:)
    seen=[]
    fetcher=Fetcher.new
    attach_source_stubs(fetcher,seen,complete)
    DataSources::UnleveredRoeService.stub(:call, {updated:0}) { fetcher.fetch_all(@stock) }
    seen
  end
end
