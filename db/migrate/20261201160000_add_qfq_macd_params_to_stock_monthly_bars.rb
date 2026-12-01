class AddQfqMacdParamsToStockMonthlyBars < ActiveRecord::Migration[7.1]
  def change
    # 标准除权前复权对某一月是仿射变换：前复权价 = scale × 不复权收盘 + base
    # 拆成两个参数存储，事件之间参数不变，新增月份无需重抓分红数据
    add_column :stock_monthly_bars, :qfq_macd_scale, :decimal, precision: 20, scale: 10,
               comment: '标准除权前复权的缩放系数（送转取倒数累乘），MACD 递推用：scale×不复权收盘+base'
    add_column :stock_monthly_bars, :qfq_macd_base, :decimal, precision: 12, scale: 4,
               comment: '标准除权前复权的常数项（现金分红累减），MACD 递推用：scale×不复权收盘+base'
    # 送转被当成减法会抬高历史价，改用上面的仿射参数；旧列保留一版便于观察，下一版删除
    change_column_comment :stock_monthly_bars, :qfq_offset,
                          from: '该月末之后发生的分红/送转折算金额合计（等差前复权偏移，用于MACD递推）',
                          to: '【已废弃】旧等差偏移（送转误当减法），MACD 已改用 qfq_macd_scale/base'
  end
end
