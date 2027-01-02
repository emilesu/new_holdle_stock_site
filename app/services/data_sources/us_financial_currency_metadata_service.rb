require "set"

module DataSources
  # Eastmoney US statement currency evidence. Historical planning is read-only.
  # An ordinary live fetch can fill *blank* currency metadata only when the
  # dedicated deployment flag has separately been authorized. No financial
  # values, report links, stock timestamps, scores or dividend caches are written.
  class UsFinancialCurrencyMetadataService
    ENABLE_FLAG = "HOLDLE_US_CURRENCY_METADATA_ENABLED".freeze
    INCOME = "RPT_USF10_FN_INCOME".freeze
    BALANCE = "RPT_USF10_FN_BALANCE".freeze
    CASHFLOW = "RPT_USSK_FN_CASHFLOW".freeze
    TABLES = [INCOME, BALANCE, CASHFLOW].freeze
    # Pin the official ISO 4217 Maintenance Agency (SIX) current list
    # 2026-09-17 and historical list 2026-01-01; historical reports may
    # legitimately carry a withdrawn code. XXX (no currency) and XTS (testing)
    # are deliberately excluded. Unknown/new codes fail closed until reviewed.
    # https://www.six-group.com/en/products-services/financial-information/market-reference-data/data-standards.html
    CURRENCIES = %w[
      ADP AED AFA AFN ALK ALL AMD ANG AOA AOK AON AOR ARA ARP ARS ARY ATS AUD AWG AYM AZM AZN
      BAD BAM BBD BDT BEC BEF BEL BGJ BGK BGL BGN BHD BIF BMD BND BOB BOP BOV BRB BRC BRE BRL
      BRN BRR BSD BTN BUK BWP BYB BYN BYR BZD CAD CDF CHC CHE CHF CHW CLF CLP CNY COP COU CRC
      CSD CSJ CSK CUC CUP CVE CYP CZK DDM DEM DJF DKK DOP DZD ECS ECV EEK EGP ERN ESA ESB ESP
      ETB EUR FIM FJD FKP FRF GBP GEK GEL GHC GHP GHS GIP GMD GNE GNF GNS GQE GRD GTQ GWE GWP
      GYD HKD HNL HRD HRK HTG HUF IDR IEP ILP ILR ILS INR IQD IRR ISJ ISK ITL JMD JOD JPY KES
      KGS KHR KMF KPW KRW KWD KYD KZT LAJ LAK LBP LKR LRD LSL LSM LTL LTT LUC LUF LUL LVL LVR
      LYD MAD MDL MGA MGF MKD MLF MMK MNT MOP MRO MRU MTL MTP MUR MVQ MVR MWK MXN MXP MXV MYR
      MZE MZM MZN NAD NGN NIC NIO NLG NOK NPR NZD OMR PAB PEH PEI PEN PES PGK PHP PKR PLN PLZ
      PTE PYG QAR RHD ROK ROL RON RSD RUB RUR RWF SAR SBD SCR SDD SDG SDP SEK SGD SHP SIT SKK
      SLE SLL SOS SRD SRG SSP STD STN SUR SVC SYP SZL THB TJR TJS TMM TMT TND TOP TPE TRL TRY
      TTD TWD TZS UAH UAK UGS UGW UGX USD USN USS UYI UYN UYP UYU UYW UZS VEB VED VEF VES VNC
      VND VUV WST XAD XAF XAG XAU XBA XBB XBC XBD XCD XCG XDR XEU XFO XFU XOF XPD XPF XPT XRE
      XSU XUA YDD YER YUD YUM YUN ZAL ZAR ZMK ZMW ZRN ZRZ ZWC ZWD ZWG ZWL ZWN ZWR
    ].freeze
    PERIOD_TYPES = %w[annual q1 h1 q3].freeze
    # Alias order deliberately mirrors the legacy financial saver: last available
    # alias is the stored value. Ordinary-shareholder and parent aliases may differ.
    ANCHORS = {
      income: {
        total_revenue: %w[营业收入 主营收入 收入总额],
        net_income_to_shareholders: %w[归属于母公司股东净利润 归属于普通股股东净利润]
      },
      balance: { total_assets: %w[总资产] },
      cash_flow: { operating_cash_flow: %w[经营活动产生的现金流量净额] },
      eps: { basic_eps: %w[基本每股收益-普通股] }
    }.freeze
    MODELS = { income: IncomeStatement, balance: BalanceSheet, cash_flow: CashFlow, eps: FinancialIndicator }.freeze
    TABLE_FOR = { income: INCOME, balance: BALANCE, cash_flow: CASHFLOW, eps: INCOME }.freeze

    def self.enabled?
      ENV[ENABLE_FLAG] == "1"
    end

    # Safe for historical review: never writes, fetches, queues or updates anything.
    # raw rows must come from the source, not a guessed currency or a stock market label.
    def self.plan(stock:, secucode:, identity_rows:, source_rows:, periods: nil)
      new(stock, secucode, identity_rows, source_rows, periods).plan
    end

    # Observed live refreshes validate previously reviewed rows but never fill a
    # pre-existing period. Only the ids actually created during this fetch may
    # receive new currency metadata. There is no historical apply entry point.
    def self.apply_after_live_fetch(stock:, secucode:, identity_rows:, source_rows:, periods:, new_report_ids:)
      return { status: :disabled, updated: 0 } unless enabled?
      return { status: :incomplete_source, updated: 0 } unless periods.is_a?(Array) && periods.any?
      unless TABLES.all? { |table| source_rows[table].is_a?(Array) && source_rows[table].any? }
        count = quarantine_after_unverified_refresh(stock: stock, periods: periods, reason: "本次币种来源分页不完整")
        return { status: :incomplete_source, updated: 0, quarantined: count }
      end
      instance = new(stock, secucode, identity_rows, source_rows, periods)
      instance.apply_live(new_report_ids.to_set)
    rescue ArgumentError
      count = quarantine_after_unverified_refresh(stock: stock, periods: periods, reason: "证券唯一身份或币种来源未核验")
      { status: :invalid_identity, updated: 0, quarantined: count }
    end

    # Invalidate BEFORE running any ordinary amount saver. A process crash,
    # incomplete source, or flag-off refresh cannot leave reviewed currency
    # attached to new amounts. If this transaction fails, the caller must stop
    # the financial refresh rather than continue with potentially stale proof.
    def self.begin_refresh(stock:, periods:, source_enabled:)
      return 0 unless stock.market == "US" && periods.is_a?(Array) && periods.any?
      allowed = periods.map { |p| [p[:report_date].to_date, p[:period_type].to_s] }.to_set
      count = 0
      FinancialReport.transaction(requires_new: true) do
        FinancialReport.where(stock_id: stock.id, market: "US", report_type: "US_ANNUAL")
                       .where(report_date: allowed.map(&:first).uniq).where.not(currency_evidence: nil).lock.order(:id).each do |report|
          next unless allowed.include?([report.report_date, report.period_type])
          proof = report.currency_evidence
          next unless proof.is_a?(Hash)
          next if proof["state"] == "quarantined"
          if source_enabled && proof["state"] == "reviewed"
            report.update_columns(currency_evidence: proof.merge("state" => "refreshing"))
          else
            # A previous interrupted or overlapping refresh is not allowed to
            # silently restore proof; a flag-off refresh requires review.
            reason = source_enabled ? "上次币种核验未完整结束或存在并发刷新" : "常规财务刷新未启用币种核验"
            report.update_columns(currency_evidence: proof.merge(
              "state" => "quarantined", "review_reason" => reason, "quarantined_at" => Time.current.iso8601
            ))
          end
          count += 1
        end
      end
      count
    end

    # A refresh without verified currency evidence (including flag-off routine
    # or legacy targeted refresh) invalidates only existing evidence. So even
    # unchanged numeric values after a source currency change cannot inherit old
    # metadata. Old all-empty rows have no evidence and perform zero writes.
    def self.quarantine_after_unverified_refresh(stock:, periods:, reason:)
      return 0 unless stock.market == "US" && periods.is_a?(Array) && periods.any?

      allowed = periods.map { |p| [p[:report_date].to_date, p[:period_type].to_s] }.to_set
      count = 0
      FinancialReport.transaction(requires_new: true) do
        FinancialReport.where(stock_id: stock.id, market: "US", report_type: "US_ANNUAL")
                       .where(report_date: allowed.map(&:first).uniq).where.not(currency_evidence: nil).lock.order(:id).each do |report|
          next unless allowed.include?([report.report_date, report.period_type])
          next unless report.currency_evidence.is_a?(Hash)
          next if report.currency_evidence["state"] == "quarantined"

          report.update_columns(currency_evidence: report.currency_evidence.merge(
            "state" => "quarantined", "review_reason" => reason, "quarantined_at" => Time.current.iso8601
          ))
          count += 1
        end
      end
      count
    end
    private_class_method :new

    def initialize(stock, secucode, identity_rows, source_rows, periods)
      @stock = stock
      @secucode = secucode.to_s.strip.upcase
      @identity_rows = identity_rows
      @rows = source_rows
      @periods = periods&.map { |p| [p[:report_date].to_date, p[:period_type].to_s] }&.to_set
    end

    def apply_live(new_report_ids)
      result = nil
      FinancialReport.transaction(requires_new: true) do
        result = plan(lock: true)
        updated = 0
        quarantined = 0
        result[:reports].each do |entry|
          report, records = @locked_records.fetch(entry[:report_id])
          if new_report_ids.include?(report.id) && !report.currency_evidence.present?
            # New reports only; an existing nonblank conflict must never be
            # overwritten, even if a caller supplied an incorrect id.
            if entry[:review_reasons].empty?
              entry[:changes].each do |change|
                model = change[:model].constantize
                relation = model.where(id: change[:record_id], currency: [nil, ""], stock_id: @stock.id,
                                       report_date: change[:report_date], period_type: change[:period_type], market: "US")
                changed = relation.update_all(currency: change[:currency])
                raise ActiveRecord::Rollback, "currency row changed concurrently" unless changed == 1
                updated += 1
              end
              report.reload
              records.each_value { |record| record&.reload }
              fields = entry[:table_evidence].to_h do |kind, evidence|
                record = records[kind]
                if evidence[:status] == "verified" && record&.currency == evidence[:currency]
                  [kind.to_s, { "state" => "verified", "currency" => evidence[:currency],
                                "fingerprint" => UsFinancialCurrencyEvidence.fingerprint(record, kind) }]
                else
                  [kind.to_s, { "state" => "blocked", "reason" => evidence[:reason] || "币种未核验" }]
                end
              end
              report.update_columns(currency_evidence: {
                "version" => UsFinancialCurrencyEvidence::VERSION, "state" => "reviewed", "identity_sha256" => @identity_sha256,
                "source_sha256" => entry[:source_sha256], "secucode" => @secucode,
                "report_currency" => entry[:verified_report_currency], "verified_at" => Time.current.iso8601, "fields" => fields
              })
            end
          elsif report.currency_evidence.present?
            view = UsFinancialCurrencyEvidence.new(report, records: records)
            next if view.quarantined?
            old = report.currency_evidence
            all_prior_match = view.existing_verified_fields.all? do |kind, field|
              symbol = kind.to_sym
              verified = entry[:table_evidence][symbol]
              record = records[symbol]
              record && record.currency == field["currency"] &&
                UsFinancialCurrencyEvidence.fingerprint(record, symbol) == field["fingerprint"] &&
                verified && verified[:status] == "verified" && verified[:currency] == field["currency"]
            end
            if old["state"] == "refreshing" && all_prior_match && entry[:review_reasons].empty? &&
               old["identity_sha256"] == @identity_sha256 && old["source_sha256"] == entry[:source_sha256]
              # The same evidence was actually re-checked. Do not fill missing
              # historical metadata or refresh an already-manually quarantined row.
              report.update_columns(currency_evidence: old.merge("state" => "reviewed"))
              next
            end

            report.update_columns(currency_evidence: old.merge(
              "state" => "quarantined", "review_reason" => "来源身份、币种或报告金额已变化，需人工复核", "quarantined_at" => Time.current.iso8601
            ))
            quarantined += 1
          end
        end
        result[:applied] = true
        result[:updated] = updated
        result[:quarantined] = quarantined
      end
      return { status: :rolled_back, updated: 0 } unless result && result[:applied]

      { status: :success, updated: result[:updated], quarantined: result[:quarantined], reports: result[:reports].size }
    end

    def plan(lock: false)
      raise ArgumentError, "only US stocks" unless @stock.market == "US"
      raise ArgumentError, "SECUCODE not linked to stock symbol" unless valid_secucode?
      raise ArgumentError, "source_rows must be a table hash" unless @rows.is_a?(Hash)

      @identity_sha256 = UsFinancialCurrencyEvidence.canonical_digest(@identity_rows)
      @locked_records = {} if lock
      scope = FinancialReport.where(stock_id: @stock.id, market: "US", report_type: "US_ANNUAL", period_type: PERIOD_TYPES)
                             .where(report_date: ..Date.current).order(:report_date, :id)
      scope = scope.lock if lock
      reports = scope.filter_map do |report|
        next if @periods && !@periods.include?([report.report_date, report.period_type])
        plan_report(report, lock: lock)
      end
      {
        symbol: @stock.symbol, secucode: @secucode, market: "US", mode: "dry_run",
        identity_sha256: @identity_sha256,
        trade_currency: StockDividend.home_currency("US"), reports: reports,
        proposed_changes: reports.sum { |report| report[:changes].size }
      }
    end

    private

    def valid_secucode?
      # Require the actual unique Eastmoney orgprofile rows for this stock, not
      # just ticker plus arbitrary exchange suffix supplied by a caller.
      return false unless @identity_rows.is_a?(Array) && @identity_rows.any?
      ticker_options = [@stock.symbol, SymbolFormat.eastmoney(@stock.symbol)].map { |s| s.to_s.upcase }
      return false unless @identity_rows.all? do |row|
        row.is_a?(Hash) && ticker_options.include?(row["SECURITY_CODE"].to_s.strip.upcase) &&
          row["SECUCODE"].to_s.strip.upcase.match?(/\A[A-Z0-9._-]+\.[A-Z0-9]+\z/)
      end
      identities = @identity_rows.map { |row| row["SECUCODE"].to_s.strip.upcase }.uniq
      identities.length == 1 && identities.first == @secucode
    end

    def explicit_period(row)
      report = row["REPORT"].to_s
      return nil unless (match = report.match(/\A\d{4}\/(FY|Q\d+)\z/))
      tag = match[1]
      case row["REPORT_TYPE"]
      when "年报" then "annual" if tag == "FY"
      when "累计季报" then {"Q3"=>"q1", "Q6"=>"h1", "Q9"=>"q3"}[tag]
      when "单季报" then "q1" if tag == "Q1"
      when "一季报" then "q1" if %w[Q1 Q3].include?(tag)
      when "中报" then "h1" if %w[Q2 Q6].include?(tag)
      when "三季报" then "q3" if %w[Q3 Q9].include?(tag)
      end
    end

    def raw_date(row)
      match = row["REPORT_DATE"].to_s.match(/\A(\d{4}-\d{2}-\d{2})(?:[ T]\d{2}:\d{2}:\d{2}(?:\.\d+)?)?\z/)
      Date.iso8601(match[1]) if match
    rescue Date::Error
      nil
    end

    def exact_decimal(value)
      return nil if value.nil? || value.is_a?(Float) || value.to_s.strip.empty?
      amount = BigDecimal(value.to_s)
      amount if amount.finite?
    rescue ArgumentError
      nil
    end

    def explicit_currency(row)
      value = row["CURRENCY_ABBR"].to_s.strip.upcase
      return nil unless CURRENCIES.include?(value)
      # If an additional recognized ISO CURRENCY was returned and contradicts
      # CURRENCY_ABBR, fail closed; its untranslated display label is not a code.
      other = row["CURRENCY"].to_s.strip.upcase
      return nil if CURRENCIES.include?(other) && other != value
      value
    end

    def period_rows(table, report)
      @indexed_rows ||= TABLES.to_h do |name|
        index = Hash.new { |h, k| h[k] = [] }
        Array(@rows[name]).each do |row|
          next unless row.is_a?(Hash) && row["SECUCODE"].to_s.strip.upcase == @secucode
          date = raw_date(row)
          type = explicit_period(row)
          index[[date, type]] << row if date && type
        end
        [name, index]
      end
      @indexed_rows.fetch(table).fetch([report.report_date, report.period_type], [])
    end

    def source_digest(report)
      table_digests = TABLES.map { |table| [table, UsFinancialCurrencyEvidence.canonical_digest(period_rows(table, report))] }
      Digest::SHA256.hexdigest(JSON.generate([@identity_sha256, table_digests]))
    end

    def exact_child(model, report, lock)
      scope = model.where(financial_report_id: report.id, stock_id: @stock.id, market: "US",
                          report_date: report.report_date, period_type: report.period_type)
      scope = scope.lock if lock
      records = scope.limit(2).to_a
      records.one? ? records.first : nil
    end

    def amount_match(rows, aliases, persisted)
      return { status: "blocked", reason: "入库金额缺失" } unless exact_decimal(persisted)
      candidates = rows.select { |row| aliases.include?(row["ITEM_NAME"]) && exact_decimal(row["AMOUNT"]) }
      return { status: "blocked", reason: "源未提供同股票/日期/期次可解析科目" } if candidates.empty?

      currencies = candidates.map { |row| explicit_currency(row) }.uniq
      return { status: "blocked", reason: "同科目来源币种缺失或冲突" } unless currencies.length == 1 && currencies.first

      # Same alias ordering as UsFetcher field_mapping, then the exact numeric
      # maximum-magnitude row in that alias (the saver preferred FY over other).
      # A tie with different amounts is ambiguous; never choose based on order.
      alias_name = aliases.reverse.find { |name| candidates.any? { |row| row["ITEM_NAME"] == name } }
      rows_for_alias = candidates.select { |row| row["ITEM_NAME"] == alias_name }
      fy = rows_for_alias.select { |row| row["REPORT"].include?("FY") }
      rows_for_alias = fy if fy.any?
      max_abs = rows_for_alias.map { |row| exact_decimal(row["AMOUNT"]).abs }.max
      winners = rows_for_alias.select { |row| exact_decimal(row["AMOUNT"]).abs == max_abs }
      amounts = winners.map { |row| exact_decimal(row["AMOUNT"]) }.uniq
      return { status: "blocked", reason: "合并科目候选金额有歧义" } unless amounts.one?
      unless amounts.first == exact_decimal(persisted)
        return { status: "blocked", reason: "已存金额与现行源选定科目不精确相等",
                 stored_amount: exact_decimal(persisted).to_s("F"), source_amount: amounts.first.to_s("F"), item: alias_name }
      end
      evidence = { status: "verified", currency: currencies.first, item: alias_name,
                   amount: amounts.first.to_s("F"), report: winners.first["REPORT"] }
      if alias_name == "归属于普通股股东净利润" &&
         candidates.any? { |row| row["ITEM_NAME"] == "归属于母公司股东净利润" && exact_decimal(row["AMOUNT"]) != amounts.first }
        evidence[:alias_note] = "源归母与普通股股东利润不同；现有入库值匹配普通股股东利润，仅核验币种，未更改金额或口径"
      end
      evidence
    end

    # The currency field describes the monetary statement anchors, not share
    # quantities or EPS. Also reject any known conflicting/unknown marker on
    # other mapped monetary source items in that same exact report.
    def monetary_rows(kind, rows)
      fetcher = Fetchers::UsFetcher
      names = case kind
              when :income then fetcher::INCOME_MAPPING.reject { |_, field| %i[basic_eps diluted_eps weighted_avg_shares diluted_avg_shares].include?(field) }.keys
              when :balance then fetcher::BALANCE_MAPPING.keys + fetcher::BALANCE_SUM_MAPPING.values.flatten
              when :cash_flow then fetcher::CASHFLOW_MAPPING.keys
              else ANCHORS[:eps][:basic_eps]
              end
      rows.select { |row| names.include?(row["ITEM_NAME"]) && exact_decimal(row["AMOUNT"]) }
    end

    def field_evidence(kind, record, report, income_record)
      return { status: "blocked", reason: "真实关联的同日同类型子表不存在或不唯一" } unless record
      rows = period_rows(TABLE_FOR.fetch(kind), report)
      anchors = ANCHORS.fetch(kind).to_h { |field, aliases| [field, amount_match(rows, aliases, record.public_send(field))] }
      if kind == :eps && income_record&.basic_eps && income_record.basic_eps != record.basic_eps
        return { status: "blocked", reason: "利润表EPS与指标表EPS不一致", anchors: anchors }
      end
      verified = anchors.values.all? { |anchor| anchor[:status] == "verified" }
      currencies = monetary_rows(kind, rows).map { |row| explicit_currency(row) }.uniq
      unless verified && currencies.length == 1 && currencies.first && anchors.values.all? { |anchor| anchor[:currency] == currencies.first }
        return { status: "blocked", reason: "锚定金额或同表来源币种未全部唯一核验", anchors: anchors }
      end
      { status: "verified", currency: currencies.first, anchors: anchors }
    end

    def fillable_currency?(value)
      value.nil? || value == ""
    end

    def change_for(record, report, currency)
      { model: record.class.name, record_id: record.id, report_date: report.report_date.iso8601,
        period_type: report.period_type, field: "currency", previous: record.currency, currency: currency }
    end

    def plan_report(report, lock:)
      records = MODELS.transform_values { |model| exact_child(model, report, lock) }
      @locked_records[report.id] = [report, records] if lock
      evidence = records.to_h { |kind, record| [kind, field_evidence(kind, record, report, records[:income])] }
      proposed = {}
      evidence.each { |kind, item| proposed[kind] = item[:currency] if item[:status] == "verified" }
      verified_all = proposed.size == MODELS.size
      consensus = proposed.values.uniq
      report_currency = consensus.first if verified_all && consensus.one?

      stale_conflicts = proposed.filter_map do |kind, currency|
        existing = records[kind].currency
        "#{kind}现有币种与来源冲突" if !fillable_currency?(existing) && existing.strip.upcase != currency
      end
      if !fillable_currency?(report.currency) && proposed.values.any? { |currency| currency != report.currency.strip.upcase }
        stale_conflicts << "既有报告币种与已核验子表冲突"
      end
      changes = []
      if stale_conflicts.empty?
        proposed.each do |kind, currency|
          changes << change_for(records[kind], report, currency) if fillable_currency?(records[kind].currency)
        end
        changes << change_for(report, report, report_currency) if report_currency && fillable_currency?(report.currency)
      end
      {
        report_id: report.id, report_date: report.report_date.iso8601, period_type: report.period_type,
        source_sha256: source_digest(report),
        existing_report_currency: report.currency, verified_report_currency: report_currency,
        table_evidence: evidence, changes: changes, review_reasons: stale_conflicts,
        mixed_report_currency: consensus.size > 1,
        differs_from_trade_currency: proposed.values.any? { |currency| currency != StockDividend.home_currency("US") },
        payout_effect: proposed[:eps].present? && proposed[:eps] != StockDividend.home_currency("US") ?
          "EPS币种不同于交易币种；现行同交易币种分红派息率应留空；不作ADS/普通股或汇率换算" : nil
      }
    end
  end
end
