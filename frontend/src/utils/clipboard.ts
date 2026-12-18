/**
 * 剪贴板读写：优先 navigator.clipboard，失败时退回 execCommand / 隐藏 textarea。
 * 全局右键菜单与三种编辑器适配器共用，保证在浏览器、Wails 与安卓 WebView 下行为一致。
 */

function currentFocus(): HTMLElement | null {
  const el = document.activeElement
  return el instanceof HTMLElement ? el : null
}

/** 写文本到剪贴板，返回是否成功 */
export async function writeClipboardText(text: string): Promise<boolean> {
  if (!text) return false
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {
    // 权限被拒 / 非安全上下文：继续走 execCommand 回退
  }
  const prev = currentFocus()
  try {
    const ta = document.createElement('textarea')
    ta.value = text
    ta.setAttribute('readonly', '')
    ta.style.cssText = 'position:fixed;left:-9999px;top:0;opacity:0;pointer-events:none'
    document.body.appendChild(ta)
    ta.select()
    const ok = document.execCommand('copy')
    ta.remove()
    prev?.focus?.({ preventScroll: true })
    return ok
  } catch {
    return false
  }
}

/** 读取剪贴板文本；失败返回 null（空剪贴板返回空串） */
export async function readClipboardText(): Promise<string | null> {
  try {
    if (navigator.clipboard?.readText) {
      const text = await navigator.clipboard.readText()
      if (typeof text === 'string') return text
    }
  } catch {
    // 浏览器可能要求权限，或宿主不支持：尝试隐藏 textarea + paste 命令
  }
  const prev = currentFocus()
  let ok = false
  let val = ''
  try {
    const ta = document.createElement('textarea')
    ta.style.cssText = 'position:fixed;left:-9999px;top:0;opacity:0'
    document.body.appendChild(ta)
    ta.focus()
    ok = document.execCommand('paste')
    val = ta.value
    ta.remove()
  } catch {
    ok = false
  }
  prev?.focus?.({ preventScroll: true })
  return ok ? val : null
}
