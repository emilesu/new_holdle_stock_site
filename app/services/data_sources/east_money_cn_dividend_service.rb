module DataSources
  # A股现金分红落库（东财数据中心 RPT_SHAREBONUS_DET，走 EastmoneyDatacenter 公共网关）
  #
  # 与 EastMoneyDividendService（月K MACD 复权用）同源不同用途：
  #   本服务保留方案原文/类型/送转比例，落库 stock_dividends 供详情页「分红历史」展示；
  #   MACD 服务只用每股现金+送转构造前复权参数，用完即弃。
  # 口径：公告口径（每股金额 = 东财字段 ÷10），展示时与当年公告方案完全对得上。
  # 只存现金分红：cash 与 share_ratio 均为 0 的记录（纯不分配）不入库。
  # EX_DIVIDEND_DATE 有值但晚于今天 → implemented=false（已公告待实施）。
  class EastMoneyCnDividendService
    REPORT_NAME = "RPT_SHAREBONUS_DET".freeze
    # 单股历史分红条数最多 30 余条，一页取满
    PAGE_SIZE = 500

    class << self
      # 抓取单只股票并落库
      # 返回 { total:, implemented: }；接口失败时 raise（调用方计 failed）
      def refresh(stock)
        code = stock.symbol[/\d{6}/]
        raise ArgumentError, "无法从 symbol 解析数字代码: #{stock.symbol}" if code.blank?

        rows = EastmoneyDatacenter.fetch_data(
          report_name: REPORT_NAME,
          columns: "ALL",
          filter: %((SECURITY_CODE="#{code}")),
          page_size: PAGE_SIZE,
          raise_on_failure: true
        ) || []

        events = build_events(rows)
        upsert!(stock, events)
        { total: events.size, implemented: events.count { |e| e[:implemented] } }
      end

      private

      def build_events(rows)
        events = Array(rows).filter_map do |row|
          ex_date = parse_date(row["EX_DIVIDEND_DATE"])
          cash = per_share(row["PRETAX_BONUS_RMB"])
          ratio = per_share(row["SEND_IT_RATIO"]) + per_share(row["BONUS_IT_RATIO"])
          # 未实施（无除权日）或纯不分配记录不入库
          next if ex_date.nil? || (cash.zero? && ratio.zero?)

          {
            ex_date: ex_date,
            cash_per_share: cash,
            currency: "CNY",
            plan_desc: row["IMPL_PLAN_PROFILE"].presence,
            kind: kind_by_report_month(row["REPORT_DATE"]),
            source: "eastmoney_cn",
            implemented: ex_date <= Date.current,
            share_ratio: ratio.zero? ? nil : ratio
          }
        end
        events.uniq { |e| e[:ex_date] }.sort_by { |e| e[:ex_date] }
      end

      # 东财字段口径：每 10 股 → 折算每股
      def per_share(value)
        to_decimal(value) / 10
      end

      def to_decimal(value)
        return BigDecimal(0) if value.blank?

        BigDecimal(value.to_s)
      rescue ArgumentError
        BigDecimal(0)
      end

      # 年报期次：12月→年度，6月→中期，3月/9月→季度分红（近年 A股 Q3 分红已常态化）
      def kind_by_report_month(report_date)
        date = parse_date(report_date)
        case date&.month
        when 12 then "annual"
        when 6 then "interim"
        when 3, 9 then "quarterly"
        else "other"
        end
      end

      def parse_date(value)
        return nil if value.blank?

        Date.parse(value.to_s)
      rescue Date::Error, ArgumentError
        nil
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
    end
  end
end
