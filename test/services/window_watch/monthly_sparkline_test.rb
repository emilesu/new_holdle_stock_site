require "test_helper"
require_relative "../../support/window_watch_snapshot_helper"

# R2③ sparkline 服务：近 6 月柱值装配 + 末根柱对账条款（契约 v0.5 §四备案）
class WindowWatchMonthlySparklineTest < ActiveSupport::TestCase
  include WindowWatchSnapshotHelper

  setup do
    ww_create_stocks!
    @snapshot, errors = WindowWatch::SnapshotIngest.call(payload: ww_payload, source_ip: "127.0.0.1")
    assert_empty errors
    @row = @snapshot.stocks.find_by!(code: "sh601985")
    @stock = Stock.find_by!(symbol: "SH601985")
  end

  test "判定月优先取月K库递推值（与其余柱同口径），不再固定取快照" do
    give_bars(%w[2026-05 2026-06 2026-07 2026-08 2026-09 2026-10])
    res = spark
    assert_equal 6, res.values.size
    refute_predicate res, :lagged
    refute_nil res.values[4] # 2026-09 由库内递推
    refute_in_delta @row.hist.to_f, res.values.last, 1e-9
    assert_in_delta hist_series([10, 11, 12, 13, 14, 15]).last, res.values.last, 1e-9
  end

  test "有标准除权参数时按 scale × 不复权收盘 + base 递推" do
    give_bars(%w[2026-05 2026-06 2026-07 2026-08 2026-09 2026-10], adjusted: true)
    res = spark

    # 参数 scale=2 / base=-3：序列 = 17,19,21,23,25,27
    expected = hist_series([17, 19, 21, 23, 25, 27]).last
    assert_in_delta expected, res.values.last, 1e-9
  end

  test "库缺判定月：lagged=true、cutoff=库内最新月，末柱仍以快照补" do
    give_bars(%w[2026-05 2026-06 2026-07 2026-08 2026-09])
    res = spark
    assert_predicate res, :lagged
    assert_equal "2026-09", res.cutoff
    assert_in_delta @row.hist.to_f, res.values.last, 1e-9
  end

  test "库完全无数据：末两柱回落快照 hist/prev_hist，更早槽位为 nil" do
    res = spark
    assert_predicate res, :lagged
    assert_nil res.cutoff
    assert_in_delta @row.prev_hist.to_f, res.values[-2], 1e-9
    assert_in_delta @row.hist.to_f, res.values[-1], 1e-9
    assert_nil res.values[-3]
  end

  test "库内仅判定月 1 根：不算滞后（评审修复2），倒数二柱回落快照 prev_hist" do
    give_bars(%w[2026-10])
    res = spark
    refute_predicate res, :lagged
    assert_equal "2026-10", res.cutoff
    assert_in_delta @row.prev_hist.to_f, res.values[-2], 1e-9
    assert_in_delta @row.hist.to_f, res.values[-1], 1e-9
  end

  test "预热窗口外的远古柱不参与拉取（评审修复1：120 个月上限）" do
    # 判定月 2026-10，窗口起点=2016-10；2015-12 的柱在窗口外，不影响末柱对账与滞后判定
    give_bars(%w[2015-12 2026-09 2026-10])
    res = spark
    refute_predicate res, :lagged
    refute_nil res.values.last
    refute_in_delta @row.hist.to_f, res.values.last, 1e-9
    refute_nil res.values[4]
  end

  test "快照月格式非法时返回空集（视图层回落双柱组件）" do
    assert_empty WindowWatch::MonthlySparkline.call([@row], snapshot_month: "2026-13")
  end

  private

  def spark
    WindowWatch::MonthlySparkline.call([@row], snapshot_month: @snapshot.month)["sh601985"]
  end

  # adjusted=false：只写后复权列（模拟标准除权参数未回填），走等比回落分支
  # adjusted=true：补写不复权收盘与标准除权参数（scale=2 / base=-3），走标准除权分支
  def give_bars(months, adjusted: false)
    months.each_with_index do |m, i|
      y, mo = m.split("-").map(&:to_i)
      close = 10 + i
      attrs = { market: "CN", trade_date: Date.new(y, mo, -1), hfq_close: close, hfq_factor: 1 }
      if adjusted
        attrs[:close] = close
        attrs[:qfq_macd_scale] = 2
        attrs[:qfq_macd_base] = -3
      end
      @stock.stock_monthly_bars.create!(attrs)
    end
  end

  def hist_series(closes)
    fast = ema(closes, 12)
    slow = ema(closes, 26)
    dif = fast.zip(slow).map { |a, b| a - b }
    dea = ema(dif, 9)
    dif.zip(dea).map { |d, e| 2 * (d - e) }
  end

  def ema(values, period)
    alpha = 2.0 / (period + 1)
    values.each_with_object([]) do |value, out|
      out << (out.empty? ? value : alpha * value + (1 - alpha) * out.last)
    end
  end
end
