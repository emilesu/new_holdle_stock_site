module DataSources
  # 分红批量抓取编排器（A股/港股/美股，详情页「分红历史」数据源）
  #
  # 原循环逻辑内联在 lib/tasks/dividends.rake 中，只有 rake 入口、后台无法触发；
  # 抽成服务后可由后台按钮 / 定时任务 / rake 三处共用，并接入统一进度上报与同步状态记录。
  #
  # 数据源按市场分发：CN → 东财 RPT_SHAREBONUS_DET，HK → 东财 F10 HKF10_MAIN_DIVBASIC，
  # US → Yahoo chart events。
  #
  # market: "CN"/"HK"/"US" 单市场；"ALL" 串行跑三市场（月度定时用），
  #         并在抓取完成后自动执行股息率回填（DividendBackfillService）兜底补齐。
  class DividendBatchService
    REQUEST_INTERVAL = 0.3

    SERVICES = {
      "CN" => "DataSources::EastMoneyCnDividendService",
      "HK" => "DataSources::EastMoneyHkDividendService",
      "US" => "DataSources::YahooDividendService"
    }.freeze
    ALL_MARKETS = %w[CN HK US].freeze

    class << self
      # 返回 { total:, success:, failed:, events:, backfill: {updated:, skipped:}|nil }
      def call(market: "CN", stock_ids: nil, after_stock_id: nil, limit: nil)
        markets = market.to_s.upcase == "ALL" ? ALL_MARKETS : [market.to_s.upcase]
        stats = { total: 0, success: 0, failed: 0, events: 0 }

        markets.each { |m| fetch_market(m, stock_ids, after_stock_id, limit, stats) }

        if market.to_s.upcase == "ALL"
          stats[:backfill] = DividendBackfillService.call(markets: ALL_MARKETS)
        end

        Rails.logger.info "[DividendBatch] 分红抓取完成：#{summary(stats)}"
        stats
      end

      def summary(stats)
        text = "总数=#{stats[:total]} 成功=#{stats[:success]} 失败=#{stats[:failed]} 事件=#{stats[:events]}"
        if stats[:backfill]
          text += " 回填=#{stats[:backfill][:updated]}条(跳过#{stats[:backfill][:skipped]}只)"
        end
        text
      end

      private

      def fetch_market(market, stock_ids, after_stock_id, limit, stats)
        stocks = target_stocks(market, stock_ids, after_stock_id, limit)
        stats[:total] += stocks.count

        Rails.logger.info "[DividendBatch] 分红抓取开始：market=#{market} 待处理 #{stocks.count} 只"
        puts "分红抓取开始：market=#{market}，待处理 #{stocks.count} 只"

        service = SERVICES.fetch(market)
        stocks.each_with_index do |stock, index|
          ok = false
          events = 0
          error = nil
          begin
            result = service.constantize.refresh(stock)
            ok = true
            events = result[:total]
            stats[:success] += 1
            stats[:events] += events
            # 对齐财务爬虫 touch_if_changed 模式：详情页弹窗缓存（indicator_detail，
            # 键含 stock.updated_at，6h 过期）与数据缓存依赖 touch 立即失效
            stock.touch
          rescue => e
            stats[:failed] += 1
            error = e
            Rails.logger.error "[DividendBatch] #{stock.symbol} 失败：#{e.message}"
          end

          SyncStateRecorder.record(stock, :dividend, ok: ok, error: error)
          CrawlContext.current&.tick(unit_id: stock.id, ok: ok)
          backfill_indicators(stock) if ok

          puts "  进度 [#{index + 1}/#{stocks.count}] #{stock.symbol}" if ((index + 1) % 100).zero?
          sleep REQUEST_INTERVAL
        end
      end

      # 抓取成功后立即回填该股年度股息率/派息率（纯 DB 操作，毫秒级），数据抓完即可见；
      # EPS/年末月K缺失时 backfill_stock 内部静默跳过，由全量回填任务兜底补齐
      def backfill_indicators(stock)
        DividendBackfillService.backfill_stock(stock)
      rescue => e
        Rails.logger.warn "[DividendBatch] #{stock.symbol} 股息率回填失败：#{e.message}"
      end

      def target_stocks(market, stock_ids, after_stock_id, limit)
        stocks = Stock.where(market: market, status: "listed")
        stocks = stocks.where(id: stock_ids) if stock_ids.present?
        stocks = stocks.where("stocks.id > ?", after_stock_id.to_i) if after_stock_id.present?
        stocks = stocks.order(:id)
        stocks = stocks.limit(limit.to_i) if limit.present?
        stocks
      end
    end
  end
end
