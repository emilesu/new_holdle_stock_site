class RemoveQfqOffsetFromStockMonthlyBars < ActiveRecord::Migration[7.1]
  # 旧等差偏移已被 qfq_macd_scale/base 取代（送转误当减法的缺陷），全库回填完成后再删除
  def change
    remove_column :stock_monthly_bars, :qfq_offset, :decimal, precision: 12, scale: 4
  end
end
