class HomeController < ApplicationController
  # 首页战绩区的「浮动盈亏」取最新前复权收盘价
  # 月K增量爬虫每个工作日收盘后刷新当月 bar（CN 22:00 / US 次日 06:30，见 recurring.yml），
  # 因此最新月 bar 的 qfq_close 即「每日抓取的最新价格」口径
  def index
    symbols = %w[SH600900 SH603259]
    @latest_prices = symbols.each_with_object({}) do |symbol, hash|
      stock = Stock.find_by(symbol: symbol)
      bar = stock&.stock_monthly_bars&.order(trade_date: :desc)&.first
      hash[symbol] = bar&.qfq_close ? { price: bar.qfq_close, date: bar.trade_date } : nil
    end
  end
end
