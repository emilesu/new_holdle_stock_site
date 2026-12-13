# frozen_string_literal: true

# 分红历史任务：MARKET=CN/HK/US 抓取入库（东财/东财F10/Yahoo）+ 年度股息率/派息率回填
# ⚠️ 需启动 Rails 进程，按运维分工由用户手动执行
#
# 用法：
#   MARKET=CN LIMIT=10 bin/rails dividends:fetch          # 限量试跑
#   MARKET=HK bin/rails dividends:fetch                   # 全量
#   MARKET=CN AFTER_STOCK_ID=500 bin/rails dividends:fetch  # 断点续跑
#   bin/rails dividends:backfill_indicators               # 回填 financial_indicators 股息率/派息率
namespace :dividends do
  SERVICES = {
    "CN" => "DataSources::EastMoneyCnDividendService",
    "HK" => "DataSources::EastMoneyHkDividendService",
    "US" => "DataSources::YahooDividendService"
  }.freeze

  desc "抓取分红数据入库：MARKET=CN/HK/US（默认CN），LIMIT=n 限量，AFTER_STOCK_ID=n 断点续跑"
  task fetch: :environment do
    market = ENV["MARKET"] || "CN"
    service = SERVICES[market]
    abort "不支持的 MARKET=#{market}（可选 CN/HK/US）" unless service

    scope = Stock.where(market: market, status: "listed").order(:id)
    scope = scope.where("id > ?", ENV["AFTER_STOCK_ID"].to_i) if ENV["AFTER_STOCK_ID"].present?
    scope = scope.limit(ENV["LIMIT"].to_i) if ENV["LIMIT"].present?

    total = scope.count
    ok = failed = 0
    interval = ENV.fetch("CRAWLER_REQUEST_INTERVAL", "0.3").to_f
    puts "分红抓取开始：MARKET=#{market} 共 #{total} 只"

    scope.each_with_index do |stock, index|
      begin
        service.constantize.refresh(stock)
        ok += 1
        puts "  ✓ [#{index + 1}/#{total}] #{stock.symbol} #{stock.name}" if ((index + 1) % 20).zero? || index + 1 == total
      rescue => e
        failed += 1
        Rails.logger.error "[Dividends] #{stock.symbol} 抓取失败：#{e.message}"
        puts "  ✗ [#{index + 1}/#{total}] #{stock.symbol} #{e.message}"
      end
      sleep interval
    end

    puts "分红抓取完成：成功 #{ok} 只，失败 #{failed} 只"
  end

  desc "回填 financial_indicators 年度股息率(dividend_yield)/派息率(payout_ratio)：LIMIT=n 可限量试跑"
  task backfill_indicators: :environment do
    # 只跑有已实施分红记录的股票；每股分红合计只取与交易币种一致的记录
    scope = Stock.where(market: %w[CN HK US], status: "listed")
                 .joins(:stock_dividends)
                 .where(stock_dividends: { implemented: true })
                 .where.not(stock_dividends: { cash_per_share: nil })
                 .distinct.order(:id)
    scope = scope.limit(ENV["LIMIT"].to_i) if ENV["LIMIT"].present?

    total = scope.count
    updated = skipped = 0
    puts "股息率回填开始：共 #{total} 只"

    scope.each_with_index do |stock, index|
      stock_updated = backfill_stock_indicators(stock)
      if stock_updated.zero?
        skipped += 1
      else
        updated += stock_updated
      end
      puts "  进度 [#{index + 1}/#{total}] 更新 #{updated} 条 跳过股票 #{skipped}" if ((index + 1) % 100).zero? || index + 1 == total
    end

    puts "股息率回填完成：更新 #{updated} 条，无数据跳过 #{skipped} 只"
  end
end

# 单只股票：按除权日历年聚合每股分红 → 股息率（÷年末不复权收盘）+ 派息率（÷当年年报EPS）
# 返回更新的行数
# 口径近似：按日历 year 匹配 report_date 落在该年的年报行；美股财年（如 AAPL 9月底止）
# 与日历年错位时 EPS 口径有偏差，属已知近似（日历年聚合与页面展示口径一致，优先保证自洽）
def backfill_stock_indicators(stock)
  home_currency = StockDividend.home_currency(stock.market)
  dps_by_year = stock.stock_dividends
                     .where(implemented: true, currency: home_currency)
                     .where.not(cash_per_share: nil)
                     .group("EXTRACT(YEAR FROM ex_date)").sum(:cash_per_share)

  updated = 0
  dps_by_year.each do |year_raw, dps|
    year = year_raw.to_s.to_i
    next if year <= 0

    # 年末不复权收盘价（月K最后一根）；当年无月K则跳过该年
    bar = stock.stock_monthly_bars
               .where(trade_date: Date.new(year, 1, 1)..Date.new(year, 12, 31))
               .order(:trade_date).last
    next unless bar&.close&.positive?

    # 年报行（report_date 落在该年的年报），股息率/派息率按年报口径写入
    indicator = FinancialIndicator.where(stock_id: stock.id, period_type: "annual")
                                  .where(report_date: Date.new(year, 1, 1)..Date.new(year, 12, 31))
                                  .order(:report_date).last
    next unless indicator

    dividend_yield = (dps / bar.close * 100).round(2)
    payout = indicator.basic_eps&.positive? ? (dps / indicator.basic_eps * 100).round(2) : nil
    indicator.update!(dividend_yield: dividend_yield, payout_ratio: payout)
    updated += 1
  end
  updated
end
