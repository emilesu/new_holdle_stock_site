# 补差升级档开放 PayPal（USD 26 = 2600 分）：履约复用 is_member_upgrade 分支，与付款方式解耦
class AddPaypalPriceToMemberFromStudent < ActiveRecord::Migration[7.1]
  def up
    Plan.find_by(plan_code: "member_from_student")&.update_column(:price_cents_usd, 2600)
  end

  def down
    Plan.find_by(plan_code: "member_from_student")&.update_column(:price_cents_usd, nil)
  end
end
