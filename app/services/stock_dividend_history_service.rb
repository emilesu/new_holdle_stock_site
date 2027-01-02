# 分红历史详情页聚合：横向年份列 + 「今年已实施 / 待实施」两列的数据准备
#
# 口径（方案A：公告口径）：
#   每股现金分红 = 当年各次已实施分红按公告币种金额直接相加（当年无送转穿插时与公告完全一致）
#   股息率/派息率 = 用当年已实施同币种金额、12月不复权收盘价和同年真实年报EPS独立计算
#   币种：每股分红合计只累加与股票交易币种一致的记录（港股美元分红原币种不入合计，但仍计次数）
#   待实施 = 已公告未除权（A股/港股有预告数据；美股 Yahoo 无预告恒为空）
class StockDividendHistoryService
  # 年报列上限，与四张财务表一致（最近 20 年）
  MAX_YEARS = Stock::MAX_ANNUAL_YEARS

  class << self
    def call(stock)
      new(stock).call
    end
  end

  def initialize(stock)
    @stock = stock
    @home_currency = StockDividend.home_currency(stock.market)
  end

  def call
    implemented_cash = cash_scope.where(implemented: true)
    pending_cash = cash_scope.where(implemented: false)

    raw_implemented = @stock.stock_dividends.where(implemented: true)
    years = build_years(raw_implemented)
    metrics = AnnualDividendMetricsService.call(@stock, years: years)
    {
      years: years,
      # 历史无任何已实施事件的断档仍显示“0”（无记录），但有事件而无可用同币种金额时不能伪示0。
      dps: years.index_with { |year| metrics[year][:recorded_events].zero? ? BigDecimal("0") : metrics[year][:dps] },
      count: count_by_year(implemented_cash, years),
      plans: plans_by_year(implemented_cash, years),
      indicators: metrics,
      current_year: current_year_summary(implemented_cash),
      pending: pending_summary(pending_cash),
      empty: years.empty? && implemented_cash.none? && pending_cash.none?
    }
  end

  private

  # 有金额的事件（港股金额解析失败的行为 nil，不参与聚合）
  def cash_scope
    @stock.stock_dividends.where.not(cash_per_share: nil)
  end

  # 年报列 = 首次分红年至去年，中间断档年份保留（显示 0），最多最近 20 年
  def build_years(implemented)
    completed = implemented.where("ex_date < ?", Date.new(Date.current.year, 1, 1))
    first_year = completed.minimum("EXTRACT(YEAR FROM ex_date)")&.to_i
    return [] if first_year.nil?

    start_year = [first_year, Date.current.year - MAX_YEARS].max
    (start_year...Date.current.year).to_a
  end

  # 分红次数：所有有金额的事件（不限币种）
  def count_by_year(implemented, years)
    counts = implemented.group(year_group_sql).count
                        .transform_keys { |k| k.to_s.to_i }
    years.index_with { |y| counts[y].to_i }
  end

  # 年度方案摘要（cell title 用）：当年各次方案原文串接
  # 只取有金额的行（港股解析失败行 plan_desc 非空但 cash 为 nil，混入会令 BigDecimal("") 崩溃）
  def plans_by_year(implemented, years)
    rows = implemented.where(currency: @home_currency)
                      .where.not(plan_desc: nil)
                      .where.not(cash_per_share: nil)
                      .order(:ex_date)
                      .pluck(Arel.sql(year_group_sql), :plan_desc, :cash_per_share)
    summaries = Hash.new { |h, k| h[k] = [] }
    rows.each do |year, plan, cash|
      summaries[year.to_i] << "#{plan}（每股 #{BigDecimal(cash.to_s)}）"
    end
    years.index_with { |y| summaries[y].join("；").presence }
  end

  def current_year_summary(implemented)
    scope = implemented.where("EXTRACT(YEAR FROM ex_date) = ?", Date.current.year)
    {
      dps: BigDecimal(scope.where(currency: @home_currency).sum(:cash_per_share).to_s),
      count: scope.count
    }
  end

  def pending_summary(pending)
    {
      dps: BigDecimal(pending.where(currency: @home_currency).sum(:cash_per_share).to_s),
      count: pending.count
    }
  end

  # EXTRACT 在 PG 里 group/pluck 出的 key 可能是字符串或 BigDecimal，统一用 to_s 归一
  def year_group_sql
    "EXTRACT(YEAR FROM ex_date)"
  end
end
