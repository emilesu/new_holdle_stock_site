require "test_helper"

module WindowWatch
  class FinancialPresetTest < ActiveSupport::TestCase
    # 跨年边界回归（2027-01-01 生产事故）：新财年（当前年 - 1）年报零披露时，
    # 财年窗口不滚入无数据年份——锚点停在最新披露年，A股预设视图命中集不被打空
    test "新财年零披露时窗口不滚动，锚点停在最新披露年" do
      stock = stocks(:three) # 招商银行（CN），夹具无财务行冲突
      # 模拟披露季：库内最新披露年报 = 2025-12-31（新财年 2026 年报尚未披露）
      [2025, 2024, 2023].each do |y|
        fr = FinancialReport.create!(stock: stock, report_date: Date.new(y, 12, 31),
                                     report_type: "CN_ANNUAL", market: "CN",
                                     period_type: "annual", currency: "CNY")
        FinancialIndicator.create!(financial_report: fr, stock: stock,
                                   report_date: Date.new(y, 12, 31), market: "CN",
                                   period_type: "annual", roe_avg: 18)
        CashFlow.create!(financial_report: fr, stock: stock,
                         report_date: Date.new(y, 12, 31), market: "CN",
                         period_type: "annual", operating_cash_flow: 100_000_000)
      end

      dates = FinancialPreset.fiscal_years(count: 3).map { |y| Date.new(y, 12, 31) }
      assert_equal Date.new(2025, 12, 31), dates.first

      metrics = FinancialPreset.preset_metrics(years: 3, mode: "consecutive", band: 10, market: "CN")
      assert_equal 18.0, metrics[stock.symbol] # 连续满足主值=3 年最小值
    end
  end
end
