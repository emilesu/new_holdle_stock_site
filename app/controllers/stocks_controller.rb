class StocksController < ApplicationController
  HUNDRED_MILLION = 100_000_000
  MAX_QUERY_LENGTH = 100
  AUTOCOMPLETE_LIMIT = 10
  # 对比栏滚动分批加载：每批条数，避免一次性渲染数百只同行股票
  COMPARISON_PAGE_SIZE = 30
  CACHE_EXPIRES_IN = 6.hours
  INDUSTRY_CACHE_EXPIRES_IN = 12.hours

  MONTHLY_TREND_CACHE_EXPIRES_IN = 12.hours
  MONTHLY_RANGES = %w[10y all].freeze
  MONTHLY_ADJS = %w[qfq hfq].freeze
  # 近 10 年 ≈ 120 根月K（实测 MACD 预热误差 0.05%）
  MONTHLY_RANGE_LIMIT = 120
  MACD_FAST = 12
  MACD_SLOW = 26
  MACD_SIGNAL = 9
  MACD_ROUND = 6

  before_action :set_stock, only: [:show, :indicator_detail, :monthly_trend, :industry_comparison]

  # 财务指标格式化统一走 format_value，视图单元格与弹窗接口口径一致
  helper_method :format_value, :indicator_cell_reason

  def autocomplete
    query = params[:q].to_s.squish
    
    if query.length < 1 || query.length > MAX_QUERY_LENGTH
      render json: []
      return
    end

    stocks = Stock.where(
      "(symbol ILIKE :q OR name ILIKE :q) OR pinyin_initials LIKE :prefix",
      q: "%#{Stock.sanitize_sql_like(query)}%",
      prefix: "#{Stock.sanitize_sql_like(query.upcase)}%"
    ).limit(AUTOCOMPLETE_LIMIT)
     .select(:id, :symbol, :name, :market, :exchange)
    # market 参数白名单过滤（2026-11-25 老板定：开窗观察检索仅A股；导航栏不传=全市场，行为不变）
    stocks = stocks.where(market: params[:market]) if %w[CN HK US].include?(params[:market].to_s)

    results = stocks.map do |stock|
      market_label = stock.market == 'CN' ? 'A股' : stock.market == 'HK' ? '港股' : '美股'
      {
        id: stock.id,
        symbol: stock.symbol,
        name: stock.name,
        market: stock.market,
        market_label: market_label,
        board: stock.cn_board,
        url: stock_path(stock)
      }
    end

    render json: results
  end

  def show
    @detail_financials = @stock.cached_detail_financials
    # 年报列（最多 20 年，可横向滚动）
    @financial_data_by_year = @detail_financials[:annual]
    @financial_years = @financial_data_by_year.keys.sort
    # 右侧同比两列：[去年同期同一期次, 最近一期定期报告]
    @quarter_columns = @detail_financials[:quarters]

    # 分红历史卡：横向年份列 + 今年已实施/待实施两列（详情见 StockDividendHistoryService）
    @dividend_history = StockDividendHistoryService.call(@stock)

    # 课程学员（268）及以上才享有金字塔分值排序；访客保持近五年ROE排序（原有体验）
    @is_member = member_comparison_view?

    # 次新股过滤开关：仅识别 hide，其余一律 show（与金字塔页参数约定一致）
    @new_listing = params[:new_listing] == 'hide' ? 'hide' : 'show'

    # 对比栏分批加载：首页只渲染第一批，其余由滚动触发 industry_comparison 接口
    comparison_sorted = sorted_industry_comparison_data
    @industry_comparison_data = comparison_sorted.first(COMPARISON_PAGE_SIZE)
    @comparison_has_more = comparison_sorted.size > @industry_comparison_data.size

    prepare_comparison_view_data(@industry_comparison_data)

    @radar_data = build_radar_data(@stock)

    @user_favorite = current_user&.user_favorites&.find_by(stock_id: @stock.id)

    # 金字塔警示标签（数据<5年 / 亏损年份 / 次新股），与金字塔列表口径一致
    @pyramid_tags = @stock.pyramid_tags

    # 企业质量档案入口：仅当该股存在可读（已发布/被取代未撤回）档案时展示，对全体用户可见
    @archive_profile = @stock.quality_profiles.readable.max_by(&:period_sort_key)
  end

  # 对比栏滚动分批加载：返回下一批对比项 HTML
  def industry_comparison
    @is_member = member_comparison_view?
    comparison_sorted = sorted_industry_comparison_data

    page = params[:page].to_i
    page = 1 if page < 1
    offset = (page - 1) * COMPARISON_PAGE_SIZE
    items = comparison_sorted.slice(offset, COMPARISON_PAGE_SIZE) || []
    has_more = offset + items.size < comparison_sorted.size

    prepare_comparison_view_data(items)
    html = if items.any?
      # 接口以 JSON 响应，但 partial 是 HTML，必须显式指定 formats
      render_to_string(partial: "stocks/comparison_items", formats: [:html], locals: { items: items, start_index: offset })
    else
      ""
    end

    render json: { html: html, has_more: has_more, next_page: has_more ? page + 1 : nil }
  end

  def indicator_detail
    indicator_key = params[:indicator_key].presence
    # annual：年报趋势（最多 20 年）；quarter：季报趋势（近 16 期）
    scope = params[:scope].presence_in(%w[annual quarter]) || "annual"

    unless @stock
      render json: { success: false, error: "股票不存在" }, status: :not_found
      return
    end
    
    unless indicator_key.present?
      render json: { success: false, error: "指标类型不能为空" }, status: :bad_request
      return
    end
    
    unless valid_indicator?(indicator_key)
      render json: { success: false, error: "无效的指标类型: #{indicator_key}" }, status: :bad_request
      return
    end

    # 扣非加权ROE 仅A股有数据（东财 F10），非A股市场拒绝，避免返回全空数据点+A股口径文案
    if indicator_key.to_sym == :deducted_roe_weighted && @stock.market != "CN"
      render json: { success: false, error: "该指标仅A股提供" }, status: :not_found
      return
    end
    
    # v4：固定资产周转率改为标准口径（营业收入/固定资产）并新增周转天数，
    # 该指标数值/unit/解读文案均变化，升级 key 使旧口径缓存失效
    data = Rails.cache.fetch(
      [@stock, :indicator_detail, :v4, indicator_key, scope, @stock.updated_at.to_i],
      expires_in: 6.hours
    ) do
      fetch_indicator_detail(@stock, indicator_key, scope)
    end
    
    render json: { success: true, data: data }
  end

  # 月K + MACD + 月ROE 三联图数据（免费开放，无会员门槛）
  def monthly_trend
    range = params[:range].presence_in(MONTHLY_RANGES) || "10y"
    # 默认前复权（与同花顺/东财一致），可切后复权
    adj = params[:adj].presence_in(MONTHLY_ADJS) || "qfq"

    data = Rails.cache.fetch(
      # 缓存键必须带 range 与 adj，否则切换区间/复权会命中另一口径的缓存；
      # 数据版本必须取月K自身 —— 月K写入不 touch stocks，若用 stocks.updated_at 会导致
      # 「先访问页面缓存了空结果 → 之后抓取入库 → 最长 12 小时仍返回空」
      # v3：MACD 前复权由等比改为等差（与东财同口径），旧缓存数值口径不同，必须换键
      # v4：MACD 后复权也改用等差序列（与前复权完全相同），旧的后复权缓存必须作废
      [@stock, :monthly_trend, :v4, range, adj, monthly_bars_version(@stock)],
      expires_in: MONTHLY_TREND_CACHE_EXPIRES_IN
    ) do
      fetch_monthly_trend(@stock, range, adj)
    end

    render json: { success: true }.merge(data)
  end

  private

  def valid_indicators
    [
      :roe, :roa, :gross_margin, :net_profit_margin, :eps,
      :deducted_roe_weighted, :unlevered_roe,
      :asset_liab_ratio, :asset_turnover_ratio, :net_income,
      :cash_to_assets_ratio, :receivable_turnover, :avg_collection_days,
      :fixed_asset_turnover, :fixed_asset_turnover_days, :cash_and_cash_equivalents,
      :operating_cash_flow, :investing_cash_flow, :financing_cash_flow,
      :net_cash_change, :cash_flow_ratio,
      :dividend_dps, :dividend_count, :dividend_yield, :dividend_payout
    ]
  end

  def valid_indicator?(key)
    valid_indicators.include?(key.to_sym)
  end

  def fetch_indicator_detail(stock, indicator_key, scope)
    # 分红历史 4 指标：数据源是 stock_dividends/回填字段，不走 financial_indicators 指标管线
    if DIVIDEND_INDICATOR_INFO.key?(indicator_key.to_sym)
      return fetch_dividend_detail(stock, indicator_key)
    end

    data_points = if scope == "quarter"
      # 季报：所有期次串成一条线，每点附带 period_type 供前端按类型逐点着色
      stock.recent_quarter_periods.map do |period|
        label = stock.period_label(period.period_type, period.report_date)
        data = stock.get_financial_data_by_period(period.period_type, period.report_date)
        build_data_point(label, data, indicator_key).merge(period_type: period.period_type)
      end
    else
      stock.financial_years.map do |year|
        build_data_point(year, stock.get_financial_data_by_year(year), indicator_key)
      end
    end

    info = get_indicator_info(indicator_key, stock)

    {
      stock_symbol: stock.symbol,
      stock_name: stock.name,
      indicator_key: indicator_key,
      indicator_name: info[:name],
      scope: scope,
      data_points: data_points,
      description: info[:description],
      formula: info[:formula],
      interpretation: info[:interpretation],
      unit: info[:unit]
    }
  end

  # ── 分红历史弹窗指标（详情页「分红历史」卡行点击）────────────────────
  DIVIDEND_INDICATOR_INFO = {
    dividend_dps: {
      name: "每股现金分红", unit: "元/股",
      description: "按除权日历年聚合的当年已实施现金分红合计（公告口径，币种为股票交易币种）；今年已实施与待实施列不参与趋势。",
      formula: "Σ 当年各次每股派息（美股已按拆股比例反算还原当年公告金额）"
    },
    dividend_count: {
      name: "分红次数", unit: "次",
      description: "当年实施现金分红的次数（含非交易币种的分红事件）；次数多说明回报频率稳定，如港股常见一年两次。",
      formula: "当年已实施的现金分红事件数"
    },
    dividend_yield: {
      name: "股息率", unit: "%",
      description: "按年末收盘价折算的当年分红回报率，用于横向比较持有回报；未回填的年份显示空值。",
      formula: "当年每股分红合计 ÷ 当年末不复权收盘价 × 100",
      interpretation: { good: "3% 以上：现金回报较为可观", normal: "1%~3%：常规水平", poor: "长期接近 0：回报依赖股价上涨" }
    },
    dividend_payout: {
      name: "派息率", unit: "%",
      description: "分红占盈利的比例，衡量分红可持续性；亏损年分红（EPS≤0）不计算。",
      formula: "当年每股分红合计 ÷ 当年年报基本每股收益 × 100",
      interpretation: { excellent: "30% 以下：留足再投入空间", good: "30%~70%：兼顾回报与成长", poor: "长期超过 100%：不可持续，需警惕" }
    }
  }.freeze

  def fetch_dividend_detail(stock, indicator_key)
    history = StockDividendHistoryService.call(stock)
    info = DIVIDEND_INDICATOR_INFO[indicator_key.to_sym]

    data_points = history[:years].map do |year|
      value = dividend_indicator_value(history, indicator_key, year)
      {
        label: year.to_s,
        value: value,
        formatted: format_dividend_value(value, indicator_key)
      }
    end

    {
      stock_symbol: stock.symbol,
      stock_name: stock.name,
      indicator_key: indicator_key,
      indicator_name: info[:name],
      scope: "annual",
      data_points: data_points,
      description: info[:description],
      formula: info[:formula],
      interpretation: info[:interpretation],
      unit: info[:unit]
    }
  end

  def dividend_indicator_value(history, indicator_key, year)
    case indicator_key.to_sym
    when :dividend_dps then history[:dps][year]&.to_f
    when :dividend_count then history[:count][year]
    when :dividend_yield then history[:indicators][year]&.dig(1)&.to_f
    when :dividend_payout then history[:indicators][year]&.dig(2)&.to_f
    end
  end

  def format_dividend_value(value, indicator_key)
    return "-" if value.nil?

    case indicator_key.to_sym
    when :dividend_count then value.to_i.to_s
    else format("%.2f", value)
    end
  end

  # 趋势图单点：label 为 x 轴显示文案（年报 2025 / 季报 2026中报）
  def build_data_point(label, data, indicator_key)    value = data&.[](indicator_key.to_sym)
    point = {
      label: label,
      value: value,
      formatted: format_value(value, indicator_key)
    }
    # 带状态标记的指标（如 unlevered_roe）随点透出 flag，供前端标注异常值原因
    flag = data&.[](:"#{indicator_key}_flag")
    point[:flag] = flag unless flag.nil?
    point
  end

  # 财务表单元格悬浮原因：带状态 flag 的指标（如 unlevered_roe）flag≠0 时
  # 说明 "—" 的具体语义（金融股剔除/未披露/净资产≤0）；Ruby 中 0 为真值需显式排除
  def indicator_cell_reason(data, indicator_key)
    flag = data && data[:"#{indicator_key}_flag"]
    return nil if flag.nil? || flag.to_i.zero?
    DataSources::UnleveredRoeService.flag_reason(flag)
  end

  def get_indicator_info(indicator_key, stock = nil)
    key = indicator_key.to_sym
    us = (stock || @stock)&.market == 'US'
    {
      roe: {
        name: 'ROE(净资产收益率)',
        description: 'ROE即净资产收益率，是衡量公司运用自有资本效率的核心财务指标。它反映了股东权益的收益水平，指标值越高，说明投资带来的收益越高。ROE是评估上市公司盈利能力的关键指标。',
        formula: 'ROE = 归属于母公司所有者的净利润 / 平均股东权益 × 100%',
        unit: '%',
        interpretation: {
          excellent: 'ROE > 20%：具备极佳的投资价值，公司盈利能力非常出色',
          good: '15% ≤ ROE ≤ 20%：盈利能力优秀，值得关注',
          normal: '10% ≤ ROE < 15%：盈利能力一般，需要综合评估',
          poor: 'ROE < 10%：盈利能力较弱，投资需谨慎'
        }
      },
      deducted_roe_weighted: {
        name: '扣非加权 ROE(扣非加权平均净资产收益率)',
        description: '扣非加权ROE是在加权平均净资产收益率的基础上，扣除非经常性损益（如政府补助、出售资产收益、财务费用减免等一次性损益）后计算的净资产收益率。它剔除了偶发性因素对利润的干扰，更能反映公司主营业务的真实盈利能力，是识别ROE“含金量”的关键指标。若扣非加权ROE长期显著低于ROE，说明公司利润依赖非经常性损益，盈利质量存疑。',
        formula: '扣非加权ROE = 归属于母公司股东的扣除非经常性损益后的净利润 / 加权平均净资产 × 100%',
        unit: '%',
        interpretation: {
          excellent: '扣非加权ROE > 20%：主业盈利能力出色，ROE含金量高',
          good: '15% ≤ 扣非加权ROE ≤ 20%：主业盈利能力优秀，值得关注',
          normal: '10% ≤ 扣非加权ROE < 15%：主业盈利能力一般，需结合ROE对比评估',
          poor: '扣非加权ROE < 10%：主业盈利能力较弱；若明显低于ROE，需警惕利润依赖一次性损益'
        }
      },
      unlevered_roe: {
        name: '无杠杆 ROE(Unlevered ROE)',
        description: '无杠杆ROE衡量假设公司完全不借钱时，全部股东资本（自有净资产+借入的有息负债）的真实回报。它在ROE的分母中加回有息负债、在分子中加回税后利息费用，剥掉杠杆对ROE的垫高效应，使高负债与低负债公司的盈利能力可以直接对比。若某公司ROE明显高于无杠杆ROE，说明其回报主要靠借钱放大而非经营能力，需警惕利率上行或再融资风险。银行、券商、保险等以负债为经营原料的行业不适用本指标（显示为—）。' + (us ? ' 美股口径：利息加回为净利息费用（利息支出−利息收入）；|无杠杆ROE|>100% 视为极端值，不展示。' : ''),
        formula: us ? '无杠杆ROE = (归母净利润TTM + (利息支出TTM − 利息收入TTM) × (1 − 实际税率)) ÷ (归母净资产 + 有息负债) × 100%' : '无杠杆ROE = (归母净利润TTM + 财务费用TTM × (1 − 实际税率)) ÷ (归母净资产 + 短期借款 + 长期借款 + 应付债券 + 一年内到期的非流动负债) × 100%',
        unit: '%',
        interpretation: {
          excellent: '无杠杆ROE > 15%：不靠借钱就有出色回报，盈利质量扎实',
          good: '10% ≤ 无杠杆ROE ≤ 15%：资本回报良好，对杠杆依赖有限',
          normal: '5% ≤ 无杠杆ROE < 10%：自有资本回报一般，需结合ROE判断杠杆贡献',
          poor: '无杠杆ROE < 5%：真实资本回报偏弱；若ROE明显更高，说明主要靠负债放大'
        }
      },
      roa: {
        name: 'ROA(总资产收益率)',
        description: 'ROA即总资产收益率，反映公司运用全部资产获取利润的能力。它衡量了企业资产的利用效率，是评估企业运营效率的重要指标。',
        formula: 'ROA = 归母净利润 / 总资产 × 100%',
        unit: '%',
        interpretation: {
          excellent: 'ROA > 15%：资产利用效率非常高',
          good: '10% ≤ ROA ≤ 15%：资产利用效率良好',
          normal: '5% ≤ ROA < 10%：资产利用效率一般',
          poor: 'ROA < 5%：资产利用效率较低'
        }
      },
      gross_margin: {
        name: '毛利率',
        description: '毛利率是毛利与营业收入的比率，反映了公司产品或服务的定价能力和成本控制水平。毛利率越高，说明公司在产业链中拥有更强的议价能力。',
        formula: '毛利率 = (营业收入 - 营业成本) / 营业收入 × 100%',
        unit: '%',
        interpretation: {
          excellent: '毛利率 > 60%：具备很强的定价权',
          good: '40% ≤ 毛利率 ≤ 60%：定价能力良好',
          normal: '20% ≤ 毛利率 < 40%：处于行业平均水平',
          poor: '毛利率 < 20%：毛利率较低'
        }
      },
      net_profit_margin: {
        name: '净利率',
        description: '净利率是净利润与营业收入的比率，反映了公司最终的盈利能力。它考虑了所有成本、费用和税收因素。',
        formula: '净利率 = 归属于母公司所有者的净利润 / 营业收入 × 100%',
        unit: '%',
        interpretation: {
          excellent: '净利率 > 25%：盈利能力非常强',
          good: '15% ≤ 净利率 ≤ 25%：盈利能力优秀',
          normal: '5% ≤ 净利率 < 15%：处于行业平均水平',
          poor: '净利率 < 5%：净利润率较低'
        }
      },
      eps: {
        name: 'EPS(每股收益)',
        description: 'EPS即每股收益，是衡量普通股股东每持有一股所能享有的企业净利润。它是投资者评估股票价值的重要指标之一。',
        formula: 'EPS = 归属于母公司所有者的净利润 / 加权平均在外普通股股数',
        unit: '',
        interpretation: {
          excellent: 'EPS持续增长且高于行业平均，分红潜力大',
          good: 'EPS稳定且为正，公司盈利稳健',
          normal: 'EPS波动但整体为正，需关注盈利稳定性',
          poor: 'EPS为负或持续下降，需谨慎评估'
        }
      },
      cash_flow_ratio: {
        name: '净现比(利润现金含量)',
        description: '净现比衡量经营活动产生的现金净流量与归母净利润的匹配程度，是检验利润"含金量"的核心指标。净利润是权责发生制下的账面数字，经营现金流则是实际收到的真金白银；长期健康经营的公司净现比应接近或大于1。若净现比长期显著低于1，说明利润可能停留在应收账款或存货上，甚至存在财务粉饰风险。注意：银行等金融企业因存款变动计入经营现金流，净现比数值畸高、参考意义有限。净利润为负、缺失或比值极端（分母过小）时不展示本指标。',
        formula: '净现比 = 经营活动现金流量净额 / 归母净利润',
        unit: '',
        interpretation: {
          excellent: '净现比 ≥ 1.0：利润含金量高，经营现金流覆盖净利润',
          good: '0.8 ≤ 净现比 < 1.0：利润基本有现金流支撑',
          normal: '0.5 ≤ 净现比 < 0.8：利润含金量一般，需关注应收账款变化',
          poor: '净现比 < 0.5：利润"纸面化"明显，需警惕利润质量风险'
        }
      },
      cash_to_assets_ratio: {
        name: '现金占总资产比率',
        description: '现金占总资产比率反映了公司持有的现金及现金等价物在总资产中的占比，是衡量公司流动性和财务安全性的重要指标。较高的现金比率意味着公司有较强的抗风险能力和充足的运营资金。',
        formula: '现金占总资产比率 = 现金及现金等价物 / 总资产 × 100%',
        unit: '%',
        interpretation: {
          excellent: '现金占总资产比率 ≥ 20%：现金充裕，抗风险能力强',
          good: '10% ≤ 现金占总资产比率 < 20%：现金充足，流动性良好',
          normal: '5% ≤ 现金占总资产比率 < 10%：现金水平一般',
          poor: '现金占总资产比率 < 5%：现金偏紧，需关注流动性风险'
        }
      },
      asset_liab_ratio: {
        name: '负债占总资产比率',
        description: '负债占总资产比率是衡量公司财务杠杆水平和长期偿债能力的重要指标。它反映了公司资产中有多少是通过负债融资的，是评估公司财务风险和资本结构的关键指标。',
        formula: '负债占总资产比率 = 总负债 / 总资产 × 100%',
        unit: '%',
        interpretation: {
          excellent: '负债占总资产比率 < 40%：财务风险较低，偿债能力强',
          good: '40% ≤ 负债占总资产比率 < 60%：财务结构相对稳健',
          normal: '60% ≤ 负债占总资产比率 < 80%：负债水平偏高',
          poor: '负债占总资产比率 ≥ 80%：财务风险较高，需密切关注'
        }
      },
      asset_turnover_ratio: {
        name: '总资产周转率',
        description: '总资产周转率是营业收入与平均总资产的比率，反映了公司资产运营效率。周转率越高，说明公司资产运营效率越高。',
        formula: '总资产周转率 = 营业收入 / 平均总资产',
        unit: '%',
        interpretation: {
          excellent: '总资产周转率 > 150%：资产运营效率很高',
          good: '100% ≤ 总资产周转率 ≤ 150%：资产运营效率良好',
          normal: '50% ≤ 总资产周转率 < 100%：资产运营效率一般',
          poor: '总资产周转率 < 50%：资产运营效率较低'
        }
      },
      net_income: {
        name: '净利润',
        description: '净利润是企业在一定会计期间的经营成果，是扣除所有成本、费用和税费后的剩余利润。它是衡量企业盈利能力的核心指标。',
        formula: '净利润 = 营业收入 - 营业成本 - 期间费用 - 所得税费用',
        unit: '亿元',
        interpretation: {
          excellent: '净利润持续增长，增长率高于行业平均',
          good: '净利润稳定，波动较小',
          normal: '净利润有波动但整体呈上升趋势',
          poor: '净利润持续下降或为负'
        }
      },
      operating_cash_flow: {
        name: '经营活动现金流量',
        description: '经营活动现金流量是企业在日常经营活动中产生的现金流入与流出的净额。它反映了企业主营业务产生现金的能力，是评估企业财务健康状况的关键指标。',
        formula: '经营活动现金流量 = 销售商品提供劳务收到的现金 - 购买商品接受劳务支付的现金 - 支付给职工以及为职工支付的现金 - 支付的各项税费',
        unit: '亿元',
        interpretation: {
          excellent: '经营活动现金流量持续为正且与净利润匹配',
          good: '经营活动现金流量为正，基本与净利润相当',
          normal: '经营活动现金流量有波动但整体为正',
          poor: '经营活动现金流量为负或与净利润差距较大'
        }
      },
      investing_cash_flow: {
        name: '投资活动现金流量',
        description: '投资活动现金流量是企业在投资活动中产生的现金流入与流出的净额。包括购建固定资产、无形资产和其他长期资产所支付的现金，以及处置这些资产所收到的现金。',
        formula: '投资活动现金流量 = 收回投资收到的现金 + 取得投资收益收到的现金 - 购建固定资产等支付的现金 - 投资支付的现金',
        unit: '亿元',
        interpretation: {
          excellent: '投资活动现金流量为正，说明公司正在回收投资',
          good: '投资活动现金流量为负但投资方向明确',
          normal: '投资活动现金流量有一定波动',
          poor: '投资活动现金流量大幅波动且方向不明'
        }
      },
      financing_cash_flow: {
        name: '筹资活动现金流量',
        description: '筹资活动现金流量是企业在筹资活动中产生的现金流入与流出的净额。包括吸收投资、发行股票、借款所收到的现金，以及偿还债务、支付股利所支付的现金。',
        formula: '筹资活动现金流量 = 吸收投资收到的现金 + 取得借款收到的现金 - 偿还债务支付的现金 - 分配股利利润支付的现金',
        unit: '亿元',
        interpretation: {
          excellent: '筹资活动现金流量为负，说明公司正在偿还债务或分红',
          good: '筹资活动现金流量与公司发展阶段匹配',
          normal: '筹资活动现金流量有一定波动',
          poor: '筹资活动现金流量大幅依赖外部融资'
        }
      },
      net_cash_change: {
        name: '净现金流量',
        description: '净现金流量是指一定时期内，现金及现金等价物的流入减去流出的余额。它是衡量企业现金状况变化的重要指标，反映了企业在一定时期内的现金净增加或净减少。',
        formula: '净现金流量 = 经营活动现金流量 + 投资活动现金流量 + 筹资活动现金流量',
        unit: '亿元',
        interpretation: {
          excellent: '净现金流量持续为正，现金储备充足',
          good: '净现金流量基本稳定',
          normal: '净现金流量有波动但整体可控',
          poor: '净现金流量持续为负，需关注现金状况'
        }
      },
      receivable_turnover: {
        name: '应收账款周转率(次)',
        description: '应收账款周转率是营业收入与应收账款的比率，反映了公司应收账款转化为现金的效率。周转率越高，说明公司回款速度越快，资金使用效率越高。',
        formula: '应收账款周转率 = 营业收入 / 应收账款',
        unit: '次',
        interpretation: {
          excellent: '应收账款周转率 > 10次：应收账款管理高效，回款速度快',
          good: '5次 ≤ 应收账款周转率 ≤ 10次：管理良好',
          normal: '2次 ≤ 应收账款周转率 < 5次：回款速度一般',
          poor: '应收账款周转率 < 2次：回款较慢，需关注'
        }
      },
      avg_collection_days: {
        name: '平均收现日数',
        description: '平均收现日数反映了公司从销售到收到现金所需的平均天数。天数越短，说明公司回款速度越快，资金使用效率越高。',
        formula: '平均收现日数 = 365 / (营业收入 / 应收账款)',
        unit: '天',
        interpretation: {
          excellent: '平均收现日数 < 30天：回款速度非常快',
          good: '30天 ≤ 平均收现日数 ≤ 60天：回款良好',
          normal: '60天 < 平均收现日数 ≤ 90天：回款一般',
          poor: '平均收现日数 > 90天：回款较慢'
        }
      },
      fixed_asset_turnover: {
        name: '固定资产周转率(次)',
        description: '固定资产周转率是营业收入与固定资产的比率，反映了每1元固定资产能支撑多少营业收入。周转率越高，说明固定资产利用效率越高；对应的周转天数（365 / 周转率）越短，说明固定资产创造营收所需时间越短。注意：不同行业资本密集度差异很大，该指标更适合与同行业或公司自身历史水平比较。',
        formula: '固定资产周转率 = 营业收入 / 固定资产',
        unit: '次',
        interpretation: {
          excellent: '固定资产周转率 > 2次：固定资产利用效率很高',
          good: '1次 ≤ 固定资产周转率 ≤ 2次：运营效率良好',
          normal: '0.5次 ≤ 固定资产周转率 < 1次：运营效率一般',
          poor: '固定资产周转率 < 0.5次：重资产负担较重，利用效率偏低'
        }
      },
      fixed_asset_turnover_days: {
        name: '固定资产周转天数',
        description: '固定资产周转天数反映了固定资产完成一轮对应营业收入所需的平均天数。天数越短，说明固定资产创造营收的速度越快、利用效率越高；不同行业资本密集度差异很大，该指标更适合与同行业或公司自身历史水平比较。',
        formula: '固定资产周转天数 = 365 / 固定资产周转率',
        unit: '天',
        interpretation: {
          excellent: '固定资产周转天数 < 183天：固定资产利用效率很高',
          good: '183天 ≤ 固定资产周转天数 ≤ 365天：运营效率良好',
          normal: '365天 < 固定资产周转天数 ≤ 730天：运营效率一般',
          poor: '固定资产周转天数 > 730天：重资产负担较重，利用效率偏低'
        }
      },
      cash_and_cash_equivalents: {
        name: '现金及现金等价物',
        description: '现金及现金等价物是指公司持有的货币资金以及短期内（通常三个月内）可以转换为已知金额现金的金融资产。它是衡量公司流动性最直接的指标。',
        formula: '资产负债表中的现金及现金等价物科目',
        unit: '亿元',
        interpretation: {
          excellent: '现金储备充足，能覆盖短期债务和运营需求',
          good: '现金状况良好，基本满足日常运营需要',
          normal: '现金水平一般，需关注短期偿债能力',
          poor: '现金储备不足，可能存在流动性风险'
        }
      },
    }[key] || { name: indicator_key.humanize, description: '暂无说明', formula: '暂无公式', unit: '%', interpretation: {} }
  end

  def format_value(value, indicator_key)
    return '-' unless value.present?
    value = value.to_f if value.is_a?(String)
    
    case indicator_key.to_sym
    when :eps
      "%.2f" % value
    when :net_income, :operating_cash_flow, :investing_cash_flow, :financing_cash_flow, :net_cash_change, :cash_and_cash_equivalents
      "%.2f" % (value / HUNDRED_MILLION)
    when :receivable_turnover, :fixed_asset_turnover, :cash_flow_ratio
      "%.2f" % value
    when :avg_collection_days, :fixed_asset_turnover_days
      "%.0f 天" % value
    when :asset_turnover_ratio
      "%.2f%%" % (value * 100)
    else
      # 所有百分比指标（包括ROE, ROA, gross_margin, net_profit_margin等）
      # 已经在 Stock 模型的 calculate_* 方法中处理为正确的百分比值
      "%.2f%%" % value
    end
  end

  def member_comparison_view?
    user_signed_in? && current_user.content_tier >= User::TIER_STUDENT
  end

  def build_radar_data(stock)
    values = stock.radar_dim_scores.presence || {}
    {
      values: values,
      name: stock.name,
      display_name: stock.display_name_for_comparison
    }
  end

  # 对比栏候选（缓存）：同市场、同板块、已有雷达数据；不按金字塔分/ROE 阈值过滤
  def industry_comparison_candidates
    Rails.cache.fetch(
      # v3：取消金字塔分与 ROE 门槛，全部有雷达数据的同行股票参与对比
      [:industry_comparison, "v3", @stock.sector, @stock.market, Date.current].join('/'),
      expires_in: INDUSTRY_CACHE_EXPIRES_IN
    ) do
      sector_stocks = Stock.where(sector: @stock.sector, market: @stock.market)
        .where.not(radar_dim_scores: nil)
        # listing_date 用于 pyramid_tags 次新股判断，必须包含在 select 中
        .select(:id, :symbol, :name, :market, :exchange, :radar_dim_scores, :pyramid_total_score, :listing_date)
        .to_a

      sector_stocks.map do |stock|
        {
          stock: stock,
          roe_average: stock.radar_dim_scores&.dig('roe'),
          pyramid_score: stock.pyramid_total_score
        }
      end
    end
  end

  # 按当前用户身份排序并标记当前股票；无对应分值的排最后
  def sorted_industry_comparison_data
    candidates = industry_comparison_candidates

    # 次新股过滤（new_listing=hide）：剔除同行候选中的次新股；
    # 当前股票豁免——被过滤后由下方追加逻辑放回列表末尾，保证用户始终能看到正在查看的股票
    if params[:new_listing] == 'hide'
      candidates = candidates.reject { |item| item[:stock].new_listing? }
    end

    sorted = if @is_member
      candidates.sort_by { |item| [item[:pyramid_score].nil? ? 1 : 0, -item[:pyramid_score].to_i, -item[:stock].id] }
    else
      candidates.sort_by do |item|
        roe = item[:roe_average]
        [roe.nil? ? 1 : 0, -roe.to_f, -item[:stock].id]
      end
    end

    sorted = sorted.map { |item| item.merge(is_current_stock: item[:stock].id == @stock.id) }

    # 当前股票不在候选（如缺少雷达数据）且自身有雷达数据时追加到末尾
    unless sorted.any? { |item| item[:is_current_stock] }
      if @stock.radar_dim_scores.present?
        sorted << {
          stock: @stock,
          roe_average: @stock.radar_dim_scores&.dig('roe'),
          pyramid_score: @stock.pyramid_total_score,
          is_current_stock: true
        }
      end
    end

    sorted
  end

  # 当前批次渲染所需标签、收藏、雷达与市场主题色（首页与分页接口共用）
  def prepare_comparison_view_data(items)
    stocks = items.map { |item| item[:stock] }
    Stock.preload_pyramid_financials(stocks)
    @comparison_tags = Stock.pyramid_tags_for(stocks)
    @favorite_stock_ids = favorite_stock_ids(stocks)
    @comparison_radar_data = build_comparison_radar_data(items)
    @market_badge_bg = helpers.market_badge_class(@stock.market)
    @market_text_color = case @stock.market
                         when 'CN' then 'text-green-600'
                         when 'HK' then 'text-amber-600'
                         else 'text-blue-600'
                         end
  end

  def build_comparison_radar_data(items)
    return {} if items.blank?

    items.each_with_object({}) do |item, hash|
      stock = item[:stock]
      values = stock.radar_dim_scores.presence || {}
      hash[stock.symbol] = {
        values: values,
        name: stock.name,
        display_name: stock.display_name_for_comparison
      }
    end
  end

  # 月K数据版本：用该股月K的最新写入时间作缓存版本
  # （月K写入不 touch stocks，不能复用 stocks.updated_at，否则数据变了缓存不变）
  def monthly_bars_version(stock)
    stock.stock_monthly_bars.maximum(:updated_at)&.to_i || 0
  end

  # 月K三联图数据
  # 关键点：MACD 必须用「库内全部历史」算完再按区间切片（预热不足会失真）。
  # K线：前复权用等差（减法）口径，与东方财富/同花顺/腾讯一致；后复权保持等比。
  # MACD：两种复权视图都用等差序列（见 compute_trend_macd），切换复权不改变红绿。
  def fetch_monthly_trend(stock, range, adj)
    all_bars = stock.stock_monthly_bars.chronological.to_a
    if all_bars.empty?
      return {
        symbol: stock.symbol,
        range: range,
        adj: adj,
        bars: [],
        macd: [],
        roe: [],
        meta: { adj: adj, total_bars: 0, returned_bars: 0, warmup_bars: 0, macd_basis: nil }
      }
    end

    macd, macd_basis = compute_trend_macd(all_bars, adj)

    start_index = range == "all" ? 0 : [all_bars.size - MONTHLY_RANGE_LIMIT, 0].max
    sliced_bars = all_bars[start_index..] || []
    sliced_roe = build_monthly_roe(stock, all_bars)[start_index..] || []

    {
      symbol: stock.symbol,
      range: range,
      adj: adj,
      bars: sliced_bars.map { |bar| monthly_bar_payload(bar, adj) },
      macd: sliced_bars.each_with_index.map do |bar, offset|
        index = start_index + offset
        {
          t: bar.trade_date.iso8601,
          dif: macd[:dif][index].round(MACD_ROUND),
          dea: macd[:dea][index].round(MACD_ROUND),
          hist: macd[:hist][index].round(MACD_ROUND)
        }
      end,
      roe: sliced_roe,
      meta: {
        adj: adj,
        total_bars: all_bars.size,
        returned_bars: sliced_bars.size,
        warmup_bars: start_index,
        macd_basis: macd_basis
      }
    }
  end

  # MACD 递推序列：
  #   ex_rights —— 标准除权前复权：前复权价 = (不复权价 − 每股现金分红) ÷ (1 + 每股送转)，
  #                与东财/同花顺/腾讯同口径。前/后复权共用同一序列：等差后复权 = 等差前复权 + 常数，
  #                而 EMA 对常数平移不变，故两种复权视图的 MACD 完全相同，切换复权时红绿不会变化
  #   hfq / ratio_fallback —— 参数尚未回填完成时的过渡兜底，沿用改造前口径（两视图不保证一致）
  def compute_trend_macd(bars, adj)
    if bars.all? { |bar| !bar.qfq_macd_scale.nil? && !bar.qfq_macd_base.nil? }
      series = bars.map { |bar| bar.qfq_macd_scale.to_f * bar.close.to_f + bar.qfq_macd_base.to_f }
      return [compute_macd(series), "ex_rights"]
    end

    macd = compute_macd(bars.map { |bar| bar.hfq_close.to_f })
    return [macd, "hfq"] if adj == "hfq"

    # 前复权兜底：等比的 EMA 是线性算子，后复权序列乘常数即可还原前复权口径
    hfq_last = bars.map(&:hfq_factor).compact.max || BigDecimal(1)
    scale = 1.0 / hfq_last.to_f
    [
      {
        dif: macd[:dif].map { |value| value * scale },
        dea: macd[:dea].map { |value| value * scale },
        hist: macd[:hist].map { |value| value * scale }
      },
      "ratio_fallback"
    ]
  end

  # MACD(12/26/9)：DIF = EMA12 − EMA26，DEA = EMA9(DIF)，hist = 2 × (DIF − DEA)
  def compute_macd(closes)
    fast = ema(closes, MACD_FAST)
    slow = ema(closes, MACD_SLOW)
    dif = fast.each_with_index.map { |value, index| value - slow[index] }
    dea = ema(dif, MACD_SIGNAL)

    {
      dif: dif,
      dea: dea,
      hist: dif.each_with_index.map { |value, index| 2 * (value - dea[index]) }
    }
  end

  # 指数移动平均：α = 2/(n+1)，以首值为种子递推（与东财/同花顺口径一致）
  def ema(values, period)
    alpha = 2.0 / (period + 1)
    previous = nil
    values.map do |value|
      previous = previous.nil? ? value.to_f : alpha * value.to_f + (1 - alpha) * previous
    end
  end

  # 月ROE阶梯：每根月K取「已生效的最新一期年报」，生效月 = report_date + 4.months
  # （A股年报法定披露截止为次年 4/30，+4 个月可避免前视偏差；最早一期生效前留空由前端断线）
  def build_monthly_roe(stock, bars)
    annual = FinancialIndicator
      .where(stock_id: stock.id, period_type: "annual")
      .where.not(roe_avg: nil)
      .order(:report_date)
      .pluck(:report_date, :roe_avg)

    effective = annual.map do |report_date, roe_avg|
      { month_seq: month_seq(report_date + 4.months), value: roe_avg.to_f, report_date: report_date }
    end

    pointer = -1
    bars.map do |bar|
      current = month_seq(bar.trade_date)
      pointer += 1 while pointer + 1 < effective.size && effective[pointer + 1][:month_seq] <= current
      item = pointer >= 0 ? effective[pointer] : nil

      {
        t: bar.trade_date.iso8601,
        value: item && item[:value].round(2),
        report_date: item && item[:report_date].iso8601
      }
    end
  end

  # 月份序列号（年 × 12 + 月），用于「生效月」比较
  def month_seq(date)
    date.year * 12 + date.month
  end

  # bars 只返回当前复权口径那一套价（两套塞进同一响应会让 payload 翻倍）
  def monthly_bar_payload(bar, adj)
    prefix = adj == "hfq" ? "hfq" : "qfq"

    {
      t: bar.trade_date.iso8601,
      o: bar.public_send("#{prefix}_open")&.to_f,
      h: bar.public_send("#{prefix}_high")&.to_f,
      l: bar.public_send("#{prefix}_low")&.to_f,
      c: bar.public_send("#{prefix}_close")&.to_f,
      v: bar.volume
    }
  end

  def set_stock
    param = params[:id]
    
    if param.match?(/\AHK\d+\z/)
      symbol = "#{param.sub(/\AHK/, '')}.HK"
      @stock = Stock.find_by(symbol: symbol, market: 'HK')
    elsif param.include?('-')
      parts = param.split('-', 2)
      exchange = parts[0]
      symbol = parts[1]
      # 支持 BRK_B → BRK.B 等含点代码的转换
      @stock = Stock.find_by(exchange: exchange, symbol: symbol) ||
               Stock.find_by(exchange: exchange, symbol: symbol.tr('_', '.')) ||
               Stock.find_by(symbol: symbol) ||
               Stock.find_by(symbol: symbol.tr('_', '.'))
    else
      @stock = Stock.find_by(symbol: param)
    end
    
    unless @stock
      raise ActiveRecord::RecordNotFound
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to root_path, alert: '股票不存在或尚未收录'
  end
end