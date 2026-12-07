# 加入会员页（/join）hero 视频配置：视频资源统一在此维护（与 HomeHelper / AiAssistantHelper 同模式）。
# 更换视频/封面时只改常量，视图零改动。
module PagesHelper
  # 会员介绍视频双源（video-player 控制器注入 iframe 播放，默认 B站，可切换 YouTube）。
  # 注意：站点为 HTTPS（assume_ssl + Nginx SSL 终结），必须使用 https:// 前缀，否则浏览器 mixed content 拦截。
  JOIN_VIDEO_BILIBILI_URL = "https://player.bilibili.com/player.html?bvid=BV1Tt411Y7Dc&page=1&autoplay=1&high_quality=1"
  JOIN_VIDEO_YOUTUBE_URL  = "https://www.youtube.com/embed/4KbjwhHDhpA?autoplay=1"

  # 会员介绍视频封面图（16:9，图床 URL）。
  JOIN_VIDEO_COVER_URL = "https://video.holdle.com/image/default/4504596F4950402F85FE7ABF8EADB491-6-2.jpg"

  def join_video_bilibili_url = JOIN_VIDEO_BILIBILI_URL
  def join_video_youtube_url  = JOIN_VIDEO_YOUTUBE_URL
  def join_video_cover_url    = JOIN_VIDEO_COVER_URL
end
