<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useWorkspace } from '../stores/workspace'
import { pushBack } from '../composables/backstack'
import { findEditorMenuAdapter, type EditorMenuAdapter } from '../composables/editorMenu'
import { armMenuSuppression, noteMenuClosed, noteMenuOpened } from '../composables/longpress'
import { readClipboardText, writeClipboardText } from '../utils/clipboard'
import { saveCurrent } from '../utils/shortcuts'
import IconSvg from './IconSvg.vue'

/**
 * 全局 Vue 右键菜单（PC 模式 / 平板模式共用）。
 *
 * - PC 编译版本：始终接管浏览器 / WebView 默认右键菜单；
 * - 平板模式：由设置里的「右键菜单」决定用软件自带（本组件）还是系统默认；
 * - 文件树已有自己的专用菜单（打开 / 新建 / 重命名 / 删除），它们会 preventDefault，
 *   本组件在 window 冒泡阶段看到 defaultPrevented 就跳过，不会重复弹；
 * - 编辑器（Tiptap / CodeMirror）与输入框的撤销、剪切、复制、粘贴、全选，
 *   按落点走各自的适配器或浏览器原生编辑命令，尽量不破坏选区与焦点；
 * - VSCode（Monaco）编辑区保留 Monaco 自带右键菜单，本组件直接跳过。
 */
const props = withDefaults(defineProps<{ enabled?: boolean }>(), { enabled: true })
const ws = useWorkspace()

type MenuKind = 'editor' | 'input' | 'contenteditable' | 'preview' | 'other'
type EditCommand = 'undo' | 'redo' | 'cut' | 'copy' | 'paste' | 'selectAll'

interface MenuTarget {
  kind: MenuKind
  adapter: EditorMenuAdapter | null
  input: HTMLInputElement | HTMLTextAreaElement | null
  ce: HTMLElement | null
  preview: HTMLElement | null
  selectionStart: number | null
  selectionEnd: number | null
  range: Range | null
  selectionText: string
  readOnly: boolean
}

interface MenuItem {
  key: string
  label: string
  icon: string
  shortcut?: string
  disabled?: boolean
  separatorBefore?: boolean
  run: () => void | Promise<void>
}

const isMac = /Mac|iPhone|iPad|iPod/i.test(navigator.platform || '')
const shortcut = (k: string) => (isMac ? '⌘' + k : 'Ctrl+' + k)
const shortcutShift = (k: string) => (isMac ? '⇧⌘' + k : 'Ctrl+Shift+' + k)

const open = ref(false)
const pos = ref({ x: 0, y: 0 })
const items = ref<MenuItem[]>([])
const menuEl = ref<HTMLElement>()
let unmountBack: (() => void) | null = null

const NON_TEXT_INPUT_TYPES = new Set([
  'checkbox', 'radio', 'button', 'submit', 'reset', 'range', 'color', 'file', 'image', 'hidden'
])

function textInputOf(target: Element | null): HTMLInputElement | HTMLTextAreaElement | null {
  const el = target?.closest('input, textarea') as HTMLInputElement | HTMLTextAreaElement | null
  if (!el) return null
  if (el instanceof HTMLInputElement) {
    const type = (el.type || 'text').toLowerCase()
    if (NON_TEXT_INPUT_TYPES.has(type)) return null
  }
  return el
}

function contenteditableOf(target: Element | null): HTMLElement | null {
  return (target?.closest('[contenteditable="true"], .tiptap, .ProseMirror') as HTMLElement | null) || null
}

function captureSelection(root: HTMLElement | null): { range: Range | null; text: string } {
  const sel = window.getSelection()
  if (!sel || !sel.rangeCount) return { range: null, text: '' }
  const range = sel.getRangeAt(0)
  if (root && !root.contains(range.commonAncestorContainer)) return { range: null, text: '' }
  return { range: range.cloneRange(), text: sel.toString() }
}

function inputSelection(el: HTMLInputElement | HTMLTextAreaElement): {
  start: number
  end: number
  text: string
} {
  try {
    const start = el.selectionStart ?? 0
    const end = el.selectionEnd ?? start
    return { start, end, text: el.value.slice(start, end) }
  } catch {
    return { start: 0, end: 0, text: '' }
  }
}

