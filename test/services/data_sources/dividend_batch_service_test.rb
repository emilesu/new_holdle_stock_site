require "test_helper"

# 分红批量编排：market=ALL 串行三市场并自动回填
class DividendBatchServiceTest < ActiveSupport::TestCase
  Service = DataSources::DividendBatchService

  setup do
    @called = []
    %w[CN HK US].each do |market|
      2.times { |i| Stock.create!(symbol: "TEST#{market}#{i}", name: "测试#{market}#{i}", market: market, exchange: "NASDAQ", status: "listed") }
    end

    %w[EastMoneyCnDividendService EastMoneyHkDividendService YahooDividendService].each do |klass|
      c = DataSources.const_get(klass)
      called = @called
      c.singleton_class.send(:alias_method, :original_refresh_for_test, :refresh)
      c.define_singleton_method(:refresh) { |_stock| called << name; { total: 1, implemented: 1 } }
    end
    DataSources::DividendBackfillService.singleton_class.send(:alias_method, :original_call_for_test, :call)
    DataSources::DividendBackfillService.define_singleton_method(:call) { |**_kwargs| { total: 1, updated: 1, skipped: 0 } }
  end

  teardown do
    %w[EastMoneyCnDividendService EastMoneyHkDividendService YahooDividendService].each do |klass|
      c = DataSources.const_get(klass)
      c.singleton_class.send(:alias_method, :refresh, :original_refresh_for_test)
      c.singleton_class.send(:remove_method, :original_refresh_for_test)
    end
    c = DataSources::DividendBackfillService
    c.singleton_class.send(:alias_method, :call, :original_call_for_test)
    c.singleton_class.send(:remove_method, :original_call_for_test)
  end

  test "ALL 编排：三市场串行 + 回填统计" do
    stats = Service.call(market: "ALL", limit: 2)

    assert_equal 6, stats[:total] # 三市场各限 2 只
    assert_equal 6, stats[:success]
    assert_equal %w[DataSources::EastMoneyCnDividendService DataSources::EastMoneyHkDividendService DataSources::YahooDividendService],
                 @called.each_slice(2).map(&:first)
    assert_equal({ total: 1, updated: 1, skipped: 0 }, stats[:backfill])
  end
end
