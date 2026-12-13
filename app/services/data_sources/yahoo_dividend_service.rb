module DataSources
  # 美股现金分红落库（Yahoo chart events=div|split）
  #
  # Yahoo 的 dividend amount 是「拆股调整后」口径（如 AAPL 2012 年显示 0.094643，
  # 当年实际公告为 2.65 ÷ 7 ÷ 4）。为与用户核对公告的习惯一致（方案A公告口径），
  # 入库前用同一响应里的 splits 事件反算还原：
  #   当年实际每股分红 = Yahoo amount ×（该除权日之后所有拆股的 numerator/denominator 累乘）
  # Yahoo 无预告数据（events 只含已实施事件），美股待实施列恒为空。
  class YahooDividendService
    CHART_BASE_URL = "https://query1.finance.yahoo.com/v8/finance/chart".freeze
    USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36".freeze
    TIMEOUT = 15
    RETRY_TIMES = 2
    RETRY_INTERVAL = 1

    class RequestError < StandardError; end

    class << self
      attr_writer :http_client

      def http_client
        @http_client || Faraday
      end

      # 抓取单只股票并落库
      # 返回 { total:, implemented: }；接口失败时 raise（调用方计 failed）
      def refresh(stock)
        body = request(chart_url(yahoo_symbol(stock.symbol)))
        result = JSON.parse(body).dig("chart", "result", 0) || {}
        events = build_events(result)
        upsert!(stock, events)
        { total: events.size, implemented: events.count { |e| e[:implemented] } }
      end

      private

      # 库内 symbol → Yahoo 代码（与 YahooMonthlyBarService 同规则：点号/斜杠/脱字符 → 连字符）
      def yahoo_symbol(symbol)
        symbol.to_s.tr("./^", "---")
      end

      def chart_url(symbol)
        "#{CHART_BASE_URL}/#{symbol}?interval=1mo&period1=0&period2=#{Time.current.to_i}&events=div%7Csplit"
      end

      # 返回事件数组；amount<=0 与无事件均返回空数组
      def build_events(result)
        events = (result.dig("events", "dividends") || {}).values
        splits = (result.dig("events", "splits") || {}).values
                   .map { |s| { date: Time.at(s["date"]).to_date, ratio: BigDecimal(s["numerator"].to_s) / BigDecimal(s["denominator"].to_s) } }
                   .sort_by { |s| s[:date] }

        events.filter_map do |div|
          date = Time.at(div["date"]).to_date
          amount = div["amount"].to_f
          next if amount <= 0

          cash, adjusted = reverse_adjust(BigDecimal(amount.to_s), date, splits)
          {
            ex_date: date,
            cash_per_share: cash,
            currency: "USD",
            plan_desc: nil,
            kind: "quarterly",
            source: "yahoo",
            implemented: true,
            share_ratio: nil,
            note: adjusted ? "已按拆股比例反算还原当年公告口径" : nil
          }
        end.sort_by { |e| e[:ex_date] }.uniq { |e| e[:ex_date] } # 同日去重对齐 CN/HK，防同批 payload 撞唯一键
      end

      # Yahoo 调整后金额 → 当年公告口径；返回 [cash, 是否有调整]
      def reverse_adjust(amount, date, splits)
        factor = splits.select { |s| s[:date] > date }.reduce(BigDecimal(1)) { |acc, s| acc * s[:ratio] }
        adjusted = amount * factor
        [adjusted.round(6), factor != 1]
      end

      def upsert!(stock, events)
        return if events.empty?

        payload = events.map { |e| e.merge(stock_id: stock.id, updated_at: Time.current, created_at: Time.current) }
        stock.stock_dividends.upsert_all(
          payload,
          unique_by: %i[stock_id ex_date],
          update_only: %i[cash_per_share currency plan_desc kind source implemented share_ratio note updated_at],
          record_timestamps: false
        )
      end

      def request(url)
        retries = RETRY_TIMES
        begin
          response = http_client.get(url) do |req|
            req.headers["User-Agent"] = USER_AGENT
            req.options.timeout = TIMEOUT
            req.options.open_timeout = TIMEOUT
          end
          raise RequestError, "HTTP #{response.status}" unless response.success?

          response.body
        rescue Faraday::TimeoutError, Faraday::ConnectionFailed, RequestError => e
          raise if retries.zero?

          retries -= 1
          Rails.logger.warn "[YahooDividend] 请求异常，重试中（剩余 #{retries} 次）：#{e.message}"
          sleep RETRY_INTERVAL
          retry
        end
      end
    end
  end
end
