# 分红历史表：三市场已实施/已公告的现金分红事件
# 只做现金派息；每股送转比例仅入库（share_ratio）供将来口径换算与月K复权对账，不展示
class CreateStockDividends < ActiveRecord::Migration[7.1]
  def change
    create_table :stock_dividends, comment: "股票现金分红事件表（A股东财/港股东财F10/美股Yahoo）" do |t|
      t.references :stock, null: false, foreign_key: true
      t.date :ex_date, null: false, comment: "除权日"
      t.decimal :cash_per_share, precision: 20, scale: 6, comment: "每股现金分红（公告口径、公告币种；美股已按拆股比例反算还原当年实际金额）"
      t.string :currency, null: false, default: "CNY", comment: "币种（CNY/HKD/USD）"
      t.string :plan_desc, comment: "方案原文（A股：10派256.00元(含税)；港股：每股派美元0.1元(相当于港币0.784088元)）"
      t.string :kind, comment: "类型：annual年度/interim中期/quarterly季度/special特别/other"
      t.string :source, null: false, comment: "来源：eastmoney_cn/eastmoney_hk/yahoo"
      t.boolean :implemented, null: false, default: true, comment: "是否已除权实施（false=已公告待实施，美股无预告数据恒为true）"
      t.decimal :share_ratio, precision: 20, scale: 6, comment: "每股送转比例（送+转，仅入库不展示）"
      t.string :note, comment: "备注（如美股拆股反算说明、港股金额解析失败等）"
      t.timestamps
    end
    add_index :stock_dividends, [:stock_id, :ex_date], unique: true,
              name: "index_stock_dividends_on_stock_id_and_ex_date"
    add_index :stock_dividends, [:stock_id, :implemented]
  end
end