function captureTarget(e: MouseEvent): MenuTarget {
  const el = e.target instanceof Element ? e.target : null

  // 1) 三种编辑器：走注册的适配器
  const hit = findEditorMenuAdapter(el)
  if (hit) {
    const sel = captureSelection(hit.root)
    return {
      kind: 'editor',
      adapter: hit.adapter,
      input: null,
      ce: null,
      preview: null,
      selectionStart: null,
      selectionEnd: null,
      range: sel.range,
      selectionText: sel.text,
      readOnly: false
    }
  }

  // 2) 输入框 / 文本域
  const input = textInputOf(el)
  if (input) {
    const sel = inputSelection(input)
    return {
      kind: 'input',
      adapter: null,
      input,
      ce: null,
      preview: null,
      selectionStart: sel.start,
      selectionEnd: sel.end,
      range: null,
      selectionText: sel.text,
      readOnly: input.disabled || input.readOnly
    }
  }

  // 3) 可编辑内容（Tiptap 已走适配器；其余 contenteditable 走原生编辑命令）
  const ce = contenteditableOf(el)
  if (ce) {
    const sel = captureSelection(ce)
    return {
      kind: 'contenteditable',
      adapter: null,
      input: null,
      ce,
      preview: null,
      selectionStart: null,
      selectionEnd: null,
      range: sel.range,
      selectionText: sel.text,
      readOnly: false
    }
  }

  // 4) 预览区正文（只读，但支持复制选中文本 / 全选）
  const preview = (el?.closest('.md-body, .preview') as HTMLElement | null) || null
  if (preview) {
    const sel = captureSelection(preview)
    return {
      kind: 'preview',
      adapter: null,
      input: null,
      ce: null,
      preview,
      selectionStart: null,
      selectionEnd: null,
      range: sel.range,
      selectionText: sel.text,
      readOnly: true
    }
  }

  // 5) 其他界面外壳（顶栏、状态栏等）：只提供应用级动作
  return {
    kind: 'other',
    adapter: null,
    input: null,
    ce: null,
    preview: null,
    selectionStart: null,
    selectionEnd: null,
    range: null,
    selectionText: '',
    readOnly: true
  }
}

function restoreInput(t: MenuTarget) {
  const el = t.input
  if (!el) return
  el.focus({ preventScroll: true })
  try {
    const start = t.selectionStart ?? el.value.length
    const end = t.selectionEnd ?? start
    el.setSelectionRange(start, end)
  } catch {
    // number / email 等类型不支持 setSelectionRange，忽略
  }
}

function restoreCe(t: MenuTarget) {
  const root = t.ce
  if (!root) return
  root.focus({ preventScroll: true })
  if (!t.range) return
  const sel = window.getSelection()
  if (!sel) return
  sel.removeAllRanges()
  try {
    sel.addRange(t.range)
  } catch {
    // 选区节点已被改动时忽略，保持在编辑器末尾
  }
}

function replaceInputSelection(el: HTMLInputElement | HTMLTextAreaElement, text: string) {
  const start = el.selectionStart ?? el.value.length
  const end = el.selectionEnd ?? start
  try {
    el.setRangeText(text, start, end, 'end')
  } catch {
    el.value = el.value.slice(0, start) + text + el.value.slice(end)
    try {
      el.setSelectionRange(start + text.length, start + text.length)
    } catch {
      // 忽略不支持选区的输入类型
    }
  }
  el.dispatchEvent(new Event('input', { bubbles: true }))
}

async function runAdapter(t: MenuTarget, cmd: EditCommand): Promise<void> {
  const a = t.adapter
  if (!a) return
  const fn = a[cmd] as (() => unknown) | undefined
  if (!fn) return
  try {
    await fn()
  } catch {
    // 编辑器自身处理失败不把菜单流程打断
  }
}

