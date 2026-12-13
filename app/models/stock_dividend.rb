# 分红事件：只做现金派息，送转比例仅入库不展示（见 migration 注释）
class StockDividend < ApplicationRecord
  belongs_to :stock

  validates :ex_date, presence: true
  validates :currency, presence: true, inclusion: { in: %w[CNY HKD USD] }
  validates :source, presence: true, inclusion: { in: %w[eastmoney_cn eastmoney_hk yahoo] }

  # 股票交易币种（股息率口径必须与其一致才能除以股价）
  def self.home_currency(market)
    { "CN" => "CNY", "HK" => "HKD", "US" => "USD" }.fetch(market, "CNY")
  end
end
