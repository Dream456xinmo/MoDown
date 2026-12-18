/**
 * 编辑器与全局右键菜单之间的适配器注册表。
 *
 * Tiptap / CodeMirror 的选区、撤销栈与剪贴板操作都走各自的 API，不能靠浏览器
 * execCommand 猜。每个编辑器挂载时把自己的根元素 + 适配器注册进来，全局右键菜单
 * 按右键落点找到对应适配器，菜单项与可用状态统一读它。
 * （VSCode / Monaco 的编辑区保留 Monaco 自带右键菜单，不注册适配器。）
 */

export interface EditorMenuAdapter {
  canUndo?: () => boolean
  canRedo?: () => boolean
  canCut?: () => boolean
  canCopy?: () => boolean
  canPaste?: () => boolean
  undo?: () => unknown
  redo?: () => unknown
  cut?: () => unknown
  copy?: () => unknown
  paste?: () => unknown
  selectAll?: () => unknown
}

interface AdapterEntry {
  root: Element
  adapter: EditorMenuAdapter
}

const entries: AdapterEntry[] = []

/** 注册编辑器适配器，返回注销函数（组件卸载时调用） */
export function registerEditorMenuAdapter(root: Element, adapter: EditorMenuAdapter): () => void {
  const entry: AdapterEntry = { root, adapter }
  entries.push(entry)
  return () => {
    const i = entries.indexOf(entry)
    if (i >= 0) entries.splice(i, 1)
  }
}

/** 按右键落点查找所属编辑器适配器（后注册的嵌套层优先） */
export function findEditorMenuAdapter(
  target: EventTarget | null
): { root: Element; adapter: EditorMenuAdapter } | null {
  if (typeof Element === 'undefined' || !(target instanceof Element)) return null
  for (let i = entries.length - 1; i >= 0; i--) {
    if (entries[i].root.contains(target)) return entries[i]
  }
  return null
}
