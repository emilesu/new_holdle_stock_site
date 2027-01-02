# Version 2 of the internal enterprise-quality archive financial facts contract.
# Current stored records, not historical revisions or investment scoring.
class ArchiveFinancialsV2Service
  DEFAULT_HISTORY = 5
  MIN_HISTORY = 3
  MAX_HISTORY = 5
  SCHEMA_VERSION = 2

  class InvalidParameter < StandardError; end

  def initialize(stock, code:, period:, history:)
    @stock = stock
    @code = code
    @period = parse_period(period)
    @history_limit = parse_history(history)
  end

  def call
    selected = select_indicator
    return nil unless selected

    @source_as_of = selected.disclosed_at || Date.current
    # Include one more prior annual report for the site's same-basis ROE fallback.
    eligible = annual_scope.where("financial_indicators.report_date <= ?", selected.report_date)
                           .where("financial_indicators.disclosed_at IS NULL OR financial_indicators.disclosed_at <= ?", @source_as_of)
                           .order("financial_indicators.report_date DESC", "financial_indicators.id DESC")
    eligible = if @stock.market == "US"
      eligible.preload(financial_report: DataSources::UsFinancialCurrencyEvidence::ASSOCIATIONS.values)
    else
      eligible.includes(financial_report: [:income_statements, :balance_sheets, :cash_flows])
    end
    eligible = eligible.limit(@history_limit + 2).to_a
    @rows = eligible
    history = eligible.first(@history_limit).map { |indicator| snapshot(indicator) }
    return nil if history.empty?

    history.first.merge(
      schema_version: SCHEMA_VERSION,
      code: @code,
      market: @stock.market,
      trade_currency: StockDividend.home_currency(@stock.market),
      history: history,
      dividend_calendar: dividend_calendar(selected),
      data_basis: "当前数据库已入库年报记录；非历史版本库，披露日缺失时不能证明当时可得"
    )
  end

  private

  def parse_period(value)
    return nil if value.nil? || value == ""
    raise InvalidParameter, "period 必须为年份、年份年报或 YYYY-MM-DD" unless value.is_a?(String)

    if (match = value.match(/\A(\d{4})(?:年报)?\z/))
      year = match[1].to_i
      raise InvalidParameter, "period 年份无效" unless year.positive?
      return Date.new(year, 1, 1)..Date.new(year, 12, 31)
    end
    if value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      date = Date.iso8601(value)
      raise InvalidParameter, "period 日期无效" unless date.year.positive?
      return date
    end
    raise InvalidParameter, "period 必须为年份、年份年报或 YYYY-MM-DD"
  rescue Date::Error, ArgumentError
    raise InvalidParameter, "period 日期无效"
  end

  def parse_history(value)
    return DEFAULT_HISTORY if value.nil? || value == ""
    raise InvalidParameter, "history 必须是整数" unless value.is_a?(String) && value.match?(/\A\d+\z/)

    value.to_i.clamp(MIN_HISTORY, MAX_HISTORY)
  end

  def annual_scope
    FinancialIndicator.joins(:financial_report)
                      .where(financial_indicators: { stock_id: @stock.id, market: @stock.market, period_type: "annual" })
                      .where(financial_reports: { stock_id: @stock.id, market: @stock.market, period_type: "annual" })
                      .where("financial_reports.report_date = financial_indicators.report_date")
                      .where("financial_indicators.report_date <= ?", Date.current)
                      .where("financial_indicators.disclosed_at IS NULL OR financial_indicators.disclosed_at <= ?", Date.current)
  end

  def select_indicator
    scope = annual_scope
    scope = scope.where(financial_indicators: { report_date: @period }) if @period
    scope.order("financial_indicators.report_date DESC", "financial_indicators.id DESC").first
  end

  def valid_child(report, association)
    report.public_send(association).select { |row|
      row.stock_id == @stock.id && row.market == @stock.market && row.period_type == "annual" && row.report_date == report.report_date
    }.max_by(&:id)
  end

  def us_currency_evidence(report)
    @us_currency_evidence ||= {}
    @us_currency_evidence[report.id] ||= DataSources::UsFinancialCurrencyEvidence.new(report)
  end

  def currency_status(report, row = nil)
    return nil unless @stock.market == "US"
    us_currency_evidence(report).status_for(row)
  end

  def currency_for(report, row = nil)
    return currency_status(report, row)[:currency] if @stock.market == "US"
    raw(row, :currency).to_s.strip.upcase.presence || report.currency.to_s.strip.upcase.presence
  end

  def raw(row, name)
    row&.respond_to?(name) ? row.public_send(name) : nil
  end

  # Amounts and ratios are lossless decimal strings (site-derived float results
  # rounded to eight decimal places), never JSON floats, no implicit scale.
  def fact(value, unit:, caliber:, source:, currency: nil, reason: nil)
    number = value.nil? ? nil : BigDecimal(value.to_s)
    number = nil if number && !number.finite?
    {
      value: number&.to_s("F"), unit: unit, currency: currency, caliber: caliber,
      source: number.nil? ? nil : source,
      reason: number.nil? ? (reason || "源未提供/待回填") : reason
    }
  end

  def amount(row, attr, report, caliber, unit: "currency")
    # FinancialIndicator.currency is EPS-specific, not a currency assertion
    # about aggregate profit fields sourced from the indicator table.
    currency_row = row.is_a?(FinancialIndicator) && unit != "currency_per_share" ? nil : row
    result = fact(raw(row, attr), unit: unit, currency: currency_for(report, currency_row),
                  caliber: caliber, source: row&.class&.table_name)
    status = currency_status(report, currency_row)
    if status && status[:state] == "unverified"
      result[:currency_state] = status[:state]
      result[:currency_reason] = status[:reason]
    end
    result
  end

  def stored(indicator, attr, caliber)
    fact(indicator.public_send(attr), unit: "percent", caliber: caliber, source: "financial_indicators")
  end

  def derived(value, unit:, caliber:, reason: nil)
    rounded = value.nil? ? nil : BigDecimal(value.to_s).round(8)
    fact(rounded, unit: unit, caliber: caliber, source: "derived_site", reason: reason)
  end

  def currencies_conflict?(report, *rows)
    rows.compact.map { |row| currency_for(report, row) }.append(currency_for(report)).compact.uniq.length > 1
  end

  def currencies_unverified?(report, *rows)
    return false unless @stock.market == "US"
    rows.compact.any? { |row| currency_status(report, row)[:state] == "unverified" }
  end

  def site_ratio(report, *rows, unit:, caliber:, reason: nil)
    if currencies_unverified?(report, *rows)
      return derived(nil, unit: unit, caliber: caliber, reason: "美股来源币种核验失效，待人工复核")
    end
    if currencies_conflict?(report, *rows)
      return derived(nil, unit: unit, caliber: caliber, reason: "同报告科目币种明确不一致，未换算")
    end
    derived(yield, unit: unit, caliber: caliber, reason: reason)
  end

  def snapshot(indicator)
    report = indicator.financial_report
    income = valid_child(report, :income_statements)
    balance = valid_child(report, :balance_sheets)
    cash = valid_child(report, :cash_flows)
    revenue = income&.total_revenue
    profit = income&.net_income_to_shareholders
    deducted = indicator.deducted_net_profit
    profit_fact = amount(income, :net_income_to_shareholders, report, "归属于上市公司股东的净利润")
    non_recurring = if currencies_unverified?(report, income)
      fact(nil, unit: "currency", currency: nil, caliber: "归母净利−扣非归母净利",
           source: "derived_site", reason: "美股来源币种核验失效，待人工复核")
    elsif currencies_conflict?(report, income)
      fact(nil, unit: "currency", currency: nil, caliber: "归母净利−扣非归母净利",
           source: "derived_site", reason: "利润科目与年报币种明确不一致，未换算")
    else
      fact(profit && deducted ? profit - deducted : nil, unit: "currency", currency: currency_for(report, income),
           caliber: "归母净利−扣非归母净利", source: "derived_site")
    end
    fields = {
      revenue: amount(income, :total_revenue, report, "合并·营业总收入"),
      net_income: profit_fact,
      parent_net_profit: profit_fact.dup,
      deducted_net_profit: amount(indicator, :deducted_net_profit, report, "扣非归母净利润"),
      non_recurring_net: non_recurring,
      parent_net_margin: site_ratio(report, income, unit: "percent", caliber: "归母净利÷营业总收入×100") {
        profit && revenue && !revenue.zero? ? (profit / revenue * 100).round(2) : nil
      },
      roe_weighted: stored(indicator, :roe_avg, "报表加权平均ROE（归母口径）"),
      roe: roe_fact(indicator, income, balance),
      deducted_roe_weighted: stored(indicator, :deducted_roe_weighted, "扣非加权平均ROE（A股F10；未提供不推算）"),
      unlevered_roe: unlevered_fact(indicator),
      gross_margin: stored(indicator, :gross_margin, "站内报表毛利率"),
      net_profit_margin: stored(indicator, :net_sales_rate, "站内报表归母净利率"),
      asset_liab_ratio: stored(indicator, :asset_liab_ratio, "站内报表资产负债率"),
      cash_and_cash_equivalents: amount(balance, :cash_and_cash_equivalents, report, "现金及现金等价物（站内口径）"),
      total_assets: amount(balance, :total_assets, report, "合并总资产"),
      cash_to_assets_ratio: site_ratio(report, balance, unit: "percent", caliber: "现金及现金等价物÷期末总资产×100") {
        @stock.calculate_cash_to_assets_ratio(balance)
      },
      asset_turnover_ratio: site_ratio(report, income, balance, unit: "multiple", caliber: "营业总收入÷期末总资产") {
        @stock.calculate_asset_turnover_ratio(income, balance)
      },
      accounts_receivable: amount(balance, :accounts_receivable, report, "期末应收账款"),
      receivable_turnover: site_ratio(report, income, balance, unit: "multiple", caliber: "营业总收入÷期末应收账款") {
        @stock.calculate_receivable_turnover(income, balance)
      },
      avg_collection_days: site_ratio(report, income, balance, unit: "days", caliber: "365÷应收账款周转率（站内口径）") {
        @stock.calculate_avg_collection_days(income, balance)
      },
      property_plant_equipment: amount(balance, :property_plant_equipment, report, "期末固定资产"),
      fixed_asset_turnover: site_ratio(report, income, balance, unit: "multiple", caliber: "营业总收入÷期末固定资产") {
        @stock.calculate_fixed_asset_turnover(income, balance)
      },
      fixed_asset_turnover_days: site_ratio(report, income, balance, unit: "days", caliber: "365÷固定资产周转率（站内口径）") {
        @stock.calculate_fixed_asset_turnover_days(income, balance)
      },
      operating_cash_flow: amount(cash, :operating_cash_flow, report, "经营活动产生的现金流量净额"),
      cash_flow_ratio: site_ratio(report, income, cash, unit: "multiple", caliber: "经营现金流净额÷归母净利润；利润≤0或绝对值>50时不展示",
                                  reason: net_cash_missing_reason(income, cash)) {
        @stock.calculate_cash_flow_ratio(income, cash)
      },
      total_liabilities: amount(balance, :total_liabilities, report, "合并总负债"),
      parent_equity: amount(balance, :parent_equity, report, "归母净资产（不以权益合计替代）"),
      total_equity: amount(balance, :total_equity, report, "股东权益合计"),
      short_term_debt: amount(balance, :short_term_debt, report, "短期债务"),
      long_term_debt: amount(balance, :long_term_debt, report, "长期债务"),
      bond_payable: amount(balance, :bond_payable, report, "应付债券"),
      noncurrent_liab_1year: amount(balance, :noncurrent_liab_1year, report, "一年内到期的非流动负债"),
      current_assets: amount(balance, :current_assets, report, "流动资产"),
      current_liabilities: amount(balance, :current_liabilities, report, "流动负债"),
      eps_basic: amount(indicator, :basic_eps, report, "基本每股收益", unit: "currency_per_share")
    }
    payload = {
      period: @stock.period_label("annual", indicator.report_date),
      report_date: indicator.report_date.iso8601,
      disclosed_at: indicator.disclosed_at&.iso8601,
      report_currency: currency_for(report),
      fiscal_year_end_is_calendar_year_end: indicator.report_date.month == 12 && indicator.report_date.day == 31,
      fields: fields
    }
    status = currency_status(report)
    if status && status[:state] == "unverified"
      payload[:report_currency_state] = status[:state]
      payload[:report_currency_reason] = status[:reason]
    end
    payload
  end

  def net_cash_missing_reason(income, cash)
    profit = income&.net_income_to_shareholders
    return "归母净利润缺失" if profit.nil?
    return "归母净利润不大于0，净现比不适用" unless profit.positive?
    value = cash&.operating_cash_flow
    return "经营现金流缺失" if value.nil?
    return "净现比绝对值大于50，分母过小，不展示" if (value / profit).abs > 50

    nil
  end

  def roe_fact(indicator, income, balance)
    return stored(indicator, :roe_avg, "站内ROE：报表加权平均ROE（优先）") if indicator.roe_avg.present?

    caliber = "站内ROE回退：归母净利润÷平均同口径权益×100"
    return derived(nil, unit: "percent", caliber: caliber, reason: "归母净利润或有效净资产缺失") unless income && balance
    return derived(nil, unit: "percent", caliber: caliber, reason: "归母净利润缺失") if income.net_income_to_shareholders.nil?
    report = indicator.financial_report
    current_parent = @stock.parent_equity_value(balance)
    current_equity = current_parent || balance.total_equity
    return derived(nil, unit: "percent", caliber: caliber, reason: "净资产缺失或不大于0，回退ROE不适用") unless current_equity&.positive?
    if currencies_unverified?(report, income, balance)
      return derived(nil, unit: "percent", caliber: caliber, reason: "美股来源币种核验失效，待人工复核")
    end
    if currencies_conflict?(report, income, balance)
      return derived(nil, unit: "percent", caliber: caliber, reason: "同报告科目币种明确不一致，未换算")
    end

    # Same annual reporting chain; never borrow a quarter or a different report's balance.
    prior = @rows.find { |ind| ind.report_date.year == indicator.report_date.year - 1 && ind.report_date < indicator.report_date }
    prior_balance = prior && valid_child(prior.financial_report, :balance_sheets)
    prior_equity = current_parent ? @stock.parent_equity_value(prior_balance) : prior_balance&.total_equity
    current_currency = currency_for(report, balance)
    prior_currency = prior_balance && currency_for(prior.financial_report, prior_balance)
    prior_equity = nil if prior_balance && currencies_unverified?(prior.financial_report, prior_balance)
    prior_equity = nil if current_currency && prior_currency && current_currency != prior_currency
    prior_equity = nil if prior_equity&.zero?
    denominator = prior_equity ? (current_equity + prior_equity) / 2 : current_equity
    return derived(nil, unit: "percent", caliber: caliber, reason: "平均同口径权益不大于0，回退ROE不适用") unless denominator.positive?

    basis = current_parent ? "归母权益" : "股东权益合计（归母权益缺失）"
    derived(income.net_income_to_shareholders / denominator * 100, unit: "percent",
            caliber: "#{caliber}；#{basis}；#{prior_equity ? '两期平均' : '单期权益'}")
  end

  def unlevered_fact(indicator)
    flag = indicator.unlevered_roe_flag
    flag_reason = DataSources::UnleveredRoeService.flag_reason(flag)
    value = [0, 4].include?(flag) ? indicator.unlevered_roe : nil
    fact(value, unit: "percent", caliber: "无杠杆ROE·归母净利润+有息负债（口径B，站内已计算值）",
         source: "financial_indicators", reason: flag_reason).merge(flag: flag, flag_reason: flag_reason)
  end

  def dividend_calendar(selected)
    trade_currency = StockDividend.home_currency(@stock.market)
    end_year = selected.report_date.year
    end_year -= 1 unless selected.report_date == Date.new(end_year, 12, 31)
    end_year = [end_year, @source_as_of.year - 1, Date.current.year - 1].min
    years = (end_year - @history_limit + 1..end_year).select(&:positive?).reverse
    metrics = AnnualDividendMetricsService.call(@stock, years: years, as_of: @source_as_of, strict_market: true)
    rows = years.map do |year|
      row = metrics.fetch(year)
      indicator = row[:indicator]
      report = indicator&.financial_report
      eps_field = report ? amount(indicator, :basic_eps, report, "同自然年真实年报基本EPS", unit: "currency_per_share") :
        fact(nil, unit: "currency_per_share", currency: nil, caliber: "同自然年真实年报基本EPS", source: nil, reason: "当年年报基本EPS尚未披露或入库")
      {
        year: year, calendar_end: Date.new(year, 12, 31).iso8601, trade_currency: trade_currency,
        eps_report_date: indicator&.report_date&.iso8601,
        eps_disclosed_at: indicator&.disclosed_at&.iso8601,
        eps_report_currency: report && currency_for(report),
        eps_currency: report && currency_for(report, indicator),
        recorded_events: row[:recorded_events],
        fields: {
          dps: fact(row[:dps], unit: "currency_per_share", currency: trade_currency, caliber: "自然年已实施、同交易币种已解析每股现金分红；不换汇", source: "stock_dividends", reason: row[:dps].nil? ? row[:yield_reason] : nil),
          dividend_yield: fact(row[:dividend_yield], unit: "percent", caliber: "自然年每股同币种分红÷当年12月最后不复权收盘价×100", source: "annual_dividend_metrics", reason: row[:yield_reason]),
          payout_ratio: fact(row[:payout_ratio], unit: "percent", caliber: "自然年每股同币种分红÷同自然年年报基本EPS×100；非自然财年可能错位；未知币种延续站内原口径", source: "annual_dividend_metrics", reason: row[:payout_reason]),
          eps_basic: eps_field
        }
      }
    end
    {
      basis: "completed_calendar_year", cutoff_report_date: selected.report_date.iso8601,
      source_disclosed_cutoff: selected.disclosed_at&.iso8601,
      years: rows,
      note: "独立自然年分红序列，只含财报截止日以前已度过的自然年；非12月财年不并入此后同年分红。数据库不是历史版本库，未知披露日期不可证明当时可得。混币种仅统计同交易币种可比金额。"
    }
  end
end
