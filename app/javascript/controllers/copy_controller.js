import { Controller } from "@hotwired/stimulus"

// 一键复制：data-controller="copy"，source 为待复制内容（value 或 textContent）。
// fallback 和 message 可选；仅显式设置它们的新安装入口才展开手动复制区域。
export default class extends Controller {
  static targets = ["source", "fallback", "message"]

  copy(event) {
    const btn = event.currentTarget
    const text = this.sourceTarget.value ?? this.sourceTarget.textContent
    if (!btn.dataset.originalLabel) {
      btn.dataset.originalLabel = btn.dataset.copyLabel || btn.textContent
    }

    try {
      const clipboard = navigator.clipboard
      if (!clipboard || typeof clipboard.writeText !== "function") {
        this._failed(btn)
        return
      }
      Promise.resolve(clipboard.writeText(text)).then(() => {
        this._feedback(btn, "已复制 ✓")
        if (this.hasMessageTarget) {
          this.messageTarget.textContent = "已复制，可在你信任的客户端粘贴。"
          this.messageTarget.hidden = false
        }
      }).catch(() => {
        this._failed(btn)
      })
    } catch {
      this._failed(btn)
    }
  }

  _failed(btn) {
    if (this.hasFallbackTarget) {
      this.fallbackTarget.open = true
      // textarea/input are used for the opt-in install panels; never print contents.
      try {
        const source = this.sourceTarget
        source.focus()
        if (typeof source.select === "function") {
          source.select()
          if (typeof source.setSelectionRange === "function") {
            source.setSelectionRange(0, source.value.length)
          }
        } else {
          const range = document.createRange()
          range.selectNodeContents(source)
          const selection = window.getSelection()
          selection.removeAllRanges()
          selection.addRange(range)
        }
      } catch {
        // Expanded content is still manually selectable when browser selection is denied.
      }
      if (this.hasMessageTarget) {
        this.messageTarget.textContent = "自动复制未成功，已展开文本；请使用系统的复制功能，或长按手动选择复制。"
        this.messageTarget.hidden = false
      }
    }
    // Existing pages with no explicit fallback retain their previous feedback.
    this._feedback(btn, "复制失败，请手动选择")
  }

  _feedback(btn, msg) {
    const original = btn.dataset.originalLabel || btn.textContent
    btn.textContent = msg
    setTimeout(() => { btn.textContent = original }, 1600)
  }
}
