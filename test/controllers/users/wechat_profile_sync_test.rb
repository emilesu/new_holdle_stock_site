require "test_helper"

# 微信登录资料同步回归：头像每次刷新、昵称仅占位值回写，无效值不得拖垮整条更新
class Users::WechatProfileSyncTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:one)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:wechat] = nil
    OmniAuth.config.mock_auth[:wechat_mobile] = nil
  end

  test "老用户微信登录同步头像，但保留用户自设昵称" do
    @user.update!(weixin_unionid: "sync_union_1", nickname: "自设昵称")
    mock_wechat(union_id: "sync_union_1", openid: "sync_openid_1",
                nickname: "微信新昵称", image: "https://thirdwx.qlogo.cn/mmopen/new/132")

    get user_wechat_omniauth_callback_path

    @user.reload
    assert_equal "自设昵称", @user.nickname
    assert_equal "https://thirdwx.qlogo.cn/mmopen/new/132", @user.avatar
    assert_equal "sync_openid_1", @user.weixin_web_openid
  end

  test "占位昵称用户微信登录补全最新昵称和头像" do
    @user.update!(weixin_unionid: "sync_union_placeholder", nickname: "微信用户")
    mock_wechat(union_id: "sync_union_placeholder", openid: "sync_openid_placeholder",
                nickname: "微信新昵称", image: "https://thirdwx.qlogo.cn/mmopen/new/132")

    get user_wechat_omniauth_callback_path

    @user.reload
    assert_equal "微信新昵称", @user.nickname
    assert_equal "https://thirdwx.qlogo.cn/mmopen/new/132", @user.avatar
  end

  test "微信返回单字昵称时保留原昵称，头像与 openid 仍同步" do
    @user.update!(weixin_unionid: "sync_union_2", nickname: "微信用户", avatar: "https://example.com/old.png")
    mock_wechat(union_id: "sync_union_2", openid: "sync_openid_2",
                nickname: "春", image: "http://thirdwx.qlogo.cn/mmopen/abc/132")

    get user_wechat_omniauth_callback_path

    @user.reload
    assert_equal "微信用户", @user.nickname
    assert_equal "https://thirdwx.qlogo.cn/mmopen/abc/132", @user.avatar
    assert_equal "sync_openid_2", @user.weixin_web_openid
  end

  test "微信未返回昵称头像时保留站点已有资料" do
    @user.update!(weixin_unionid: "sync_union_3", nickname: "已有昵称", avatar: "https://example.com/keep.png")
    mock_wechat(union_id: "sync_union_3", openid: "sync_openid_3", nickname: nil, image: nil)

    get user_wechat_omniauth_callback_path

    @user.reload
    assert_equal "已有昵称", @user.nickname
    assert_equal "https://example.com/keep.png", @user.avatar
    assert_equal "sync_union_3", @user.weixin_unionid
  end

  test "微信未返回 unionid 时不清空已存 unionid" do
    @user.update!(weixin_unionid: "sync_union_4", weixin_web_openid: "sync_openid_4")
    mock_wechat(union_id: nil, openid: "sync_openid_4", nickname: "有昵称", image: nil)

    get user_wechat_omniauth_callback_path

    assert_equal "sync_union_4", @user.reload.weixin_unionid
  end

  test "手机端公众号回调同步 weixin_app_openid 与资料" do
    @user.update!(weixin_unionid: "sync_union_app", nickname: "微信用户")
    mock_wechat(provider: :wechat_mobile, union_id: "sync_union_app", openid: "sync_openid_app",
                nickname: "手机端昵称", image: "https://thirdwx.qlogo.cn/mmopen/app/132")

    get user_wechat_mobile_omniauth_callback_path

    @user.reload
    assert_equal "sync_openid_app", @user.weixin_app_openid
    assert_nil @user.weixin_web_openid
    assert_equal "手机端昵称", @user.nickname
    assert_equal "https://thirdwx.qlogo.cn/mmopen/app/132", @user.avatar
  end

  test "无凭据新用户用兜底昵称建号" do
    mock_wechat(union_id: "sync_union_5", openid: "sync_openid_5", nickname: "春", image: nil)

    assert_difference "User.count", 1 do
      get user_wechat_omniauth_callback_path
    end
    assert_equal "微信用户", User.find_by(weixin_unionid: "sync_union_5").nickname
  end

  private

  def mock_wechat(union_id:, openid:, nickname:, image:, provider: :wechat)
    OmniAuth.config.mock_auth[provider] = OmniAuth::AuthHash.new(
      provider: provider.to_s,
      uid: openid,
      info: { nickname: nickname, image: image },
      extra: { raw_info: { "unionid" => union_id } }
    )
  end
end
