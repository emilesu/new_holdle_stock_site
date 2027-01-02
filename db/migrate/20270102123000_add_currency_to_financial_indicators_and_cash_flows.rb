class AddCurrencyToFinancialIndicatorsAndCashFlows < ActiveRecord::Migration[7.1]
  def change
    # Metadata only: no default, backfill, financial value, index or association change.
    add_column :cash_flows, :currency, :string, comment: "已核验的报告现金流科目币种"
    add_column :financial_indicators, :currency, :string, comment: "已核验的基本每股收益币种"
    add_column :financial_reports, :currency_evidence, :jsonb, comment: "美股独立币种核验来源、金额指纹与复核状态"
  end
end
