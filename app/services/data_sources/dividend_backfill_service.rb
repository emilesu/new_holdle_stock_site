module DataSources
  # 年度股息率/派息率回填：把 stock_dividends 的年度每股分红写进 financial_indicators
  # 的 dividend_yield / payout_ratio（与详情页实时计算共用口径，仅更新已有真实年报行）
  #
  # 口径近似：按除权日历年聚合每股分红，匹配 report_date 落在同一个日历年的年报行；
  # 美股财年（如 AAPL 9月底止）与日历年错位时 EPS 口径有偏差，属已知近似
  # （日历年聚合与页面展示口径一致，优先保证自洽）。
  #
  # 原逻辑内联在 lib/tasks/dividends.rake，抽出后供后台按钮 / 定时任务 / rake 共用。
  class DividendBackfillService
    class << self
      # 返回 { total:, updated:, skipped: }
      def call(markets: nil, limit: nil)
        markets = Array(markets).presence || %w[CN HK US]
        scope = Stock.where(market: markets, status: "listed")
                     .joins(:stock_dividends)
                     .where(stock_dividends: { implemented: true })
                     .where.not(stock_dividends: { cash_per_share: nil })
                     .distinct.order(:id)
        scope = scope.limit(limit.to_i) if limit.present?

        stats = { total: scope.count, updated: 0, skipped: 0 }
        puts "股息率回填开始：共 #{stats[:total]} 只"

        scope.each_with_index do |stock, index|
          updated = backfill_stock(stock)
          if updated.zero?
            stats[:skipped] += 1
          else
            stats[:updated] += updated
          end
          # 后台按钮/定时触发时上报进度与心跳：无 tick 会导致进度条停在 0，
          # 且看门狗 10 分钟心跳超时会误判僵尸任务
          CrawlContext.current&.tick(unit_id: stock.id, ok: updated.positive?)
          puts "  进度 [#{index + 1}/#{stats[:total]}] 更新 #{stats[:updated]} 条 跳过 #{stats[:skipped]}" if ((index + 1) % 100).zero? || index + 1 == stats[:total]
        end

        puts "股息率回填完成：更新 #{stats[:updated]} 条，无数据跳过 #{stats[:skipped]} 只"
        stats
      end

      # 单只股票回填，返回更新的年报行数
      def backfill_stock(stock)
        updated = 0
        AnnualDividendMetricsService.call(stock).each_value do |metrics|
          indicator = metrics[:indicator]
          next unless indicator

          # 两项指标独立可用；无足够输入时清除旧回填值，不新建财报。
          indicator.update!(dividend_yield: metrics[:dividend_yield], payout_ratio: metrics[:payout_ratio])
          updated += 1
        end
        updated
      end
    end
  end
end
