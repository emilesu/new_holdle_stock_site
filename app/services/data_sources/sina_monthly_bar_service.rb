module DataSources
  # 新浪 A股月K抓取服务
  #
  # 数据流：不复权月K（scale=7200，一次取满全历史）+ 前/后复权因子 → 本地等比换算 → 落库 stock_monthly_bars
  #
  # 复权换算式（Task 0 探针已验证，见设计方案 §2.4.2）：
  #   后复权价 = 不复权价 × hfq_factor      （以上市首日归一，只增不改）
  #   前复权价 = 不复权价 ÷ qfq_factor      （以最新日归一，除权后整段重写）
  #
  # 除权事件月修正（2026-09-30，修复「月中除权」失真，见 correct_event_months）：
  #   单一因子换算只对「整月因子不变」的月份成立；除权日落在月中时，
  #   open/high/low 若发生在除权日之前，整月套除权后因子会虚高一个事件比率。
  #   修正方式与雪球/同花顺一致：取该月不复权日线（同源新浪，scale=240 一次取满全历史），
  #   逐日按当日因子复权后再聚合成月K。
  #
  # 重算策略（D9/D14）：
  #   :full        —— 全量重算并覆盖所有列（首次建库；前复权基准变更时使用）
  #   :incremental —— 已有历史行只更新前复权列，后复权列保持不动（后复权只增不改）
  class SinaMonthlyBarService
    KLINE_URL = "https://money.finance.sina.com.cn/quotes_service/api/json_v2.php/CN_MarketData.getKLineData".freeze
    REFERER = "https://finance.sina.com.cn/".freeze
    USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36".freeze
    TIMEOUT = 15
    RETRY_TIMES = 2
    RETRY_INTERVAL = 1

    # 请求间隔（秒），避免触发数据源限流
    REQUEST_INTERVAL = 0.3

    # 7200 秒 = 2 小时周期 → 新浪月K
    SCALE = 7200
    # 实测单次可返回全历史（A股最长约 400 根月K）
    MAX_BARS = 1000

    # 240 分钟 = 日线周期 → 新浪不复权日线（事件月修正用）
    DAILY_SCALE = 240
    # 实测单次可返回全历史（A股最长约 8600 根日线，1990 年上市的老股）
    DAILY_MAX_BARS = 10000

    PRICE_SCALE = 4
    FACTOR_SCALE = 10
    # 常数比值自检的相对误差容差
    RATIO_TOLERANCE = 1e-4
    # 因子跳变判定容差：真实除权至少千分之几，远大于递推乘积的定点噪声
    FACTOR_EPSILON = 1e-9

    # 北交所 920 代码段：2025 年起由 83xxxx/87xxxx 迁移而来。
    # 新浪月K（scale=7200）在新代码下只返回迁移日之后的月份，日线（scale=240）则回填了全历史，
    # 故这些标的的月K历史需由日线聚合回补（见 fetch_source_bars）
    BJ_MIGRATED_PREFIX = "BJ920".freeze

    # HTTP 非 2xx 响应（纳入重试范围）
    class RequestError < StandardError; end

    # 冲突时需要更新的列（created_at 不参与覆盖）
    FULL_UPDATE_COLUMNS = %i[
      market open close high low volume
      qfq_open qfq_close qfq_high qfq_low qfq_factor
      hfq_open hfq_close hfq_high hfq_low hfq_factor
      updated_at
    ].freeze

    # 增量模式：已有历史行只重写前复权列（前复权随时间整段变化），后复权列「只增不改」
    INCREMENTAL_UPDATE_COLUMNS = %i[qfq_open qfq_close qfq_high qfq_low qfq_factor updated_at].freeze

    # 增量模式下「本轮新修正的事件月」行需要额外落库后复权价列
    # （事件月的 hfq 同样是旧单因子算法写错的，属于修 bug，不违反「只增不改」）
    EVENT_MONTH_UPDATE_COLUMNS = %i[
      qfq_open qfq_close qfq_high qfq_low
      hfq_open hfq_close hfq_high hfq_low updated_at
    ].freeze

    class << self
      # HTTP客户端，默认为Faraday，测试时可替换
      attr_writer :http_client

      def http_client
        @http_client || Faraday
      end

      # 抓取单只股票并落库
      # 返回 { total:, inserted:, updated:, bars: }
      def refresh(stock, mode: :full)
        raw_bars, daily_bars = fetch_source_bars(stock, mode: mode)
        if raw_bars.empty?
          Rails.logger.warn "[SinaMonthlyBar] #{stock.symbol} 未获取到月K数据"
          return empty_result
        end

        # 因子抓取失败时返回空数组；此时若继续换算，前/后复权价会双双退化为不复权价，
        # 且「后复权 ÷ 前复权」恒为 1 恰好通过 verify_constant_ratio 自检，属静默写错数据 ——
        # 故因子缺失直接跳过本只，不落库
        qfq_factors = SinaAdjFactorService.fetch_qfq(stock.symbol)
        hfq_factors = SinaAdjFactorService.fetch_hfq(stock.symbol)
        if qfq_factors.empty? || hfq_factors.empty?
          Rails.logger.error "[SinaMonthlyBar] #{stock.symbol} 复权因子缺失，跳过本只以避免写入未复权口径"
          return empty_result
        end

        bars = build_bars(stock, raw_bars, qfq_factors, hfq_factors)
        return empty_result if bars.empty?

        corrected_dates, daily_bars = correct_event_months(
          stock, bars, qfq_factors, hfq_factors, mode: mode, daily_bars: daily_bars
        )
        # 等差前复权偏移：仅在拿到日线（有新事件/全量/回补）时才能精确折算；
        # 拿不到时保持库内已有偏移不动（增量模式），避免用近似值污染 MACD 递推基准
        offsets_ready = apply_qfq_offsets(stock, bars, qfq_factors, daily_bars)
        incremental_columns = INCREMENTAL_UPDATE_COLUMNS + (offsets_ready ? [:qfq_offset] : [])
        full_columns = FULL_UPDATE_COLUMNS + (offsets_ready ? [:qfq_offset] : [])
        event_columns = EVENT_MONTH_UPDATE_COLUMNS + (offsets_ready ? [:qfq_offset] : [])

        verify_constant_ratio(stock, bars)
        cleanup_stale_dates(stock, bars)

        before = stock.stock_monthly_bars.count
        if mode == :incremental
          stock.stock_monthly_bars.upsert_all(
            bars,
            unique_by: %i[stock_id trade_date],
            update_only: incremental_columns,
            record_timestamps: false
          )
          # 回补出来的历史行不在本次月K源序列内，单独按新基准重算前复权列
          rebased = rebase_qfq_rows(stock, bars, hfq_factors)
          if rebased.any?
            # 回补段的行不在本次 payload 内、不带 qfq_offset（偏移已由 update_older_offsets 单独写），
            # 故这里固定用不含 qfq_offset 的列集，避免把偏移覆盖成 NULL
            stock.stock_monthly_bars.upsert_all(
              rebased,
              unique_by: %i[stock_id trade_date],
              update_only: INCREMENTAL_UPDATE_COLUMNS,
              record_timestamps: false
            )
          end
          # 本轮修正过的事件月行：后复权价列也要覆盖（其余行后复权保持「只增不改」）
          if corrected_dates.any?
            corrected_bars = bars.select { |bar| corrected_dates.include?(bar[:trade_date]) }
            stock.stock_monthly_bars.upsert_all(
              corrected_bars,
              unique_by: %i[stock_id trade_date],
              update_only: event_columns,
              record_timestamps: false
            )
          end
        else
          stock.stock_monthly_bars.upsert_all(
            bars,
            unique_by: %i[stock_id trade_date],
            update_only: full_columns,
            record_timestamps: false
          )
        end
        after = stock.stock_monthly_bars.count
        inserted = after - before

        { total: bars.size, inserted: inserted, updated: bars.size - inserted, bars: bars.size }
      end

      # 不复权月K全历史（新浪 getKLineData），按交易日升序
      def fetch_raw_bars(symbol)
        code = SinaAdjFactorService.sina_code(symbol)
        url = "#{KLINE_URL}?symbol=#{code}&scale=#{SCALE}&ma=no&datalen=#{MAX_BARS}"
        body = request(url)
        data = JSON.parse(body)
        return [] unless data.is_a?(Array)

        data.sort_by { |item| item["day"].to_s }
      rescue JSON::ParserError => e
        Rails.logger.error "[SinaMonthlyBar] #{code} 月K解析失败：#{e.message}"
        []
      end

      # 月K原始序列（必要时用日线聚合回补 BJ920 的历史缺口）
      # 返回 [月K原始行, 已抓取的日线或 nil]；日线非 nil 时供事件月修正复用，避免二次请求
      def fetch_source_bars(stock, mode:)
        monthly = fetch_raw_bars(stock.symbol)
        return [ monthly, nil ] unless bj920_history_missing?(stock, monthly, mode: mode)

        daily =
          begin
            fetch_daily_bars(stock.symbol)
          rescue StandardError => e
            Rails.logger.error "[SinaMonthlyBar] #{stock.symbol} 日线抓取失败：#{e.message}"
            []
          end
        if daily.empty?
          Rails.logger.warn "[SinaMonthlyBar] #{stock.symbol} 日线缺失，月K历史暂不回补"
          return [ monthly, nil ]
        end

        # 剔除新三板挂牌期后再聚合；同一份裁剪后的日线交给事件月修正，
        # 避免上市首月（常为除权事件月）混入上市前交易日的价格
        days = stock.listing_date ? daily.select { |day| day[:date] >= stock.listing_date } : daily
        aggregated = aggregate_monthly_bars(days)
        unless covers_monthly_start?(aggregated, monthly)
          Rails.logger.warn "[SinaMonthlyBar] #{stock.symbol} 日线聚合起点晚于月K，放弃回补"
          return [ monthly, days ]
        end

        [ aggregated, days ]
      end

      # BJ920 月K历史是否缺失：
      #   源端首月晚于上市月，且（全量模式 / 库里也还没有上市以来的历史）
      # 增量模式命中过一次回补后，库内首月已回到上市月，不再重复请求日线
      def bj920_history_missing?(stock, monthly, mode:)
        return false unless bj920_stock?(stock)

        if stock.listing_date.nil?
          Rails.logger.warn "[SinaMonthlyBar] #{stock.symbol} 缺少上市日期，跳过月K历史回补（请先同步上市日期）"
          return false
        end

        listing = stock.listing_date.beginning_of_month
        first_month = parse_trade_date(monthly.first&.dig("day"))&.beginning_of_month
        # 月K整段为空：无法比较首月，直接改用日线回补
        return true if first_month.nil?
        return false if first_month <= listing
        return true if mode.to_sym == :full

        stored_first = stock.stock_monthly_bars.minimum(:trade_date)
        stored_first.nil? || stored_first.beginning_of_month > listing
      end

      # 北交所 920 代码段（新三板旧代码迁移而来）
      def bj920_stock?(stock)
        stock.market == "CN" && stock.symbol.to_s.upcase.start_with?(BJ_MIGRATED_PREFIX)
      end

      # 日线按自然月聚合为月K，口径与新浪月K一致：
      #   开=首日、高=区间最高、低=区间最低、收=末日、量=求和
      # 调用方需先按 listing_date 剔除北交所标的新三板挂牌期
      def aggregate_monthly_bars(daily)
        daily.group_by { |day| day[:date].beginning_of_month }.sort.map do |_month, month_days|
          volumes = month_days.map { |day| day[:volume] }
          {
            "day" => month_days.last[:date].iso8601,
            "open" => month_days.first[:open].to_s("F"),
            "high" => month_days.map { |day| day[:high] }.max.to_s("F"),
            "low" => month_days.map { |day| day[:low] }.min.to_s("F"),
            "close" => month_days.last[:close].to_s("F"),
            # 任一交易日缺量即不采信求和结果，置空交由数据质量检查暴露
            "volume" => volumes.all? ? volumes.sum.to_s : nil
          }
        end
      end

      # 聚合结果不能比月K更短，否则宁可保留源端序列（防止日线本身被截断时反而丢历史）
      # 月K整段为空时没有可比起点，直接采信日线聚合结果
      def covers_monthly_start?(aggregated, monthly)
        return false if aggregated.empty?

        aggregated_first = parse_trade_date(aggregated.first["day"])
        monthly_first = parse_trade_date(monthly.first&.dig("day"))
        return false if aggregated_first.nil?
        return true if monthly_first.nil?

        aggregated_first.beginning_of_month <= monthly_first.beginning_of_month
      end

      # 增量模式：回补出来的历史行不在本次月K源序列内，前复权列不会随新除权重算。
      # 后复权「只增不改」且满足恒等式 前复权 = 后复权 ÷ hfq_last，
      # 故直接由库内 hfq 列推导，不重抓日线；否则将来除权后回补段前复权会停在旧基准
      def rebase_qfq_rows(stock, bars, hfq_factors)
        return [] unless bj920_stock?(stock)
        return [] if bars.empty? || hfq_factors.empty?

        hfq_last = hfq_factors.last[:factor]
        cutoff = bars.first[:trade_date].beginning_of_month
        now = Time.current

        stock.stock_monthly_bars.where(trade_date: ...cutoff).filter_map do |row|
          next if row.hfq_open.nil? || row.hfq_factor.nil? || row.hfq_factor.zero?

          {
            stock_id: stock.id,
            market: row.market,
            trade_date: row.trade_date,
            qfq_open: (row.hfq_open / hfq_last).round(PRICE_SCALE),
            qfq_close: row.hfq_close && (row.hfq_close / hfq_last).round(PRICE_SCALE),
            qfq_high: row.hfq_high && (row.hfq_high / hfq_last).round(PRICE_SCALE),
            qfq_low: row.hfq_low && (row.hfq_low / hfq_last).round(PRICE_SCALE),
            qfq_factor: (hfq_last / row.hfq_factor).round(FACTOR_SCALE),
            # NOT NULL 在冲突判定前校验：即便命中 ON CONFLICT 更新，也要给出 created_at
            created_at: row.created_at,
            updated_at: now
          }
        end
      end

      # 不复权日线全历史（同源新浪，scale=240），按交易日升序
      # 返回 [{date:, open:, high:, low:, close:, volume:}]，
      # 供事件月逐日复权聚合与 BJ920 月K历史回补使用
      def fetch_daily_bars(symbol)
        code = SinaAdjFactorService.sina_code(symbol)
        url = "#{KLINE_URL}?symbol=#{code}&scale=#{DAILY_SCALE}&ma=no&datalen=#{DAILY_MAX_BARS}"
        body = request(url)
        data = JSON.parse(body)
        return [] unless data.is_a?(Array)

        data.filter_map do |item|
          date = parse_trade_date(item["day"])
          open = to_decimal(item["open"])
          close = to_decimal(item["close"])
          high = to_decimal(item["high"])
          low = to_decimal(item["low"])
          next if date.nil? || open.nil? || close.nil? || high.nil? || low.nil?

          { date: date, open: open, high: high, low: low, close: close, volume: to_integer(item["volume"]) }
        end.sort_by { |d| d[:date] }
      rescue JSON::ParserError => e
        Rails.logger.error "[SinaMonthlyBar] #{code} 日线解析失败：#{e.message}"
        []
      end

      # 不复权月K + 两套因子 → 落库行数组
      def build_bars(stock, raw_bars, qfq_factors, hfq_factors, now: Time.current)
        qfq_cursor = [0]
        hfq_cursor = [0]

        raw_bars.filter_map do |raw|
          trade_date = parse_trade_date(raw["day"])
          open = to_decimal(raw["open"])
          close = to_decimal(raw["close"])
          next if trade_date.nil? || open.nil? || close.nil?

          high = to_decimal(raw["high"])
          low = to_decimal(raw["low"])
          qfq_factor = factor_for(qfq_factors, trade_date, qfq_cursor)
          hfq_factor = factor_for(hfq_factors, trade_date, hfq_cursor)

          {
            stock_id: stock.id,
            market: stock.market,
            trade_date: trade_date,
            open: open.round(PRICE_SCALE),
            close: close.round(PRICE_SCALE),
            high: high&.round(PRICE_SCALE),
            low: low&.round(PRICE_SCALE),
            volume: to_integer(raw["volume"]),
            qfq_open: (open / qfq_factor).round(PRICE_SCALE),
            qfq_close: (close / qfq_factor).round(PRICE_SCALE),
            qfq_high: high && (high / qfq_factor).round(PRICE_SCALE),
            qfq_low: low && (low / qfq_factor).round(PRICE_SCALE),
            qfq_factor: qfq_factor.round(FACTOR_SCALE),
            hfq_open: (open * hfq_factor).round(PRICE_SCALE),
            hfq_close: (close * hfq_factor).round(PRICE_SCALE),
            hfq_high: high && (high * hfq_factor).round(PRICE_SCALE),
            hfq_low: low && (low * hfq_factor).round(PRICE_SCALE),
            hfq_factor: hfq_factor.round(FACTOR_SCALE),
            qfq_offset: nil,
            created_at: now,
            updated_at: now
          }
        end
      end

      # 回填等差偏移：只写 qfq_offset，不改任何价格列。
      # 返回 { total:, updated:, skipped: }；skipped=true 表示因子/日线缺失，未写入
      def backfill_qfq_offsets(stock)
        dates = stock.stock_monthly_bars.order(:trade_date).pluck(:trade_date)
        return { total: 0, updated: 0, skipped: true } if dates.empty?

        qfq_factors = SinaAdjFactorService.fetch_qfq(stock.symbol)
        return { total: dates.size, updated: 0, skipped: true } if qfq_factors.empty?

        events = dividend_events(qfq_factors, fetch_daily_bars(stock.symbol), symbol: stock.symbol)
        return { total: dates.size, updated: 0, skipped: true } if events.nil?

        write_offsets(stock, offsets_by_date(dates, events))
        { total: dates.size, updated: dates.size, skipped: false }
      end

      private

      def empty_result
        { total: 0, inserted: 0, updated: 0, bars: 0 }
      end

      def request(url)
        retries = RETRY_TIMES
        begin
          response = http_client.get(url) do |req|
            req.headers["User-Agent"] = USER_AGENT
            req.headers["Referer"] = REFERER
            req.options.timeout = TIMEOUT
            req.options.open_timeout = TIMEOUT
          end

          raise RequestError, "HTTP #{response.status}" unless response.success?

          response.body
        rescue Faraday::TimeoutError, Faraday::ConnectionFailed, RequestError => e
          # 首次请求 + RETRY_TIMES 次重试
          raise if retries.zero?

          retries -= 1
          Rails.logger.warn "[SinaMonthlyBar] 请求异常，重试中（剩余 #{retries} 次）：#{e.message}"
          sleep RETRY_INTERVAL
          retry
        end
      end

      # 取「因子事件日 ≤ 交易日」中最新的一条因子（除权日当月即生效）
      # cursor 为跨行复用的下标（因子与月K均按日期升序，单次遍历即可）
      def factor_for(factors, trade_date, cursor)
        return BigDecimal(1) if factors.empty?

        cursor[0] += 1 while cursor[0] + 1 < factors.size && factors[cursor[0] + 1][:date] <= trade_date
        factors[cursor[0]][:factor]
      end

      # 除权事件月修正：把「除权日落在月中」的月份改为按日复权聚合
      #
      #   单一因子换算（build_bars 的产物）只对整月因子不变的月份成立。事件月内
      #   open/high/low 可能发生在除权日之前，须用除权前的旧因子换算，否则虚高。
      #   聚合规则与雪球/同花顺一致：open=首日、high=逐日复权高的最大值、
      #   low=逐日复权低的最小值、close=末日（末日必在除权日后，与单因子结果一致）。
      #
      #   full 模式修正全部事件月；incremental 模式只修正「库里仍是旧算法值」
      #   或「未落库 / 当月进行中」的行，已修正过的历史事件月不再请求日线
      #   （其前复权列按恒等式 前复权 = 后复权 ÷ hfq_last 逐字段成立，直接推导）。
      #
      #   日线与月K同源（新浪 scale=240），每股一次取满全历史后本地按月筛选聚合；
      #   请求失败时保持单因子值降级落库，下一轮增量会因「仍是旧算法值」被重新识别修正，
      #   具备自愈能力。
      #
      # 返回 [本轮实际修正过的 trade_date 数组, 本轮所依赖的日线（可能为 nil/空）]。
      # daily_bars 为调用方已抓取的日线（BJ920 历史回补时复用），避免同一只股票重复请求；
      # 返回值继续向后传，供等差偏移（qfq_offset）复用同一份日线，不多发请求
      def correct_event_months(stock, bars, qfq_factors, hfq_factors, mode:, daily_bars: nil)
        event_dates = qfq_factors.map { |f| f[:date] }.reject { |d| d.year < 1970 } # 剔除 1900 哨兵
        affected = bars.select do |bar|
          month_begin = bar[:trade_date].beginning_of_month
          event_dates.any? { |d| d >= month_begin && d <= bar[:trade_date] }
        end
        return [[], daily_bars] if affected.empty?

        pending =
          if mode == :incremental
            pick_uncorrected_bars(stock, affected, bars, hfq_factors)
          else
            affected
          end
        return [[], daily_bars] if pending.empty?

        daily =
          if daily_bars
            daily_bars
          else
            begin
              fetch_daily_bars(stock.symbol)
            rescue StandardError => e
              Rails.logger.error "[SinaMonthlyBar] #{stock.symbol} 日线抓取失败：#{e.message}"
              []
            end
          end
        if daily.empty?
          Rails.logger.warn "[SinaMonthlyBar] #{stock.symbol} 日线缺失，事件月暂按单因子落库，下次增量自动重试"
          return [[], daily]
        end

        # 覆盖断言：日线起点晚于最早待修正事件月月初、且该月并非该股最早月份时，
        # 说明日线历史被截断（datalen 不够），聚合出的 open 会缺首日，本轮整体放弃修正。
        # 待修正事件月恰为上市首月时，日线从上市日起即是完整的，晚于月初属正常。
        earliest_begin = pending.map { |bar| bar[:trade_date].beginning_of_month }.min
        first_month_begin = bars.first[:trade_date].beginning_of_month
        if daily.first[:date] > earliest_begin && earliest_begin > first_month_begin
          Rails.logger.error "[SinaMonthlyBar] #{stock.symbol} 日线起于 #{daily.first[:date]}，" \
                             "覆盖不住最早事件月 #{earliest_begin}，本轮跳过修正"
          return [[], daily]
        end

        corrected_dates = []
        pending.each do |bar|
          month_begin = bar[:trade_date].beginning_of_month
          month_days = daily.select { |d| d[:date] >= month_begin && d[:date] <= bar[:trade_date] }
          next if month_days.empty?

          apply_event_month_correction(bar, month_days, qfq_factors, hfq_factors)
          corrected_dates << bar[:trade_date]
        end
        [corrected_dates, daily]
      end

      # 增量模式的事件月分流：
      #   需要重新修正：未落库的新行 / 当月进行中的行（每日推进，无法靠数值判断）/
      #                 库里 hfq_open 仍是「不复权open × 月末因子」旧算法值的行
      #   已修正过：用库里 hfq 列按恒等式推导出本轮要重写的前复权列，返回 false 不再请求日线
      #
      #   注：除权日恰为当月首个交易日时，修正本就是恒等操作，旧算法值 == 修正值，
      #   会被反复识别为「待修正」而多一次日线请求，结果仍正确，可接受。
      def pick_uncorrected_bars(stock, affected, bars, hfq_factors)
        stored_rows = stock.stock_monthly_bars
          .where(trade_date: affected.map { |bar| bar[:trade_date] })
          .index_by(&:trade_date)
        latest_date = bars.last[:trade_date]
        hfq_last = hfq_factors.last[:factor]

        affected.select do |bar|
          row = stored_rows[bar[:trade_date]]
          if row.nil? || row.hfq_open.nil? || bar[:trade_date] == latest_date || row.hfq_open == bar[:hfq_open]
            true
          else
            # 已修正过：前复权 = 后复权 ÷ hfq_last（§2.4.1 常数关系，逐字段成立）
            bar[:qfq_open] = (row.hfq_open / hfq_last).round(PRICE_SCALE)
            bar[:qfq_close] = (row.hfq_close / hfq_last).round(PRICE_SCALE)
            bar[:qfq_high] = row.hfq_high && (row.hfq_high / hfq_last).round(PRICE_SCALE)
            bar[:qfq_low] = row.hfq_low && (row.hfq_low / hfq_last).round(PRICE_SCALE)
            false
          end
        end
      end

      # 用「该月逐日不复权价 × 当日因子」聚合结果覆盖事件月的两套复权价
      def apply_event_month_correction(bar, month_days, qfq_factors, hfq_factors)
        first = month_days.first
        last = month_days.last

        qfq_high = month_days.map { |d| d[:high] / factor_on(qfq_factors, d[:date]) }.max
        qfq_low = month_days.map { |d| d[:low] / factor_on(qfq_factors, d[:date]) }.min
        hfq_high = month_days.map { |d| d[:high] * factor_on(hfq_factors, d[:date]) }.max
        hfq_low = month_days.map { |d| d[:low] * factor_on(hfq_factors, d[:date]) }.min

        bar[:qfq_open] = (first[:open] / factor_on(qfq_factors, first[:date])).round(PRICE_SCALE)
        bar[:qfq_close] = (last[:close] / factor_on(qfq_factors, last[:date])).round(PRICE_SCALE)
        bar[:qfq_high] = qfq_high && qfq_high.round(PRICE_SCALE)
        bar[:qfq_low] = qfq_low && qfq_low.round(PRICE_SCALE)
        bar[:hfq_open] = (first[:open] * factor_on(hfq_factors, first[:date])).round(PRICE_SCALE)
        bar[:hfq_close] = (last[:close] * factor_on(hfq_factors, last[:date])).round(PRICE_SCALE)
        bar[:hfq_high] = hfq_high && hfq_high.round(PRICE_SCALE)
        bar[:hfq_low] = hfq_low && hfq_low.round(PRICE_SCALE)
      end

      # 取「因子事件日 <= 指定日期」中最新的一条（日线逐日取因子；事件条数很小，反向线性查找即可）
      def factor_on(factors, date)
        factors.reverse_each.find { |f| f[:date] <= date }&.fetch(:factor) || BigDecimal(1)
      end

      # ── 等差前复权偏移（qfq_offset）──
      #
      # 本站月K按新浪因子链做等比前复权，而东方财富/同花顺/腾讯用等差（减法）复权：
      #   等差前复权价 = 不复权价 − 该月末之后所有分红/送转折算金额之和
      # 两者在历史区间可差 20~30%，会让月K MACD 的临界月份红绿翻转（实测 6.5% 的股票受影响）。
      # MACD 递推改用等差序列后与用户软件同色，K 线仍展示等比价格。
      #
      # 单个事件的折算金额（与等差复权定义一致，已用 SH600803 逐月对账东财，误差 0.000）：
      #   D = 除权前一交易日收盘价 × (1 − 事件后因子 ÷ 事件前因子)

      # 把偏移写入 bars（payload 行）并同步 payload 之外的历史行；
      # 返回是否成功（有事件但日线缺失时无法精确折算，保持库内原值）
      def apply_qfq_offsets(stock, bars, qfq_factors, daily_bars)
        return false if bars.empty?

        events = dividend_events(qfq_factors, daily_bars, symbol: stock.symbol)
        if events.nil?
          carry_forward_offsets(stock, bars, qfq_factors)
          return false
        end

        offsets = offsets_by_date(bars.map { |bar| bar[:trade_date] }, events)
        bars.each { |bar| bar[:qfq_offset] = offsets[bar[:trade_date]] }

        update_older_offsets(stock, bars.first[:trade_date], events)
        true
      end

      # 日线未抓取（本期没有新除权、无需请求）时，新增的尾部月份沿用库内最新一行偏移（通常为 0）。
      # 若因子链存在库内尚未消化的新事件，则不做，等下一轮日线修正，避免写入错误偏移
      def carry_forward_offsets(stock, bars, qfq_factors)
        latest_event = qfq_factors.reject { |f| f[:date].year < 1970 }.last&.dig(:date)
        return if latest_event.nil?

        stored = stock.stock_monthly_bars.order(:trade_date).last
        return if stored.nil? || stored.qfq_offset.nil?
        return if latest_event > stored.trade_date

        bars.each do |bar|
          next unless bar[:trade_date] > stored.trade_date
          next unless bar[:qfq_offset].nil?

          bar[:qfq_offset] = stored.qfq_offset
        end
      end

      # 事件金额列表；无事件返回 []，有事件但日线缺失/取不到除权前收盘返回 nil（调用方据此跳过写入）
      def dividend_events(qfq_factors, daily_bars, symbol: nil)
        return [] if qfq_factors.size < 2

        pairs = qfq_factors.each_cons(2).select do |previous, current|
          current[:date].year >= 1970 &&
            (current[:factor].to_d / previous[:factor].to_d - 1).abs > FACTOR_EPSILON
        end
        return [] if pairs.empty?
        return nil if daily_bars.blank?

        pairs.filter_map do |previous, current|
          base = close_before(daily_bars, current[:date])
          if base.nil?
            # 事件早于日线起点（如北交所迁移股上市前的新三板期分红）：折算金额无从取得，
            # 整只跳过偏移，避免写入少算的错值；页面回落等比口径，用日志暴露以便人工复核
            Rails.logger.warn "[SinaMonthlyBar] #{symbol} 除权事件 #{current[:date]} 早于日线起点，跳过等差偏移"
            return nil
          end

          { date: current[:date], amount: base * (1 - current[:factor].to_d / previous[:factor].to_d) }
        end
      end

      # 倒序累加：{ trade_date => 该月末之后所有事件的累计折算金额 }
      def offsets_by_date(dates, events)
        offset = BigDecimal(0)
        cursor = events.size - 1
        dates.sort.reverse.each_with_object({}) do |date, result|
          while cursor >= 0 && events[cursor][:date] > date
            offset += events[cursor][:amount]
            cursor -= 1
          end
          result[date] = offset.round(PRICE_SCALE)
        end
      end

      # 除权日前一交易日收盘价（daily_bars 按日期升序）
      def close_before(daily_bars, date)
        index = daily_bars.bsearch_index { |row| row[:date] >= date }
        return daily_bars.last[:close].to_d if index.nil?
        return nil if index.zero?

        daily_bars[index - 1][:close].to_d
      end

      # payload 之外的历史行（北交所 920 回补段）不在本次月K序列内，按偏移分段批量更新
      def update_older_offsets(stock, earliest_date, events)
        older_dates = stock.stock_monthly_bars
          .where(trade_date: ...earliest_date)
          .order(:trade_date)
          .pluck(:trade_date)
        return if older_dates.empty?

        write_offsets(stock, offsets_by_date(older_dates, events))
      end

      # 按偏移取值分组批量落库（同一偏移的行合并成一条 UPDATE）
      def write_offsets(stock, offsets)
        offsets.group_by { |_date, value| value }.each do |value, pairs|
          stock.stock_monthly_bars
               .where(trade_date: pairs.map(&:first))
               .update_all(qfq_offset: value, updated_at: Time.current)
        end
      end

      # 清理与本次抓取结果「同月但日期不同」的旧行：
      # 尚未走完的当月，新浪以「当前最新交易日」为日期且月内逐日推进（09-29 → 09-30），
      # 若只 upsert 会在同一月份留下多行；跨月时上月残留的部分月行（如 08-30）
      # 与本月才拿到的真实月末行（08-31）也会并存，故按「本次覆盖到的月份」整体收敛
      def cleanup_stale_dates(stock, bars)
        new_dates = bars.map { |bar| bar[:trade_date] }
        months = new_dates.map(&:beginning_of_month).uniq.sort

        deleted = stock.stock_monthly_bars
          .where(trade_date: months.first..months.last.end_of_month)
          .where.not(trade_date: new_dates)
          .delete_all
        Rails.logger.info "[SinaMonthlyBar] #{stock.symbol} 清理同月旧行 #{deleted} 条" if deleted.positive?
      end

      # 自检：同一行必须满足 后复权收盘价 ÷ 前复权收盘价 ≡ 常数（= hfq_last）
      def verify_constant_ratio(stock, bars)
        ratios = bars.filter_map do |bar|
          next if bar[:hfq_close].blank? || bar[:qfq_close].to_d.zero?

          bar[:hfq_close] / bar[:qfq_close]
        end
        return if ratios.size < 2

        expected = ratios.first
        max_deviation = ratios.map { |ratio| ((ratio - expected) / expected).abs }.max
        return if max_deviation <= RATIO_TOLERANCE

        Rails.logger.warn "[SinaMonthlyBar] #{stock.symbol} 前后复权常数关系异常，最大相对偏差 #{max_deviation}"
      end

      def parse_trade_date(value)
        Date.parse(value.to_s)
      rescue Date::Error, ArgumentError
        nil
      end

      def to_decimal(value)
        return nil if value.nil?

        str = value.to_s.strip
        return nil if str.empty?

        BigDecimal(str)
      rescue ArgumentError
        nil
      end

      def to_integer(value)
        Integer(value.to_s.strip)
      rescue ArgumentError, TypeError
        nil
      end
    end
  end
end