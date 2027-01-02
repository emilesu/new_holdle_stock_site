require 'test_helper'
require 'tempfile'

class DataDrivenProfilesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  setup do
    travel_to Time.zone.local(2027,1,2,12)
    @orig = ENV['HOLDLE_DATA_DRIVEN_ARCHIVE_ENABLED']
    ENV['HOLDLE_DATA_DRIVEN_ARCHIVE_ENABLED'] = 'true'
    @stock = new_stock('SH611901','CN','医疗服务')
    (2021..2025).each { |y| annual(@stock, "#{y}-12-31", roe: y-2005, currency: 'CNY') }
    @member = users(:one); @member.update!(role:'member', member_expire_at:1.year.from_now)
    @profile = publish(@stock)
  end
  teardown do
    ENV['HOLDLE_DATA_DRIVEN_ARCHIVE_ENABLED']=@orig
    travel_back
  end
  test 'default off preserves old page, enabled member shows exactly five cards and full published old text' do
    sign_in @member
    ENV.delete('HOLDLE_DATA_DRIVEN_ARCHIVE_ENABLED')
    get "/archive/#{@stock.symbol}"
    assert_response :success
    refute_includes response.body, 'data-archive-layout="data-driven"'
    ENV['HOLDLE_DATA_DRIVEN_ARCHIVE_ENABLED']='true'
    get "/archive/#{@stock.symbol}"
    assert_response :success
    assert_select '[data-quality-step]', count:5
    assert_select '[data-archive-layout=data-driven]', count:1
    assert_includes response.body, '公司实际主营文字'
    assert_includes response.body, '原档案全文保留'
    assert_includes response.body, '原档案 / 深度说明'
    assert_includes response.body, '2025-12-31'
    assert_includes response.body, '20.00%'
    assert_includes response.body, '/ai-assistant'
    assert_match(/private.*no-store/i, response.headers['Cache-Control'])
    refute_includes response.body, '已审核事件专属测试'
  end
  test 'visitor, user, student and expired member cannot receive new stats or member body' do
    [nil, 'user', 'student', 'expired'].each do |role|
      sign_out @member
      if role
        u=User.create!(email:"#{role}@example.test", password:'password123',nickname:role,onboarded_at:Time.current,
          role:role=='expired' ? 'member' : role, member_expire_at:1.day.ago)
        u.update!(member_expire_at: 1.day.ago) if role == 'expired'
        sign_in u
      end
      get "/archive/#{@stock.symbol}"
      assert_response :success
      assert_includes response.body, '企业质量档案为会员专属内容'
      refute_includes response.body, 'data-archive-layout="data-driven"'
      refute_includes response.body, '原档案全文保留'
      refute_includes response.body, '公司实际主营文字'
      assert_match(/no-store/i,response.headers['Cache-Control'])
    end
  end
  test 'pending update retains old published version and no future historical splice' do
    old = @profile.visible_content
    draft,=QualityProfilePublisher.call(stock:@stock, period:'2025年报', title:'待审新标题绝密', markdown:"## 主营业务\n未发布敏感内容",meta:{'gate_passed'=>true,'ai_generated'=>true})
    assert_equal 'pending_review', draft.status
    sign_in @member
    get "/archive/#{@stock.symbol}"
    assert_includes response.body, old.title
    refute_includes response.body, '未发布敏感内容'
    refute_includes response.body, '待审新标题绝密'
    prior=publish(@stock,period:'2024年报')
    get "/archive/#{@stock.symbol}/2025A"
    assert_includes response.body,'2025-12-31'
    assert_includes response.body, '/2024A'
    get "/archive/#{@stock.symbol}/2024A"
    assert_includes response.body,'2024-12-31'
    refute_includes response.body,'2025-12-31'
    get "/archive/#{@stock.symbol}/2023H1"
    refute_includes response.body,'data-archive-layout="data-driven"'
  end
  test 'no profile, withdrawn, no matching annual, financial industry and quarter stay old' do
    sign_in @member
    missing=new_stock('SH611902','CN','通信设备')
    get "/archive/#{missing.symbol}";assert_includes response.body,'尚在制作中';refute_includes response.body,'data-archive-layout="data-driven"'
    publish(missing);get "/archive/#{missing.symbol}";refute_includes response.body,'data-archive-layout="data-driven"'
    bank=new_stock('SH611903','CN','银行');annual(bank,'2025-12-31');publish(bank)
    get "/archive/#{bank.symbol}";refute_includes response.body,'data-archive-layout="data-driven"'
    publish(@stock,period:'2026中报');get "/archive/#{@stock.symbol}/2026H1";refute_includes response.body,'data-archive-layout="data-driven"'
    @profile.reload.withdraw!
    get "/archive/#{@stock.symbol}/2025A";refute_includes response.body,'data-archive-layout="data-driven"'
  end
  test 'non-USD fiscal year and unknown currency keep exact period and do not display unverified amounts or payout' do
    us=new_stock('US-SYNTH-ARCH','US','Communication Equipment');annual(us,'2025-09-30',currency:nil,roe:-2)
    publish(us,data_cutoff:'2025-09-30');sign_in @member;get "/archive/#{us.symbol}"
    assert_response :success
    assert_includes response.body,'2025-09-30'
    assert_includes response.body,'自然年 2024'
    assert_includes response.body,'币种未核实，不展示金额'
    assert_includes response.body,'目前未达到HOLDLE的基本质量要求'
    refute_includes response.body,'亿 USD'
    assert_select '[data-quality-step]',count:5
    refute_includes response.body[/data-archive-layout=.*?id="original-archive"/m].to_s, '扣非ROE'
  end
  test 'low ROE even if continuously improving remains insufficient; intermediate values cautious' do
    sign_in @member
    (2021..2025).each { |y| FinancialIndicator.where(stock:@stock,report_date:"#{y}-12-31").update_all(roe_avg:y-2020) }
    get "/archive/#{@stock.symbol}"; assert_includes response.body,'目前未达到HOLDLE的基本质量要求'; assert_includes response.body,'逐年提高到'
    {10=>'谨慎考察',14.99=>'谨慎考察',15=>'尚可',17.99=>'尚可',18=>'接近理想水平',20=>'较好',35=>'突出'}.each do |value,expectation|
      FinancialIndicator.where(stock:@stock,report_date:'2025-12-31').update_all(roe_avg:value)
      get "/archive/#{@stock.symbol}"; assert_includes response.body,expectation
    end
  end

  test 'loss, cash trend and low margins present real findings without inventing business model' do
    sign_in @member
    FinancialIndicator.where(stock:@stock,report_date:'2025-12-31').update_all(roe_avg:25,gross_margin:5)
    IncomeStatement.where(stock:@stock,report_date:'2025-12-31').update_all(total_revenue:1000,net_income_to_shareholders:50)
    CashFlow.where(stock:@stock,report_date:'2025-12-31').update_all(operating_cash_flow:-25)
    get "/archive/#{@stock.symbol}"
    assert_response :success
    assert_includes response.body,'股东利润空间较薄'
    assert_includes response.body,'每100元营业收入，约有5元成为归母净利润'
    assert_includes response.body,'有利润，经营现金流却为负'
    assert_includes response.body,'约50元经营现金净流出'
    refute_includes response.body,'薄利多销'
    refute_includes response.body,'回款慢'
    IncomeStatement.where(stock:@stock,report_date:'2025-12-31').update_all(net_income_to_shareholders:-100)
    get "/archive/#{@stock.symbol}"
    assert_includes response.body,'本期归母净利润为负'
    assert_includes response.body,'约10元归母亏损'
    assert_includes response.body,'净现比不适用'
    refute_includes response.body,'有利润，经营现金流却为负'
  end

  test 'negative ROE alone does not label a profitable company a loss' do
    sign_in @member
    FinancialIndicator.where(stock:@stock,report_date:'2025-12-31').update_all(roe_avg:-2)
    get "/archive/#{@stock.symbol}"
    assert_includes response.body,'资本回报为负'
    assert_includes response.body,'约有20元成为归母净利润'
    refute_includes response.body,'本期归母净利润为负'
    refute_includes response.body,'本期处于亏损'
  end

  test 'exceptionally high ROE includes plain-language context and actual unlevered comparison' do
    sign_in @member
    indicator = FinancialIndicator.where(stock:@stock,report_date:'2025-12-31')
    [35,150,500].each do |roe|
      indicator.update_all(roe_avg:roe,unlevered_roe:26,unlevered_roe_flag:0)
      get "/archive/#{@stock.symbol}"
      assert_response :success
      assert_includes response.body,'无杠杆ROE为26.00%，低于报表ROE'
      assert_includes response.body,'净资产规模和利润构成'
      refute_includes response.body,'回购'
    end
    indicator.update_all(roe_avg:150,unlevered_roe:160,unlevered_roe_flag:0)
    get "/archive/#{@stock.symbol}"
    assert_includes response.body,'无杠杆ROE为160.00%，高于报表ROE'
    indicator.update_all(roe_avg:150,unlevered_roe:150,unlevered_roe_flag:0)
    get "/archive/#{@stock.symbol}"
    assert_includes response.body,'无杠杆ROE为150.00%，与报表ROE相同'
    indicator.update_all(roe_avg:150,unlevered_roe:26,unlevered_roe_flag:4)
    get "/archive/#{@stock.symbol}"
    assert_select '[data-quality-step="1"] .qda-metric small', text:'利息缺项'
    refute_includes response.body,'无杠杆ROE为26.00%，低于报表ROE'
    assert_includes response.body,'净资产规模和利润构成'
    indicator.update_all(roe_avg:150,unlevered_roe:nil,unlevered_roe_flag:1)
    get "/archive/#{@stock.symbol}"
    assert_includes response.body,'净资产规模和利润构成'
    refute_includes response.body,'无杠杆ROE为26.00%'
    indicator.update_all(roe_avg:34.99,unlevered_roe:26,unlevered_roe_flag:0)
    get "/archive/#{@stock.symbol}"
    refute_includes response.body,'净资产规模和利润构成'
  end

  test 'apple-like high ROE in US avoids inferring buybacks and keeps incomplete interest label visible' do
    stock=new_stock('US-SYNTH-APPLE','US','Consumer Electronics')
    annual(stock,'2025-09-30',currency:'USD',roe:151)
    indicator=FinancialIndicator.where(stock:stock,report_date:'2025-09-30')
    indicator.update_all(unlevered_roe:55,unlevered_roe_flag:0)
    publish(stock,data_cutoff:'2025-09-30')
    sign_in @member
    get "/archive/#{stock.symbol}"
    assert_response :success
    assert_includes response.body,'无杠杆ROE为55.00%，低于报表ROE'
    assert_includes response.body,'净资产规模和利润构成'
    refute_includes response.body[/data-archive-layout=.*?id="original-archive"/m].to_s,'扣非ROE'
    refute_includes response.body,'回购'
    indicator.update_all(unlevered_roe_flag:4)
    get "/archive/#{stock.symbol}"
    assert_select '.qda-hero-metrics .qda-metric small',text:'利息缺项'
    assert_select '[data-quality-step="1"] .qda-metric small',text:'利息缺项'
    refute_includes response.body,'无杠杆ROE为55.00%'
  end

  test 'known classification only, financial and ambiguous industry remain old' do
    base=Struct.new(:market,:sector,:industry)
    [['CN','非银金融','证券'],['CN','通信','未知'],['CN','通信','医疗服务'],['CN','未分类','其他'],['HK','金融业','其他金融'],['US','Technology','Asset Management'],['US','Technology','信用服务'],['US','Technology','寿险'],['US','Technology','壳公司'],['US','Financial Services','Capital Markets'],['US','Technology','Unknown'],['US','Other','Communication Equipment'],['US','Technology','不可核实行业']].each do |market,sector,industry|
      refute QualityArchiveDashboard.nonfinancial_classification?(base.new(market,sector,industry)), [market,sector,industry].join('/')
    end
    [['CN','通信','通信设备'],['US','Technology','Communication Equipment'],['HK','工业','工业工程']].each do |market,sector,industry|
      assert QualityArchiveDashboard.nonfinancial_classification?(base.new(market,sector,industry)), [market,sector,industry].join('/')
    end
  end

  test 'exact published cutoff mismatch retains old archive, even for same year' do
    publish(@stock,data_cutoff:'2025-09-30')
    sign_in @member;get "/archive/#{@stock.symbol}"
    assert_response :success
    refute_includes response.body,'data-archive-layout="data-driven"'
    assert_includes response.body,'原档案全文保留'
  end

  test 'legacy official annual period labels need exact matching disclosure' do
    sign_in @member
    [['2025年报','2026-03-31',true],['2025年报','2026-04-01',false],['2025年报',nil,false],['2024年报','2026-03-31',false],['2025年报 ', '2026-03-31',false],['2025-12-31','2026-04-01',false],['2025-12-31',nil,true]].each do |cutoff,disclosed,expected|
      publish(@stock,data_cutoff:cutoff,disclosed_at:disclosed)
      get "/archive/#{@stock.symbol}"
      assert_response :success
      assert_equal expected,response.body.include?('data-archive-layout="data-driven"'),[cutoff,disclosed].inspect
      assert_includes response.body,'原档案全文保留'
      if expected && cutoff=='2025年报'
        assert_includes response.body,'原档案报告期 2025年报'
        refute_includes response.body,'原文数据截止 2025年报'
      end
    end
  end

  test 'different fiscal dates and current missing disclosure never match legacy period label' do
    profile=Struct.new(:period).new('2026年报')
    content=Struct.new(:meta).new({'data_cutoff'=>'2026年报','disclosed_at'=>'2026-11-10'})
    facts={period:'2026年报',report_date:'2026-09-30',disclosed_at:'2026-11-10'}
    assert QualityArchiveDashboard.compatible_published_period?(profile,content,facts)
    refute QualityArchiveDashboard.compatible_published_period?(profile,content,facts.merge(disclosed_at:nil))
    refute QualityArchiveDashboard.compatible_published_period?(profile,content,facts.merge(period:'2025年报'))
    refute QualityArchiveDashboard.compatible_published_period?(profile,content,facts.merge(disclosed_at:'2026-11-11'))
    content.meta['data_cutoff']='2026-12-31'
    refute QualityArchiveDashboard.compatible_published_period?(profile,content,facts)
    content.meta['data_cutoff']=nil
    refute QualityArchiveDashboard.compatible_published_period?(profile,content,facts)
  end

  test 'fallback ROE explicitly preserves actual source caliber' do
    FinancialIndicator.where(stock:@stock,report_date:'2025-12-31').update_all(roe_avg:nil,roe_ttm:12)
    sign_in @member;get "/archive/#{@stock.symbol}"
    assert_response :success
    assert_includes response.body,'本期ROE口径'
    refute_includes response.body,'本期采用报表加权平均ROE'
  end

  test 'published section extraction bounded, missing or hostile titles fail closed' do
    text="## 二、主营业务\n\n公开主营 <script>alert(123)</script> 文本。\n\n## 三、行业与竞争\n\n公开行业。\n\n## 其他\n\n不应出现在摘录"
    profile=publish(@stock,markdown:text);d=QualityArchiveDashboard.build(stock:@stock,profile:profile,content:profile.visible_content)
    assert_includes d.business.join,'公开主营';refute_includes d.business.join,'不应出现在摘录'
    assert_includes d.industry.join,'公开行业'
    assert_equal [], QualityArchiveDashboard.build(stock:@stock,profile:profile,content:Struct.new(:markdown,:version_no,:meta).new('无明确标题',1,{'data_cutoff'=>'2025-12-31'})).business
  end
  test 'reviewed observation only for exact report and published version, source and fingerprint, default empty' do
    content=@profile.visible_content
    quote='仅合成测试，真实结构'
    row={'security'=>@stock.symbol,'report_date'=>'2025-12-31','state'=>'approved','invalidated_at'=>nil,'snapshot_version'=>content.version_no,'snapshot_sha256'=>Digest::SHA256.hexdigest(content.markdown),'review_kind'=>'human','reviewed_at'=>'2027-01-02','event_type'=>'verified_fact','title'=>'已审核事件专属测试','value'=>'5','unit'=>'亿元','caption'=>'仅合成测试','explanation'=>'对应已审核原文事实','source_url'=>'https://pdf.dfcfw.com/pdf/example.pdf','source_section'=>'年报公开章节','evidence_excerpt'=>quote,'evidence_sha256'=>Digest::SHA256.hexdigest(quote)}
    Tempfile.create(['archive_reviewed','.json']) do |file|
      registry=ArchiveReviewedObservationRegistry.new(path:file.path)
      write=->(r){File.write(file.path,JSON.generate([r]))}
      lookup=->{registry.for(stock:@stock,report_date:'2025-12-31',content:content)}
      write.call(row);assert_equal '已审核事件专属测试',lookup.call['title'];refute lookup.call.key?('evidence_excerpt')
      %w[report_date snapshot_sha256 evidence_sha256 state].each do |key|
        write.call(row.merge(key=>'bad'));assert_nil lookup.call,key
      end
      write.call(row.merge('invalidated_at'=>'2027-01-02'));assert_nil lookup.call
      write.call(row.merge('source_url'=>'javascript:alert(1)'));assert_nil lookup.call
      write.call(row.merge('snapshot_version'=>content.version_no+1));assert_nil lookup.call
    end
  end
  test 'bounded five-year report queries and visible published archive only' do
    counts=Hash.new(0);sign_in @member
    cb=->(*a){p=a.last;m=p[:sql].match(/\ASELECT.*? FROM "(income_statements|balance_sheets|cash_flows|financial_indicators)"/i);counts[m[1]]+=1 if m && !p[:cached] && p[:name]!='SCHEMA'}
    ActiveSupport::Notifications.subscribed(cb,'sql.active_record'){get "/archive/#{@stock.symbol}"}
    assert_response :success
    %w[income_statements balance_sheets cash_flows].each{|name|assert_operator counts[name],:<=,3,counts.inspect}
    assert_operator counts['financial_indicators'],:<=,6,counts.inspect
    puts "QDA query counts #{counts.inspect}"
  end
  private
  def new_stock(symbol,market,industry)
    Stock.create!(symbol:symbol,name:'合成企业',market:market,sector: (market == 'US' ? 'Technology' : DataSources::AStockListService::INDUSTRY_MAPPING.values.find { |v| v[:industry] == industry }&.dig(:sector) || industry),industry:industry,exchange:'SYNTH',status:'active')
  end
  def annual(stock,date,currency:'CNY',roe:20)
    date=Date.iso8601(date);r=FinancialReport.create!(stock:stock,report_date:date,report_type:"#{stock.market}_ANNUAL",period_type:'annual',market:stock.market,currency:currency,status:'success')
    attrs={financial_report:r,stock:stock,report_date:date,period_type:'annual',market:stock.market}
    IncomeStatement.create!(**attrs,total_revenue:1000,net_income_to_shareholders:roe.negative? ? -100 : 200)
    BalanceSheet.create!(**attrs,total_assets:500,cash_and_cash_equivalents:100,parent_equity:300,total_equity:300,total_liabilities:200)
    CashFlow.create!(**attrs,operating_cash_flow:220)
    FinancialIndicator.create!(**attrs,disclosed_at:date+90,roe_avg:roe,deducted_roe_weighted:roe-1,unlevered_roe:roe-3,unlevered_roe_flag:0,gross_margin:40,asset_liab_ratio:40,basic_eps:2)
  end
  def publish(stock,period:'2025年报',data_cutoff:nil,disclosed_at:nil,markdown:"# 已发布标题\n\n试读导语\n\n## 二、主营业务\n\n公司实际主营文字。\n\n## 三、行业与竞争\n\n已发布竞争背景。\n\n## 其他\n\n原档案全文保留。")
    profile,=QualityProfilePublisher.call(stock:stock,period:period,title:'已发布标题',markdown:markdown,meta:{'gate_passed'=>true,'ai_generated'=>true,'data_cutoff'=>data_cutoff || "#{period[0,4]}-12-31",'disclosed_at'=>disclosed_at});profile.publish!(users(:two));profile
  end
end