async function runInput(t: MenuTarget, cmd: EditCommand): Promise<void> {
  const el = t.input
  if (!el) return
  restoreInput(t)
  if (cmd === 'selectAll') {
    el.select()
    return
  }
  if (cmd === 'undo' || cmd === 'redo') {
    if (!t.readOnly) document.execCommand(cmd)
    return
  }
  if (cmd === 'copy') {
    if (document.execCommand('copy')) return
    if (t.selectionText) await writeClipboardText(t.selectionText)
    return
  }
  if (cmd === 'cut') {
    if (t.readOnly) return
    if (document.execCommand('cut')) return
    if (!t.selectionText) return
    if (await writeClipboardText(t.selectionText)) {
      restoreInput(t)
      replaceInputSelection(el, '')
    }
    return
  }
  if (cmd === 'paste') {
    if (t.readOnly) return
    if (document.execCommand('paste')) return
    const text = await readClipboardText()
    if (text === null) {
      ws.notify('无法读取剪贴板，请检查浏览器 / 系统的剪贴板权限')
      return
    }
    // readClipboardText 回退路径会临时抢焦点，插入前恢复选区
    restoreInput(t)
    replaceInputSelection(el, text)
  }
}

async function runContentEditable(t: MenuTarget, cmd: EditCommand): Promise<void> {
  const root = t.ce
  if (!root) return
  restoreCe(t)
  if (cmd === 'selectAll') {
    const sel = window.getSelection()
    if (!sel) return
    const range = document.createRange()
    range.selectNodeContents(root)
    sel.removeAllRanges()
    sel.addRange(range)
    return
  }
  if (cmd === 'undo' || cmd === 'redo') {
    document.execCommand(cmd)
    return
  }
  if (cmd === 'copy') {
    if (document.execCommand('copy')) return
    if (t.selectionText) await writeClipboardText(t.selectionText)
    return
  }
  if (cmd === 'cut') {
    if (document.execCommand('cut')) return
    if (!t.selectionText) return
    if (await writeClipboardText(t.selectionText)) {
      restoreCe(t)
      document.execCommand('delete')
    }
    return
  }
  if (cmd === 'paste') {
    if (document.execCommand('paste')) return
    const text = await readClipboardText()
    if (text === null) {
      ws.notify('无法读取剪贴板，请检查浏览器 / 系统的剪贴板权限')
      return
    }
    restoreCe(t)
    if (!document.execCommand('insertText', false, text)) {
      const sel = window.getSelection()
      if (!sel || !sel.rangeCount) return
      const range = sel.getRangeAt(0)
      range.deleteContents()
      const node = document.createTextNode(text)
      range.insertNode(node)
      range.setStartAfter(node)
      range.collapse(true)
      sel.removeAllRanges()
      sel.addRange(range)
      root.dispatchEvent(new Event('input', { bubbles: true }))
    }
  }
}

async function copyPreview(t: MenuTarget): Promise<void> {
  const text = t.selectionText || window.getSelection()?.toString() || ''
  if (!text) return
  await writeClipboardText(text)
}

function selectAllPreview(t: MenuTarget) {
  const root = t.preview
  if (!root) return
  const sel = window.getSelection()
  if (!sel) return
  const range = document.createRange()
  range.selectNodeContents(root)
  sel.removeAllRanges()
  sel.addRange(range)
}

async function runEdit(t: MenuTarget, cmd: EditCommand): Promise<void> {
  if (t.kind === 'editor') return runAdapter(t, cmd)
  if (t.kind === 'input') return runInput(t, cmd)
  if (t.kind === 'contenteditable') return runContentEditable(t, cmd)
}

