# 微信头像 URL 协议统一（2026-11-29）：
# 线上 4513 条 users.avatar 仍是旧站/旧接口时代的 http://thirdwx.qlogo.cn/...，
# 全站 HTTPS 下属于混合内容（Chrome 自动升级失败、Safari/Firefox 直接拦截），
# 前端只能兜底显示文字头像——用户观感即「头像没同步」。
# 实测同一 URL 的 https 版本返回 200，故仅升级协议、不改路径。
# 不刷新 updated_at：这些用户并未登录或操作，避免污染「最近活跃」类查询。
# 不可逆：无法区分哪些 https 地址是本次升级来的，回滚需回放旧站数据。
class NormalizeWechatAvatarUrls < ActiveRecord::Migration[7.1]
  def up
    execute <<~SQL
      UPDATE users
      SET avatar = 'https://' || substr(avatar, 8)
      WHERE avatar LIKE 'http://thirdwx.qlogo.cn/%'
         OR avatar LIKE 'http://wx.qlogo.cn/%'
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
