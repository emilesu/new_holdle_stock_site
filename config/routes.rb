Rails.application.routes.draw do

  # Devise OAuth回调路由
  devise_for :users, controllers: { sessions: 'sessions', registrations: 'users/registrations', omniauth_callbacks: 'users/omniauth_callbacks', passwords: 'users/password_resets' }

  # OAuth失败跳转路由
  devise_scope :user do
    get '/users/oauth_failure', to: 'sessions#oauth_failure', as: :oauth_failure
  end

  # B站数据API回调地址
  match '/oauth/callback', to: 'bilibili/callbacks#create', via: [:get, :post], as: :bilibili_callback

  get "up" => "rails/health#show", as: :rails_health_check

  # sitemap（SEO）
  get "/sitemap.xml", to: "sitemaps#index", as: :sitemap_index
  get "/sitemap-static.xml", to: "sitemaps#static", as: :sitemap_static
  get "/sitemap-articles.xml", to: "sitemaps#articles", as: :sitemap_articles
  get "/sitemap-stocks-:id.xml", to: "sitemaps#stocks", as: :sitemap_stocks, id: /\d+/

  root "home#index"

  resources :user_favorites, only: [:create, :update, :destroy]

  resources :stocks, only: [:show] do
    member do
      get :radar_comparison
      get :indicator_detail
      get :monthly_trend
      get :industry_comparison
    end
    collection do
      get :autocomplete
    end
  end

  get "pyramid", to: "pyramids#index"
  get "pyramid/compare", to: "pyramids#compare"
  get "pyramid/update_sectors", to: "pyramids#update_sectors"
  get "pyramid/update_industries", to: "pyramids#update_industries"
  get "pyramid/update_list", to: "pyramids#update_list"
  get "pyramid/load_more", to: "pyramids#load_more"
  get "pyramid/permission", to: "pyramids#permission"

  # 股票筛选（会员专属）
  get "screener", to: "screeners#index", as: :screener
  get "screener/filters", to: "screeners#filters", as: :screener_filters

  # 月K开窗观察（会员可见，数据为 DSH 月批快照，见 01/02 文档 v0.3）
  get "window-watch", to: "window_watch#index", as: :window_watch

  resources :courses, only: [:index, :show]
  resources :lessons, only: [:show]
  resources :articles, only: [:index, :show]

  get "join", to: "pages#join"
  # SKU 套餐选购页（v1.40.0 由 preview/plans 转正；购买按钮走 orders/new 新流程）
  get "plans", to: "pages#plans"

  # 注册引导（新用户首次注册后进入；admin 可 ?preview=1 预览）
  get "onboarding", to: "onboardings#show", as: :onboarding
  post "onboarding/complete", to: "onboardings#complete", as: :onboarding_complete

  # 服务协议 / 隐私政策（公开静态页）
  get "terms", to: "legal#terms"
  get "privacy", to: "legal#privacy"

  # AI 助手教程页（v1.39.0 由 preview/ai_assistant 转正）
  get "ai-assistant", to: "ai_assistants#show", as: :ai_assistant

  get "video", to: "pages#video"
  get "about", to: "pages#about"

  # 企业质量档案前台详情（付费会员可见；全站唯一入口在股票详情页，不设列表页；详情路径已锁定不改）
  get "archive/:symbol", to: "profiles#show", constraints: { symbol: /[A-Za-z0-9._-]+/ }
  get "archive/:symbol/:period_code", to: "profiles#show",
      constraints: { symbol: /[A-Za-z0-9._-]+/, period_code: /\d{4}(A|H1|Q1|Q3)/ }

  # 微信支付订单
  resources :orders, only: [:new, :create, :show] do
    member do
      get :status
    end
  end

  # 微信支付回调
  namespace :wechat do
    post "pay_callbacks", to: "pay_callbacks#create"
  end

  # 支付宝支付回调（订单码扫码 + 手机网站支付）
  namespace :alipay do
    post "notify", to: "payments#notify"
    get "return", to: "payments#return_url", as: :return
  end

  # PayPal 支付回调（海外用户 USD）
  namespace :paypal do
    get "return", to: "payments#return_url"
    get "cancel", to: "payments#cancel"
    post "webhook", to: "payments#webhook"
  end

  # T7 计费后台：MCP 服务三步扣次接口（内部 token 鉴权，见 03_T7计费后台设计_v0.2.md）
  namespace :api do
    namespace :v1 do
      namespace :mcp do
        post :precheck
        post :confirm
        post :release
      end

      # 企业质量档案只读数据接口（Bearer token 鉴权，见 企业质量档案接口对齐方案_20261012.md）
      get "archive/pyramid", to: "archive#pyramid"
      get "archive/financials", to: "archive#financials"
      get "archive/ranking", to: "archive#ranking"

      # 企业质量档案发布通道（Bearer HOLDLE_PUBLISH_TOKEN 鉴权，见 19/20/22 对齐系列）
      get "archive/profiles", to: "archive_profiles#index"
      post "archive/profiles", to: "archive_profiles#create"
      post "archive/profiles/:id/withdraw", to: "archive_profiles#withdraw"

      # 开窗页面月批快照 ingest（Bearer HOLDLE_WINDOW_TOKEN 鉴权，契约 02 v0.3 §四）
      post "window_watch/snapshots", to: "window_watch/snapshots#create"
    end
  end

  # 前台登录用户会话页（微信式消息流：一问一答正序展示，向上翻历史）
  get  "/messages",         to: "messages#show",    as: :messages
  post "/messages",         to: "messages#create"
  get  "/messages/earlier", to: "messages#earlier", as: :earlier_messages

  namespace :users do
    get "profile", to: "profiles#show", as: :profile
    post "profile/regenerate_api_key", to: "profiles#regenerate_api_key", as: :regenerate_api_key
    get "profile/edit", to: "profiles#edit", as: :edit_profile
    patch "profile", to: "profiles#update"
    get "profile/favorites", to: "profiles#favorites", as: :profile_favorites
    # PR-4 账号绑定管理：发起第三方授权绑定 / 解绑
    get "identities/:provider/link", to: "identities#link", as: :link_identity
    delete "identities/:id", to: "identities#destroy", as: :identity
    delete "wechat_credentials", to: "identities#unlink_wechat", as: :unlink_wechat
    # PR-6 绑定真实邮箱：发验证码 / 验码并提交
    post "email_binding/code", to: "email_bindings#create", as: :email_binding_code
    patch "email_binding", to: "email_bindings#update", as: :email_binding
    # 登录态设置/修改登录密码（绑定邮箱验证码方式，免当前密码）
    post "password_setting/code", to: "password_settings#create", as: :password_setting_code
    patch "password_setting", to: "password_settings#update", as: :password_setting
    # PR-7 自助归并：用原账号邮箱+密码验证后并入老账号
    post "claim", to: "claims#create", as: :claim
  end

  namespace :admin do
    root to: "dashboard#index"
    
    # 爬虫管理：任务定义来自 DataSources::CrawlerRegistry，后台只传 task_key
    get  "stock_crawlers",           to: "stock_crawlers#index"
    post "stock_crawlers/:task_key", to: "stock_crawlers#create", as: :run_stock_crawler

    # 爬虫执行历史与重试
    resources :crawler_executions, only: [:index, :show] do
      member { post :retry }
    end

    # 数据看板：覆盖率与新鲜度、批量补抓
    get  "stock_data",         to: "stock_data#index"
    post "stock_data/recrawl", to: "stock_data#recrawl", as: :recrawl_stock_data

    # 数据质量问题台账
    get  "data_quality",             to: "data_quality#index"
    post "data_quality/:id/resolve", to: "data_quality#resolve", as: :resolve_data_quality

    # 管理员后台会话管理：列表按用户聚合，详情正序消息流，回复=新建 admin 消息
    resources :messages, only: [:index, :destroy] do
      member { patch :restore } # 恢复软删除消息
    end
    get  "messages/:user_id",       to: "messages#show",  as: :message_thread  # 某用户的会话详情
    post "messages/:user_id/reply", to: "messages#reply", as: :reply_message_thread
    
    resources :users, only: [:index, :show, :new, :create, :edit, :update, :destroy] do
      member do
        post :adjust_api_key_quota  # 调整 key 次数（补偿）
        post :disable_api_key       # 停用 key
        post :enable_api_key        # 启用 key
        post :regenerate_api_key    # 重新生成 key
        get :merge_form             # PR-5 账号归并表单
        post :merge                 # PR-5 执行归并
      end
    end

    # T7 Phase2：套餐只读
    resources :plans, only: [:index]

    # T7 Phase3：AI 提问分析报表（只读）
    get "usage_analytics", to: "usage_analytics#index"
    get "video_attribution", to: "video_attribution#index"
    resources :stocks, only: [:index, :show, :edit, :update] do
      collection do
        get :sectors
      end
      member do
        post :recalculate_pyramid
      end
    end
    resources :courses do
      resources :chapters do
        resources :lessons
      end
    end
    resources :articles
    resources :videos

    # 企业质量档案人工闸门（审核发布/撤回/回滚/手动编辑/批量处理）
    resources :profiles, only: [:index, :show, :edit, :update] do
      member do
        post :publish
        post :withdraw
        post :rollback
      end
      collection do
        post :bulk_review  # 批量发布前的逐条摘要确认页
        post :bulk_apply   # 执行批量发布/批量撤回
      end
    end

    # 后台订单管理
    resources :orders, only: [:index, :show]

    # resources :payment_records, only: [:index, :show]  # 待开发
  end
end
