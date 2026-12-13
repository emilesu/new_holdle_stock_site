module DataSources
  # 年度股息率/派息率回填：把 stock_dividends 的年度每股分红写进 financial_indicators
  # 的 dividend_yield / payout_ratio（详情页分红历史卡的第三/四行数据源）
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
        home_currency = StockDividend.home_currency(stock.market)
        dps_by_year = stock.stock_dividends
                           .where(implemented: true, currency: home_currency)
                           .where.not(cash_per_share: nil)
                           .group("EXTRACT(YEAR FROM ex_date)").sum(:cash_per_share)

        updated = 0
        dps_by_year.each do |year_raw, dps|
          year = year_raw.to_s.to_i
          next if year <= 0

          # 年末不复权收盘价（月K最后一根）；当年无月K则跳过该年
          bar = stock.stock_monthly_bars
                     .where(trade_date: Date.new(year, 1, 1)..Date.new(year, 12, 31))
                     .order(:trade_date).last
          next unless bar&.close&.positive?

          # 年报行（report_date 落在该年的年报），股息率/派息率按年报口径写入
          indicator = FinancialIndicator.where(stock_id: stock.id, period_type: "annual")
                                        .where(report_date: Date.new(year, 1, 1)..Date.new(year, 12, 31))
                                        .order(:report_date).last
          next unless indicator

          dividend_yield = (dps / bar.close * 100).round(2)
          payout = indicator.basic_eps&.positive? ? (dps / indicator.basic_eps * 100).round(2) : nil
          indicator.update!(dividend_yield: dividend_yield, payout_ratio: payout)
          updated += 1
        end
        updated
      end
    end
  end
end
