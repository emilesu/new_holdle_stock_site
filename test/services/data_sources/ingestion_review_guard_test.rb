require "test_helper"
require "minitest/mock"

class IngestionReviewGuardTest < ActiveSupport::TestCase
  US = DataSources::Fetchers::UsFetcher
  HK = DataSources::Fetchers::HkFetcher

  def response(data)
    { "result" => { "data" => data, "pages" => 1, "count" => data.length } }
  end

  def seed_annual(market, date)
    stock = Stock.create!(symbol: "REVIEW#{market}", name: "Synthetic", market: market)
    report = FinancialReport.create!(stock: stock, market: market, report_type: "#{market}_ANNUAL", period_type: "annual", report_date: date)
    income = IncomeStatement.create!(stock: stock, financial_report: report, market: market, period_type: "annual", report_date: date, total_revenue: 100)
    [stock, report, income]
  end

  test "US latest good but older annual missing from whitelist leaves report and row unchanged" do
    stock, report, income = seed_annual("US", Date.new(2020, 12, 31))
    before = income.attributes
    f = US.new
    f.define_singleton_method(:resolve_secucode) { |_| "REVIEWUS.O" }
    f.define_singleton_method(:fetch_and_save_report) { |*args, **kw| {status: :success} }
    f.define_singleton_method(:fetch_and_save_indicator) { |*args| {status: :success} }
    rows = [
      {"REPORT_DATE"=>"2025-12-31", "REPORT"=>"2025/FY", "REPORT_TYPE"=>"年报"},
      {"REPORT_DATE"=>"invalid", "REPORT"=>"2020/FY", "REPORT_TYPE"=>"年报"}
    ]
    [rows, rows.first(1), [rows.first,rows.last.merge("REPORT_DATE"=>nil)]].each do |records|
      f.stub(:http_get, response(records)) do
        DataSources::UnleveredRoeService.stub(:call, {updated: 0}) do
          result = f.fetch_all(stock)
          assert_equal({success: false, changed: false}, result)
        end
      end
    end
    assert_equal before, income.reload.attributes
    assert_equal report.id, income.financial_report_id
  end

  test "HK latest good but prior annual missing from the cashflow summary preserves history" do
    stock, report, income = seed_annual("HK", Date.new(2020, 12, 31))
    before = income.attributes
    f = HK.new
    %i[fetch_and_save_income fetch_and_save_balance fetch_and_save_cashflow fetch_and_save_indicator].each do |method|
      f.define_singleton_method(method) { |*args| {status: :success} }
    end
    rows = [{"REPORT_LIST"=>[
      {"REPORT_DATE"=>"2025-12-31","REPORT_TYPE"=>"年报"},
      {"REPORT_DATE"=>"invalid","REPORT_TYPE"=>"年报"}
    ]}]
    list=rows.first["REPORT_LIST"]
    [list,list.first(1),[list.first,list.last.merge("REPORT_DATE"=>nil)]].each do |records|
      f.stub(:http_get,response([{"REPORT_LIST"=>records}])) do
        result=f.fetch_all(stock)
        assert_not(result == true || (result.is_a?(Hash) && result[:success]))
      end
    end
    assert_equal before, income.reload.attributes
    assert_equal report.id, income.financial_report_id
  end

  test "annual baseline checks report-only history and accepts explicit same-date different retained period" do
    stock = Stock.create!(symbol: "BASEUS",name: "Synthetic",market: "US")
    date = Date.new(2020,6,30)
    FinancialReport.create!(stock: stock, market:"US",report_type:"US_ANNUAL",period_type:"annual",report_date:date)
    f=US.new
    assert_not f.send(:annual_period_baseline_complete?, stock, "US", [{period_type:"annual",report_date:Date.new(2025,12,31)}])
    assert f.send(:annual_period_baseline_complete?, stock, "US", [{period_type:"h1",report_date:date}])
    assert_not f.send(:annual_period_baseline_complete?, stock, "US", [{period_type:"h1",report_date:date}], inferred_nonannual_dates:Set[date])
  end

  test "HK missing REPORT_LIST is malformed while explicit empty can use alternate" do
    f = HK.new
    f.stub(:http_get,response([{"SECUCODE"=>"00700.HK"}])) do
      assert_nil f.send(:fetch_periods_from_cashflow_summary,"00700")
    end
    f.stub(:http_get,response([{"REPORT_LIST"=>[]}])) do
      assert_equal [], f.send(:fetch_periods_from_cashflow_summary,"00700")
    end
  end

  test "US transport or malformed identity cannot trigger Yahoo or recalculate even with existing report" do
    stock, _, _ = seed_annual("US", Date.new(2020,12,31))
    [nil, {"success"=>false,"code"=>500}, {"result"=>{"data"=>[{}]}}, {"result"=>{"data"=>[],"count"=>1}}].each do |reply|
      f=US.new
      f.stub(:http_get, reply) do
        f.stub(:fallback_indicator_with_db_periods, ->(*) { flunk "Yahoo fallback on identity failure" }) do
          assert_equal({success:false,changed:false},f.fetch_all(stock))
        end
        f.stub(:recompute_unlevered, ->(*) { flunk "recompute on identity failure" }) do
          assert_equal :failed,f.backfill_unlevered_roe(stock)[:status]
        end
      end
    end
    f=US.new
    [response([]),{"success"=>true,"code"=>0,"result"=>nil},{"success"=>false,"code"=>9501}].each do |reply|
      f.stub(:http_get,reply) do
        assert_nil f.send(:resolve_secucode,stock.symbol)
      end
    end
  end

  test "US dot symbol may retry explicitly empty response but retry transport failure fails closed" do
    f=US.new
    replies=[response([]),nil]
    f.stub(:http_get,->(*args,**kw){ replies.shift }) do
      assert_equal false, f.send(:resolve_secucode,"BF.B")
      assert_empty replies
    end
  end

  test "financial task all failures marked failed, mixed and zero scope remain success" do
    task_key="us_finance"
    [[0,2,"failed"],[1,1,"success"],[0,0,"success"]].each do |success,failed,status|
      execution=CrawlerExecution.create!(task_key:task_key,task_name:"Synthetic",status:"pending",executed_at:Time.current,duration:0)
      result = ->(**args) {
        success.times { DataSources::CrawlContext.current.tick(ok:true) }
        failed.times { DataSources::CrawlContext.current.tick(ok:false) }
        {success:success,failed:failed}
      }
      DataSources::EastMoneyFinanceService.stub(:call,result) do
        CrawlerJob.perform_now(task_key:task_key,execution_id:execution.id,params:{})
      end
      assert_equal status,execution.reload.status
      assert_equal success,execution.success_count
      assert_equal failed,execution.failed_count
    end
  end
end
