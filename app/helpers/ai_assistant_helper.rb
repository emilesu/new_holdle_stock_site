# AI 助手教程页配置：视频 / 截图资源统一在此维护。
# v1.39.0 起教程页已转正（preview/ai_assistant → 正式 /ai-assistant），本配置直接沿用。
module AiAssistantHelper
  # 宣传视频 BV 号（B站）。空字符串 = 视频未发布，页面显示「制作中」占位。
  AI_ASSISTANT_BVID = "BV1ZF8o6eE8P"

  # 宣传视频封面图（16:9，图床 URL）。空 = 未提供，页面显示「制作中」占位块。
  AI_ASSISTANT_COVER_URL = "https://video.holdle.com/image/default/95B29629FC6E4D00B3C4C42B5BF6C327-6-2.jpg"

  # 宣传视频 YouTube 地址（海外观众渠道）。空 = 未提供，按钮呈禁用态。
  AI_ASSISTANT_YOUTUBE_URL = "https://youtu.be/Ff4kyVRO7RI"

  # 安装方法的原创本地 SVG 示意图，按五步顺序排列，由 Rails 解析指纹资产路径。
  AI_ASSISTANT_SCREENSHOTS = %w[
    ai-assistant/installation-01.svg
    ai-assistant/installation-02.svg
    ai-assistant/installation-03.svg
    ai-assistant/installation-04.svg
    ai-assistant/installation-05.svg
  ].freeze

  def ai_assistant_bvid
    AI_ASSISTANT_BVID
  end

  def ai_assistant_cover_url
    AI_ASSISTANT_COVER_URL
  end

  def ai_assistant_youtube_url
    AI_ASSISTANT_YOUTUBE_URL
  end

  # 第 index 步本地示意图（index 从 0 开始），空字符串返回 nil
  def ai_assistant_screenshot_url(index)
    url = AI_ASSISTANT_SCREENSHOTS[index].to_s.strip
    url.presence
  end
end
