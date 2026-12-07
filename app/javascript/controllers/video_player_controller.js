import { Controller } from "@hotwired/stimulus"

// 宣传视频：封面占位 → 点击注入播放器（懒加载，不占首屏）。
// videoUrlValue 为 B站/YouTube 等 embed 地址时注入 iframe；为 .mp4/.webm 直链时注入原生 <video> 并自动播放。
// videoUrlValue 为空时（视频未发布）播放按钮不渲染，仅显示「制作中」占位。
// titleValue 为注入播放器的可访问性标题，各页面显式传入；默认值兼容 AI 助手教程页旧用法。
//
// 多源切换（可选）：页面提供 data-video-player-target="source" 的按钮并带 data-video-player-url-param 时，
// 点击按钮调用 switchSource，替换播放器为对应源；connect 时按 videoUrlValue 统一初始化按钮高亮
// （data-active 控制样式、aria-pressed 供无障碍读取），视图无需硬编码默认激活态。
// 未提供 source 按钮的页面（如 AI 助手教程页）行为不变。
const DIRECT_VIDEO_URL_PATTERN = /\.(mp4|webm)(\?|$)/i

export default class extends Controller {
  static targets = ["cover", "player", "source"]
  static values = { videoUrl: String, title: { type: String, default: "HOLDLE AI 投研助手宣传视频" } }

  // 挂载时以 videoUrlValue 为单一事实来源同步按钮状态，避免视图硬编码默认源导致漂移
  connect() {
    this.updateSourceButtons()
  }

  play() {
    if (!this.videoUrlValue) return
    if (this.playerTarget.children.length > 0) return // 幂等：已注入过播放器不再重复追加

    this.playerTarget.appendChild(this.buildPlayer(this.videoUrlValue))
    this.revealPlayer()
  }

  // 切换视频源：替换 iframe 并播放，同时高亮当前激活按钮。
  switchSource(event) {
    const url = event.params.url
    if (!url) return
    // 同源保护：点击当前正在播放的源不重建播放器，避免视频从头重启
    if (url === this.videoUrlValue && this.playerTarget.children.length > 0) return

    this.videoUrlValue = url
    this.playerTarget.innerHTML = ""
    this.playerTarget.appendChild(this.buildPlayer(url))
    this.revealPlayer()
    this.updateSourceButtons()
  }

  // 按当前 videoUrlValue 同步所有源按钮的激活态（样式 + 无障碍）
  updateSourceButtons() {
    this.sourceTargets.forEach((btn) => {
      const active = btn.dataset.videoPlayerUrlParam === this.videoUrlValue
      btn.dataset.active = active ? "true" : "false"
      btn.setAttribute("aria-pressed", active ? "true" : "false")
    })
  }

  revealPlayer() {
    this.playerTarget.classList.remove("hidden")
    this.coverTarget.classList.add("hidden")
  }

  // 根据地址类型选择原生 <video> 或第三方 iframe 播放器
  buildPlayer(url) {
    return DIRECT_VIDEO_URL_PATTERN.test(url) ? this.buildNativeVideo(url) : this.buildIframe(url)
  }

  // 原生 <video>：MP4/WebM 直链场景，带控制条并立即播放
  buildNativeVideo(url) {
    const video = document.createElement("video")
    video.src = url
    video.controls = true
    video.autoplay = true
    video.playsInline = true
    video.className = "absolute inset-0 w-full h-full bg-black"
    video.setAttribute("aria-label", this.titleValue)
    return video
  }

  // B站/YouTube embed iframe：第三方播放器场景
  buildIframe(url) {
    const iframe = document.createElement("iframe")
    iframe.src = url
    iframe.className = "absolute inset-0 w-full h-full"
    iframe.allow = "accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen"
    iframe.allowFullscreen = true
    iframe.setAttribute("frameborder", "0")
    iframe.scrolling = "no"
    iframe.title = this.titleValue
    return iframe
  }
}
