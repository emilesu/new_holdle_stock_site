require "test_helper"

# 分红历史聚合：年度合计（公告口径）、断档年份补 0、今年已实施/待实施、币种过滤
class StockDividendHistoryServiceTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.local(2026, 12, 31, 12)
    @stock = Stock.create!(symbol: "00005.HK", name: "测试港股", market: "HK")
    create_dividend("2023-06-01", "2.0", "HKD", true, "每股派港币2元")
    create_dividend("2023-09-01", "1.0", "HKD", true, "每股派港币1元")
    create_dividend("2024-06-01", nil, "HKD", true, nil)                       # 金额解析失败行（无原文），不参与聚合
    create_dividend("2024-09-01", nil, "HKD", true, "每股派发实物股票")         # 金额解析失败行（保留原文），不得令聚合崩溃
    create_dividend("2023-08-01", "0.9", "USD", true, "每股派美元0.9元")       # 非交易币种：计次数不入合计
    create_dividend("2025-05-05", "3.0", "HKD", true, "每股派港币3元")
    create_dividend("2026-05-01", "1.5", "HKD", true, "每股派港币1.5元")
    create_dividend("2026-12-18", "0.5", "HKD", false, "每股派港币0.5元")
  end

  teardown { travel_back }

  test "聚合：年度合计只算交易币种、未解析年留空、今年与待实施分列" do
    result = StockDividendHistoryService.call(@stock)

    assert_equal [2023, 2024, 2025], result[:years]

    assert_equal BigDecimal("3.0"), result[:dps][2023] # 2.0 + 1.0（USD 0.9 不入合计）
    assert_equal 3, result[:count][2023]               # 次数含 USD 事件
    assert_nil result[:dps][2024]                     # 有未解析事件，不能显示为0
    assert_equal 0, result[:count][2024]
    assert_equal BigDecimal("3.0"), result[:dps][2025]

    assert_equal BigDecimal("1.5"), result[:current_year][:dps]
    assert_equal 1, result[:current_year][:count]
    assert_equal BigDecimal("0.5"), result[:pending][:dps]
    assert_equal 1, result[:pending][:count]

    assert_equal "每股派港币2元（每股 2.0）；每股派港币1元（每股 1.0）", result[:plans][2023]
    assert_not result[:empty]
  end

  test "无任何分红事件 → empty 标记" do
    stock = Stock.create!(symbol: "03690.HK", name: "无分红股", market: "HK")
    assert StockDividendHistoryService.call(stock)[:empty]
  end

  private

  def create_dividend(ex_date, cash, currency, implemented, plan_desc)
    StockDividend.create!(
      stock: @stock,
      ex_date: Date.parse(ex_date),
      cash_per_share: cash,
      currency: currency,
      implemented: implemented,
      plan_desc: plan_desc,
      source: "eastmoney_hk"
    )
  end
end
