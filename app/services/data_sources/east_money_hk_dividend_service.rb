module DataSources
  # 港股现金分红落库（东财 F10 RPT_HKF10_MAIN_DIVBASIC，走 EastmoneyDatacenter 公共网关）
  #
  # 该报表金额只在 PLAN_EXPLAIN 文本里（无结构化金额字段），需正则解析：
  #   每股派港币5.3元
  #   每股派美元0.1元(相当于港币0.784088元)
  #   每股派美元0.1元,每股派港元0.783194元   ← 港币/港元两种写法都出现
  # 币种策略：优先取「港币/港元」金额（与股价同币种，股息率才能直接除价）；
  #   无港币折算时退回公告原币种（如 USD），股息率行对非 HKD 年份显示 —。
  # 「未派发或宣派股息」记录不入库；已宣派但除权日未定 → ex_date 取公告日并标记待实施。
  class EastMoneyHkDividendService
    REPORT_NAME = "RPT_HKF10_MAIN_DIVBASIC".freeze
    PAGE_SIZE = 200

    # 文本中的币种金额对，如 [["美元","0.1"],["港元","0.783194"]]
    # 只保留与 StockDividend 校验一致的币种（其余币种走「解析失败」分支保留原文，不入数值列）
    CURRENCY_PATTERN = /(港币|港元|美元|人民币|加元|欧元|日元|澳元)([\d.]+)元/.freeze
    CURRENCY_MAP = {
      "港币" => "HKD", "港元" => "HKD",
      "美元" => "USD", "人民币" => "CNY"
    }.freeze
    HOME_CURRENCIES = %w[HKD CNY USD].freeze
    NO_DIVIDEND_TEXT = "未派发或宣派股息".freeze

    class << self
      # 抓取单只股票并落库
      # 返回 { total:, implemented: }；接口失败时 raise（调用方计 failed）
      def refresh(stock)
        rows = EastmoneyDatacenter.fetch_data(
          report_name: REPORT_NAME,
          columns: "ALL",
          filter: %((SECUCODE="#{stock.symbol}")),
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
          plan = row["PLAN_EXPLAIN"].to_s
          next if plan.blank? || plan.include?(NO_DIVIDEND_TEXT)

          ex_date = parse_date(row["EX_DIVIDEND_DATE"]) || parse_date(row["NOTICE_DATE"])
          next if ex_date.nil?

          cash, currency, note = parse_amount(plan)
          next if cash.nil? && note.blank? # 金额解析不出且未标记异常 → 文本里根本没有金额，跳过

          {
            ex_date: ex_date,
            cash_per_share: cash,
            currency: currency || "HKD",
            plan_desc: plan.presence,
            kind: kind_by_report_type(row["REPORT_TYPE"]),
            source: "eastmoney_hk",
            implemented: parse_date(row["EX_DIVIDEND_DATE"]).present? && parse_date(row["EX_DIVIDEND_DATE"]) <= Date.current,
            share_ratio: nil,
            note: note
          }
        end
        events.uniq { |e| e[:ex_date] }.sort_by { |e| e[:ex_date] }
      end

      # 解析方案文本金额：港币金额全量相加（方案文本可能同段列出中期+特别两笔）；
      # 无港币时退回公告原币种（仅 CNY/USD，见 HOME_CURRENCIES）
      # 返回 [cash, currency, note]；note 非空表示解析异常（金额保留原文不入数值列）
      def parse_amount(plan)
        pairs = plan.scan(CURRENCY_PATTERN)
        return [nil, nil, "金额解析失败: #{plan}"] if pairs.empty?

        hkd_pairs = pairs.select { |c, _| CURRENCY_MAP[c] == "HKD" }
        if hkd_pairs.any?
          total = hkd_pairs.reduce(BigDecimal(0)) { |acc, (_, v)| acc + BigDecimal(v) }
          [total, "HKD", nil]
        else
          c, v = pairs.first
          currency = CURRENCY_MAP[c]
          currency ? [BigDecimal(v), currency, nil] : [nil, nil, "币种不支持: #{plan}"]
        end
      rescue ArgumentError
        [nil, nil, "金额解析失败: #{plan}"]
      end

      # REPORT_TYPE：年度分配/中期分配/一季度分配/三季度分配/四季度分配/特别股息
      def kind_by_report_type(report_type)
        type = report_type.to_s
        return "special" if type.include?("特别")
        return "annual" if type.include?("年度")
        return "interim" if type.include?("中期")

        type.include?("季度") ? "quarterly" : "other"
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
