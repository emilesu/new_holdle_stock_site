class AddQfqOffsetToStockMonthlyBars < ActiveRecord::Migration[7.1]
  def change
    add_column :stock_monthly_bars, :qfq_offset, :decimal, precision: 12, scale: 4,
               comment: '该月末之后发生的分红/送转折算金额合计（等差前复权偏移，用于MACD递推）'
  end
end
