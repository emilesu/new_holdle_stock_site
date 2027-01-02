require "test_helper"

# A股现金分红落库：解析口径（每10股→每股、待实施标记、期次类型）与幂等 upsert
class EastMoneyCnDividendServiceTest < ActiveSupport::TestCase
  Service = DataSources::EastMoneyCnDividendService

  setup do
    travel_to Time.zone.local(2026, 12, 1, 12)
    @stock = Stock.create!(symbol: "SH600803", name: "测试股", market: "CN")
    stub_fetch_data([
      { "EX_DIVIDEND_DATE" => "2026-12-18", "PRETAX_BONUS_RMB" => 256, "REPORT_DATE" => "2026-09-30 00:00:00", "IMPL_PLAN_PROFILE" => "10派256.00元(含税)" },
      { "EX_DIVIDEND_DATE" => "2024-06-07", "PRETAX_BONUS_RMB" => 1.7, "BONUS_IT_RATIO" => 4, "REPORT_DATE" => "2023-12-31 00:00:00" },
      { "EX_DIVIDEND_DATE" => nil, "PRETAX_BONUS_RMB" => 2.5 } # 未实施，不入库
    ])
  end

  teardown do
    travel_back
    restore_fetch_data
    Service.remove_instance_variable(:@rows) if Service.instance_variable_defined?(:@rows)
  end

  test "解析落库：每10股折算每股、未来除权日标记待实施、期次按报告月判断" do
    result = Service.refresh(@stock)

    assert_equal 2, result[:total]
    assert_equal 1, result[:implemented]

    pending_ev = @stock.stock_dividends.find_by(ex_date: Date.new(2026, 12, 18))
    assert_not pending_ev.implemented
    assert_equal BigDecimal("25.6"), pending_ev.cash_per_share
    assert_equal "quarterly", pending_ev.kind
    assert_equal "10派256.00元(含税)", pending_ev.plan_desc

    done = @stock.stock_dividends.find_by(ex_date: Date.new(2024, 6, 7))
    assert done.implemented
    assert_equal BigDecimal("0.17"), done.cash_per_share
    assert_equal BigDecimal("0.4"), done.share_ratio
    assert_equal "annual", done.kind
  end

  test "重跑幂等：不产生重复行" do
    Service.refresh(@stock)
    assert_no_difference -> { @stock.stock_dividends.count } do
      Service.refresh(@stock)
    end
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
