# Shared calendar-year metrics for the public dividend table and indicator backfill.
# Only completed calendar years; cash uses the existing same-trading-currency
# announcement basis, not converted foreign cash or pending/split-only events.
class AnnualDividendMetricsService
  YEAR_SQL = "EXTRACT(YEAR FROM ex_date)".freeze

  def self.call(stock, years: nil, as_of: Date.current, strict_market: false)
    new(stock, as_of: as_of, strict_market: strict_market).call(years)
  end

  def initialize(stock, as_of:, strict_market:)
    @stock = stock
    @as_of = [as_of.to_date, Date.current].min
    @strict_market = strict_market
    @currency = StockDividend.home_currency(stock.market)
  end

  def call(years)
    completed = @stock.stock_dividends.where(implemented: true).where("ex_date < ?", @as_of.beginning_of_year)
    years = (years || completed.distinct.pluck(Arel.sql(YEAR_SQL)).map(&:to_i))
            .select { |year| year.positive? && year < @as_of.year }.uniq.sort
    return {} if years.empty?

    dates = Date.new(years.first, 1, 1)..Date.new(years.last, 12, 31)
    events = completed.where(ex_date: dates)
    totals = events.where(currency: @currency).where.not(cash_per_share: nil)
                   .group(YEAR_SQL).sum(:cash_per_share).transform_keys(&:to_i)
    event_counts = events.group(YEAR_SQL).count.transform_keys(&:to_i)

    # December only: never substitute November, adjusted prices, or a prior year.
    prices = @stock.stock_monthly_bars.where(trade_date: dates)
                   .where("EXTRACT(MONTH FROM trade_date) = 12")
                   .order(:trade_date).pluck(:trade_date, :close)
                   .to_h { |date, close| [date.year, close] }

    # A real linked annual financial report, not quarter or fabricated annual row.
    # Older records may lack disclosure dates/currency; retain the established
    # EPS convention when unknown, but reject explicitly future or foreign EPS.
    indicators = FinancialIndicator.joins(:financial_report)
                                    .where(stock_id: @stock.id, period_type: "annual", report_date: dates)
                                    .where(financial_reports: { stock_id: @stock.id, period_type: "annual" })
                                    .where("financial_reports.report_date = financial_indicators.report_date")
                                    .where("financial_indicators.disclosed_at IS NULL OR financial_indicators.disclosed_at <= ?", @as_of)
    indicators = indicators.where(financial_indicators: { market: @stock.market }, financial_reports: { market: @stock.market }) if @strict_market
    indicators = if @stock.market == "US"
      # Inspect every independently stored currency, not just the report's
      # (which may legitimately be blank). Batch the exact associations used by
      # UsFinancialCurrencyEvidence so even long legacy histories stay bounded.
      indicators.preload(financial_report: DataSources::UsFinancialCurrencyEvidence::ASSOCIATIONS.values)
    else
      indicators.includes(:financial_report)
    end
    indicators = indicators.order("financial_indicators.report_date ASC", "financial_indicators.id ASC")
                           .index_by { |indicator| indicator.report_date.year }

    years.index_with do |year|
      dps = totals[year]
      price = prices[year]
      indicator = indicators[year]
      cash_reason = if dps.nil?
        event_counts[year].to_i.zero? ? "暂无当年已实施分红记录" : "无可用同交易币种分红金额（非交易币种或金额未解析）"
      elsif dps.negative?
        "当年同币种分红金额异常"
      end
      yield_reason = cash_reason || ("缺少有效的当年12月不复权收盘价" unless price&.positive?)
      payout_reason = cash_reason || payout_missing_reason(indicator)
      {
        dps: cash_reason ? nil : dps,
        recorded_events: event_counts[year].to_i,
        indicator: indicator,
        dividend_yield: yield_reason ? nil : (dps / price * 100).round(2),
        payout_ratio: payout_reason ? nil : (dps / indicator.basic_eps * 100).round(2),
        yield_reason: yield_reason,
        payout_reason: payout_reason
      }
    end
  end

  private

  def payout_missing_reason(indicator)
    return "当年年报尚未披露或入库" unless indicator
    report = indicator.financial_report
    report_currency = report.currency.to_s.strip.upcase
    if @stock.market == "US"
      evidence = DataSources::UsFinancialCurrencyEvidence.new(report)
      # Old US records with all metadata absent retain the established unknown
      # currency convention. Once evidence or a raw currency exists, invalid or
      # refreshed-unverified values cannot silently fall back to that convention.
      if evidence.metadata_present?
        eps_state = evidence.status(:eps)
        return "美股基本EPS币种未核验或已失效，待人工复核" unless eps_state[:state] == "verified"
        eps_currency = eps_state[:currency]
        if report_currency.present? && report_currency != eps_currency
          return "年报与基本EPS币种明确不同，未换算"
        end
        return "基本EPS币种与股票交易币种不同，未换算" if eps_currency != @currency
      end
    elsif report_currency.present? && report_currency != @currency
      return "年报币种与股票交易币种不同，未换算"
    end
    return "当年年报基本每股收益未披露或缺失" if indicator.basic_eps.nil?
    return "当年年报基本每股收益不大于0" unless indicator.basic_eps.positive?

    nil
  end
end
