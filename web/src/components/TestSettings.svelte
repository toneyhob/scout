<script lang="ts">
  import { uitests as u } from '../lib/uitests.svelte'
  import type { TestSettings, UITestCase } from '../lib/types'

  let { test, locked, dirty = $bindable(false) }: { test: UITestCase; locked: boolean; dirty?: boolean } = $props()

  /** What the Host applies to a test without settings. */
  const DEFAULTS: TestSettings = { stepTimeout: 10, quiet: 0.3, selectGap: 0.3, launchTimeout: 30, focusRecheck: 15, waitIgnore: [] }
  const NUMBERS: { key: Exclude<keyof TestSettings, 'waitIgnore'>; text: string }[] = [
    { key: 'stepTimeout', text: 'รอหน้าจอนิ่งต่อ step' },
    { key: 'quiet', text: 'ถือว่านิ่งเมื่อไม่ขยับ' },
    { key: 'selectGap', text: 'เว้นก่อนกด select' },
    { key: 'launchTimeout', text: 'รอแอปเปิด' },
    { key: 'focusRecheck', text: 'รอหน้าจอถึงสภาพที่บันทึกไว้ได้นานสุด' },
  ]

  let draft = $state<Record<string, number | null>>({})
  let ignore = $state('')

  /** Refill the form from the open test whenever it, or its stored settings, change. */
  $effect(() => {
    const st = test.settings ?? DEFAULTS
    draft = Object.fromEntries(NUMBERS.map((n) => [n.key, st[n.key]]))
    ignore = st.waitIgnore.join('\n')
  })

  /** Unsaved edits: the popover asks before closing over them. */
  $effect(() => {
    const st = test.settings ?? DEFAULTS
    dirty = NUMBERS.some((n) => draft[n.key] !== st[n.key]) || ignore !== st.waitIgnore.join('\n')
  })

  const valid = $derived(NUMBERS.every((n) => typeof draft[n.key] === 'number'))

  function save() {
    const st = Object.fromEntries(NUMBERS.map((n) => [n.key, draft[n.key]])) as Omit<TestSettings, 'waitIgnore'>
    u.saveSettings({ ...st, waitIgnore: ignore.split('\n').map((l) => l.trim()).filter(Boolean) })
  }
</script>

<div class="settings">
  <strong class="head">ตั้งค่า</strong>
  <div class="grid">
    {#each NUMBERS as n (n.key)}
      <label class="lbl">
        <span>{n.text} (วินาที)</span>
        <input class="field mono" type="number" step="any" bind:value={draft[n.key]} disabled={locked} />
      </label>
    {/each}
    <label class="lbl wide">
      <span>ไม่ต้องรอ URL ที่มีคำเหล่านี้ (บรรทัดละคำ)</span>
      <textarea class="field mono" rows="3" bind:value={ignore} disabled={locked}></textarea>
    </label>
  </div>
  <div class="btns">
    <button class="btn sm primary" onclick={save} disabled={locked || !valid}>บันทึก</button>
    <button class="btn sm" onclick={() => u.saveSettings(null)} disabled={locked}>คืนค่าเริ่มต้น</button>
  </div>
</div>

<style>
  .head { font-size: 13px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 8px 16px; margin-top: 8px; }
  .lbl { display: flex; flex-direction: column; gap: 4px; font-size: 12px; color: var(--fg-2); }
  .wide { grid-column: 1 / -1; }
  .btns { display: flex; gap: 8px; margin-top: 8px; }
</style>
