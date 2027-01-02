module DataSources
  module Fetchers
    # 美股财务数据抓取器（东方财富数据源）
    # 使用 datacenter.eastmoney.com/securities/api/data/v1/get
    # 报表名: RPT_USF10_FN_INCOME / RPT_USF10_FN_BALANCE / RPT_USSK_FN_CASHFLOW
    #
    # 注意：API返回数据为分解格式（每行一个STD_ITEM_CODE+AMOUNT），
    #   同一报表日期可能存在多条同科目数据（不同合并层面或分部），
    #   需通过去重逻辑优先选择年报(FY)层面的合并数据。
    class UsFetcher < BaseFetcher
      # 利润表科目映射（东方财富API返回中文ITEM_NAME → 模型字段）
      INCOME_MAPPING = {
        "营业收入"              => :total_revenue,
        "主营收入"              => :total_revenue,
        "收入总额"              => :total_revenue,   # MKTX 等美股用此名称
        "营业成本"              => :operating_cost,
        "主营成本"              => :operating_cost,
        "毛利"                  => :gross_profit,
        "营业费用"              => :operating_expense,
        "营销费用"              => :selling_expense,
        "研发费用"              => :rd_expense,
        "一般及行政费用"         => :admin_expense,   # MKTX 等美股用此名称
        "营业利润"              => :operating_income,
        "经营溢利"              => :operating_income, # 港股风格命名
        "其他收入(支出)"        => :non_operating_income,
        "持续经营税前利润"      => :income_before_tax,
        "所得税"                => :income_tax,
        "净利润"                => :net_income,
        "持续经营净利润"        => :net_income,
        "归属于母公司股东净利润"  => :net_income_to_shareholders,
        "归属于普通股股东净利润"  => :net_income_to_shareholders,
        "基本每股收益-普通股"    => :basic_eps,
        "摊薄每股收益-普通股"    => :diluted_eps,
        "基本加权平均股数-普通股" => :weighted_avg_shares,
        "摊薄加权平均股数-普通股" => :diluted_avg_shares,
        # 东财美股「利息支出」为负数（贷方列示），计算净利息时取绝对值；
        # 「利息收入」用于还原净利息费用，与 A 股 FINANCE_EXPENSE 净额口径对齐
        "利息支出"              => :interest_expense,
        "利息收入"              => :interest_income,
        "利息收入合计"           => :interest_income, # 金融股口径，金融股会被 flag 3 剔除
      }.freeze

      # Current Eastmoney raw annual-response evidence (AAPL/AM/AMPY/BABA/KO):
      # these exact standard codes + labels distinguish total from components,
      # and parent profit from amounts available to ordinary shareholders.
      # Limited to annual income statements; no unit/currency inference.
      ANNUAL_INCOME_ANCHORS = {
        total_revenue: ["004001999", "营业收入"],
        net_income_to_shareholders: ["004015999", "归属于母公司股东净利润"]
      }.freeze

      # 资产负债表科目映射
      BALANCE_MAPPING = {
        "总资产"                     => :total_assets,
        "总负债"                     => :total_liabilities,
        "股东权益合计"               => :total_equity,
        # 归母净资产单列：无杠杆ROE 的分子是归母净利，分母必须同口径用归母净资产
        "归属于母公司股东权益"       => :parent_equity,
        "流动资产合计"               => :current_assets,
        "流动负债合计"               => :current_liabilities,
        "现金及现金等价物"           => :cash_and_cash_equivalents,
        "应收账款"                   => :accounts_receivable,
        "存货"                       => :inventory,
        "物业、厂房及设备"           => :property_plant_equipment,
        "固定资产"                   => :property_plant_equipment,  # 别名
        "留存收益"                   => :retained_earnings,
        "无形资产"                   => :intangible_assets,
        "商誉"                       => :goodwill,
        "长期投资"                   => :investments,
        "其他投资"                   => :investments,              # 别名
        "其他应收款"                 => :other_current_assets,
        "预付款项及其他应收款"        => :other_current_assets,     # MKTX 用此名称
        "其他流动资产"               => :other_current_assets,
        "其他非流动资产"             => :other_non_current_assets,
        "其他流动负债"               => :other_current_liabilities,
        "应付帐款及其他应付款"        => :other_current_liabilities, # MKTX 用此名称
        "其他非流动负债"             => :other_non_current_liabilities,
        "负债其他项目"               => :other_non_current_liabilities, # 别名
        "普通股"                     => :common_stock,
        "库存股"                     => :treasury_stock,
        "股本溢价"                   => :additional_paid_in_capital,
        "少数股东权益"               => :non_controlling_interest,
      }.freeze

      # 有息负债多科目汇总（无杠杆ROE 分母）：
      # 美股债务分散在短期债务/长期负债/本期到期部分/资本租赁/应付票据等多个科目，
      # 同一 model 字段不能直接映射（会互相覆盖），必须按科目清单求和。
      # 口径说明：Notes payable 在美股通常为有息债务（如 ORCL 长期 122B、AAPL 商业票据），
      # 与 A 股「应付票据为经营性质」不同；资本租赁债务按 US GAAP 债务化计入。
      BALANCE_SUM_MAPPING = {
        short_term_debt: [ "短期债务", "应付票据(流动)", "资本租赁债务(流动)" ],
        long_term_debt: [ "长期负债", "长期债务", "应付票据(非流动)", "资本租赁债务(非流动)" ],
        noncurrent_liab_1year: [ "长期负债(本期部分)", "长期债务(本期部分)" ]
      }.freeze

      # 现金流量表科目映射
      CASHFLOW_MAPPING = {
        "经营活动产生的现金流量净额"  => :operating_cash_flow,
        "投资活动产生的现金流量净额"  => :investing_cash_flow,
        "筹资活动产生的现金流量净额"  => :financing_cash_flow,
        "现金及现金等价物增加(减少)额" => :net_cash_change,
        "现金及现金等价物期初余额"    => :beginning_cash,
        "现金及现金等价物期末余额"    => :ending_cash,
      }.freeze

      REPORT_TYPE_CODE = "US_ANNUAL".freeze

      # 期次类型文本 → period_type（东财部分报表直接给中文标准期次）
      # 资产负债表（RPT_USF10_FN_BALANCE）用「一季报/中报/三季报」而非「单季报/累计季报」，
      # 此时 REPORT 中的 Qn 不可按月数解析（如 2026/Q1 实为 3 个月），须优先按文本判定
      PERIOD_TYPE_BY_LABEL = { "一季报" => "q1", "中报" => "h1", "三季报" => "q3" }.freeze

      def fetch_all(stock)
        @currency_metadata_rows = nil
        @currency_identity_rows = nil
        @currency_new_report_ids = nil
        @currency_source_enabled = DataSources::UsFinancialCurrencyMetadataService.enabled?
        symbol = stock.symbol
        market = stock.market

        puts "\n#{'=' * 60}"
        puts "美股财务数据: #{stock.symbol}"
        puts "#{'=' * 60}"

        # Step 1: 获取美股 SECUCODE（如 AAPL → AAPL.O）
        secucode = resolve_secucode(symbol)
        if secucode == false
          log_progress(stock, "SECUCODE", :failed, "代码来源失败，本次不入库或回退")
          return { success: false, changed: false }
        end
        unless secucode
          log_progress(stock, "SECUCODE", :failed, "无法解析美股代码")
          # 东财 orgprofile 对部分正常标的（实测 AVB/EQR/WBS 等）也返回空，
          # 若库内已有报表期次，则用库内期次走 Yahoo 回退补指标，避免这类股票指标永远为空
          return fallback_indicator_with_db_periods(stock)
        end
        puts "  SECUCODE: #{secucode}"

        # Step 2: 获取全部报告期次（年报全量 + 季报近 16 期）
        periods = fetch_report_periods(secucode)
        if periods.nil?
          log_progress(stock, "报告期次", :failed, "期次分页不完整，本次不入库或回退")
          return { success: false, changed: false }
        end
        if periods.empty?
          log_progress(stock, "报告期次", :failed, "未获取到报告期次")
          return fallback_indicator_with_db_periods(stock)
        end
        unless annual_period_baseline_complete?(stock, market, periods)
          return { success: false, changed: false }
        end
        annual_count = periods.count { |p| p[:period_type] == "annual" }
        puts "  获取到 #{periods.size} 个报告期次（其中年报 #{annual_count} 期）"

        DataSources::UsFinancialCurrencyMetadataService.begin_refresh(
          stock: stock, periods: periods, source_enabled: @currency_source_enabled
        )

        if @currency_source_enabled
          @currency_metadata_rows = {}
          @currency_new_report_ids = Set.new
          # All pre-existing report dates, even if legacy type/association was
          # wrong, are explicitly excluded from live metadata filling.
          @currency_existing_dates = existing_period_pairs(stock, market).map(&:last).to_set
          @currency_existing_dates.merge(FinancialReport.where(stock_id: stock.id, market: market).pluck(:report_date))
        end
        results = []
        results << fetch_and_save_report(stock, secucode, market, "RPT_USF10_FN_INCOME",
                                         IncomeStatement, INCOME_MAPPING, periods, "利润表")
        results << fetch_and_save_report(stock, secucode, market, "RPT_USF10_FN_BALANCE",
                                         BalanceSheet, BALANCE_MAPPING, periods, "资产负债表",
                                         sum_mapping: BALANCE_SUM_MAPPING)
        results << fetch_and_save_report(stock, secucode, market, "RPT_USSK_FN_CASHFLOW",
                                         CashFlow, CASHFLOW_MAPPING, periods, "现金流量表")
        results << fetch_and_save_indicator(stock, secucode, market, periods)

        # Metadata-only, separately enabled. Existing periods can only retain
        # or quarantine earlier evidence; they are never filled as a side effect
        # of the ordinary full-history fetch.
        begin
          if @currency_metadata_rows && results.all? { |result| %i[success skipped].include?(result[:status]) }
            metadata = DataSources::UsFinancialCurrencyMetadataService.apply_after_live_fetch(
              stock: stock, secucode: secucode, identity_rows: @currency_identity_rows,
              source_rows: @currency_metadata_rows, periods: periods, new_report_ids: @currency_new_report_ids
            )
            Rails.logger.info "[UsFetcher] #{stock.symbol} 币种元数据 #{metadata[:status]} 更新 #{metadata[:updated]}"
          else
            reason = @currency_source_enabled ? "本次完整来源核验失败" : "常规财务刷新未启用币种核验"
            DataSources::UsFinancialCurrencyMetadataService.quarantine_after_unverified_refresh(stock: stock, periods: periods, reason: reason)
          end
        rescue => e
          Rails.logger.warn "[UsFetcher] #{stock.symbol} 币种元数据未写入: #{e.class}"
          DataSources::UsFinancialCurrencyMetadataService.quarantine_after_unverified_refresh(
            stock: stock, periods: periods, reason: "本次来源核验异常"
          )
        ensure
          @currency_metadata_rows = nil
          @currency_new_report_ids = nil
          @currency_identity_rows = nil
        end

        success_count = results.count { |r| r[:status] == :success }
        fail_count = results.count { |r| r[:status] == :failed }

        puts "  [#{stock.symbol}] 统计: 成功 #{success_count} 表, 失败 #{fail_count} 表"

        # 清理不在保留期次内的历史残留记录（历史抓取未记录期次，中报/季报被标成年报）
        cleanup_stale_records(stock, market, periods) if fail_count.zero?

        # A failed sheet must not trigger cleanup or recomputation from a
        # potentially mixed refresh. Successfully completed sheets keep their
        # existing independent-save behavior; no cross-table transaction added.
        unlevered = fail_count.zero? ? DataSources::UnleveredRoeService.call(stock: stock, market: market) : { updated: 0 }
        if unlevered[:error].present?
          Rails.logger.error "[UsFetcher] #{stock.symbol} 无杠杆ROE重算失败: #{unlevered[:error]}"
          begin
            DataQualityIssue.record!(stock, "financial", "unlevered_roe_calc_error", severity: "warning",
                                     detail: { market: market, error: unlevered[:error] })
          rescue => e
            Rails.logger.error "[UsFetcher] #{stock.symbol} 无杠杆ROE异常落账失败: #{e.message}"
          end
        end
        # 指标变化不会触发 EastMoneyFinanceService 的 touch_if_changed，需自行失效详情页缓存
        stock.touch if unlevered[:updated].to_i.positive?

        # success: 是否有报表抓取失败；changed: 是否有报表数据新建/更新了记录
        { success: fail_count == 0, changed: success_count > 0 }
      end

      # 无杠杆ROE 专用回填：只重抓利润表/资产负债表以补齐新科目
      # （不抓现金流/指标、不清任期次），更新已存在期次后立即重算。
      # 供 rake unlevered_roe:backfill_us 分批调用，避免全量四表重爬。
      def backfill_unlevered_roe(stock)
        @currency_metadata_rows = nil
        @currency_new_report_ids = nil
        @currency_source_enabled = false
        secucode = resolve_secucode(stock.symbol)
        return { status: :failed, reason: "SECUCODE 来源失败", updated: 0 } if secucode == false
        unless secucode
          # 代码解析失败也要用库内已有报表重算，避免指标永远停在 nil
          calc = recompute_unlevered(stock)
          reason = [ "SECUCODE 解析失败", calc[:error] ].compact.join("; ")
          return { status: :failed, reason: reason, updated: calc[:updated] }
        end

        periods = fetch_report_periods(secucode)
        return { status: :failed, reason: "期次分页不完整", updated: 0 } if periods.nil?
        if periods.empty?
          calc = recompute_unlevered(stock)
          reason = [ "未获取到报告期次", calc[:error] ].compact.join("; ")
          return { status: :failed, reason: reason, updated: calc[:updated] }
        end

        unless annual_period_baseline_complete?(stock, stock.market, periods)
          return { status: :failed, reason: "期次遗漏已有年报", updated: 0 }
        end
        DataSources::UsFinancialCurrencyMetadataService.begin_refresh(stock: stock, periods: periods, source_enabled: false)
        results = []
        results << fetch_and_save_report(stock, secucode, stock.market, "RPT_USF10_FN_INCOME",
                                         IncomeStatement, INCOME_MAPPING, periods, "利润表")
        results << fetch_and_save_report(stock, secucode, stock.market, "RPT_USF10_FN_BALANCE",
                                         BalanceSheet, BALANCE_MAPPING, periods, "资产负债表",
                                         sum_mapping: BALANCE_SUM_MAPPING)
        DataSources::UsFinancialCurrencyMetadataService.quarantine_after_unverified_refresh(
          stock: stock, periods: periods, reason: "专项财报刷新未核验币种"
        )
        return { status: :failed, reason: "财报分页或来源失败", updated: 0 } if results.any? { |r| r[:status] == :failed }
        calc = recompute_unlevered(stock)
        # 计算异常不能被“报表抓取成功”掩盖，否则任务显示 success/updated=0
        if calc[:error].present?
          return { status: :failed, updated: calc[:updated].to_i, reason: calc[:error] }
        end

        status = results.all? { |r| r[:status] != :failed } ? :success : :failed
        { status: status, updated: calc[:updated] }
      rescue => e
        Rails.logger.error "[UsFetcher] #{stock.symbol} 无杠杆ROE回填失败: #{e.message}"
        { status: :failed, reason: e.message }
      end

      private

      # 通过查询组织信息获取美股 SECUCODE
      # 注意：东财 API 要求 SECURITY_CODE 用下划线（实测 BRK_B/AKO_A 可查，BRK.B、BRK/B 均返回空）
      def resolve_secucode(symbol)
        clean_symbol = DataSources::SymbolFormat.eastmoney(symbol)

        params = {
          reportName: "RPT_USF10_INFO_ORGPROFILE",
          columns: "SECUCODE,SECURITY_CODE,SECURITY_NAME_ABBR",
          filter: %((SECURITY_CODE="#{clean_symbol}")),
          source: "SECURITIES", client: "PC"
        }

        response = http_get(BASE_URL, params: params)
        data = secucode_response_rows(response)
        return false if data.nil?

        # 若转换后未找到，尝试原始符号（兼容东财保留点号格式的代码）；
        # 含 / 或 ^ 的代码原样查询实测必空（东财美股无此格式），跳过重试避免注定失败的请求
        if data.empty? && clean_symbol != symbol && !symbol.match?(%r{[/^]})
          params[:filter] = %((SECURITY_CODE="#{symbol}"))
          response = http_get(BASE_URL, params: params)
          data = secucode_response_rows(response)
          return false if data.nil?
        end

        # Retain actual orgprofile identity rows for the metadata path. The
        # legacy resolver retains its established behavior; metadata rejects
        # ambiguity or another symbol before considering any currency write.
        @currency_identity_rows = data if @currency_source_enabled
        data.empty? ? nil : data.first["SECUCODE"]
      rescue StandardError
        false
      end

      # Unlike the legacy extractor, absence and HTTP/malformed results must
      # have distinct outcomes. Explicit unsupported/empty responses can use
      # the established Yahoo path; a failed request cannot.
      def secucode_response_rows(response)
        return nil unless response.is_a?(Hash)
        return [] if response["success"] == false && response["code"].to_s == "9501" && response["result"].nil?
        return nil if response["success"] == false
        result = response["result"]
        return [] if response.key?("result") && result.nil? && response["success"] == true && response["code"].to_s == "0"
        return nil unless result.is_a?(Hash) && result["data"].is_a?(Array)
        data = result["data"]
        pages = strict_nonnegative_integer(result["pages"])
        count = strict_nonnegative_integer(result["count"])
        return nil if (result.key?("pages") && (pages.nil? || pages > 1)) ||
                      (result.key?("count") && count != data.size)
        return nil if data.any? && !data.all? { |row| row.is_a?(Hash) && row["SECUCODE"].is_a?(String) && row["SECUCODE"].present? }
        data
      end

      def find_or_create_financial_report(stock, **args)
        report = super
        if @currency_new_report_ids && report.previously_new_record? && !@currency_existing_dates.include?(report.report_date)
          @currency_new_report_ids << report.id
        end
        report
      end

      # 获取美股全部报告期次（年报全量 + 季报近 16 期）
      # 东财美股数据特点：
      #   - REPORT_TYPE = 年报 / 累计季报 / 单季报
      #   - REPORT = 期次标签（如 2025/FY、2026/Q9、2026/Q3）
      #   - 同一报告日期会同时返回「单季报」与「累计季报」两个变体，本系统统一采用累计口径
      #   - 财年结束日不固定（AAPL 9 月、MSFT 6 月），不能用 12-31 判定
      # 返回 [{ report_date: Date, period_type: String }, ...]，按报告日期倒序
      def fetch_report_periods(secucode)
        params = {
          reportName: "RPT_USF10_FN_INCOME",
          columns: "REPORT_DATE,REPORT,REPORT_TYPE",
          filter: %((SECUCODE="#{secucode}")),
          pageNumber: 1, pageSize: 5000,
          sortTypes: -1, sortColumns: "REPORT_DATE",
          source: "SECURITIES", client: "PC"
        }

        data = complete_result_pages(BASE_URL, params)
        return nil if data.nil?
        return [] if data.empty?

        entries = data.filter_map do |item|
          return nil unless item.is_a?(Hash)
          period_type = us_period_type(item["REPORT"], item["REPORT_TYPE"])
          next if period_type.nil? # e.g. single-quarter non-cumulative variants
          date_str = item["REPORT_DATE"].to_s.split(" ").first.to_s
          return nil if date_str.empty?
          { report_date: Date.parse(date_str), period_type: period_type }
        rescue ArgumentError
          return nil
        end
        return nil if entries.empty?

        allowed = retention_period_set(entries)
        entries.select { |e| allowed.include?([ e[:period_type], e[:report_date] ]) }
               .uniq { |e| e[:report_date] }
               .sort_by { |e| e[:report_date] }
               .reverse
      end

      # 美股期次判定
      # period_label: 期次标签（2025/FY、2026/Q9、2026/Q3）
      # type_label:   期次类型文本（年报 / 累计季报 / 单季报 / 一季报 / 中报 / 三季报）
      # 说明：累计季报的 Qn 中 n 即累计月数；单季报的 Qn 中 n 为财季序号（×3 = 月数），
      #       但只有 Q1（3 个月）本身属于累计口径，其余单季报变体一律排除
      def us_period_type(period_label, type_label)
        return nil if period_label.blank?
        return "annual" if type_label == "年报" || period_label.include?("FY")
        return PERIOD_TYPE_BY_LABEL[type_label] if PERIOD_TYPE_BY_LABEL.key?(type_label)

        n = period_label.to_s.split("/").last.to_s.delete("Q").to_i
        months = type_label == "单季报" ? n * 3 : n
        return nil if type_label == "单季报" && months != 3

        { 3 => "q1", 6 => "h1", 9 => "q3", 12 => "annual" }[months]
      end

      # 报告日期字符串 → period_type
      def period_type_map(periods)
        periods.each_with_object({}) { |p, h| h[p[:report_date].to_s] = p[:period_type] }
      end

      # 用库内已入库报表重算无杠杆ROE；成功更新时失效详情页缓存
      def recompute_unlevered(stock)
        calc = DataSources::UnleveredRoeService.call(stock: stock, market: stock.market)
        stock.touch if calc[:updated].to_i.positive?
        calc
      end

      # 多科目汇总：同一字段由多个 ITEM_NAME 相加（美股债务科目）。
      # 组件全空不写（避免把 NULL 当 0 覆盖已有值）；有任一值则求和写入。
      def apply_sum_mapping(financial_data, field_values, sum_mapping)
        sum_mapping.each do |model_field, item_names|
          values = item_names.filter_map { |name| parse_decimal(field_values[name]&.dig(:amount)) }
          financial_data[model_field] = values.sum if values.any?
        end
      end

      def parse_http_response(body, params)
        if @currency_metadata_rows && DataSources::UsFinancialCurrencyMetadataService::TABLES.include?(params[:reportName])
          # Keep legacy monetary JSON parsing/saving unchanged. Metadata compares
          # exact source decimal strings/BigDecimal, never rounded JSON Float.
          begin
            @currency_exact_page = {
              report_name: params[:reportName], page: params[:pageNumber],
              response: JSON.parse(body, decimal_class: BigDecimal)
            }
          rescue => e
            @currency_exact_page = nil
            Rails.logger.warn "[UsFetcher] 精确币种来源解析未通过: #{e.class}"
          end
        end
        super
      end

      # Validate all targeted annual income anchors before any report is
      # created/saved. Keep existing no-code paths only if available alias
      # amounts agree; their semantics remain unverified and are logged.
      # Q4 variants legitimately share dates with FY, but cannot become annual
      # values. No change to quarterly mappings or other statement fields.
      def annual_income_anchor_values(items, secucode, period_map)
        locks = {}
        annual_dates = period_map.select { |_date, type| type == "annual" }.keys
        return locks if annual_dates.empty?
        anchor_codes = ANNUAL_INCOME_ANCHORS.values.map(&:first)
        per_date = Hash.new { |hash, date| hash[date] = [] }

        items.each do |item|
          next unless item.is_a?(Hash)
          code = item["STD_ITEM_CODE"].to_s
          label = item["ITEM_NAME"]
          relevant = anchor_codes.include?(code) || ANNUAL_INCOME_ANCHORS.key?(INCOME_MAPPING[label])
          next unless relevant

          report = item["REPORT"].to_s
          type = item["REPORT_TYPE"].to_s
          annual_claim = type == "年报" || report.match?(%r{/FY\z})
          date = item["REPORT_DATE"].to_s.split(" ").first
          if annual_claim && anchor_codes.include?(code)
            begin
              raise ArgumentError unless date && Date.iso8601(date).iso8601 == date
            rescue ArgumentError
              raise ArgumentError, "年度利润表标准科目报告日期无效"
            end
          end
          next unless annual_dates.include?(date)
          next unless annual_claim # ordinary Q4 row on same day, never an annual row
          if item["SECUCODE"].present? && item["SECUCODE"] != secucode
            raise ArgumentError, "年度利润表关键科目证券身份冲突 #{date}"
          end
          if item["SECUCODE"].blank?
            Rails.logger.warn "[UsFetcher] #{secucode} #{date} 年度利润表关键科目无证券代码（未核验）"
          end
          if anchor_codes.include?(code) && !(type == "年报" && report.match?(%r{\A\d{4}/FY\z}))
            raise ArgumentError, "年度利润表标准科目报告类型冲突 #{date}"
          end
          per_date[date] << item
        end

        per_date.each do |date, rows|
          # Source fiscal labels, not the calendar year, are authoritative.
          # An exact date carrying two explicit fiscal-year labels is ambiguous
          # even if the values happen to agree.
          fiscal_labels = rows.filter_map { |row| row["REPORT"].to_s if row["REPORT"].to_s.match?(%r{\A\d{4}/FY\z}) }.uniq
          raise ArgumentError, "年度利润表关键科目财年标签冲突 #{date}" if fiscal_labels.length > 1
          # Currency only if the existing source request explicitly supplied it;
          # absence remains allowed on the legacy ordinary fetch. No metadata
          # write or unit/scale inference is performed here.
          currencies = rows.filter_map { |row| row["CURRENCY_ABBR"].presence }.uniq
          raise ArgumentError, "年度利润表关键科目币种冲突 #{date}" if currencies.length > 1
          locks[date] = {}
          ANNUAL_INCOME_ANCHORS.each do |field, (code, label)|
            canonical = rows.select { |row| row["STD_ITEM_CODE"].to_s == code }
            if canonical.any?
              unless canonical.all? { |row| row["SECUCODE"] == secucode && row["ITEM_NAME"] == label }
                raise ArgumentError, "年度利润表标准科目身份或标签冲突 #{date} #{code}"
              end
              values = canonical.map { |row| exact_income_anchor_amount(row["AMOUNT"]) }
              if values.any?(&:nil?) || values.uniq.length != 1
                raise ArgumentError, "年度利润表标准科目金额冲突 #{date} #{code}"
              end
              locks[date][field] = values.first.round(2)
            else
              aliases = rows.select { |row| INCOME_MAPPING[row["ITEM_NAME"]] == field }
              values = aliases.filter_map { |row| exact_income_anchor_amount(row["AMOUNT"]) }.uniq
              if values.length > 1
                raise ArgumentError, "年度利润表无标准科目且别名金额冲突 #{date} #{field}"
              end
              if aliases.any?
                Rails.logger.warn "[UsFetcher] #{secucode} #{date} #{field} 缺少标准科目，保留既有无冲突映射（未核验）"
              end
            end
          end
        end
        locks
      end

      def exact_income_anchor_amount(value)
        return nil if value.nil? || value.is_a?(TrueClass) || value.is_a?(FalseClass)
        parsed = BigDecimal(value.to_s)
        parsed.finite? ? parsed : nil
      rescue ArgumentError
        nil
      end

      # 通用三大报表获取与保存
      # 注意：API可能返回同一报表日期同一科目的多条记录（不同合并层面），
      # 通过 dedup 逻辑优先选择年报(FY)合并数据
      # 注意：东财API不支持REPORT_DATE IN (...)过滤，需在代码层面过滤
      def fetch_and_save_report(stock, secucode, market, report_name,
                                model_class, field_mapping, periods, statement_name,
                                sum_mapping: nil)
        params = {
          reportName: report_name,
          columns: "SECUCODE,REPORT_DATE,REPORT,REPORT_TYPE,STD_ITEM_CODE,AMOUNT,ITEM_NAME" +
            (@currency_metadata_rows ? ",CURRENCY_ABBR" : ""),
          filter: %((SECUCODE="#{secucode}")),
          pageNumber: 1, pageSize: 5000,
          sortTypes: -1,
          sortColumns: "REPORT_DATE",
          source: "SECURITIES", client: "PC"
        }

        metadata_exact_items = []
        metadata_complete = !!@currency_metadata_rows
        reset_exact_page = -> { @currency_exact_page = nil if @currency_metadata_rows }
        items = complete_result_pages(BASE_URL, params, before_page: reset_exact_page) do |response, batch, page|
          if @currency_metadata_rows
            exact = @currency_exact_page
            exact_batch = exact && exact[:report_name] == report_name && exact[:page] == page ?
              extract_data_list(exact[:response]) : []
            metadata_exact_items.concat(exact_batch)
            metadata_complete &&= exact_batch.length == batch.length &&
              exact[:response].dig("result", "count") == response.dig("result", "count")
          end
        end
        if items.nil? || items.empty?
          log_progress(stock, statement_name, :failed, items.nil? ? "分页不完整，本次不入库" : "API 无返回数据")
          return { status: :failed }
        end
        if @currency_metadata_rows && metadata_complete && metadata_exact_items.length == items.length
          @currency_metadata_rows[report_name] = metadata_exact_items
        end

        # 在代码层面过滤：仅保留保留期次内、且期次口径一致的记录
        # （同一日期会返回「单季报」与「累计季报」两个变体，只取累计口径的那一条）
        period_map = period_type_map(periods)
        annual_anchor_values = if report_name == "RPT_USF10_FN_INCOME" && model_class == IncomeStatement
          annual_income_anchor_values(items, secucode, period_map)
        else
          {}
        end
        items = items.select do |item|
          date_str = item["REPORT_DATE"].to_s.split(" ").first
          period_type = period_map[date_str]
          next false if period_type.nil?
          us_period_type(item["REPORT"], item["REPORT_TYPE"]) == period_type
        end

        # 允许的科目名 = 直接映射 + 多科目汇总组件；汇总组件不在 field_mapping 里，
        # 若只按 field_mapping 过滤会在聚合前就被丢掉（美股债务科目全部丢失）
        allowed_item_names = field_mapping.keys
        allowed_item_names += sum_mapping.values.flatten if sum_mapping

        # 按(日期, ITEM_NAME)聚合，自动去重：
        #   同一日期同一ITEM_NAME有多个值时，优先选 REPORT 含"FY"的，
        #   若都含/都不含FY则选绝对值较大的（合并数据 > 分部数据）
        grouped = {}
        items.each do |item|
          date = item["REPORT_DATE"].to_s.split(" ").first
          next unless date.present?

          item_name = item["ITEM_NAME"]
          next unless item_name.present? && allowed_item_names.include?(item_name)

          report = item["REPORT"] || ""
          amount = item["AMOUNT"]
          abs_amount = amount.to_s.to_f.abs

          grouped[date] ||= {}

          if grouped[date][item_name].nil?
            grouped[date][item_name] = { amount: amount, report: report }
          else
            existing = grouped[date][item_name]
            existing_is_fy = existing[:report].include?("FY")
            current_is_fy = report.include?("FY")

            # 优先级：FY > 非FY；同级别选绝对值大的
            if current_is_fy && !existing_is_fy
              grouped[date][item_name] = { amount: amount, report: report }
            elsif current_is_fy == existing_is_fy && abs_amount > existing[:amount].to_s.to_f.abs
              grouped[date][item_name] = { amount: amount, report: report }
            end
          end
        end

        saved_count = 0
        skipped_count = 0
        grouped.each do |date_str, field_values|
          report_date = Date.parse(date_str)
          period_type = period_map[date_str]
          financial_report = find_or_create_financial_report(
            stock, report_date: report_date, report_type: REPORT_TYPE_CODE, market: market,
            period_type: period_type
          )

          financial_data = {}
          field_mapping.each do |cn_name, model_field|
            value = parse_decimal(field_values[cn_name]&.dig(:amount))
            financial_data[model_field] = value if value
          end
          # These verified annual total/parent aliases must never be replaced by
          # later component or common-shareholder labels in the legacy map.
          financial_data.merge!(annual_anchor_values.fetch(date_str, {}))
          apply_sum_mapping(financial_data, field_values, sum_mapping) if sum_mapping

          # 处理净值字段：若股东权益合计缺失则用 总资产 - 总负债 推算
          if model_class == BalanceSheet && financial_data[:total_equity].nil?
            total_assets = financial_data[:total_assets]
            total_liabilities = financial_data[:total_liabilities]
            financial_data[:total_equity] = (total_assets && total_liabilities ? total_assets - total_liabilities : nil)
          end

          result = save_model_record(
            stock, financial_report, model_class, report_date, market, financial_data,
            period_type: period_type
          )
          case result
          when :success then saved_count += 1
          when :skipped then skipped_count += 1
          end
        end

        status = saved_count > 0 ? :success : (skipped_count > 0 ? :skipped : :failed)
        detail = saved_count > 0 ? "#{saved_count} 条" : (skipped_count > 0 ? "已存在 #{skipped_count} 条" : nil)
        log_progress(stock, statement_name, status, detail)
        { status: status, count: saved_count }
      rescue => e
        log_progress(stock, statement_name, :failed, e.message)
        { status: :failed, error: e.message }
      end

      # 指标接口分页拉取：返回全部行；无数据返回 []；页数不可信（超上限）返回 nil 作废本次拉取
      def fetch_indicator_pages(secucode, report_name)
        params = {
          reportName: report_name,
          columns: "SECUCODE,REPORT_DATE,DATE_TYPE,REPORT_TYPE,BASIC_EPS,DILUTED_EPS,ROE_AVG,ROA," \
                   "GROSS_PROFIT_RATIO,NET_PROFIT_RATIO,CURRENT_RATIO,SPEED_RATIO,DEBT_ASSET_RATIO",
          filter: %((SECUCODE="#{secucode}")),
          pageNumber: 1, pageSize: 5000,
          sortTypes: -1, sortColumns: "REPORT_DATE",
          source: "SECURITIES", client: "PC"
        }
        complete_result_pages(BASE_URL, params, allow_unsupported: true)
      end

      # 美股财务指标
      # 注意：API 的期次字段与其他报表相反——DATE_TYPE 为期次类型文本，REPORT_TYPE 为期次标签
      # 注意：API可能返回同一DATE多条记录（不同合并层面），
      # 通过按日期分组后取 BASIC_EPS 最大的记录（合并报表级别 > 分部级别）
      def fetch_and_save_indicator(stock, secucode, market, periods)
        # 分页拉取：长历史股票的指标行数可能超过单页上限（同一报告日有单季报/累计季报等多个变体），
        # 只取第一页会静默截断早期期次，与期次列表接口同理
        items = fetch_indicator_pages(secucode, "RPT_USF10_FN_GMAININDICATOR")
        if items.nil?
          log_progress(stock, "财务指标", :failed, "主指标分页不完整，不回退")
          return { status: :failed }
        end
        items = fetch_indicator_pages(secucode, "RPT_USF10_FN_IMAININDICATOR") if items.empty?
        if items.nil?
          log_progress(stock, "财务指标", :failed, "备选指标分页不完整，不回退")
          return { status: :failed }
        end
        return save_yahoo_indicator(stock, market, periods) if items.empty?

        period_map = period_type_map(periods)

        # 按日期分组，仅保留保留期次内、且口径一致的记录
        grouped = {}
        items.each do |item|
          report_date_str = item["REPORT_DATE"].to_s.split(" ").first
          next unless report_date_str.present?
          period_type = period_map[report_date_str]
          next if period_type.nil?
          next unless us_period_type(item["REPORT_TYPE"], item["DATE_TYPE"]) == period_type

          basic_eps = parse_decimal(item["BASIC_EPS"]) || BigDecimal("0")
          abs_eps = basic_eps.abs

          if grouped[report_date_str].nil? || abs_eps > grouped[report_date_str][:abs_eps]
            grouped[report_date_str] = { item: item, abs_eps: abs_eps }
          end
        end

        saved_count = 0
        skipped_count = 0
        grouped.each do |report_date_str, entry|
          next unless entry[:item]
          item = entry[:item]
          report_date = Date.parse(report_date_str)
          period_type = period_map[report_date_str]

          financial_report = find_or_create_financial_report(
            stock, report_date: report_date, report_type: REPORT_TYPE_CODE, market: market,
            period_type: period_type
          )
          financial_data = {
            report_type: REPORT_TYPE_CODE,
            basic_eps: parse_decimal(item["BASIC_EPS"]),
            diluted_eps: parse_decimal(item["DILUTED_EPS"]),
            roe_avg: parse_decimal(item["ROE_AVG"]),
            net_interest_of_ta: parse_decimal(item["ROA"]),
            gross_margin: parse_decimal(item["GROSS_PROFIT_RATIO"]),
            net_sales_rate: parse_decimal(item["NET_PROFIT_RATIO"]),
            current_ratio: parse_decimal(item["CURRENT_RATIO"]),
            quick_ratio: parse_decimal(item["SPEED_RATIO"]),
            asset_liab_ratio: parse_decimal(item["DEBT_ASSET_RATIO"]),
          }
          result = save_model_record(
            stock, financial_report, FinancialIndicator, report_date, market, financial_data,
            period_type: period_type
          )
          case result
          when :success then saved_count += 1
          when :skipped then skipped_count += 1
          end
        end

        status = saved_count > 0 ? :success : (skipped_count > 0 ? :skipped : :failed)
        detail = saved_count > 0 ? "#{saved_count} 条" : (skipped_count > 0 ? "已存在 #{skipped_count} 条" : nil)
        log_progress(stock, "财务指标", status, detail)
        { status: status, count: saved_count }
      rescue => e
        log_progress(stock, "财务指标", :failed, e.message)
        { status: :failed, error: e.message }
      end

      # 东财指标回退：Yahoo fundamentals-timeseries 补近 4 年年报指标（实测 SOFI 等约 800 只东财两接口全空）
      # 仅写入本轮期次白名单内真实存在的年报期次（按「同年同月」对齐），避免孤儿期次入库；
      # 季报不回退——东财季报指标为累计口径，Yahoo 为单季口径，跨财年累加不可靠
      def save_yahoo_indicator(stock, market, periods)
        yahoo = DataSources::YahooIndicatorService.fetch_annual(stock)
        if yahoo.empty?
          log_progress(stock, "财务指标", :failed, "东财 API 无数据，Yahoo 回退亦无数据")
          return { status: :failed }
        end

        annual_by_month = periods.select { |p| p[:period_type] == "annual" }
                                 .index_by { |p| p[:report_date].strftime("%Y-%m") }

        saved_count = 0
        skipped_count = 0
        yahoo.each do |month_key, data|
          period = annual_by_month[month_key]
          next if period.nil?

          report_date = period[:report_date]
          financial_report = find_or_create_financial_report(
            stock, report_date: report_date, report_type: REPORT_TYPE_CODE, market: market,
            period_type: "annual"
          )
          result = save_model_record(
            stock, financial_report, FinancialIndicator, report_date, market,
            data.merge(report_type: REPORT_TYPE_CODE), period_type: "annual"
          )
          case result
          when :success then saved_count += 1
          when :skipped then skipped_count += 1
          end
        end

        if @currency_metadata_rows.nil?
          DataSources::UsFinancialCurrencyMetadataService.quarantine_after_unverified_refresh(
            stock: stock, periods: periods, reason: "Yahoo指标回退未核验本期EPS币种"
          )
        end
        status = saved_count > 0 ? :success : (skipped_count > 0 ? :skipped : :failed)
        detail = status == :failed ? "Yahoo 数据与站内年报期次无一匹配" : "#{saved_count} 条（Yahoo 回退）"
        log_progress(stock, "财务指标", status, detail)
        { status: status, count: saved_count }
      rescue => e
        log_progress(stock, "财务指标", :failed, "Yahoo 回退异常: #{e.message}")
        { status: :failed, error: e.message }
      end

      # Step1/Step2 东财失败时的兜底：用库内已有年报期次走 Yahoo 指标回退
      # 适用场景（实测 AVB/EQR/WBS 等 25 只）：东财 orgprofile/期次接口对历史曾正常入库的
      # 标的也返回空，若直接 return false 其指标将永远缺失；库内有期次即可对齐 Yahoo 数据。
      # 无任何报表的标的（权证/优先股等）库内无期次可对齐，维持原失败行为返回 false。
      # 返回值语义：报表步确实失败故 success 恒为 false；指标补录成功时 changed=true 触发缓存失效
      def fallback_indicator_with_db_periods(stock)
        db_periods = FinancialReport.where(stock_id: stock.id, market: "US", period_type: "annual")
                                    .distinct.pluck(:report_date)
                                    .map { |d| { report_date: d, period_type: "annual" } }
        return false if db_periods.empty?

        DataSources::UsFinancialCurrencyMetadataService.begin_refresh(stock: stock, periods: db_periods, source_enabled: false)
        result = save_yahoo_indicator(stock, "US", db_periods)
        return false unless result[:status] == :success

        # 期次接口失败时仍用库内既有报表重算无杠杆ROE，避免这类标的指标永不刷新
        unlevered = DataSources::UnleveredRoeService.call(stock: stock, market: "US")
        stock.touch if unlevered[:updated].to_i.positive?

        { success: false, changed: true }
      end
    end
  end
end