function buildItems(t: MenuTarget): MenuItem[] {
  const canSave = (ws.hasFile || !!ws.content) && ws.settings.editorMode !== 'preview'
  const saveItem: MenuItem = {
    key: 'save',
    label: '保存',
    icon: 'save',
    shortcut: shortcut('S'),
    disabled: !canSave,
    run: () => {
      closeMenu()
      void saveCurrent()
    }
  }

  if (t.kind === 'editor' || t.kind === 'input' || t.kind === 'contenteditable') {
    const a = t.adapter
    const fromAdapter = t.kind === 'editor'
    const canUndo = fromAdapter ? (a?.canUndo?.() ?? true) : !t.readOnly
    const canRedo = fromAdapter ? (a?.canRedo?.() ?? true) : !t.readOnly
    const canCut = fromAdapter
      ? (a?.canCut?.() ?? true)
      : !t.readOnly && t.selectionText.length > 0
    const canCopy = fromAdapter ? (a?.canCopy?.() ?? true) : t.selectionText.length > 0
    const canPaste = fromAdapter ? (a?.canPaste?.() ?? true) : !t.readOnly
    const act = (cmd: EditCommand) => () => {
      closeMenu()
      return runEdit(t, cmd)
    }
    return [
      {
        key: 'undo',
        label: '撤销',
        icon: 'undo',
        shortcut: shortcut('Z'),
        disabled: !canUndo,
        run: act('undo')
      },
      {
        key: 'redo',
        label: '重做',
        icon: 'redo',
        shortcut: shortcutShift('Z'),
        disabled: !canRedo,
        run: act('redo')
      },
      {
        key: 'cut',
        label: '剪切',
        icon: 'cut',
        shortcut: shortcut('X'),
        disabled: !canCut,
        separatorBefore: true,
        run: act('cut')
      },
      {
        key: 'copy',
        label: '复制',
        icon: 'copy',
        shortcut: shortcut('C'),
        disabled: !canCopy,
        run: act('copy')
      },
      {
        key: 'paste',
        label: '粘贴',
        icon: 'paste',
        shortcut: shortcut('V'),
        disabled: !canPaste,
        run: act('paste')
      },
      {
        key: 'selectAll',
        label: '全选',
        icon: 'select-all',
        shortcut: shortcut('A'),
        separatorBefore: true,
        run: act('selectAll')
      },
      { ...saveItem, separatorBefore: true }
    ]
  }

  if (t.kind === 'preview') {
    const canCopy = t.selectionText.length > 0
    const list: MenuItem[] = [
      {
        key: 'copy',
        label: '复制',
        icon: 'copy',
        shortcut: shortcut('C'),
        disabled: !canCopy,
        run: () => {
          closeMenu()
          return copyPreview(t)
        }
      },
      {
        key: 'selectAll',
        label: '全选',
        icon: 'select-all',
        shortcut: shortcut('A'),
        separatorBefore: true,
        run: () => {
          closeMenu()
          selectAllPreview(t)
        }
      }
    ]
    if (canSave) list.push({ ...saveItem, separatorBefore: true })
    return list
  }

  return [
    saveItem,
    {
      key: 'saveAs',
      label: '另存为…',
      icon: 'save',
      disabled: !canSave,
      run: () => {
        closeMenu()
        void ws.saveAs()
      }
    }
  ]
}

async function clampMenu() {
  await nextTick()
  const el = menuEl.value
  if (!el || !open.value) return
  const pad = 6
  const rect = el.getBoundingClientRect()
  const maxX = Math.max(pad, window.innerWidth - rect.width - pad)
  const maxY = Math.max(pad, window.innerHeight - rect.height - pad)
  pos.value = {
    x: Math.min(Math.max(pad, pos.value.x), maxX),
    y: Math.min(Math.max(pad, pos.value.y), maxY)
  }
}

function closeMenu() {
  if (!open.value) return
  open.value = false
  items.value = []
  unmountBack?.()
  unmountBack = null
  noteMenuClosed()
  // 关菜单的那一下点击不该落到下面的元素上（与文件树菜单同一套抑制窗）
  armMenuSuppression()
}

async function openMenuAt(x: number, y: number, t: MenuTarget) {
  if (open.value) closeMenu()
  items.value = buildItems(t)
  pos.value = { x, y }
  open.value = true
  noteMenuOpened()
  armMenuSuppression()
  // 安卓返回键先关右键菜单（平板模式）
  unmountBack = pushBack(() => {
    closeMenu()
    return true
  })
  await clampMenu()
}

function runItem(it: MenuItem) {
  if (it.disabled) return
  void it.run()
}

function onContextMenu(e: MouseEvent) {
  if (!props.enabled) return
  const el = e.target instanceof Element ? e.target : null
  if (el?.closest('.ctx-global-menu, .ctx-global-mask')) return
  // VSCode（Monaco）编辑区使用 Monaco 自带右键菜单，不走全局 Vue 菜单
  if (el?.closest('.monaco-editor, .monaco-menu')) return
  // 文件树 / 内联输入等已有自己的右键处理（会 preventDefault 或 stopPropagation）
  if (e.defaultPrevented) return
  if (el?.closest('.ctx-menu, .ctx-mask')) return
  e.preventDefault()
  const t = captureTarget(e)
  const x = e.clientX || Math.round(window.innerWidth / 2)
  const y = e.clientY || Math.round(window.innerHeight / 2)
  void openMenuAt(x, y, t)
}

function onKeydown(e: KeyboardEvent) {
  if (!open.value) return
  if (e.key === 'Escape') {
    e.preventDefault()
    e.stopPropagation()
    closeMenu()
  }
}

