<script setup lang="ts">
import { inject, nextTick, onBeforeUnmount, onMounted, ref, type Ref } from 'vue'
import IconSvg from './IconSvg.vue'
import { bridge } from '../bridge'
import { INLINE_STATE_KEY, INLINE_ACTIONS_KEY, type InlineCreate } from '../composables/treeCreate'

const props = defineProps<{ depth?: number }>()

const state = inject<Ref<InlineCreate | null>>(INLINE_STATE_KEY)!
const actions = inject<{ confirm: () => void; cancel: () => void }>(INLINE_ACTIONS_KEY)!

const input = ref<HTMLInputElement>()
let keyboardTimer = 0

onMounted(async () => {
  await nextTick()
  input.value?.focus()
  input.value?.select()
  // 移动端软键盘：程序 focus 不算用户手势，WebView 可能不主动拉起；补一次原生请求
  if (bridge.ensureKeyboard) {
    keyboardTimer = window.setTimeout(() => {
      try {
        void Promise.resolve(bridge.ensureKeyboard?.()).catch(() => {})
      } catch {
        // 兜底失败不影响内联输入本身
      }
    }, 120)
  }
})

onBeforeUnmount(() => {
  if (keyboardTimer) window.clearTimeout(keyboardTimer)
})

/** 输入法组字中的回车只是选词，不能当成提交 */
function onEnter(e: KeyboardEvent) {
  if (e.isComposing) return
  e.preventDefault()
  actions.confirm()
}

/** 阻止冒泡，避免触发外层文件树 click 关闭菜单等逻辑 */
function stop(e: Event) {
  e.stopPropagation()
}
</script>

<template>
  <div class="tree-row inline-row" :style="{ paddingLeft: (props.depth || 0) * 14 + 8 + 'px' }" @click.stop>
    <span class="twisty"></span>
    <IconSvg
      :name="state?.kind === 'dir' ? 'folder-plus' : 'file-plus'"
      :size="15"
      :color="state?.kind === 'dir' ? '#d9a441' : 'var(--accent)'"
      class="node-icon"
    />
    <input
      ref="input"
      class="inline-input"
      :value="state?.value"
      enterkeyhint="done"
      @input="state && (state.value = ($event.target as HTMLInputElement).value)"
      @keydown.enter="onEnter"
      @keydown.esc.prevent="actions.cancel()"
      @contextmenu.stop.prevent
    />
    <button class="inline-act ok" type="button" title="确定" @click.stop="actions.confirm()">✓</button>
    <button class="inline-act cancel" type="button" title="取消" @click.stop="actions.cancel()">✕</button>
  </div>
</template>

<style scoped>
.inline-row { gap: 4px; }
.inline-act {
  flex: none;
  width: 28px;
  height: 28px;
  min-width: 28px;
  padding: 0;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 6px;
  font-size: 14px;
  line-height: 1;
  color: var(--fg-dim);
  background: var(--bg-hover);
  touch-action: manipulation;
}
.inline-act.ok { color: var(--accent); }
.inline-act.cancel:hover, .inline-act.ok:hover { background: var(--bg-active); }
</style>
