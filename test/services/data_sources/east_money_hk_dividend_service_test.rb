require "test_helper"

# 港股现金分红落库：方案文本金额解析（优先港币）、未派发跳过、解析失败保留原文
class EastMoneyHkDividendServiceTest < ActiveSupport::TestCase
  Service = DataSources::EastMoneyHkDividendService

  setup do
    @stock = Stock.create!(symbol: "00005.HK", name: "测试港股", market: "HK")
    stub_fetch_data([
      # USD 派息但带港币折算 → 取港币
      { "EX_DIVIDEND_DATE" => "2026/08/13", "NOTICE_DATE" => "2026/07/01", "REPORT_TYPE" => "二季度分配", "PLAN_EXPLAIN" => "每股派美元0.1元(相当于港币0.784088元)" },
      # 逗号分隔港元写法
      { "EX_DIVIDEND_DATE" => "2026/11/05", "NOTICE_DATE" => "2026/10/01", "REPORT_TYPE" => "三季度分配", "PLAN_EXPLAIN" => "每股派美元0.1元,每股派港元0.783194元" },
      # 未派发 → 跳过
      { "EX_DIVIDEND_DATE" => nil, "NOTICE_DATE" => "2026/03/01", "REPORT_TYPE" => "年度分配", "PLAN_EXPLAIN" => "未派发或宣派股息" },
      # 金额解析失败 → 入库但金额为空、保留原文
      { "EX_DIVIDEND_DATE" => "2025/05/14", "NOTICE_DATE" => "2025/04/01", "REPORT_TYPE" => "一季度分配", "PLAN_EXPLAIN" => "每股派发实物股票" },
      # 同段两笔港币 → 相加
      { "EX_DIVIDEND_DATE" => "2025/08/14", "NOTICE_DATE" => "2025/07/01", "REPORT_TYPE" => "中期分配", "PLAN_EXPLAIN" => "中期股息每股港币5.3元，特别股息每股港币2.2元" },
      # 校验外币种（加元）→ 金额不入数值列、保留原文
      { "EX_DIVIDEND_DATE" => "2025/11/06", "NOTICE_DATE" => "2025/10/01", "REPORT_TYPE" => "三季度分配", "PLAN_EXPLAIN" => "每股派加元1.5元" }
    ])
  end

  teardown { restore_fetch_data }

  test "方案文本解析：优先港币金额，两种写法都识别" do
    result = Service.refresh(@stock)

    assert_equal 5, result[:total] # 未派发行被跳过

    may = @stock.stock_dividends.find_by(ex_date: Date.new(2026, 8, 13))
    assert_equal BigDecimal("0.784088"), may.cash_per_share
    assert_equal "HKD", may.currency
    assert_equal "quarterly", may.kind

    nov = @stock.stock_dividends.find_by(ex_date: Date.new(2026, 11, 5))
    assert_equal BigDecimal("0.783194"), nov.cash_per_share
    assert_equal "HKD", nov.currency

    interim = @stock.stock_dividends.find_by(ex_date: Date.new(2025, 8, 14))
    assert_equal BigDecimal("7.5"), interim.cash_per_share # 5.3 + 2.2

    cad = @stock.stock_dividends.find_by(ex_date: Date.new(2025, 11, 6))
    assert_nil cad.cash_per_share
    assert cad.note.present?
  end

  test "金额解析失败的行保留原文、金额为空" do
    Service.refresh(@stock)

    fail_row = @stock.stock_dividends.find_by(ex_date: Date.new(2025, 5, 14))
    assert_nil fail_row.cash_per_share
    assert_equal "每股派发实物股票", fail_row.plan_desc
    assert fail_row.note.present?
  end

  private

  def stub_fetch_data(rows)
    Service.instance_variable_set(:@rows, rows)
    DataSources::EastmoneyDatacenter.singleton_class.send(:alias_method, :original_fetch_data, :fetch_data)
    DataSources::EastmoneyDatacenter.define_singleton_method(:fetch_data) { |**_opts| Service.instance_variable_get(:@rows) }
  end

  def restore_fetch_data
    dc = DataSources::EastmoneyDatacenter
    dc.singleton_class.send(:alias_method, :fetch_data, :original_fetch_data)
    dc.singleton_class.send(:remove_method, :original_fetch_data)
  end
end
