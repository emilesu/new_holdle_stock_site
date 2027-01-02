class SessionsController < Devise::SessionsController
  # 登录页入口带 return_to（导航栏「登录」等）：暂存目标页，登录成功后跳回该页
  before_action :store_return_to_location, only: [:new]
  skip_before_action :redirect_to_onboarding_if_needed, only: [:oauth_failure]

  # Successful login of an existing account consumes the anonymous visit marker.
  def create
    super { clear_video_tag }
  end

  def destroy
    clear_video_tag
    super
  end

  def oauth_failure
    session.delete(:after_wechat_auth)
    session.delete(:after_wechat_order_plan)
    session.delete(:after_wechat_order_user_id)
    session.delete(:after_wechat_order_started_at)
    redirect_to new_user_session_path, alert: '第三方登录授权中断，请重新登录'
  end
end