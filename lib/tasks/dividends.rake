# frozen_string_literal: true

# 分红历史任务：MARKET=CN/HK/US/ALL 抓取入库（东财/东财F10/Yahoo）+ 年度股息率/派息率回填
# ⚠️ 需启动 Rails 进程，按运维分工由用户手动执行
#
# 编排逻辑在 DataSources::DividendBatchService / DividendBackfillService，
# 与后台爬虫管理页按钮、每月定时任务共用同一入口，本文件只保留薄壳。
#
# 用法：
#   MARKET=CN LIMIT=10 bin/rails dividends:fetch          # 限量试跑
#   MARKET=ALL bin/rails dividends:fetch                  # 三市场全量 + 回填
#   MARKET=CN AFTER_STOCK_ID=500 bin/rails dividends:fetch  # 断点续跑
#   bin/rails dividends:backfill_indicators               # 回填 financial_indicators 股息率/派息率
namespace :dividends do
  desc "抓取分红数据入库：MARKET=CN/HK/US/ALL（默认CN），LIMIT=n 限量，AFTER_STOCK_ID=n 断点续跑；ALL 含回填"
  task fetch: :environment do
    market = ENV["MARKET"] || "CN"
    stats = DataSources::DividendBatchService.call(
      market: market,
      after_stock_id: ENV["AFTER_STOCK_ID"]&.to_i,
      limit: ENV["LIMIT"]&.to_i
    )
    puts "分红抓取完成：#{DataSources::DividendBatchService.summary(stats)}"
  end

  desc "回填 financial_indicators 年度股息率(dividend_yield)/派息率(payout_ratio)：LIMIT=n 可限量试跑"
  task backfill_indicators: :environment do
    DataSources::DividendBackfillService.call(limit: ENV["LIMIT"]&.to_i)
  end
end
