# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.1].define(version: 2027_01_02_123000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "plpgsql"

  create_table "api_key_adjustments", comment: "API key 次数调整记录", force: :cascade do |t|
    t.bigint "api_key_id", null: false, comment: "被调整的 key"
    t.bigint "user_id", null: false, comment: "key 所属用户"
    t.bigint "admin_id", null: false, comment: "操作管理员"
    t.integer "delta", null: false, comment: "调整次数（正=加，负=减）"
    t.string "reason", comment: "调整原因/备注"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["admin_id"], name: "index_api_key_adjustments_on_admin_id"
    t.index ["api_key_id"], name: "index_api_key_adjustments_on_api_key_id"
    t.index ["user_id"], name: "index_api_key_adjustments_on_user_id"
  end

  create_table "api_keys", force: :cascade do |t|
    t.string "key_hash", null: false, comment: "SHA256(key)，不存明文"
    t.string "key_prefix", null: false, comment: "前 11 位（hl_ + 前 8 位 hex），展示用"
    t.bigint "user_id", null: false
    t.string "plan_code", null: false, comment: "当前套餐"
    t.string "status", default: "active", null: false, comment: "active/disabled/revoked"
    t.integer "quota_remaining", comment: "剩余次数（member_permanent=nil 无限）"
    t.integer "quota_total", default: 0, comment: "总次数（累计充值次数）"
    t.datetime "last_used_at", comment: "最近使用"
    t.string "disabled_reason", comment: "停用原因"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "key_plaintext", comment: "Key 明文（Rails 加密存储，供 profile 页展示与复制）"
    t.index ["key_hash"], name: "index_api_keys_on_key_hash", unique: true
    t.index ["user_id", "status"], name: "index_api_keys_on_user_id_and_status"
    t.index ["user_id"], name: "index_api_keys_on_user_id"
  end

  create_table "articles", comment: "AI复盘报告文章表", force: :cascade do |t|
    t.string "title", null: false, comment: "文章标题"
    t.text "summary", comment: "简介/摘要"
    t.text "content", comment: "Markdown 正文内容"
    t.boolean "is_published", default: false, comment: "发布状态(false=草稿, true=发布)"
    t.integer "access_level", default: 0, comment: "访问级别(0=公开, 1=学员, 2=会员)"
    t.integer "sort", default: 0, comment: "排序权重"
    t.datetime "published_at", comment: "发布时间"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["published_at"], name: "index_articles_on_published_at"
  end

  create_table "baidu_push_states", force: :cascade do |t|
    t.date "push_date", null: false, comment: "对应配额日期"
    t.integer "remain", default: 0, comment: "当日剩余可推条数（百度返回）"
    t.boolean "over_quota", default: false, null: false, comment: "当日是否已超配额"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "baidu_push_urls", force: :cascade do |t|
    t.string "url", null: false, comment: "已推送的绝对 URL"
    t.datetime "pushed_at", null: false, comment: "推送成功时间"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["url"], name: "index_baidu_push_urls_on_url", unique: true
  end

  create_table "balance_sheets", force: :cascade do |t|
    t.bigint "financial_report_id", null: false, comment: "关联财务报告主表ID"
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.date "report_date", null: false, comment: "财报日期"
    t.string "market", default: "US", null: false, comment: "市场类型（US/A股等）"
    t.string "report_type", comment: "报告类型（年度/季度）"
    t.string "currency", comment: "货币类型"
    t.decimal "total_assets", precision: 20, scale: 2, comment: "总资产"
    t.decimal "total_liabilities", precision: 20, scale: 2, comment: "总负债"
    t.decimal "total_equity", precision: 20, scale: 2, comment: "股东权益合计"
    t.decimal "current_assets", precision: 20, scale: 2, comment: "流动资产"
    t.decimal "current_liabilities", precision: 20, scale: 2, comment: "流动负债"
    t.decimal "cash_and_cash_equivalents", precision: 20, scale: 2, comment: "现金及现金等价物"
    t.decimal "accounts_receivable", precision: 20, scale: 2, comment: "应收账款"
    t.decimal "inventory", precision: 20, scale: 2, comment: "存货"
    t.decimal "property_plant_equipment", precision: 20, scale: 2, comment: "固定资产"
    t.decimal "long_term_debt", precision: 20, scale: 2, comment: "长期负债"
    t.decimal "short_term_debt", precision: 20, scale: 2, comment: "短期负债"
    t.decimal "retained_earnings", precision: 20, scale: 2, comment: "留存收益"
    t.decimal "intangible_assets", precision: 20, scale: 2, comment: "无形资产"
    t.decimal "goodwill", precision: 20, scale: 2, comment: "商誉"
    t.decimal "investments", precision: 20, scale: 2, comment: "投资"
    t.decimal "other_current_assets", precision: 20, scale: 2, comment: "其他流动资产"
    t.decimal "other_non_current_assets", precision: 20, scale: 2, comment: "其他非流动资产"
    t.decimal "other_current_liabilities", precision: 20, scale: 2, comment: "其他流动负债"
    t.decimal "other_non_current_liabilities", precision: 20, scale: 2, comment: "其他非流动负债"
    t.decimal "common_stock", precision: 20, scale: 2, comment: "普通股"
    t.decimal "additional_paid_in_capital", precision: 20, scale: 2, comment: "资本公积"
    t.decimal "treasury_stock", precision: 20, scale: 2, comment: "库存股"
    t.decimal "non_controlling_interest", precision: 20, scale: 2, comment: "非控制权益"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "period_type", default: "annual", null: false, comment: "期次类型（annual/q1/h1/q3，累计口径）"
    t.decimal "parent_equity", precision: 20, scale: 2, comment: "归母净资产（源TOTAL_PARENT_EQUITY）"
    t.decimal "bond_payable", precision: 20, scale: 2, comment: "应付债券（源BOND_PAYABLE）"
    t.decimal "noncurrent_liab_1year", precision: 20, scale: 2, comment: "一年内到期的非流动负债（源NONCURRENT_LIAB_1YEAR）"
    t.index ["financial_report_id", "report_date"], name: "idx_balance_sheets_report_date"
    t.index ["financial_report_id"], name: "index_balance_sheets_on_financial_report_id"
    t.index ["stock_id", "period_type", "report_date"], name: "idx_balance_sheets_stock_period_date"
    t.index ["stock_id", "report_date", "market"], name: "index_balance_sheets_on_stock_id_and_report_date_and_market", unique: true
    t.index ["stock_id"], name: "index_balance_sheets_on_stock_id"
  end

  create_table "cash_flows", force: :cascade do |t|
    t.bigint "financial_report_id", null: false, comment: "关联财务报告主表ID"
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.date "report_date", null: false, comment: "财报日期"
    t.string "market", default: "US", null: false, comment: "市场类型（US/A股等）"
    t.string "report_type", comment: "报告类型（年度/季度）"
    t.decimal "operating_cash_flow", precision: 20, scale: 2, comment: "经营活动现金流量净额"
    t.decimal "investing_cash_flow", precision: 20, scale: 2, comment: "投资活动现金流量净额"
    t.decimal "financing_cash_flow", precision: 20, scale: 2, comment: "筹资活动现金流量净额"
    t.decimal "net_cash_change", precision: 20, scale: 2, comment: "现金及等价物净增加额"
    t.decimal "beginning_cash", precision: 20, scale: 2, comment: "期初现金及等价物"
    t.decimal "ending_cash", precision: 20, scale: 2, comment: "期末现金及等价物"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "period_type", default: "annual", null: false, comment: "期次类型（annual/q1/h1/q3，累计口径）"
    t.string "currency", comment: "已核验的报告现金流科目币种"
    t.index ["financial_report_id", "report_date"], name: "idx_cash_flows_report_date"
    t.index ["financial_report_id"], name: "index_cash_flows_on_financial_report_id"
    t.index ["stock_id", "period_type", "report_date"], name: "idx_cash_flows_stock_period_date"
    t.index ["stock_id", "report_date", "market"], name: "index_cash_flows_on_stock_id_and_report_date_and_market", unique: true
    t.index ["stock_id"], name: "index_cash_flows_on_stock_id"
  end

  create_table "chapters", force: :cascade do |t|
    t.string "title"
    t.text "summary"
    t.integer "sort_num", default: 0
    t.boolean "is_published", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "course_id", null: false
    t.integer "access_level", comment: "访问级别（null=继承课程，0=公开，1=学员，2=会员）"
    t.index ["course_id"], name: "index_chapters_on_course_id"
  end

  create_table "courses", force: :cascade do |t|
    t.string "title", null: false
    t.text "description"
    t.boolean "is_published", default: false
    t.integer "access_level", default: 0, comment: "访问级别(0=公开, 1=学员, 2=会员)"
    t.integer "sort", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "cover", comment: "封面图片URL"
  end

  create_table "crawler_executions", force: :cascade do |t|
    t.string "task_name", null: false
    t.string "status", default: "success", null: false
    t.string "message"
    t.decimal "duration", precision: 10, scale: 2
    t.datetime "executed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "task_key", comment: "注册表任务 key（DataSources::CrawlerRegistry），历史记录为 NULL"
    t.string "trigger_source", default: "manual", null: false, comment: "触发来源（manual/schedule/retry）"
    t.string "market", comment: "涉及市场（US/HK/CN），便于筛选"
    t.jsonb "params", default: {}, null: false, comment: "本次执行参数（stock_ids/after_stock_id/mode/stale_after）"
    t.integer "total_count", default: 0, null: false, comment: "目标股票总数"
    t.integer "processed_count", default: 0, null: false, comment: "已处理数量"
    t.integer "success_count", default: 0, null: false, comment: "成功数量"
    t.integer "failed_count", default: 0, null: false, comment: "失败数量"
    t.string "progress_message", comment: "高频刷新的进度文案"
    t.jsonb "checkpoint", default: {}, null: false, comment: "断点（如 {\"last_unit_id\": 12345}），供中断后续跑"
    t.text "error_detail", comment: "异常类/消息/堆栈前 20 行"
    t.datetime "heartbeat_at", comment: "心跳时间，看门狗据此判定执行进程是否已死"
    t.datetime "finished_at", comment: "结束时间"
    t.index ["executed_at"], name: "index_crawler_executions_on_executed_at"
    t.index ["status", "heartbeat_at"], name: "idx_crawler_executions_status_heartbeat_at"
    t.index ["task_key", "executed_at"], name: "idx_crawler_executions_task_key_executed_at"
  end

  create_table "data_quality_issues", comment: "数据质量问题台账", force: :cascade do |t|
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.string "market", null: false, comment: "市场类型（US/HK/CN）"
    t.string "data_type", null: false, comment: "数据类型（financial/monthly_bar）"
    t.string "issue_type", null: false, comment: "问题类型（month_gap/hfq_factor_decrease/ratio_deviation/partial_period/empty_financials/future_report_date/value_overflow）"
    t.string "severity", default: "warning", null: false, comment: "严重级别（info/warning/error）"
    t.jsonb "detail", default: {}, null: false, comment: "问题细节（区间、字段名、数值等）"
    t.datetime "detected_at", null: false, comment: "最近一次检出时间"
    t.datetime "resolved_at", comment: "处理时间（NULL=未处理）"
    t.string "resolution", comment: "处理说明（manual/ignored 等）"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["data_type", "severity"], name: "idx_dq_issues_type_severity"
    t.index ["market", "resolved_at"], name: "idx_dq_issues_market_resolved"
    t.index ["stock_id", "data_type", "issue_type"], name: "idx_dq_issues_open_unique", unique: true, where: "(resolved_at IS NULL)"
  end

  create_table "email_verifications", comment: "邮箱验证码（PR-6：绑定真实邮箱等场景；只存摘要不存明文）", force: :cascade do |t|
    t.string "email", null: false
    t.string "purpose", null: false, comment: "bind_email=绑定/换绑邮箱"
    t.string "code_digest", null: false
    t.datetime "expires_at", null: false
    t.integer "attempt_count", default: 0, null: false
    t.string "ip"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_email_verifications_on_created_at"
    t.index ["email", "purpose"], name: "index_email_verifications_on_email_and_purpose"
  end

  create_table "financial_indicators", force: :cascade do |t|
    t.bigint "financial_report_id", null: false, comment: "关联财务报告主表ID"
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.date "report_date", null: false, comment: "财报日期"
    t.string "market", default: "US", null: false, comment: "市场类型（US/A股等）"
    t.string "report_type", comment: "报告类型（年度/季度）"
    t.decimal "basic_eps", precision: 20, scale: 2, comment: "基本每股收益"
    t.decimal "diluted_eps", precision: 20, scale: 2, comment: "稀释每股收益"
    t.decimal "nav_ps", precision: 20, scale: 2, comment: "每股净资产"
    t.decimal "ncf_from_oa_ps", precision: 20, scale: 2, comment: "每股经营现金流"
    t.decimal "capital_reserve", precision: 20, scale: 2, comment: "资本公积"
    t.decimal "roe_avg", precision: 20, scale: 2, comment: "平均净资产收益率"
    t.decimal "roe_ttm", precision: 20, scale: 2, comment: "TTM净资产收益率"
    t.decimal "net_interest_of_ta", precision: 20, scale: 2, comment: "总资产净利率"
    t.decimal "net_sales_rate", precision: 20, scale: 2, comment: "销售净利率"
    t.decimal "asset_liab_ratio", precision: 20, scale: 2, comment: "资产负债率"
    t.decimal "current_ratio", precision: 20, scale: 2, comment: "流动比率"
    t.decimal "quick_ratio", precision: 20, scale: 2, comment: "速动比率"
    t.decimal "gross_margin", precision: 20, scale: 2, comment: "毛利率"
    t.decimal "operating_margin", precision: 20, scale: 2, comment: "营业利润率"
    t.decimal "ebitda_margin", precision: 20, scale: 2, comment: "EBITDA利润率"
    t.decimal "pe_ratio", precision: 20, scale: 2, comment: "市盈率"
    t.decimal "pb_ratio", precision: 20, scale: 2, comment: "市净率"
    t.decimal "ps_ratio", precision: 20, scale: 2, comment: "市销率"
    t.decimal "dividend_yield", precision: 20, scale: 2, comment: "股息率"
    t.decimal "payout_ratio", precision: 20, scale: 2, comment: "派息率"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "period_type", default: "annual", null: false, comment: "期次类型（annual/q1/h1/q3，累计口径）"
    t.decimal "deducted_net_profit", precision: 20, scale: 2, comment: "扣非归母净利润"
    t.decimal "deducted_roe_weighted", precision: 20, scale: 2, comment: "扣非加权平均ROE"
    t.date "disclosed_at", comment: "披露日期"
    t.decimal "eps_diluted", precision: 20, scale: 2, comment: "稀释每股收益（源EPSXS）"
    t.decimal "unlevered_roe", precision: 20, scale: 2, comment: "无杠杆ROE%（口径B：归母净利TTM+税后净财务费用 ÷ 归母净资产+有息负债）"
    t.integer "unlevered_roe_flag", comment: "无杠杆ROE状态（0正常/1未披露/2净资产≤0/3金融股；NULL=未计算）"
    t.string "currency", comment: "已核验的基本每股收益币种"
    t.index ["financial_report_id", "report_date"], name: "idx_fin_indicators_report_date"
    t.index ["financial_report_id"], name: "index_financial_indicators_on_financial_report_id"
    t.index ["report_date"], name: "idx_fi_annual_report_date", where: "((period_type)::text = 'annual'::text)"
    t.index ["stock_id", "period_type", "report_date"], name: "idx_financial_indicators_stock_period_date"
    t.index ["stock_id", "report_date", "market"], name: "idx_on_stock_id_report_date_market_cbb7ad04c1", unique: true
    t.index ["stock_id"], name: "index_financial_indicators_on_stock_id"
  end

  create_table "financial_reports", force: :cascade do |t|
    t.bigint "stock_id", null: false
    t.date "report_date"
    t.string "report_type"
    t.string "currency"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "market", default: "US", null: false, comment: "市场类型（US/A股等）"
    t.string "status", default: "pending", comment: "爬取状态（pending/success/failed）"
    t.integer "retry_count", default: 0, comment: "重试次数"
    t.datetime "last_crawled_at", comment: "最后爬取时间"
    t.string "period_type", default: "annual", null: false, comment: "期次类型（annual/q1/h1/q3，累计口径）"
    t.jsonb "currency_evidence", comment: "美股独立币种核验来源、金额指纹与复核状态"
    t.index ["market"], name: "index_financial_reports_on_market"
    t.index ["stock_id", "period_type", "report_date"], name: "idx_financial_reports_stock_period_date"
    t.index ["stock_id", "report_date", "report_type"], name: "idx_on_stock_id_report_date_report_type_c30446abbc", unique: true
    t.index ["stock_id", "report_date"], name: "idx_financial_reports_stock_date"
    t.index ["stock_id", "status"], name: "idx_financial_reports_stock_status"
    t.index ["stock_id"], name: "index_financial_reports_on_stock_id"
  end

  create_table "identities", comment: "第三方登录凭据（PR-3：Google 等 OAuth 凭据与账号解耦，按 provider+uid 精确归一）", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "provider", null: false
    t.string "uid", null: false
    t.string "email", comment: "绑定时的第三方邮箱快照（仅审计参考，匹配以 uid 为准）"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["provider", "uid"], name: "index_identities_on_provider_and_uid", unique: true
    t.index ["user_id"], name: "index_identities_on_user_id"
  end

  create_table "income_statements", force: :cascade do |t|
    t.bigint "financial_report_id", null: false, comment: "关联财务报告主表ID"
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.date "report_date", null: false, comment: "财报日期"
    t.string "market", default: "US", null: false, comment: "市场类型（US/A股等）"
    t.string "report_type", comment: "报告类型（年度/季度）"
    t.string "currency", comment: "货币类型"
    t.decimal "total_revenue", precision: 20, scale: 2, comment: "总营收"
    t.decimal "operating_revenue", precision: 20, scale: 2, comment: "营业收入"
    t.decimal "operating_cost", precision: 20, scale: 2, comment: "营业成本"
    t.decimal "gross_profit", precision: 20, scale: 2, comment: "毛利润"
    t.decimal "gross_margin", precision: 15, scale: 4, comment: "毛利率"
    t.decimal "operating_expense", precision: 20, scale: 2, comment: "营业费用"
    t.decimal "selling_expense", precision: 20, scale: 2, comment: "销售费用"
    t.decimal "admin_expense", precision: 20, scale: 2, comment: "管理费用"
    t.decimal "rd_expense", precision: 20, scale: 2, comment: "研发费用"
    t.decimal "operating_income", precision: 20, scale: 2, comment: "营业利润"
    t.decimal "non_operating_income", precision: 20, scale: 2, comment: "非营业收益"
    t.decimal "non_operating_expense", precision: 20, scale: 2, comment: "非营业支出"
    t.decimal "ebit", precision: 20, scale: 2, comment: "息税前利润"
    t.decimal "interest_expense", precision: 20, scale: 2, comment: "利息费用"
    t.decimal "income_before_tax", precision: 20, scale: 2, comment: "税前利润"
    t.decimal "income_tax", precision: 20, scale: 2, comment: "所得税费用"
    t.decimal "net_income", precision: 20, scale: 2, comment: "净利润"
    t.decimal "net_income_to_shareholders", precision: 20, scale: 2, comment: "归属于母公司股东净利润"
    t.decimal "basic_eps", precision: 15, scale: 4, comment: "基本每股收益"
    t.decimal "diluted_eps", precision: 15, scale: 4, comment: "稀释每股收益"
    t.decimal "weighted_avg_shares", precision: 20, scale: 2, comment: "加权平均股数"
    t.decimal "diluted_avg_shares", precision: 20, scale: 2, comment: "稀释加权平均股数"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "period_type", default: "annual", null: false, comment: "期次类型（annual/q1/h1/q3，累计口径）"
    t.decimal "interest_income", precision: 20, scale: 2, comment: "利息收入（美股口径，用于计算净利息费用）"
    t.index ["financial_report_id", "report_date"], name: "idx_income_stmts_report_date"
    t.index ["financial_report_id"], name: "index_income_statements_on_financial_report_id"
    t.index ["report_date"], name: "idx_is_annual_report_date", where: "((period_type)::text = 'annual'::text)"
    t.index ["stock_id", "period_type", "report_date"], name: "idx_income_statements_stock_period_date"
    t.index ["stock_id", "report_date", "market"], name: "index_income_statements_on_stock_id_and_report_date_and_market", unique: true
    t.index ["stock_id"], name: "index_income_statements_on_stock_id"
  end

  create_table "lessons", force: :cascade do |t|
    t.bigint "chapter_id", null: false
    t.string "title"
    t.text "content"
    t.integer "sort_num", default: 0
    t.boolean "is_published", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "access_level", comment: "访问级别（null=继承章节，0=公开，1=学员，2=会员）"
    t.index ["chapter_id"], name: "index_lessons_on_chapter_id"
  end

  create_table "merge_logs", comment: "账号归并审计日志（PR-5 后台 / PR-7 用户自助共用）", force: :cascade do |t|
    t.integer "source_user_id", null: false
    t.integer "target_user_id", null: false
    t.integer "admin_user_id"
    t.string "channel", default: "admin", null: false, comment: "admin=后台人工 / claim=用户自助归并"
    t.text "payload", comment: "JSON：源账号快照与迁移计数"
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["source_user_id"], name: "index_merge_logs_on_source_user_id"
    t.index ["target_user_id"], name: "index_merge_logs_on_target_user_id"
  end

  create_table "message_boards", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "username", null: false
    t.string "email", null: false
    t.text "content", null: false
    t.text "reply_content"
    t.datetime "replied_at"
    t.boolean "is_read", default: false
    t.datetime "deleted_at", comment: "软删除时间，非空代表已隐藏"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deleted_at"], name: "index_message_boards_on_deleted_at"
    t.index ["is_read"], name: "index_message_boards_on_is_read"
    t.index ["user_id"], name: "index_message_boards_on_user_id"
  end

  create_table "messages", comment: "会话消息（用户↔站长多轮问答，按user_id聚合为一条会话）", force: :cascade do |t|
    t.bigint "user_id", null: false, comment: "会话归属用户ID，关联users表"
    t.string "sender", null: false, comment: "发送方（user=用户 / admin=站长大苏）"
    t.text "content", null: false, comment: "消息内容"
    t.boolean "is_read", default: false, null: false, comment: "接收方是否已读（user消息=站长已读；admin消息=用户已读）"
    t.datetime "deleted_at", comment: "软删除时间，非空代表已隐藏"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["is_read"], name: "index_messages_on_is_read"
    t.index ["user_id", "created_at"], name: "index_messages_on_user_id_and_created_at"
  end

  create_table "orders", force: :cascade do |t|
    t.string "order_no", null: false
    t.bigint "user_id", null: false
    t.string "product_code", default: "member_permanent", null: false
    t.string "title", default: "HOLD LE 永久会员", null: false
    t.integer "amount_cents", default: 46800, null: false
    t.string "currency", default: "cny"
    t.string "payment_method"
    t.string "status", default: "pending", null: false
    t.string "prepay_id"
    t.string "code_url"
    t.string "wechat_transaction_id"
    t.datetime "paid_at"
    t.jsonb "notify_raw"
    t.datetime "expire_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "plan_code", default: "member_permanent", null: false, comment: "购买套餐编码"
    t.integer "quota", comment: "本次购买次数（member_permanent=nil 表示无限）"
    t.string "alipay_trade_no", comment: "支付宝交易号"
    t.string "paypal_order_id", comment: "PayPal 订单号"
    t.string "paypal_capture_id", comment: "PayPal 扣款号"
    t.index ["order_no"], name: "index_orders_on_order_no", unique: true
    t.index ["status"], name: "index_orders_on_status"
    t.index ["user_id"], name: "index_orders_on_user_id"
  end

  create_table "plans", force: :cascade do |t|
    t.string "plan_code", null: false, comment: "套餐编码（welcome/starter/light/standard/member_permanent）"
    t.string "name", null: false, comment: "展示名"
    t.integer "price_cents", default: 0, comment: "价格（分）"
    t.integer "quota", comment: "次数（nil=无限，member_permanent）"
    t.boolean "is_member_upgrade", default: false, comment: "是否升级会员（468 档=true）"
    t.boolean "active", default: true, comment: "是否在售"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "is_student_upgrade", default: false, comment: "是否学员单（268 档=true，履约时 role 置 student）"
    t.integer "price_cents_usd", comment: "美元价（分），null=不开放 PayPal"
    t.index ["plan_code"], name: "index_plans_on_plan_code", unique: true
  end

  create_table "quality_profile_versions", force: :cascade do |t|
    t.bigint "quality_profile_id", null: false, comment: "所属档案"
    t.integer "version_no", null: false, comment: "版本号（从 1 递增）"
    t.string "title", null: false, comment: "该版本标题快照"
    t.text "markdown", null: false, comment: "该版本正文快照"
    t.jsonb "meta", default: "{}", null: false, comment: "该版本元数据快照"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["quality_profile_id", "version_no"], name: "idx_qpv_profile_version", unique: true
    t.index ["quality_profile_id"], name: "index_quality_profile_versions_on_quality_profile_id"
  end

  create_table "quality_profiles", force: :cascade do |t|
    t.bigint "stock_id", null: false, comment: "关联股票"
    t.string "period", null: false, comment: "财报期标签（如 2025年报），与取数接口 period 完全一致"
    t.string "title", null: false, comment: "档案标题"
    t.text "markdown", null: false, comment: "最新稿正文（Markdown，待审内容不直接对外）"
    t.jsonb "meta", default: "{}", null: false, comment: "发布元数据快照（data_cutoff/disclosed_at/pyramid_score/pyramid_calc_at/gate_passed/ai_generated 等）"
    t.string "status", default: "draft", null: false, comment: "状态：draft/pending_review/published/withdrawn/superseded"
    t.integer "current_version_no", default: 0, null: false, comment: "当前版本号（每次覆盖发布 +1）"
    t.integer "published_version_no", comment: "对外可见版本号（闸门放行时写入，指向 versions.version_no）"
    t.datetime "published_at", comment: "最近一次发布时间"
    t.bigint "published_by_id", comment: "发布操作人（人工闸门追责）"
    t.datetime "withdrawn_at", comment: "撤回时间"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["published_by_id"], name: "index_quality_profiles_on_published_by_id"
    t.index ["status"], name: "index_quality_profiles_on_status"
    t.index ["stock_id", "period"], name: "idx_quality_profiles_stock_period", unique: true
    t.index ["stock_id"], name: "index_quality_profiles_on_stock_id"
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.string "concurrency_key", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "queue_name", null: false
    t.string "class_name", null: false
    t.text "arguments"
    t.integer "priority", default: 0, null: false
    t.string "active_job_id"
    t.datetime "scheduled_at"
    t.datetime "finished_at"
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.string "queue_name", null: false
    t.datetime "created_at", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.bigint "supervisor_id"
    t.integer "pid", null: false
    t.string "hostname"
    t.text "metadata"
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "task_key", null: false
    t.datetime "run_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.string "key", null: false
    t.string "schedule", null: false
    t.string "command", limit: 2048
    t.string "class_name"
    t.text "arguments"
    t.string "queue_name"
    t.integer "priority", default: 0
    t.boolean "static", default: true, null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "scheduled_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.string "key", null: false
    t.integer "value", default: 1, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "stock_data_sync_states", comment: "股票数据同步状态表（新鲜度看板 / 失败重试基础）", force: :cascade do |t|
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.string "market", null: false, comment: "市场类型（US/HK/CN），冗余字段便于按市场聚合"
    t.string "data_type", null: false, comment: "数据类型（profile/financial/monthly_bar/listing_date）"
    t.string "status", default: "pending", null: false, comment: "同步状态（pending/success/failed）"
    t.datetime "last_success_at", comment: "最近一次成功时间"
    t.datetime "last_attempt_at", comment: "最近一次尝试时间（含失败）"
    t.integer "retry_count", default: 0, null: false, comment: "连续失败次数，成功后归零"
    t.string "error_message", comment: "最近一次失败原因"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["data_type", "status"], name: "idx_stock_data_sync_states_type_status"
    t.index ["market", "data_type", "last_success_at"], name: "idx_stock_data_sync_states_market_type_time"
    t.index ["stock_id", "data_type"], name: "idx_stock_data_sync_states_stock_type", unique: true
  end

  create_table "stock_dividends", comment: "股票现金分红事件表（A股东财/港股东财F10/美股Yahoo）", force: :cascade do |t|
    t.bigint "stock_id", null: false
    t.date "ex_date", null: false, comment: "除权日"
    t.decimal "cash_per_share", precision: 20, scale: 6, comment: "每股现金分红（公告口径、公告币种；美股已按拆股比例反算还原当年实际金额）"
    t.string "currency", default: "CNY", null: false, comment: "币种（CNY/HKD/USD）"
    t.string "plan_desc", comment: "方案原文（A股：10派256.00元(含税)；港股：每股派美元0.1元(相当于港币0.784088元)）"
    t.string "kind", comment: "类型：annual年度/interim中期/quarterly季度/special特别/other"
    t.string "source", null: false, comment: "来源：eastmoney_cn/eastmoney_hk/yahoo"
    t.boolean "implemented", default: true, null: false, comment: "是否已除权实施（false=已公告待实施，美股无预告数据恒为true）"
    t.decimal "share_ratio", precision: 20, scale: 6, comment: "每股送转比例（送+转，仅入库不展示）"
    t.string "note", comment: "备注（如美股拆股反算说明、港股金额解析失败等）"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stock_id", "ex_date"], name: "index_stock_dividends_on_stock_id_and_ex_date", unique: true
    t.index ["stock_id", "implemented"], name: "index_stock_dividends_on_stock_id_and_implemented"
    t.index ["stock_id"], name: "index_stock_dividends_on_stock_id"
  end

  create_table "stock_monthly_bars", comment: "股票月K线数据表（含前复权/后复权两套价格）", force: :cascade do |t|
    t.bigint "stock_id", null: false, comment: "股票ID，关联stocks表"
    t.string "market", default: "CN", null: false, comment: "市场类型"
    t.date "trade_date", null: false, comment: "月末交易日"
    t.decimal "open", precision: 12, scale: 4, comment: "不复权开盘价（溯源用，不直接展示）"
    t.decimal "close", precision: 12, scale: 4, comment: "不复权收盘价（溯源用，不直接展示）"
    t.decimal "high", precision: 12, scale: 4, comment: "不复权最高价（溯源用，不直接展示）"
    t.decimal "low", precision: 12, scale: 4, comment: "不复权最低价（溯源用，不直接展示）"
    t.bigint "volume", comment: "成交量"
    t.decimal "qfq_open", precision: 12, scale: 4, comment: "前复权开盘价（默认展示口径）"
    t.decimal "qfq_close", precision: 12, scale: 4, comment: "前复权收盘价（默认展示口径）"
    t.decimal "qfq_high", precision: 12, scale: 4, comment: "前复权最高价（默认展示口径）"
    t.decimal "qfq_low", precision: 12, scale: 4, comment: "前复权最低价（默认展示口径）"
    t.decimal "hfq_open", precision: 12, scale: 4, comment: "后复权开盘价（可切换展示，亦为MACD递推基准）"
    t.decimal "hfq_close", precision: 12, scale: 4, comment: "后复权收盘价（可切换展示，亦为MACD递推基准）"
    t.decimal "hfq_high", precision: 12, scale: 4, comment: "后复权最高价（可切换展示，亦为MACD递推基准）"
    t.decimal "hfq_low", precision: 12, scale: 4, comment: "后复权最低价（可切换展示，亦为MACD递推基准）"
    t.decimal "qfq_factor", precision: 20, scale: 10, comment: "该月适用的前复权因子"
    t.decimal "hfq_factor", precision: 20, scale: 10, comment: "该月适用的后复权因子"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "qfq_macd_scale", precision: 20, scale: 10, comment: "标准除权前复权的缩放系数（送转取倒数累乘），MACD 递推用：scale×不复权收盘+base"
    t.decimal "qfq_macd_base", precision: 12, scale: 4, comment: "标准除权前复权的常数项（现金分红累减），MACD 递推用：scale×不复权收盘+base"
    t.index ["market", "trade_date"], name: "index_stock_monthly_bars_on_market_and_trade_date"
    t.index ["stock_id", "trade_date"], name: "index_stock_monthly_bars_on_stock_id_and_trade_date", unique: true
  end

  create_table "stocks", force: :cascade do |t|
    t.string "symbol"
    t.string "name"
    t.string "market"
    t.string "industry"
    t.string "exchange"
    t.string "status"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "sector", comment: "行业板块（中文）"
    t.decimal "pyramid", precision: 12, scale: 2, comment: "金字塔分数"
    t.integer "pyramid_total_score", default: 0, null: false
    t.datetime "last_pyramid_calc_at"
    t.jsonb "radar_dim_scores"
    t.string "pinyin_initials", comment: "中文名拼音首字母（如'平安银行'→'PAYH'），用于搜索"
    t.date "listing_date", comment: "上市日期（用于次新股标签）"
    t.index ["market", "listing_date"], name: "idx_stocks_market_listing_date"
    t.index ["market", "pyramid"], name: "idx_stocks_market_pyramid", order: { pyramid: :desc }
    t.index ["market", "sector", "industry", "pyramid_total_score"], name: "index_stocks_on_market_sector_industry_pyramid_total_score"
    t.index ["market", "sector", "pyramid"], name: "idx_stocks_market_sector_pyramid", order: { pyramid: :desc }
    t.index ["market", "sector", "pyramid_total_score"], name: "index_stocks_on_market_and_sector_and_pyramid_total_score", order: { pyramid_total_score: :desc }
    t.index ["pinyin_initials"], name: "idx_stocks_pinyin_initials"
    t.index ["radar_dim_scores"], name: "index_stocks_on_radar_dim_scores", using: :gin
    t.index ["sector", "market"], name: "idx_stocks_sector_market"
    t.index ["sector"], name: "index_stocks_on_sector"
    t.index ["symbol", "market"], name: "index_stocks_on_symbol_and_market", unique: true
    t.index ["symbol"], name: "idx_stocks_symbol", unique: true
  end

  create_table "usage_logs", force: :cascade do |t|
    t.string "request_id", null: false, comment: "幂等键（MCP 生成）"
    t.bigint "api_key_id", null: false
    t.bigint "user_id", null: false
    t.string "tool_name", comment: "holdle_ask / holdle_get_rules"
    t.text "question", comment: "问题内容（可脱敏）"
    t.string "status", default: "precheck", comment: "precheck/confirmed/released"
    t.integer "consumed", default: 0, comment: "确认扣次数（=1）"
    t.string "ip", comment: "来源 IP"
    t.datetime "created_at", null: false
    t.datetime "confirmed_at", comment: "确认时间"
    t.string "round_id", comment: "回合标识（90s 窗口内合并的请求共用；NULL=老数据）"
    t.string "round_id_source", comment: "round_id 来源：caller=调用方传入 / generated=Rails 兜底生成（调用方未传）/ NULL=老数据"
    t.string "billing_question_digest", limit: 64
    t.boolean "billing_round_explicit"
    t.index ["api_key_id", "status", "confirmed_at"], name: "index_usage_logs_on_api_key_id_and_status_and_confirmed_at"
    t.index ["created_at"], name: "index_usage_logs_on_created_at"
    t.index ["request_id"], name: "index_usage_logs_on_request_id", unique: true
    t.index ["round_id"], name: "index_usage_logs_on_round_id"
    t.index ["user_id"], name: "index_usage_logs_on_user_id"
  end

  create_table "user_favorites", force: :cascade do |t|
    t.bigint "user_id", null: false, comment: "用户ID"
    t.bigint "stock_id", null: false, comment: "股票ID"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "rating", default: 3, null: false, comment: "收藏星级 1-5"
    t.index ["user_id", "rating"], name: "index_user_favorites_on_user_id_and_rating"
    t.index ["user_id", "stock_id"], name: "index_user_favorites_on_user_id_and_stock_id", unique: true
    t.check_constraint "rating >= 1 AND rating <= 5", name: "user_favorites_rating_range"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "role", default: "user", null: false
    t.string "nickname"
    t.integer "member_level", default: 0, null: false
    t.datetime "member_expire_at"
    t.text "bio"
    t.datetime "last_login_at"
    t.string "weixin_unionid"
    t.string "weixin_web_openid"
    t.string "weixin_app_openid"
    t.string "avatar", limit: 255
    t.datetime "onboarded_at", comment: "注册引导完成时间（NULL=未完成，需先过引导页）"
    t.datetime "archived_at", comment: "账号归并归档时间（PR-5）：非空即禁止登录，数据保留仅供审计"
    t.string "confirmation_token"
    t.datetime "confirmed_at", comment: "邮箱验证通过时间（PR-6 :confirmable）；NULL=未验证"
    t.datetime "confirmation_sent_at"
    t.integer "failed_attempts", default: 0, null: false, comment: "连续登录失败次数（PR-8 :lockable，成功登录后清零）"
    t.string "unlock_token"
    t.datetime "locked_at"
    t.index ["archived_at"], name: "index_users_on_archived_at"
    t.index ["confirmation_token"], name: "index_users_on_confirmation_token", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["unlock_token"], name: "index_users_on_unlock_token", unique: true
    t.index ["weixin_app_openid"], name: "index_users_on_weixin_app_openid", unique: true
    t.index ["weixin_unionid"], name: "index_users_on_weixin_unionid", unique: true
    t.index ["weixin_web_openid"], name: "index_users_on_weixin_web_openid", unique: true
  end

  create_table "video_registrations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "source", limit: 8
    t.string "medium", limit: 7
    t.string "campaign", limit: 24
    t.datetime "captured_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_video_registrations_on_user_id", unique: true
    t.check_constraint "source IS NULL AND medium IS NULL AND campaign IS NULL AND captured_at IS NULL OR source IS NOT NULL AND medium IS NOT NULL AND campaign IS NOT NULL AND captured_at IS NOT NULL AND ((source::text = ANY (ARRAY['bilibili'::character varying, 'youtube'::character varying]::text[])) AND medium::text = 'video'::text OR source::text = 'wechat'::text AND medium::text = 'article'::text) AND (campaign::text = 'ai_research_system'::text OR campaign::text ~ '^investment_lab_[0-9]{2,3}$'::text)", name: "video_registrations_valid_tag"
  end

  create_table "videos", comment: "视频展示", force: :cascade do |t|
    t.string "title", null: false, comment: "视频标题"
    t.string "cover_url", comment: "封面图 URL"
    t.string "bilibili_url", comment: "B站视频链接"
    t.string "youtube_url", comment: "YouTube 视频链接"
    t.boolean "is_published", default: false, comment: "是否发布"
    t.integer "sort", default: 0, comment: "排序（越小越前）"
    t.datetime "published_at", comment: "发布时间"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["sort"], name: "index_videos_on_sort"
  end

  create_table "window_watch_ingest_logs", force: :cascade do |t|
    t.string "snapshot_month", comment: "快照 month（解析不出时为 null）"
    t.string "snapshot_version", comment: "快照契约版本"
    t.jsonb "counts", comment: "落库计数（成功时）"
    t.string "source_ip", comment: "来源 IP"
    t.string "result", null: false, comment: "ok/rejected"
    t.text "error_messages", comment: "拒绝原因逐条（rejected 时；列名避开 AR errors 方法）"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "market", comment: "快照市场（CN/US，契约 v0.8 审计条款；解析不出时为 null）"
    t.index ["created_at"], name: "index_window_watch_ingest_logs_on_created_at"
  end

  create_table "window_watch_snapshot_stocks", force: :cascade do |t|
    t.bigint "window_watch_snapshot_id", null: false, comment: "所属快照"
    t.string "symbol", null: false, comment: "CN=600519.SH；US=<YAHOO码>.US（契约 v0.8）"
    t.string "code", null: false, comment: "CN=sh600519 底座码；US=Yahoo 底座码（落库归一小写）"
    t.string "name", null: false, comment: "股票简称（含 ST 前缀）"
    t.string "industry", default: "", null: false, comment: "行业（质量矩阵口径，允许空串）"
    t.string "exchange", null: false, comment: "CN=SH/SZ/BJ；US 恒 US（契约 v0.8）"
    t.string "tier", null: false, comment: "T1/T2_P2/T2_P1/T3"
    t.string "subtag", default: "", null: false, comment: "continuation/sticky_micro/high_gate/no_low_premise/空"
    t.decimal "hist", precision: 14, scale: 6, null: false, comment: "判定月 MACD 柱（前复权，6位小数；页面不渲染数值）"
    t.decimal "prev_hist", precision: 14, scale: 6, null: false, comment: "上月 MACD 柱"
    t.decimal "dif", precision: 14, scale: 6, null: false, comment: "判定月 DIF"
    t.decimal "dea", precision: 14, scale: 6, null: false, comment: "判定月 DEA"
    t.decimal "ratio", precision: 14, scale: 6, null: false, comment: "|hist|/|DEA| 贴0轴比值（仅排序/标注）"
    t.string "open_month", comment: "T1 专属：开窗月"
    t.integer "months_since_open", comment: "T1 专属：开窗至今月数"
    t.string "last_close_month", comment: "T2_P2 续命用：前窗关闭月"
    t.integer "sa_run", null: false, comment: "状态A连续成立月数（P1 档=中断前连续月数）"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "entry_month", comment: "IN_POSITION 专属：存活窗口入场月 YYYY-MM（可晚于判定月）"
    t.integer "months_in_position", comment: "IN_POSITION 专属：持仓月数（DSH 计算，int≥1）"
    t.index ["window_watch_snapshot_id", "industry"], name: "idx_wwss_snapshot_industry"
    t.index ["window_watch_snapshot_id", "symbol"], name: "idx_wwss_snapshot_symbol", unique: true
    t.index ["window_watch_snapshot_id", "tier"], name: "idx_wwss_snapshot_tier"
    t.index ["window_watch_snapshot_id"], name: "index_window_watch_snapshot_stocks_on_window_watch_snapshot_id"
  end

  create_table "window_watch_snapshots", force: :cascade do |t|
    t.string "month", null: false, comment: "判定月 YYYY-MM（幂等键，同月重推=整包覆盖）"
    t.string "snapshot_version", null: false, comment: "契约版本（结构变更必须升版）"
    t.string "caliber_version", null: false, comment: "01_口径映射表版本"
    t.string "script_version", null: false, comment: "月批脚本版本"
    t.datetime "generated_at", comment: "DSH 生成时刻（含时区）"
    t.jsonb "data_snapshot", default: "{}", null: false, comment: "底座信息整块（trade_date/adjust/is_stale/stale_days 等，页面直接读）"
    t.jsonb "universe", default: "{}", null: false, comment: "全市场计数（market/count/exchanges）"
    t.jsonb "stats", default: "{}", null: false, comment: "统计（tier_counts/main_group_run3/run5/finance/st/bj，全字段非空）"
    t.text "disclaimer", null: false, comment: "免责声明原文（页脚逐字渲染，不得改写）"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "market", default: "CN", null: false, comment: "市场（CN/US，契约 v0.8）：幂等键=(market, month)，同键重推=整包覆盖"
    t.index ["market", "month"], name: "index_window_watch_snapshots_on_market_and_month", unique: true
  end

  add_foreign_key "api_key_adjustments", "api_keys"
  add_foreign_key "api_key_adjustments", "users"
  add_foreign_key "api_key_adjustments", "users", column: "admin_id"
  add_foreign_key "api_keys", "users"
  add_foreign_key "balance_sheets", "financial_reports"
  add_foreign_key "balance_sheets", "stocks"
  add_foreign_key "cash_flows", "financial_reports"
  add_foreign_key "cash_flows", "stocks"
  add_foreign_key "chapters", "courses"
  add_foreign_key "data_quality_issues", "stocks"
  add_foreign_key "financial_indicators", "financial_reports"
  add_foreign_key "financial_indicators", "stocks"
  add_foreign_key "financial_reports", "stocks"
  add_foreign_key "identities", "users"
  add_foreign_key "income_statements", "financial_reports"
  add_foreign_key "income_statements", "stocks"
  add_foreign_key "lessons", "chapters"
  add_foreign_key "message_boards", "users", on_delete: :cascade
  add_foreign_key "messages", "users"
  add_foreign_key "orders", "users"
  add_foreign_key "quality_profile_versions", "quality_profiles"
  add_foreign_key "quality_profiles", "stocks"
  add_foreign_key "quality_profiles", "users", column: "published_by_id"
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "stock_data_sync_states", "stocks"
  add_foreign_key "stock_dividends", "stocks"
  add_foreign_key "stock_monthly_bars", "stocks"
  add_foreign_key "usage_logs", "api_keys"
  add_foreign_key "usage_logs", "users"
  add_foreign_key "user_favorites", "stocks"
  add_foreign_key "user_favorites", "users"
  add_foreign_key "video_registrations", "users", on_delete: :cascade
  add_foreign_key "window_watch_snapshot_stocks", "window_watch_snapshots"
end
