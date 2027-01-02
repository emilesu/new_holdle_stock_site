require "test_helper"
require "minitest/mock"
require "digest"

class UsAnnualIncomeAnchorTest < ActiveSupport::TestCase
  F = DataSources::Fetchers::UsFetcher
  FIX = Pathname.new(File.expand_path("../../fixtures/files/us_income_anchor", __dir__))
  EXPECT = {
    "AAPL" => [478834000000,132175000000,132175000000],
    "AM" => [1188426000,413163000,413163000],
    "AMPY" => [263361000,43968000,43968000],
    "BABA" => [1023670000000,103592000000,102127000000],
    "KO" => [47941000000,13107000000,13137000000]
  }.freeze

  def data(symbol)
    bytes=File.binread(FIX.join("#{symbol}.raw.json"))
    manifest=JSON.parse(File.read(FIX.join("source_manifest.json")))
    sample=manifest["responses"].find { |r| r["symbol"]==symbol }
    assert_equal sample["raw_sha256"],Digest::SHA256.hexdigest(bytes)
    parsed=JSON.parse(bytes)
    assert_equal parsed["result"]["count"],parsed["result"]["data"].size
    [sample,parsed["result"]["data"]]
  end

  def response(rows)
    {"result"=>{"data"=>rows,"count"=>rows.size,"pages"=>1}}
  end

  def perform(stock,code,periods,rows)
    fetcher=F.new
    fetcher.stub(:http_get,response(rows)) do
      fetcher.send(:fetch_and_save_report,stock,code,"US","RPT_USF10_FN_INCOME",
                   IncomeStatement,F::INCOME_MAPPING,periods,"利润表")
    end
  end

  def account(symbol)
    sample,rows=data(symbol)
    d=Date.iso8601(sample["date_requested"]); code=sample["secucode_requested"]
    stock=Stock.create!(symbol:"ANCHOR#{symbol}",name:"Fixture",market:"US")
    [stock,code,[{period_type:"annual",report_date:d}],rows]
  end

  test "five exact raw current provider fixtures select true total and parent values, reverse row order unchanged" do
    EXPECT.each do |symbol,expected|
      stock,code,periods,rows=account(symbol)
      assert_equal :success,perform(stock,code,periods,rows)[:status]
      income=stock.income_statements.sole
      assert_equal expected, [income.total_revenue.to_i,income.net_income_to_shareholders.to_i,income.net_income.to_i],symbol
      before=income.attributes
      assert_equal :skipped,perform(stock,code,periods,rows.reverse)[:status]
      assert_equal before,income.reload.attributes
      assert_equal 1,stock.financial_reports.count
    end
  end

  test "duplicate annual standard code same exact amount harmless; competing amount and mixed currency fail before write" do
    stock,code,periods,rows=account("AM")
    anchor=rows.find { |r| r["STD_ITEM_CODE"]=="004001999" && r["REPORT_TYPE"]=="年报" }
    assert_equal :success,perform(stock,code,periods,rows+[anchor.dup])[:status]
    income=stock.income_statements.sole; report=stock.financial_reports.sole
    before=income.attributes; old_report=report.attributes
    [anchor.merge("AMOUNT"=>1188426001),anchor.merge("CURRENCY_ABBR"=>"HKD"),
     anchor.merge("ITEM_NAME"=>"主营收入"),anchor.merge("SECUCODE"=>"OTHER.O"),
     anchor.merge("REPORT_TYPE"=>"单季报"),anchor.merge("REPORT"=>"2025/Q4"),
     anchor.merge("AMOUNT"=>nil),anchor.merge("AMOUNT"=>"NaN")].each do |bad|
      assert_equal :failed,perform(stock,code,periods,rows+[bad])[:status],bad.inspect
      assert_equal before,income.reload.attributes
      assert_equal old_report,report.reload.attributes
    end
  end

  test "ambiguous annual date in source rejects entire income statement including another valid annual period" do
    stock,code,periods,rows=account("AMPY")
    anchor=rows.find { |r| r["STD_ITEM_CODE"]=="004015999" && r["REPORT_TYPE"]=="年报" }
    bad=anchor.merge("REPORT_DATE"=>"not-a-date")
    assert_equal :failed,perform(stock,code,periods,rows+[bad])[:status]
    assert_empty stock.income_statements
    assert_empty stock.financial_reports
  end

  test "missing canonical code unequal aliases reject but equal aliases keep legacy path unverified" do
    stock,code,periods,rows=account("AM")
    no_code=rows.map { |r| r["STD_ITEM_CODE"]=="004001999" ? r.except("STD_ITEM_CODE") : r }
    assert_equal :failed,perform(stock,code,periods,no_code)[:status]
    assert_empty stock.financial_reports
    apple,apple_code,apple_periods,apple_rows=account("AAPL")
    missing=apple_rows.map { |r| r.except("STD_ITEM_CODE") }
    assert_equal :success,perform(apple,apple_code,apple_periods,missing)[:status]
    assert_equal 478834000000,apple.income_statements.sole.total_revenue.to_i
  end

  test "missing standard code cannot write another security, missing security retains unverified old path" do
    stock,code,periods,rows=account("AAPL")
    missing_codes=rows.map { |r| r.except("STD_ITEM_CODE") }
    foreign=missing_codes.find { |r| r["ITEM_NAME"]=="归属于普通股股东净利润" && r["REPORT_TYPE"]=="年报" }
    assert_equal :failed,perform(stock,code,periods,missing_codes+[foreign.merge("SECUCODE"=>"OTHER.O")])[:status]
    assert_empty stock.financial_reports
    assert_empty stock.income_statements
    # Existing sources that do not include any security ID remain a legacy,
    # unverified and non-conflicting fallback; no blanket coverage change.
    assert_equal :success,perform(stock,code,periods,missing_codes.map { |r| r.except("SECUCODE") })[:status]
    assert_equal 132175000000,stock.income_statements.sole.net_income_to_shareholders.to_i
  end

  test "same date conflicting fiscal labels reject even same values without natural year guess" do
    stock,code,periods,rows=account("AAPL")
    anchor=rows.find { |r| r["STD_ITEM_CODE"]=="004001999" && r["REPORT_TYPE"]=="年报" }
    assert_equal :failed,perform(stock,code,periods,rows+[anchor.merge("REPORT"=>"2025/FY")])[:status]
    assert_empty stock.financial_reports
    # A non-calendar fiscal naming convention is valid if all explicit annual
    # labels agree. The stored reporting date still stays exact.
    consistent=rows.map { |r| r["REPORT_TYPE"]=="年报" ? r.merge("REPORT"=>"2027/FY") : r }
    assert_equal :success,perform(stock,code,periods,consistent)[:status]
    assert_equal Date.new(2026,9,26),stock.income_statements.sole.report_date
  end

  test "normal disabled currency metadata path has no currency field yet annual mapping works and quarter-only unchanged" do
    stock,code,periods,rows=account("AMPY")
    no_currency=rows.map { |r| r.except("CURRENCY_ABBR") }
    assert_equal :success,perform(stock,code,periods,no_currency)[:status]
    assert_equal 43968000,stock.income_statements.sole.net_income_to_shareholders.to_i
    # Other quarters are intentionally untouched by this candidate. A synthetic
    # cumulative h1 reuses the source fixture values only to test mapping scope.
    qstock=Stock.create!(symbol:"ANCHORQ",name:"Fixture",market:"US")
    date=Date.new(2025,6,30)
    quarter=rows.select { |r| r["REPORT_TYPE"]=="年报" }.map do |r|
      r.merge("REPORT_DATE"=>"#{date} 00:00:00","REPORT"=>"2025/Q6","REPORT_TYPE"=>"累计季报")
    end
    assert_equal :success,perform(qstock,code,[{period_type:"h1",report_date:date}],quarter)[:status]
    item=qstock.income_statements.sole
    assert_equal 256097000,item.total_revenue.to_i
    assert_equal 41601000,item.net_income_to_shareholders.to_i
    assert_equal "h1",item.period_type
  end
end
