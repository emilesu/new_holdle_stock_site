module ApplicationHelper
  SITE_NAME = "HOLDLE"

  # 品牌 logo（JSON-LD Organization / Article 的 publisher.logo 用）。
  # 2026-08-31 由 PIL 程序化生成（public/holdle-logo.png，深蓝+金，上升柱+字标）；
  # 若后续有更好的品牌 logo 图，放 public/ 下替换此处即可。
  BRAND_LOGO_URL = "https://www.holdle.com/holdle-logo.png"

  # ── SEO 辅助方法 ──────────────────────────────────
  # 在视图中调用以设置页面级元数据，例如：
  #   <% set_page_title "自定义标题" %>
  #   <% set_page_description "页面描述，约 150 字" %>
  #   <% set_page_keywords "关键词1, 关键词2" %>
  # ──────────────────────────────────────────────────

  def set_page_title(title)
    content_for(:page_title, title)
  end

  def set_page_description(desc)
    content_for(:page_description, desc)
  end

  def set_page_keywords(kw)
    content_for(:page_keywords, kw)
  end

  # ── return_to 清洗 ────────────────────────────────
  # 登录页「立即注册」与注册页「立即登录」链接会把当前 params[:return_to] 原样再包一层往下传。
  # AI 客户端在两页间来回跳转时，URL 指数膨胀（2026-12-08 事故：单 URL 嵌套 20+ 层、
  # 每条日志数 KB、nginx 日志 1.1G/天）。此处逐层解码 return_to 取最内层真实目标
  # （如 /stocks/SH688188），既掐断膨胀又保留「登录/注册后跳回原页」的体验；
  # 最内层仍指向 /users/ 自身时返回 nil，链接不带 return_to，彻底终止循环。
  def clean_return_to_param
    # Array(...) 防御：params 值被程序化注入为数组时取首个，避免 Array#to_s 产生垃圾值
    value = Array(params[:return_to]).first.to_s
    30.times do
      break unless value.start_with?("/users/") && !value.start_with?("/users/profile")
      query = value.split("?", 2)[1].to_s
      nested = Array(Rack::Utils.parse_query(query)["return_to"]).last
      break if nested.blank?
      value = nested
    end
    safe_return_to_location(value)
  rescue ArgumentError
    nil
  end

  # 渲染静态 Markdown 内容（关于页等），渲染后做白名单 sanitize 防 XSS
  def markdown_render(source)
    sanitize MarkdownRenderer.render(source), tags: %w[p a img ul ol li h1 h2 h3 h4 h5 h6 pre code blockquote table thead tbody tr th td strong em br hr span div], attributes: %w[href src alt class id target rel width height]
  end

  # 便捷方法：一键设置股票详情页的 SEO 元数据
  def set_stock_seo(stock)
    name    = stock.name.presence || stock.symbol
    market  = market_label(stock.market)
    sector  = stock.sector.presence
    desc    = "查看#{name}(#{stock.symbol})的完整财务数据、#{sector}行业对比、金字塔评分及智能投资分析。#{market}股票实时数据。"
    set_page_title "#{name}(#{stock.symbol}) - #{market}"
    set_page_description desc
    set_page_keywords "#{stock.symbol},#{name},#{market},#{sector},股票分析,财务数据,金字塔评分"
  end

  # 页面 title：统一模板「{页面主题} | HOLDLE」（品牌名固定在末尾）。
  # 首页保留完整品牌化 title，不追加后缀，避免 HOLDLE 重复。
  def page_title(default_title = "概率交易系统与长期投资学习社区")
    t = content_for(:page_title)
    return t if t.present? && home_page?
    t.present? ? "#{t} | #{SITE_NAME}" : "#{SITE_NAME} | #{default_title}"
  end

  # 是否首页（首页 index 不套「 | HOLDLE」后缀）
  def home_page?
    controller_name == "home" && action_name == "index"
  end

  def page_description(default_desc = nil)
    d = content_for(:page_description)
    d.presence || default_desc || "HOLDLE 提供港股、美股、A股财务数据深度分析，金字塔评分系统、行业对比与智能选股工具，助力投资者做出更明智的决策。"
  end

  def page_keywords(default_kw = nil)
    k = content_for(:page_keywords)
    k.presence || default_kw || "股票分析,港股,美股,A股,财务数据,金字塔评分,智能选股,行业对比,投资分析"
  end

  # OG 类型：默认 website；文章页等需单独类型时用 set_og_type 覆盖
  def set_og_type(type)
    content_for(:og_type, type)
  end

  def page_og_type
    content_for(:og_type).presence || "website"
  end

  # ── JSON-LD 结构化数据 ──────────────────────────────────
  # 页面调用 add_json_ld(hash) 追加自己的结构化数据；layout 头部统一渲染。
  # 全站 Organization 由 layout 直接渲染，见 organization_json_ld。
  def add_json_ld(data)
    content_for(:page_json_ld, json_ld_script(data))
  end

  def json_ld_script(data)
    raw %(<script type="application/ld+json">#{json_escape(data.to_json)}</script>)
  end

  # 全站 Organization（品牌 + 社交媒体链接，来自 footer 真实地址）
  def organization_json_ld
    {
      "@context": "https://schema.org",
      "@type": "Organization",
      "name": "HOLDLE",
      "url": "https://www.holdle.com/",
      "logo": BRAND_LOGO_URL,
      "description": "HOLDLE 投研助手——把 17 年投资方法论装进你的 AI",
      "sameAs": [
        "https://www.youtube.com/@EmileSu",
        "https://space.bilibili.com/270587047"
      ]
    }
  end

  # 首页 FAQ 数据（单一数据源）。⚠️ 修改首页 FAQ 区块文案时，请同步更新此常量，
  # 保证 FAQPage JSON-LD 与页面展示保持一致（见 home/index.html.erb 的 FAQ 区块）。
  HOME_FAQ_DATA = [
    ["适合什么人学习？", "对未来有更高追求，希望凭自己的智慧独立去做投资交易的人。萌新手能树立正确的投资交易意识，少走弯路、少掉坑；多年老手可对比这里的方法和原则是否殊途同归。一定会让你成为更好的自己。"],
    ["会不会很难？", "比想象的简单得多，收获的大小取决于你学习的耐心与对这件事的诚心。交易无非解决三个问题：买卖什么、什么时候买卖、什么价格买卖。尽量少用金融术语，用文字加视频让你轻松易懂。"],
    ["能学到什么？", "成为专业交易者必备的素质：用简单高效的财务分析方法找出具备长期上涨潜力的股票、如何等待最佳交易时机、买卖等环节的优化处理、高效率分散投资的方法、避免交易中的各种陷阱，原则同样适用于外汇、期货等。这里是一个持续成长、持续更新的学习社区。"],
    ["有荐股群吗？", "有会员群，但没有荐股群。不会开任何每日荐股、牛股推荐之类的群，目的是授人以渔，让你学会一套长期经过实践检验、能提高胜率的交易方法。荐股群容易被不良股票诈骗者利用，轻信很可能造成经济损失。"]
  ].freeze

  # 首页 FAQPage（数据源为上方 HOME_FAQ_DATA 单一常量）
  def home_faq_json_ld
    {
      "@context": "https://schema.org",
      "@type": "FAQPage",
      "mainEntity": HOME_FAQ_DATA.map do |q, a|
        { "@type": "Question", "name": q, "acceptedAnswer": { "@type": "Answer", "text": a } }
      end
    }
  end

  # 股票详情页面包屑（当前无市场列表页路由，故仅 首页 > 股票名(代码)）
  def stock_breadcrumb_json_ld(stock)
    name = stock.name.presence || stock.symbol
    {
      "@context": "https://schema.org",
      "@type": "BreadcrumbList",
      "itemListElement": [
        { "@type": "ListItem", "position": 1, "name": "首页", "item": "https://www.holdle.com/" },
        { "@type": "ListItem", "position": 2, "name": "#{name}(#{stock.symbol})" }
      ]
    }
  end

  # /pyramid 面包屑
  def pyramid_breadcrumb_json_ld
    {
      "@context": "https://schema.org",
      "@type": "BreadcrumbList",
      "itemListElement": [
        { "@type": "ListItem", "position": 1, "name": "首页", "item": "https://www.holdle.com/" },
        { "@type": "ListItem", "position": 2, "name": "金字塔评分 - 股票智能排行" }
      ]
    }
  end

  # 文章详情 Article schema（仅公开文章由视图注入；.compact 丢弃 nil 时间字段）
  def article_json_ld(article)
    {
      "@context": "https://schema.org",
      "@type": "Article",
      "headline": article.title,
      "datePublished": (article.published_at || article.created_at)&.iso8601,
      "dateModified": article.updated_at&.iso8601,
      "author": { "@type": "Organization", "name": "HOLDLE" },
      "publisher": {
        "@type": "Organization",
        "name": "HOLDLE",
        "logo": { "@type": "ImageObject", "url": BRAND_LOGO_URL }
      },
      "mainEntityOfPage": "https://www.holdle.com/articles/#{article.id}"
    }.compact
  end

  # 市场代码转中文
  def market_label(market)
    case market
    when "US" then "美股"
    when "HK" then "港股"
    when "CN" then "A股"
    else market
    end
  end

  # 市场主题色徽章类（A股绿 / 港股琥珀 / 美股蓝）
  # 用于金字塔警示标签、详情页市场徽章、行业/板块徽章等，全站统一
  def market_badge_class(market)
    case market
    when "CN" then "bg-green-100 text-green-800"
    when "HK" then "bg-amber-100 text-amber-800"
    else "bg-blue-100 text-blue-800"
    end
  end

  # 市场主题色文字类（与 market_badge_class 同一色系，取 600 档适配小图标）
  # 用于已收藏星标等无底色小图标的着色，全站统一
  def market_star_class(market)
    case market
    when "CN" then "text-green-600"
    when "HK" then "text-amber-600"
    else "text-blue-600"
    end
  end

  # 市场主题色滑动开关开启态底色（与 market_star_class 同一色系，600 档）
  # 用于详情页对比栏次新股开关，全站开关统一
  def market_switch_bg_class(market)
    case market
    when "CN" then "peer-checked:bg-green-600"
    when "HK" then "peer-checked:bg-amber-600"
    else "peer-checked:bg-blue-600"
    end
  end

  # 市场主题色对比栏选中态（与 market_star_class 同一色系）：
  # 行底色取 50 档浅底，序号徽章取 600 档实底白字，用于详情页右侧对比栏当前股票
  def market_selected_row_bg_class(market)
    case market
    when "CN" then "bg-green-50"
    when "HK" then "bg-amber-50"
    else "bg-blue-50"
    end
  end

  def market_selected_badge_class(market)
    case market
    when "CN" then "bg-green-600 text-white"
    when "HK" then "bg-amber-600 text-white"
    else "bg-blue-600 text-white"
    end
  end

  # A股板块徽章元数据（单字 + 悬停全称 + 板块色）：
  # 科创=蓝 / 创业=橙 / 北交所=紫红，描边低饱和风格，视觉权重低于市场实心徽章
  BOARD_BADGE_META = {
    "star"    => { char: "科", label: "科创板", css: "border-blue-200 text-blue-600" },
    "chinext" => { char: "创", label: "创业板", css: "border-orange-200 text-orange-600" },
    "bse"     => { char: "北", label: "北交所", css: "border-purple-200 text-purple-600" }
  }.freeze

  # 按板块 key 渲染徽章；主板/港股/美股（key 为 nil）返回空串
  def board_badge_tag(board)
    meta = BOARD_BADGE_META[board]
    return "".html_safe unless meta
    tag.span meta[:char], title: meta[:label],
             class: "ml-1 inline-flex items-center justify-center px-1 py-px text-hl-11 font-medium leading-none rounded border align-middle shrink-0 #{meta[:css]}"
  end

  # 股票名称后的板块徽章（Stock 版）：列表/详情/搜索/对比栏全站统一入口
  def board_badge(stock)
    board_badge_tag(stock&.cn_board)
  end

  # 金字塔警示标签的紧凑文字颜色（对比栏窄栏使用，按严重程度区分）
  def pyramid_tag_text_class(tag)
    case tag
    when "亏损年份" then "text-red-500"
    when "数据<5年" then "text-amber-600"
    else "text-muted-3"
    end
  end

  # 财务表右侧季报同比两列的市场主题样式
  # head：表头底色（100 档，与徽章一致）；cell：单元格底色（50 档，大面积浅底保证数字可读）；
  # hover：该市场列 hover 加深时用的 CSS 变量类（配合 application.tailwind.css 的 .financial-row 分区高亮）
  def market_financial_column_classes(market)
    case market
    when "CN" then { head: "bg-green-100", cell: "bg-green-50", hover: "hl-quarter-hover-cn" }
    when "HK" then { head: "bg-amber-100", cell: "bg-amber-50", hover: "hl-quarter-hover-hk" }
    else { head: "bg-blue-100", cell: "bg-blue-50", hover: "hl-quarter-hover-us" }
    end
  end

  # ── 筛选结果页小图标 ─────────────────────────────
  # 内联 SVG（Heroicons 24px 线条/实心路径），全站无图标字体依赖，颜色继承调用处的 text-* 类。
  # 目前用于 /screener 结果表：次新股（钟表）与已收藏（星标），图标与表头图例共用同一份定义。
  ICON_NEW_LISTING_PATH = "M12 6v6h4.5m4.5 0a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z".freeze
  ICON_FAVORITE_PATH = "M10.788 3.21c.448-1.077 1.976-1.077 2.424 0l2.082 5.006 5.404.433c1.164.093 1.636 1.545.749 2.305l-4.117 3.527 1.257 5.273c.271 1.136-.964 2.033-1.96 1.425L12 18.354 7.373 21.18c-.996.608-2.231-.29-1.96-1.425l1.257-5.273-4.117-3.527c-.887-.76-.415-2.212.749-2.305l5.404-.433 2.082-5.006Z".freeze

  # 次新股图标：钟表，寓意上市时间短
  def new_listing_icon_tag(class_name: "w-3 h-3")
    tag.svg(
      tag.path(nil, d: ICON_NEW_LISTING_PATH, "stroke-linecap": "round", "stroke-linejoin": "round"),
      class: class_name, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor",
      "stroke-width": 2, "aria-hidden": "true"
    )
  end

  # 已收藏图标：实心星
  def favorite_icon_tag(class_name: "w-3 h-3")
    tag.svg(
      tag.path(nil, d: ICON_FAVORITE_PATH, "fill-rule": "evenodd", "clip-rule": "evenodd", fill: "currentColor"),
      class: class_name, viewBox: "0 0 24 24", fill: "currentColor", "aria-hidden": "true"
    )
  end

  # ── 设备检测 ─────────────────────────────────────

  def mobile_device?
    request.user_agent =~ /Mobile|webOS|iPhone|iPad|Android|BlackBerry|Windows Phone|Opera Mini|IEMobile/i
  end

  def wechat_browser?
    request.user_agent.to_s.include?("MicroMessenger")
  end

  # ── 原有方法 ─────────────────────────────────────

  def human_role(role)
    case role
    when "super_admin" then "超级管理员"
    when "admin" then "管理员"
    when "member" then "会员"
    when "student" then "课程学员"
    when "user" then "访客"
    else role.humanize
    end
  end

  # 内容访问级别标签（三级阶梯：0=公开 1=学员 2=会员，见迁移 20261104120000）
  def access_level_label(level)
    case level.to_i
    when User::TIER_STUDENT then "学员"
    when User::TIER_MEMBER then "会员"
    else "公开"
    end
  end

  # 课程目录/详情页档位标签（对外营销口径：免费开放/学员专享/会员专享）
  def access_level_badge_label(level)
    case level.to_i
    when User::TIER_STUDENT then "学员专享"
    when User::TIER_MEMBER then "会员专享"
    else "免费开放"
    end
  end

  # 内容访问不足时的引导文案：按所需档位区分学员 / 会员
  def tier_unlock_hint(level)
    level.to_i == User::TIER_STUDENT ? "该内容为课程学员专属，¥268 开通后可见" : "该内容为会员专属，升级会员后可见"
  end

  def user_avatar_tag(user, css_class: "", size: nil)
    size_css = size || "w-10 h-10"

    if user.avatar.present?
      tag.img(
        src: user.avatar,
        alt: user.nickname.presence || "avatar",
        class: "#{size_css} rounded object-cover shrink-0 #{css_class}",
        onerror: "this.onerror=null;this.style.display='none';this.nextElementSibling.style.display='flex'"
      ) + tag.div(
        user.avatar_char,
        class: "#{size_css} rounded bg-link flex items-center justify-center text-white font-bold shrink-0 #{css_class}",
        style: "display:none"
      )
    else
      tag.div(
        user.avatar_char,
        class: "#{size_css} rounded bg-link flex items-center justify-center text-white font-bold shrink-0 #{css_class}"
      )
    end
  end
end
