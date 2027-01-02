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
  attr_reader :facts, :rows, :calendar, :observation, :business, :industry, :cards, :summary, :risk, :hero, :profile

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
    @risk = if @observation
      @observation['title']
    elsif number(current(:roe)) && number(current(:roe)) < 10
      '资本回报是当前短板'
    elsif facts[:market] != 'US' && comparable(:roe, :deducted_roe_weighted) && number(current(:roe)) > number(current(:deducted_roe_weighted))
      '留意报表回报与扣非回报差异'
    else
      '结合现金创造与财务结构考察'
    end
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

  def build_cards
    roe = number(current(:roe)); deducted = @roe_keys.include?(:deducted_roe_weighted) ? number(current(:deducted_roe_weighted)) : nil; net_margin = number(current(:parent_net_margin)); gross = number(current(:gross_margin)); cash = number(current(:cash_flow_ratio)); debt = number(current(:asset_liab_ratio)); profit = number(current(:net_income)); ocf = number(current(:operating_cash_flow)); old_debt = number(history_rows[-2]&.dig(:fields,:asset_liab_ratio)); payout = number(current(:payout_ratio));
    roe_values = historical(:roe).map { |r| number(r) }
    negatives = roe_values.compact.count(&:negative?)
    all_negative = roe_values.none?(&:nil?) && roe_values.all?(&:negative?)
    improving = roe_values.none?(&:nil?) && roe_values.each_cons(2).all? { |a,b| b>a }
    old_gross = number(history_rows[-2]&.dig(:fields,:gross_margin))
    roe_note = if roe.nil?
      '同报告期资本回报数据不足，暂不作确定性判断。'
    elsif roe <= 0
      "#{all_negative ? '连续5个年报ROE为负；' : negatives > 1 ? "已提供#{roe_values.compact.size}期中#{negatives}期ROE为负；" : ''}本期资本回报不大于零，当前不符合基本企业质量要求。"
    elsif roe < 10
      '当前经营回报未达基本企业质量要求。'
    elsif roe < 15
      '本期ROE在10%至15%之间，慎碰。'
    elsif roe < 18
      '本期ROE在15%至18%之间，继续观察。'
    elsif roe >= 35
      '本期ROE较高，需查明经营利润、资本结构等原因。'
    else
      '本期资本回报值得进一步研究。'
    end
    roe_note += '连续5期ROE持续提高，但仍按本期水平判断。' if improving
    roe_note += '报表ROE高于扣非ROE，结合扣非口径理解经常性回报；差额原因须回到真实报告证据。' if deducted && roe && roe > deducted
    roe_note += '无杠杆ROE仅供综合参考。'
    roe_note += number(current(:roe_weighted)) ? '本期采用报表加权平均ROE，不以期末权益代替加权分母。' : "本期ROE口径：#{current(:roe)&.dig(:caliber) || '未提供'}。"
    roe_title = roe.nil? ? '资本回报数据不足' : (roe < 10 ? '资本回报未达到基本要求' : roe < 15 ? '经营回报仍须慎碰' : roe < 18 ? '继续观察资本回报' : roe >= 35 ? '查明高资本回报来源' : deducted && roe > deducted ? '区分报表回报与扣非回报' : '关注实际经营回报')
    profit_note = if net_margin&.negative?
      '本期归母净利率为负，营业收入并未最终兑现为股东利润。'
    elsif gross && net_margin
      trend = old_gross ? (gross > old_gross ? '毛利率较上一报告年提高。' : gross < old_gross ? '毛利率较上一报告年回落。' : '毛利率较上一报告年持平。') : ''
      trend + '归母净利率同时受费用及非经营因素影响；结合真实利润来源判断。'
    else '盈利指标不完整，保留缺项。' end
    cash_note = if profit && profit <= 0
      "本期归母净利润不大于零，净现比不适用。#{ocf&.positive? ? '经营活动现金流为正不等于主营恢复盈利。' : ''}"
    elsif cash && cash < 1
      '经营现金流低于同期归母净利润；须结合利润来源与现金变动，不能由净现比单独判断回款速度。'
    elsif cash
      '经营现金流覆盖同期归母净利润，结合现金储备与资金用途继续考察。'
    else '现金流与利润口径不完整或不可比，暂不推断。' end
    debt_note = if debt && old_debt
      trend = debt < old_debt ? '回落' : debt > old_debt ? '上升' : '持平'
      "资产负债率较上一真实年度#{trend}，实际偿债压力仍需结合现金、债务期限和经营现金流。"
    else '缺少可比较的负债数据；实际偿债压力仍须结合现金和债务期限。' end
    payout_note = "#{calendar_period_label}的分红独立按已实施事件统计，派息率只用同自然年、同币种正EPS；与本报告期经营利润分别判断。"
    payout_note += '本报告期亏损限制股东回报。' if profit && profit <= 0
    if payout
      payout_note += '结合经常性盈利和再投入回报理解。'
      if calendar.last[:eps_report_date] == facts[:report_date] && number(current(:non_recurring_net))&.positive?
        payout_note += '同年报表利润含非经常性净额，EPS分母可能受其影响。'
      end
    else
      payout_note += field_reason(current(:payout_ratio)).to_s.include?('EPS币种') ? '派息率缺项：EPS币种未核实或与交易币种不同。' : '派息率缺项，缺记录不代表零分红。'
    end
    [
      {topic:'ROE与资本回报', title:roe_title,note:roe_note, metrics:@roe_keys,chart_keys:@roe_keys,reference:15,reference_label:'15% 审慎参考'},
      {topic:'获利水平',title:net_margin&.negative? ? '收入未兑现为股东利润' : '结合实际生意看利润率',note:profit_note,metrics:[:gross_margin,:parent_net_margin],chart_keys:[:gross_margin,:parent_net_margin]},
      {topic:'现金量与现金流',title:'现金创造与利润分开看',note:cash_note,metrics:[:cash_to_assets_ratio,:cash_flow_ratio,:operating_cash_flow,:net_income],chart_keys:cash.nil? ? [:cash_to_assets_ratio] : [:cash_flow_ratio],reference:cash.nil? ? nil : 1,reference_label:'现金流与利润相等'},
      {topic:'财务结构',title:'考察负债与流动性',note:debt_note,metrics:[:asset_liab_ratio],chart_keys:[:asset_liab_ratio]},
      {topic:'分红与成长',title:profit && profit <= 0 ? '亏损限制股东回报' : '分红与再投入回报',note:payout_note,metrics:[:payout_ratio,:dps],chart_keys:[:payout_ratio],dividend:true}
    ]
  end
end
