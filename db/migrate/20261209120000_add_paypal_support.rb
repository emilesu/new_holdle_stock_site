# PayPal 支付接入（海外用户）：
# - plans 加美元价（null=不开放 PayPal）
# - orders 加 PayPal 订单号/扣款号（履约复用 mark_as_paid!）
class AddPaypalSupport < ActiveRecord::Migration[7.1]
  def up
    add_column :plans, :price_cents_usd, :integer, comment: "美元价（分），null=不开放 PayPal"
    add_column :orders, :paypal_order_id, :string, comment: "PayPal 订单号"
    add_column :orders, :paypal_capture_id, :string, comment: "PayPal 扣款号"

    # 会员档 USD 78、学员档 USD 52（覆盖 4.4% 跨境费率）；补差升级档/次数包暂不开放
    Plan.find_by(plan_code: "member_permanent")&.update_column(:price_cents_usd, 7800)
    Plan.find_by(plan_code: "student_course")&.update_column(:price_cents_usd, 5200)
  end

  def down
    remove_column :orders, :paypal_capture_id
    remove_column :orders, :paypal_order_id
    remove_column :plans, :price_cents_usd
  end
end
