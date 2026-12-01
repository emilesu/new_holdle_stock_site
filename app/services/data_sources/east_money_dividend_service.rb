module DataSources
  # 东财分红送转明细（数据中心 RPT_SHAREBONUS_DET）
  #
  # 返回每个已实施除权事件的「每股现金分红 + 每股送转比例」：
  #   [{ date: Date, cash: BigDecimal, share_ratio: BigDecimal }]
  # 用于按标准除权公式构造等差前复权序列（月K MACD 的递推基准）：
  #   前复权价 = (不复权价 − 每股派息) ÷ (1 + 每股送转)
  # 该公式已用 SH603725 与同花顺（12.64）、腾讯（12.68）逐分对账一致；
  # 只用新浪因子的「合并因子比」无法区分现金分红与送转，送转会被错当成减法。
  #
  # 返回值语义（调用方必须区分）：
  #   []   —— 确实没有除权事件（前复权价 = 不复权价）
  #   nil  —— 抓取/解析失败，不得当作「无事件」写入未复权价
  class EastMoneyDividendService
    BASE_URL = "https://datacenter-web.eastmoney.com/api/data/v1/get".freeze
    REPORT_NAME = "RPT_SHAREBONUS_DET".freeze
    # 单只股票的历史分红送转条数很少（最多 30 余条），一页取满
    PAGE_SIZE = 500
    TIMEOUT = 20
    RETRY_TIMES = 2
    RETRY_INTERVAL = 1

    # HTTP 非 2xx 响应（纳入重试范围）
    class RequestError < StandardError; end

    class << self
      # HTTP客户端，默认为Faraday，测试时可替换
      attr_writer :http_client

      def http_client
        @http_client || Faraday
      end

      # 库内 symbol（SH600803 / SZ000001 / BJ920982）→ 东财纯数字代码
      def security_code(symbol)
        symbol.to_s[/\d{6}/]
      end

      # 返回事件数组或 nil（失败）
      def fetch(symbol)
        code = security_code(symbol)
        if code.blank?
          Rails.logger.warn "[EastMoneyDividend] #{symbol} 无法解析出数字代码"
          return nil
        end

        first = JSON.parse(request(url(code, 1)))
        pages = first.dig("result", "pages").to_i
        rows = Array(first.dig("result", "data"))
        # 单股记录通常 <40 条（一页取满），分页兜底防止数据源调整后静默截断
        (2..pages).each do |page|
          body = JSON.parse(request(url(code, page)))
          rows.concat(Array(body.dig("result", "data")))
        end

        parse(rows)
      rescue JSON::ParserError => e
        Rails.logger.error "[EastMoneyDividend] #{symbol} 解析失败：#{e.message}"
        nil
      rescue RequestError => e
        Rails.logger.error "[EastMoneyDividend] #{symbol} 抓取失败：#{e.message}"
        nil
      end

      private

      def url(code, page)
        filter = CGI.escape(%[(SECURITY_CODE="#{code}")])
        "#{BASE_URL}?reportName=#{REPORT_NAME}&columns=ALL&filter=#{filter}" \
          "&pageNumber=#{page}&pageSize=#{PAGE_SIZE}&sortColumns=REPORT_DATE&sortTypes=-1"
      end

      # 东财字段口径：派息、送股、转增均为「每 10 股」，统一折算为每股
      def parse(rows)
        return nil unless rows.is_a?(Array)

        events = rows.filter_map do |row|
          date = parse_date(row["EX_DIVIDEND_DATE"])
          next if date.nil? # 仅有预案、尚未实施的记录没有除权日

          cash = per_share(row["PRETAX_BONUS_RMB"])
          ratio = per_share(row["SEND_IT_RATIO"]) + per_share(row["BONUS_IT_RATIO"])
          next if cash.zero? && ratio.zero?

          { date: date, cash: cash, share_ratio: ratio }
        end
        events.uniq { |event| event[:date] }.sort_by { |event| event[:date] }
      end

      def per_share(value)
        to_decimal(value) / 10
      end

      def to_decimal(value)
        return BigDecimal(0) if value.nil?

        BigDecimal(value.to_s)
      rescue ArgumentError
        BigDecimal(0)
      end

      def parse_date(value)
        return nil if value.blank?

        Date.parse(value.to_s)
      rescue Date::Error, ArgumentError
        nil
      end

      def request(url)
        retries = RETRY_TIMES
        begin
          response = http_client.get(url) do |req|
            req.headers["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"
            req.headers["Referer"] = "https://data.eastmoney.com/"
            req.options.timeout = TIMEOUT
            req.options.open_timeout = TIMEOUT
          end

          raise RequestError, "HTTP #{response.status}" unless response.success?

          response.body
        rescue Faraday::TimeoutError, Faraday::ConnectionFailed, RequestError => e
          raise if retries.zero?

          retries -= 1
          Rails.logger.warn "[EastMoneyDividend] 请求异常，重试中（剩余 #{retries} 次）：#{e.message}"
          sleep RETRY_INTERVAL
          retry
        end
      end
    end
  end
end
