require "test_helper"
require "minitest/mock"

class IngestionP0GuardTest < ActiveSupport::TestCase
  A = DataSources::AStockListService
  HK = DataSources::HkStockListService
  US = DataSources::Fetchers::UsFetcher
  H = DataSources::Fetchers::HkFetcher
  CN = DataSources::Fetchers::CnFetcher
  Error = DataSources::StockListIntegrity::IncompleteList
  PERIOD = [{ report_date: Date.new(2025, 12, 31), period_type: "annual" }].freeze

  def response(rows, pages: 1, count: rows.size)
    { "result" => { "data" => rows, "pages" => pages, "count" => count } }
  end

  def a_row(n)
    { "SECUCODE" => "#{600000+n}.SH", "SECURITY_NAME_ABBR" => "样本#{n}",
      "TRADE_MARKET" => "上交所主板", "PUBLISHNAME" => "银行" }
  end

  def us_row(name, amount)
    { "REPORT_DATE"=>"2025-12-31", "REPORT"=>"2025/FY","REPORT_TYPE"=>"年报","ITEM_NAME"=>name,"AMOUNT"=>amount }
  end

  def hk_row(name, amount)
    { "REPORT_DATE"=>"2025-12-31","STD_ITEM_NAME"=>name,"AMOUNT"=>amount }
  end

  def with_pages(fetcher, responses)
    calls=[]
    fetcher.stub(:http_get, ->(_url, params:) { calls << params.dup; responses.shift }) { yield calls }
  end

  test "A full source empty cannot overwrite existing share or mark profile success" do
    stock=Stock.create!(symbol:"SH600519",name:"原资料",market:"CN",exchange:"沪市",sector:"消费",industry:"其他")
    before=stock.attributes
    A.stub(:fetch_stock_list, []) do
      assert_raises(Error) { A.call }
    end
    assert_equal before,stock.reload.attributes
    assert_nil StockDataSyncState.find_by(stock:stock,data_type:"profile")
  end

  test "A source count is required and each expected page must be complete" do
    A.stub(:get_total_count, 0) { assert_raises(Error) { A.send(:fetch_stock_list,1,100) } }
    A.stub(:get_total_count, A::PAGE_SIZE * (A::MAX_LIST_PAGES+1)) do
      assert_raises(Error) { A.send(:fetch_stock_list,1,100) }
    end
    A.stub(:get_total_count, 501) do
      A.stub(:fetch_page, ->(page) { page == 1 ? (1..500).map { |n| a_row(n) } : [] }) do
        assert_raises(Error) { A.send(:fetch_stock_list,1,100) }
      end
    end
  end

  test "A complete list normal path still accepts complete short final page" do
    A.stub(:get_total_count, 501) do
      A.stub(:sleep, nil) do
        A.stub(:fetch_page, ->(page) { page == 1 ? (1..500).map { |n| a_row(n) } : [a_row(501)] }) do
          result=A.send(:fetch_stock_list,1,100)
          assert_equal 501,result.size
          assert_equal "SH600501",result.last["symbol"]
        end
      end
    end
  end

  test "duplicate or tiny full market list rejected before stock processing, not a targeted finance task" do
    row={"symbol"=>"SH600519","name"=>"有效公司","exchange"=>"沪市"}
    assert_raises(Error) { A.stub(:fetch_stock_list,[row,row]) { A.call } }
    assert_raises(Error) do
      scope=Struct.new(:count).new(5593)
      Stock.stub(:where, scope) { DataSources::StockListIntegrity.validate!([row],market:"CN",symbol_key:"symbol",name_key:"name") }
    end
    # A genuinely small initial test/installation is not forced to have thousands of stocks.
    scope=Struct.new(:count).new(2)
    Stock.stub(:where, scope) do
      assert_equal [row],DataSources::StockListIntegrity.validate!([row],market:"CN",symbol_key:"symbol",name_key:"name")
    end
  end

  test "HK source empty cannot modify an existing stock or mark sync success" do
    stock=Stock.create!(symbol:"00001.HK",name:"原资料",market:"HK",exchange:"HK",sector:"原行业",industry:"原行业")
    before=stock.attributes
    HK.stub(:fetch_hk_list_from_mairui,[]) do
      assert_raises(Error) { HK.call }
    end
    assert_equal before,stock.reload.attributes
    assert_nil StockDataSyncState.find_by(stock:stock,data_type:"profile")
  end

  test "HK duplicate full list rejected and over-small existing market rejected" do
    row={symbol:"00001.HK",name:"有效公司",exchange:"HK"}
    HK.stub(:fetch_hk_list_from_mairui,[row,row]) do
      assert_raises(Error) { HK.call }
    end
    Stock.stub(:where,Struct.new(:count).new(3098)) do
      assert_raises(Error) { DataSources::StockListIntegrity.validate!([row],market:"HK",symbol_key: :symbol,name_key: :name) }
    end
  end

  test "both source failures propagate genuine CrawlerJob failure, no success items" do
    [[A,:fetch_stock_list,"a_stock_list","CN"],[HK,:fetch_hk_list_from_mairui,"hk_stock_list","HK"]].each do |service,method,key,market|
      execution=CrawlerExecution.create!(task_name:key,task_key:key,market:market,status:"running",executed_at:Time.current)
      service.stub(method,[]) do
        CrawlerJob.perform_now(task_key:key,execution_id:execution.id,params:{})
      end
      assert_equal "failed",execution.reload.status
      assert_equal 0,execution.success_count
      assert_equal 0,execution.processed_count
    end
  end

  test "strict page chain success, missing count, too-short last page, duplicate and explicit empty" do
    f=US.new
    params={reportName:"synthetic",pageSize:2}
    with_pages(f,[response([1,2],pages:2,count:3),response([3],pages:2,count:3)]) do |calls|
      assert_equal [1,2,3],f.send(:complete_result_pages,"synthetic",params)
      assert_equal [1,2],calls.map { |c| c[:pageNumber] }
    end
    with_pages(f,[response([1,2],pages:2,count:4),response([3],pages:2,count:4)]) do
      assert_nil f.send(:complete_result_pages,"synthetic",params)
    end
    with_pages(f,[response([1,2],pages:2,count:4),response([1,2],pages:2,count:4)]) do
      assert_nil f.send(:complete_result_pages,"synthetic",params)
    end
    with_pages(f,[response([1,2],pages:2,count:4),response([2,1],pages:2,count:4)]) do
      assert_nil f.send(:complete_result_pages,"synthetic",params)
    end
    with_pages(f,[{"result"=>{"data"=>[1],"pages"=>1}}]) { assert_nil f.send(:complete_result_pages,"synthetic",params) }
    with_pages(f,[nil]) { assert_nil f.send(:complete_result_pages,"synthetic",params) }
    with_pages(f,[response([],pages:1,count:0)]) { assert_equal [],f.send(:complete_result_pages,"synthetic",params) }
    with_pages(f,[{"success"=>true,"code"=>0,"result"=>nil}]) { assert_equal [],f.send(:complete_result_pages,"synthetic",params) }
  end

  test "failed US finance page does not save existing row or create a new report" do
    stock=Stock.create!(symbol:"P0US",name:"Synthetic",market:"US")
    report=FinancialReport.create!(stock:stock,market:"US",report_type:"US_ANNUAL",period_type:"annual",report_date:PERIOD.first[:report_date])
    income=IncomeStatement.create!(stock:stock,financial_report:report,market:"US",period_type:"annual",report_date:report.report_date,total_revenue:100)
    before=income.attributes
    fetcher=US.new
    with_pages(fetcher,[response([us_row("营业收入","999")],pages:2,count:2),nil]) do
      result=fetcher.send(:fetch_and_save_report,stock,"P0US.O","US","report",IncomeStatement,US::INCOME_MAPPING,PERIOD,"利润表")
      assert_equal :failed,result[:status]
    end
    assert_equal before,income.reload.attributes
    assert_equal 1,stock.financial_reports.count
    with_pages(fetcher,[response([us_row("营业收入","120")],pages:2,count:2),response([us_row("归属于母公司股东净利润","10")],pages:2,count:2)]) do
      result=fetcher.send(:fetch_and_save_report,stock,"P0US.O","US","report",IncomeStatement,US::INCOME_MAPPING,PERIOD,"利润表")
      assert_equal :success,result[:status]
    end
    assert_equal BigDecimal("120"),income.reload.total_revenue
  end

  test "US primary or secondary indicator incomplete cannot trigger other provider fallback" do
    stock=Stock.create!(symbol:"P0I",name:"Synthetic",market:"US")
    fetcher=US.new
    recorder=->(*) { flunk "Yahoo must not run on partial response" }
    DataSources::YahooIndicatorService.stub(:fetch_annual,recorder) do
      [[response([{"REPORT_DATE"=>"2025-12-31"}],pages:2,count:2),nil],
       [response([],pages:1,count:0),response([{"REPORT_DATE"=>"2025-12-31"}],pages:2,count:2),nil]].each do |responses|
        with_pages(fetcher,responses) do |calls|
          result=fetcher.send(:fetch_and_save_indicator,stock,"P0I.O","US",PERIOD)
          assert_equal :failed,result[:status]
        end
        assert_equal 0,stock.financial_reports.count
      end
    end
  end

  test "US period partial fails without Yahoo fallback or cleanup" do
    stock=Stock.create!(symbol:"P0P",name:"Synthetic",market:"US")
    f=US.new
    f.stub(:resolve_secucode,"P0P.O") do
      f.stub(:fallback_indicator_with_db_periods,->(*) { flunk "must not fall back on failed pagination" }) do
        with_pages(f,[response([us_row("营业收入","100")],pages:2,count:2),nil]) do
          assert_equal({success:false,changed:false},f.fetch_all(stock))
        end
      end
    end
    assert_equal 0,stock.financial_reports.count
  end

  test "HK finance partial page no save, complete chain still writes" do
    stock=Stock.create!(symbol:"P0HK",name:"Synthetic",market:"HK")
    report=FinancialReport.create!(stock:stock,market:"HK",report_type:"HK_ANNUAL",period_type:"annual",report_date:PERIOD.first[:report_date])
    income=IncomeStatement.create!(stock:stock,financial_report:report,market:"HK",period_type:"annual",report_date:report.report_date,total_revenue:100)
    before=income.attributes
    fetcher=H.new
    with_pages(fetcher,[response([hk_row("营业额","999")],pages:2,count:2),response([],pages:2,count:2)]) do
      assert_equal :failed,fetcher.send(:fetch_and_save_income,stock,"P0HK","HK",PERIOD)[:status]
    end
    assert_equal before,income.reload.attributes
    with_pages(fetcher,[response([hk_row("营业额","120")],pages:2,count:2),response([hk_row("股东应占溢利","10")],pages:2,count:2)]) do
      assert_equal :success,fetcher.send(:fetch_and_save_income,stock,"P0HK","HK",PERIOD)[:status]
    end
    assert_equal BigDecimal("120"),income.reload.total_revenue
  end

  test "HK explicit empty or unsupported indicator can use legitimate alternate, partial cannot" do
    stock=Stock.create!(symbol:"P0HI",name:"Synthetic",market:"HK")
    f=H.new
    record={"REPORT_DATE"=>"2025-12-31","BASIC_EPS"=>"2"}
    with_pages(f,[response([record],pages:2,count:2),nil]) do |calls|
      assert_equal :failed,f.send(:fetch_and_save_indicator,stock,"P0HI","HK",PERIOD)[:status]
      assert_equal 2,calls.size
    end
    assert_equal 0,stock.financial_reports.count
    with_pages(f,[response([],pages:1,count:0),{"success"=>false,"code"=>9501},response([record])]) do |calls|
      assert_equal :success,f.send(:fetch_and_save_indicator,stock,"P0HI","HK",PERIOD)[:status]
      assert_equal 3,calls.size
    end
    assert_equal BigDecimal("2"),stock.financial_indicators.first.basic_eps
  end

  test "HK partial fiscal-period fallback rejects entire list" do
    f=H.new
    row={"REPORT_DATE"=>"2025-12-31","DATE_TYPE_CODE"=>"001"}
    with_pages(f,[response([],pages:1,count:0),response([row],pages:2,count:2),nil]) do
      assert_nil f.send(:fetch_report_periods,"PROBE")
    end
  end

  test "failed sheet prevents historical cleanup for US and HK full refresh" do
    stock=Stock.create!(symbol:"P0FUS",name:"Synthetic",market:"US")
    f=US.new
    f.define_singleton_method(:resolve_secucode) { |_| "P0FUS.O" }
    f.define_singleton_method(:fetch_report_periods) { |_| PERIOD }
    f.define_singleton_method(:fetch_and_save_report) { |*args,**| {status:args[3].include?("CASHFLOW") ? :failed : :success} }
    f.define_singleton_method(:fetch_and_save_indicator) { |*| {status: :success} }
    f.stub(:cleanup_stale_records,->(*) { flunk "cleanup on failed US sheet" }) do
      DataSources::UnleveredRoeService.stub(:call,->(**) { flunk "recompute on failed US sheet" }) do
        assert_equal false,f.fetch_all(stock)[:success]
      end
    end
    stock=Stock.create!(symbol:"P0FHK",name:"Synthetic",market:"HK")
    h=H.new
    h.define_singleton_method(:fetch_report_periods) { |_| PERIOD }
    h.define_singleton_method(:fetch_and_save_income) { |*| {status: :success} }
    h.define_singleton_method(:fetch_and_save_balance) { |*| {status: :failed} }
    h.define_singleton_method(:fetch_and_save_cashflow) { |*| {status: :success} }
    h.define_singleton_method(:fetch_and_save_indicator) { |*| {status: :success} }
    h.stub(:cleanup_stale_records,->(*) { flunk "cleanup on failed HK sheet" }) do
      assert_equal false,h.fetch_all(stock)[:success]
    end
  end

  test "CN disclosure chronology rejects sentinel, pre-report, same-day and future while retaining valid prelisting evidence" do
    f=CN.new;stock=Struct.new(:listing_date).new(Date.new(2009,11,17));report=Date.new(2004,12,31)
    assert_not f.send(:disclosed_at_valid?,Date.new(1900,1,1),report,stock)
    assert_not f.send(:disclosed_at_valid?,Date.new(2004,12,30),report,stock)
    assert_not f.send(:disclosed_at_valid?,report,report,stock)
    assert_not f.send(:disclosed_at_valid?,Date.current+1,report,stock)
    assert f.send(:disclosed_at_valid?,Date.new(2005,3,15),report,stock)
    recent=Struct.new(:listing_date).new(Date.new(2026,3,4))
    # A report disclosed after IPO but within the valid annual window still passes.
    assert f.send(:disclosed_at_valid?,Date.new(2026,4,15),Date.new(2025,12,31),recent)
    assert_not f.send(:disclosed_at_valid?,Date.new(2026,9,30),Date.new(2025,12,31),recent)
  end
end
