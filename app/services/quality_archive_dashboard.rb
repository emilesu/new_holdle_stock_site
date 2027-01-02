# Read-only member layout: same report as selected published archive. No API,
# model, scores, forecast or trade signal. Unknown/financial industry uses old page.
class QualityArchiveDashboard
  LABELS = {
    roe: 'ROE', deducted_roe_weighted: '扣非ROE', unlevered_roe: '无杠杆ROE', gross_margin: '毛利率',
    parent_net_margin: '归母净利率', cash_to_assets_ratio: '现金占总资产', cash_flow_ratio: '净现比',
    net_income: '归母净利润', operating_cash_flow: '经营现金流', asset_liab_ratio: '资产负债率',
    dps: '每股现金分红', payout_ratio: '自然年派息率'
  }.freeze
  FINANCIAL = /银行|保险|证券|金融|资本市场|资产管理|信贷|信用服务|寿险|财险|信托|期货|基金|交易所|按揭|融资|壳公司|Shell Companies|Financial|Bank|Insurance|Brokerage|Asset Management|Capital Markets|Credit|Mortgage|REIT/i
  UNKNOWN = /未知|未分类|其他\z|\A其他\z|\AUnknown\z|\AN\/A\z|\ANone\z|\A-+\z/i
  COLORS = %w[#416850 #9d784c #708b9a].freeze
  attr_reader :facts, :rows, :calendar, :observation, :business, :industry, :cards, :summary, :risk, :hero, :profile, :focus_note

  def self.build(stock:, profile:, content:, registry: ArchiveReviewedObservationRegistry.new)
    return nil unless profile&.period&.match?(/\A\d{4}年报\z/) && content && nonfinancial_classification?(stock)
    facts = ArchiveFinancialsV2Service.new(stock, code: stock.symbol, period: profile.period, history: '5').call
    return nil unless facts && facts[:period] == profile.period && facts[:history].present? && facts[:report_date].present?
    return nil if facts[:history].map { |r| r[:report_date][0, 4] }.uniq.size != facts[:history].size
    # A published archive with a different exact cutoff may describe a different
    # fiscal period or vintage, even within the same calendar year. Keep its old page.
    return nil unless compatible_published_period?(profile, content, facts)
    new(facts, profile, content, stock, registry)
  end

  # The original batch publisher persisted data_cutoff as the official period
  # label (e.g. 2025年报), not a report date. Accept that exact format only
  # with matching disclosure metadata; date-form snapshots still match exactly.
  # Unknown formats or ambiguous periods always keep the original member page.
  def self.compatible_published_period?(profile, content, facts)
    cutoff = content.meta.to_h["data_cutoff"]
    disclosed = content.meta.to_h["disclosed_at"]
    return false unless cutoff.is_a?(String) && facts[:period] == profile.period
    if disclosed.present?
      return false unless disclosed.is_a?(String) && disclosed.match?(/\A\d{4}-\d{2}-\d{2}\z/) && disclosed == facts[:disclosed_at]
    end
    if cutoff == profile.period && cutoff.match?(/\A\d{4}年报\z/)
      return disclosed.present? && facts[:disclosed_at].present?
    end
    cutoff.match?(/\A\d{4}-\d{2}-\d{2}\z/) && cutoff == facts[:report_date]
  end

  def self.nonfinancial_classification?(stock)
    sector, industry = stock.sector.to_s.strip, stock.industry.to_s.strip
    return false if [sector, industry].any? { |v| v.blank? || v.match?(UNKNOWN) || v.match?(FINANCIAL) }
    case stock.market
    when 'CN', 'HK'
      mapping = stock.market == 'CN' ? DataSources::AStockListService::INDUSTRY_MAPPING : DataSources::HkStockListService::HK_INDUSTRY_MAPPING
      mapping.values.any? { |v| v[:sector] == sector && v[:industry] == industry }
    when 'US'
      klass = DataSources::UsStockBasicInfoService
      sectors = klass::SECTOR_MAPPING
      industries = klass::INDUSTRY_MAPPING
      (sectors.key?(sector) || sectors.value?(sector)) && (industries.key?(industry) || industries.value?(industry))
    else false
    end
  end

  def initialize(facts, profile, content, stock, registry)
    @facts, @profile = facts, profile
    @rows = facts[:history].sort_by { |r| r[:report_date] }
    @calendar = facts.dig(:dividend_calendar, :years).to_a.sort_by { |r| r[:year] }
    @observation = registry.for(stock: stock, report_date: facts[:report_date], content: content)
    @business = extract_excerpt(content.markdown, '主营业务')
    @industry = extract_excerpt(content.markdown, '行业与竞争', '行业竞争', '行业与竞争格局', '行业前景与竞争格局')
    @roe_keys = facts[:market] == 'US' ? [:roe, :unlevered_roe] : [:roe, :deducted_roe_weighted, :unlevered_roe]
    @hero = facts[:market] == 'US' ? [:roe, :unlevered_roe, :asset_liab_ratio] : [:roe, :deducted_roe_weighted, :asset_liab_ratio]
    @cards = build_cards
    @summary = @cards.first[:note]
    focus = if number(current(:parent_net_margin))&.negative?
      @cards[1]
    elsif number(current(:cash_flow_ratio)) && number(current(:cash_flow_ratio)) < 1
      @cards[2]
    elsif number(current(:parent_net_margin))
      @cards[1]
    else
      @cards[3]
    end
    @risk = @observation ? @observation['title'] : focus[:title]
    @focus_note = focus[:note]
  end

  def current(key)
    return dividend_fact(@calendar.last, key) if [:dps, :payout_ratio].include?(key)
    facts[:fields][key]
  end

  def historical(key)
    if [:dps, :payout_ratio].include?(key)
      calendar.map { |row| dividend_fact(row, key) }
    else
      history_rows.map { |row| row && row[:fields][key] }
    end
  end

  def history_rows
    # Gaps in annual history remain gaps, not a visible straight line between missing years.
    year = facts[:report_date][0,4].to_i
    indexed = rows.index_by { |r| r[:report_date][0,4].to_i }
    ((year - 4)..year).map { |y| indexed[y] }
  end

  def years(dividend: false)
    return calendar.map { |row| row[:year].to_s } if dividend
    y = facts[:report_date][0,4].to_i
    ((y-4)..y).map(&:to_s)
  end

  def related_observation(index)
    return nil unless observation
    relevance = { 'customer_concentration' => 1, 'nonrecurring_gain' => 0, 'restructuring' => 3 }
    relevance[observation['event_type']] == index ? observation : nil
  end

  def calendar_period_label
    calendar.last ? "自然年 #{calendar.last[:year]}" : "暂无已完成自然年"
  end

  def report_labels(dividend: false)
    return years(dividend: true) if dividend
    history_rows.zip(years).map { |r,y| r ? (r[:fiscal_year_end_is_calendar_year_end] ? y : r[:report_date]) : "#{y}（缺）" }
  end

  def number(field)
    return nil if field.nil? || field[:value].nil? || field[:currency_state] == 'unverified'
    val = BigDecimal(field[:value].to_s)
    val.finite? ? val : nil
  rescue ArgumentError
    nil
  end

  def display_number(field)
    number = number(field)
    return '—' if number.nil?
    case field[:unit]
    when 'currency', 'currency_per_share'
      currency = field[:currency].to_s
      return '—' unless currency.match?(/\A[A-Z]{3}\z/)
      if field[:unit] == 'currency'
        scaled = number / 100000000
        if !number.zero? && scaled.abs < 0.005
          smaller = number / 10000
          return smaller.abs < 0.005 ? "#{format_number(number)} #{currency}" : "#{format_number(smaller)}万 #{currency}"
        end
        "#{format_number(scaled)}亿 #{currency}"
      else
        "#{format('%.4f', number).sub(/0+\z/, '').sub(/\.\z/, '')} #{currency}/股"
      end
    when 'percent' then "#{format_number(number)}%"
    else format_number(number)
    end
  end

  def format_number(number)
    s = format('%.2f', number)
    integer, fraction = s.split('.')
    "#{integer.gsub(/\B(?=(\d{3})+(?!\d))/, ',')}.#{fraction}"
  end

  def field_reason(field)
    return '缺少同报告期数据' unless field
    return field[:currency_reason] || '币种未核实，不展示金额' if field[:currency_state] == 'unverified'
    return '币种未核实，不展示金额' if %w[currency currency_per_share].include?(field[:unit]) && !field[:currency].to_s.match?(/\A[A-Z]{3}\z/)
    field[:reason] || field[:flag_reason]
  end

  def chart(card)
    keys = card[:chart_keys]
    values = keys.map { |key| historical(key).map { |field| number(field)&.to_f } }
    nums = values.flatten.compact
    return nil if nums.empty?
    reference = card[:reference]
    high = ([0, reference].compact + nums).max
    low = ([0, reference].compact + nums).min
    high = low + 1 if high == low
    span = high - low
    width, height, left, right, top, bottom = 360, 132, 40, 14, 12, 24
    y = ->(v) { (top + (high-v)/span*(height-top-bottom)).round(2) }
    x = ->(i) { (left + (width-left-right) * i.to_f / [values.first.size-1,1].max).round(2) }
    ticks = [low, (low+high)/2, high].uniq.map { |v| {y: y.call(v), label: v.abs >= 1000 ? "#{(v/1000.0).round(1)}k" : v.round(1).to_s} }
    series = values.each_with_index.map do |points,i|
      pieces = points.each_with_index.chunk { |v,_| v.nil? }.reject { |missing,_| missing }.map do |_,hits|
        hits.map { |v,j| "#{x.call(j)},#{y.call(v)}" }.join(' ')
      end
      {label: LABELS.fetch(keys[i]), color: COLORS[i], paths: pieces,
       points: points.each_with_index.filter_map { |v,j| v.nil? ? nil : {x:x.call(j),y:y.call(v),value:v,label:ys(card)[j]} }}
    end
    {width:width,height:height,left:left,right:width-right,ticks:ticks,reference:reference && y.call(reference),
     reference_label:card[:reference_label],zero:y.call(0),series:series,years:ys(card).each_with_index.map{|label,i|{label:label,x:x.call(i)}}}
  end

  def ys(card)
    years(dividend: card[:dividend])
  end

  private

  def comparable(*keys)
    keys.all? { |k| number(current(k)) }
  end

  def dividend_fact(row, key)
    return nil unless row
    field = row.dig(:fields,key)
    return field unless key == :payout_ratio && field
    # V2/old stock detail keep existing unknown-EPS-currency convention. New
    # member assessment does not assume that an unknown EPS uses trade money.
    return field if row[:eps_currency].present? && row[:eps_currency] == row[:trade_currency]
    field.merge(value: nil, reason: 'EPS币种未核实或与交易币种不同，新档案不展示派息率')
  end

  def extract_excerpt(markdown, *titles)
    safe = MarkdownRenderer.render_safe(markdown)
    fragment = Nokogiri::HTML5.fragment(safe)
    headers = fragment.element_children.select do |node|
      %w[h2 h3].include?(node.name) && titles.include?(node.text.strip.sub(/\A(?:第?[一二三四五六七八九十0-9]+[、.．章节：:])\s*/, ''))
    end
    return [] unless headers.one?
    heading = headers.first
    chunks = []
    heading.next_element.tap do |node|
      while node && !node.name.match?(/\Ah[1-6]\z/)
        if node.name == 'p'
          t = node.text.to_s.strip.squish
          if t.present?
            # Complete original sentences only; old forecasts, policy targets and peer ranks stay in the dated full article.
            sentences = t.scan(/[^。！？]+[。！？]/).reject { |line| line.match?(/预计|预测|预期|将突破|将达到|将增至|未来|目标|金字塔|名次|排名|Top\b/i) }
            bounded = []
            sentences.each do |line|
              next if line.length > 240 || bounded.join.length + line.length > 240
              bounded << line
            end
            chunks << bounded.join if bounded.any?
            break if chunks.size >= 2
          end
        end
        node = node.next_element
      end
    end
    chunks
  end

  def prior(key)
    number(history_rows[-2]&.dig(:fields, key))
  end

  def pct(value)
    "#{format_number(value)}%"
  end

  def simple(value)
    rounded = value.round(0).to_i
    rounded.zero? && !value.zero? ? format_number(value) : rounded.to_s
  end

  def change_word(value, previous)
    value > previous ? '上升' : value < previous ? '回落' : '持平'
  end

  def build_cards
    roe = number(current(:roe))
    deducted = @roe_keys.include?(:deducted_roe_weighted) ? number(current(:deducted_roe_weighted)) : nil
    net_margin = number(current(:parent_net_margin))
    gross = number(current(:gross_margin))
    cash = number(current(:cash_flow_ratio))
    cash_assets = number(current(:cash_to_assets_ratio))
    debt = number(current(:asset_liab_ratio))
    profit = number(current(:net_income))
    ocf = number(current(:operating_cash_flow))
    old_debt = prior(:asset_liab_ratio)
    old_cash_assets = prior(:cash_to_assets_ratio)
    old_cash = prior(:cash_flow_ratio)
    old_gross = prior(:gross_margin)
    old_net_margin = prior(:parent_net_margin)
    old_roe = prior(:roe)
    payout = number(current(:payout_ratio))
    dps = number(current(:dps))
    revenue = number(current(:revenue))
    # Revenue sign matters for a "per 100 revenue" reading. Never narrate a
    # negative denominator as sales, and prefer actual verified profit sign.
    net_margin = nil if revenue && revenue <= 0
    loss = profit.nil? ? net_margin&.negative? : profit.negative?
    nonpositive_profit = loss || profit&.zero? ||
      (cash.nil? && current(:cash_flow_ratio)&.dig(:reason).to_s.match?(/净利润.*(?:小于|等于|不大于|≤|非正|为负)/))
    money_unit = facts[:market] == 'CN' ? '元' : '单位'
    roe_values = historical(:roe).map { |r| number(r) }
    all_negative = roe_values.none?(&:nil?) && roe_values.all?(&:negative?)
    improving = roe_values.none?(&:nil?) && roe_values.each_cons(2).all? { |a,b| b > a }
    roe_title = if roe.nil?
      '资本回报数据暂缺'
    elsif roe < 0
      all_negative ? '资本回报连续五年为负' : '资本回报为负'
    elsif roe.zero?
      '资本回报率为零'
    elsif roe < 10
      '资本回报低于基本要求'
    elsif roe < 15
      '资本回报不够理想'
    elsif improving
      '资本回报越来越强'
    elsif old_roe && roe > old_roe
      '资本回报较上年改善'
    elsif roe < 18
      '资本回报尚可'
    elsif roe < 20
      '资本回报接近理想水平'
    elsif roe < 35
      '资本回报表现较好'
    else
      '资本回报表现突出'
    end
    roe_note = if roe.nil?
      '本期缺少可用的资本回报数据。'
    else
      base = if improving
        "过去五个年报的ROE从#{pct(roe_values.first)}逐年提高到#{pct(roe)}。"
      elsif old_roe && roe >= 15 && roe > old_roe
        "ROE由上年的#{pct(old_roe)}提高到#{pct(roe)}。"
      else
        "本期ROE为#{pct(roe)}。"
      end
      if roe < 10
        base += '目前未达到HOLDLE的基本质量要求。'
      elsif roe < 15
        base += '按HOLDLE方法，这个水平应谨慎考察。'
      elsif improving || (old_roe && roe > old_roe)
        level = roe < 18 ? '尚可' : roe < 20 ? '接近理想水平' : roe < 35 ? '较好' : '突出'
        base += "目前资本回报#{level}。"
      end
      base
    end
    if deducted
      comparison = prior(:deducted_roe_weighted)
      roe_note += "扣除非经常性损益后的ROE为#{pct(deducted)}#{comparison ? "（上年#{pct(comparison)}）" : ''}。"
    end

    if roe && roe >= 35
      # Exceptional reported returns can reflect profit structure or the size of
      # equity, not just an outstanding underlying business. Compare the actual
      # unlevered measure only when the report's interest inputs are complete.
      unlevered_field = current(:unlevered_roe)
      unlevered = number(unlevered_field)
      if unlevered && unlevered_field[:flag] == 0
        direction = unlevered == roe ? '与报表ROE相同' : unlevered < roe ? '低于报表ROE' : '高于报表ROE'
        roe_note += "无杠杆ROE为#{pct(unlevered)}，#{direction}。"
      end
      roe_note += '回报很高，也值得看看其中有多少来自生意本身，又有多少来自净资产规模和利润构成。'
    end

    profit_title = if loss
      '本期归母净利润为负'
    elsif net_margin&.zero?
      '本期归母净利率为零'
    elsif gross && net_margin && gross >= 30 && net_margin >= 10
      old_gross && old_net_margin && gross > old_gross && net_margin > old_net_margin ? '利润空间进一步提升' : '利润空间较好'
    elsif net_margin && net_margin >= 10
      '股东利润率较好'
    elsif net_margin
      '股东利润空间较薄'
    elsif gross
      '产品本身的利润空间'
    else
      '获利数据暂缺'
    end
    profit_note = []
    if net_margin
      amount = simple(net_margin.abs)
      profit_note << if net_margin.negative?
        "每100#{money_unit}营业收入，最终对应约#{amount}#{money_unit}归母亏损。"
      elsif net_margin.zero?
        '本期归母净利率为0%。'
      else
        "每100#{money_unit}营业收入，约有#{amount}#{money_unit}成为归母净利润。"
      end
    elsif profit&.negative?
      profit_note << '本期归母净利润为负。'
    end
    if gross
      profit_note << (old_gross ? "毛利率为#{pct(gross)}，较上年的#{pct(old_gross)}#{change_word(gross,old_gross)}。" : "扣除营业成本后的毛利率为#{pct(gross)}。")
    end
    profit_note << '本期利润率数据暂缺。' if profit_note.empty?

    cash_title = if nonpositive_profit
      loss ? '亏损期间仍需观察现金流' : '本期没有正利润可比较现金流'
    elsif cash&.negative?
      '有利润，经营现金流却为负'
    elsif cash && cash < 1
      old_cash && old_cash < 1 && old_cash >= 0 ? '近两年现金流低于利润' : '现金流低于利润'
    elsif cash
      '利润有现金流支撑'
    elsif cash_assets
      '现金储备有数据，现金流暂缺'
    else
      '现金数据暂缺'
    end
    cash_note = []
    if cash_assets
      cash_note << "现金占总资产#{pct(cash_assets)}#{old_cash_assets ? "，较上年的#{pct(old_cash_assets)}#{change_word(cash_assets,old_cash_assets)}" : ''}。"
    end
    cash_note << if nonpositive_profit
      "本期#{loss ? '处于亏损' : '未产生正的归母净利润'}，净现比不适用#{ocf&.positive? ? '；经营活动仍产生了正的现金流' : ''}。"
    elsif cash
      amount = simple(cash.abs * 100)
      prior_text = old_cash ? "（上年每100#{money_unit}利润对应#{simple(old_cash * 100)}#{money_unit}经营现金流净额）" : ''
      cash.negative? ? "每100#{money_unit}归母净利润，对应约#{amount}#{money_unit}经营现金净流出#{prior_text}。" : "每100#{money_unit}归母净利润，对应约#{amount}#{money_unit}经营现金流净额#{prior_text}。"
    else
      '本期利润与经营现金流的比较数据暂缺。'
    end

    improving_structure = debt && old_debt && debt < old_debt && cash_assets && old_cash_assets && cash_assets > old_cash_assets
    debt_title = if debt.nil?
      '负债数据暂缺'
    elsif improving_structure
      '负债占比下降，现金占比增加'
    elsif old_debt
      "负债占比#{change_word(debt,old_debt)}"
    else
      "每100#{money_unit}资产对应约#{simple(debt)}#{money_unit}负债"
    end
    debt_note = if debt
      sentence = "每100#{money_unit}资产对应约#{simple(debt)}#{money_unit}负债"
      if old_debt
        difference = debt - old_debt
        sentence += "，较上年#{pct(old_debt)}#{change_word(debt,old_debt)}"
        sentence += "#{format_number(difference.abs)}个百分点" unless difference.zero?
      end
      sentence += '。'
      sentence += "现金占总资产从#{pct(old_cash_assets)}提高至#{pct(cash_assets)}，账面财务结构有所改善。" if improving_structure
      sentence
    else
      '本期资产负债率数据暂缺。'
    end
    dps_values = historical(:dps).map { |f| number(f) }
    dps_fields = historical(:dps)
    dps_growing = dps_values.size == 5 && dps_values.none?(&:nil?) &&
      calendar.map { |row| row[:year].to_i }.each_cons(2).all? { |a,b| b == a + 1 } &&
      dps_fields.map { |f| f[:currency] }.uniq == [current(:dps)&.dig(:currency)] &&
      dps_values.each_cons(2).all? { |a,b| b > a }
    dps_display = display_number(current(:dps))
    dps_prose = dps_display.sub(' CNY/股', '元').sub(' USD/股','美元').sub(' HKD/股','港元')
    payout_title = if dps && dps.positive? && dps_display != '—'
      dps_growing ? '近五个自然年每股分红逐年增加' : '本自然年有现金分红'
    elsif dps && dps.zero? && dps_display != '—'
      '本自然年每股分红为零'
    else
      '本自然年分红数据暂缺'
    end
    payout_note = dps && dps_display != '—' ? "#{calendar_period_label}，每股现金分红为#{dps_prose}。" : '暂缺可展示的自然年分红金额。'
    payout_note += "这一自然年的派息率为#{pct(payout)}。" if payout
    [
      {topic:'ROE与资本回报', title:roe_title,note:roe_note, metrics:@roe_keys,chart_keys:@roe_keys,reference:15,reference_label:'15% 审慎参考'},
      {topic:'获利水平',title:profit_title,note:profit_note.join,metrics:[:gross_margin,:parent_net_margin],chart_keys:[:gross_margin,:parent_net_margin]},
      {topic:'现金量与现金流',title:cash_title,note:cash_note.join,metrics:[:cash_to_assets_ratio,:cash_flow_ratio,:operating_cash_flow,:net_income],chart_keys:cash.nil? ? [:cash_to_assets_ratio] : [:cash_flow_ratio],reference:cash.nil? ? nil : 1,reference_label:'现金流与利润相等'},
      {topic:'财务结构',title:debt_title,note:debt_note,metrics:[:asset_liab_ratio],chart_keys:[:asset_liab_ratio]},
      {topic:'分红与成长',title:payout_title,note:payout_note,metrics:[:payout_ratio,:dps],chart_keys:[:payout_ratio],dividend:true}
    ]
  end
end