function onDismiss() {
  closeMenu()
}

watch(
  () => props.enabled,
  v => {
    if (!v) closeMenu()
  }
)

onMounted(() => {
  window.addEventListener('contextmenu', onContextMenu)
  window.addEventListener('keydown', onKeydown, true)
  window.addEventListener('blur', onDismiss)
  window.addEventListener('resize', onDismiss)
  window.addEventListener('scroll', onDismiss, true)
})

onBeforeUnmount(() => {
  window.removeEventListener('contextmenu', onContextMenu)
  window.removeEventListener('keydown', onKeydown, true)
  window.removeEventListener('blur', onDismiss)
  window.removeEventListener('resize', onDismiss)
  window.removeEventListener('scroll', onDismiss, true)
  closeMenu()
})
</script>

<template>
  <Teleport to="body">
    <template v-if="open">
      <div
        class="ctx-global-mask"
        @click="closeMenu"
        @contextmenu.prevent.stop="closeMenu"
        @wheel.prevent="closeMenu"
        @touchstart="closeMenu"
      ></div>
      <div
        ref="menuEl"
        class="ctx-global-menu"
        role="menu"
        aria-label="右键菜单"
        data-testid="global-context-menu"
        :style="{ left: pos.x + 'px', top: pos.y + 'px' }"
        @click.stop
        @contextmenu.prevent.stop
        @wheel.stop
        @touchstart.stop
      >
        <template v-for="it in items" :key="it.key">
          <div v-if="it.separatorBefore" class="ctx-global-sep" role="separator"></div>
          <button
            class="ctx-global-item"
            role="menuitem"
            :data-action="it.key"
            :disabled="it.disabled"
            @click="runItem(it)"
            @mousedown.prevent
          >
            <IconSvg :name="it.icon" :size="15" class="ctx-global-icon" />
            <span class="ctx-global-label">{{ it.label }}</span>
            <span v-if="it.shortcut" class="ctx-global-shortcut">{{ it.shortcut }}</span>
          </button>
        </template>
      </div>
    </template>
  </Teleport>
</template>

<style scoped>
.ctx-global-mask {
  position: fixed;
  inset: 0;
  z-index: 10000;
}
.ctx-global-menu {
  position: fixed;
  z-index: 10001;
  min-width: 196px;
  padding: 5px;
  background: var(--bg);
  color: var(--fg);
  border: 1px solid var(--border);
  border-radius: 10px;
  box-shadow: 0 10px 28px rgba(0, 0, 0, 0.2), 0 2px 6px rgba(0, 0, 0, 0.08);
  font-size: 13px;
  line-height: 1.35;
  user-select: none;
  -webkit-user-select: none;
  -webkit-touch-callout: none;
  animation: ctx-pop 0.1s ease-out;
  transform-origin: top left;
}
@keyframes ctx-pop {
  from {
    opacity: 0;
    transform: scale(0.96) translateY(-2px);
  }
}
.ctx-global-item {
  display: flex;
  align-items: center;
  gap: 9px;
  width: 100%;
  padding: 7px 10px;
  border: none;
  border-radius: 6px;
  background: transparent;
  color: var(--fg);
  font: inherit;
  text-align: left;
  cursor: pointer;
  white-space: nowrap;
}
.ctx-global-item:hover:not(:disabled),
.ctx-global-item:focus-visible:not(:disabled) {
  background: var(--bg-hover);
  outline: none;
}
.ctx-global-item:active:not(:disabled) {
  background: var(--bg-active);
}
.ctx-global-item:disabled {
  opacity: 0.42;
  cursor: default;
}
.ctx-global-icon {
  color: var(--fg-dim);
  flex: none;
}
.ctx-global-label {
  flex: 1;
  min-width: 0;
}
.ctx-global-shortcut {
  margin-left: 18px;
  font-size: 11.5px;
  color: var(--fg-dim);
  letter-spacing: 0.1px;
  flex: none;
}
.ctx-global-sep {
  height: 1px;
  margin: 4px 6px;
  background: var(--border);
}
@media (pointer: coarse) {
  .ctx-global-menu {
    min-width: 210px;
    font-size: 14px;
    padding: 6px;
  }
  .ctx-global-item {
    padding: 10px 12px;
  }
}
</style>
