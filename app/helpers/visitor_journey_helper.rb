module VisitorJourneyHelper
  # Carry the intended installation location across signup; signed-in users go directly.
  def ai_install_destination_path
    destination = users_profile_path(anchor: "ai-install")
    user_signed_in? ? destination : new_user_registration_path(return_to: destination)
  end

  def ai_install_cta_label
    user_signed_in? ? "去复制安装提示词" : "免费体验 AI（15 次）"
  end

  # Existing account entitlements determine the visible offer, not payment/authorization.
  def membership_join_cta
    if user_signed_in? && current_user.is_member?
      ["查看我的会员权益", users_profile_path]
    elsif user_signed_in? && current_user.is_student?
      upgrade = Plan.active.find_by(plan_code: "member_from_student")
      if upgrade
        ["补差价 ¥#{format('%g', upgrade.price_yuan)} 升级会员", new_order_path(plan: upgrade.plan_code)]
      else
        ["查看会员权益", plans_path]
      end
    else
      ["马上加入会员", new_order_path(plan: "member_permanent")]
    end
  end
end
