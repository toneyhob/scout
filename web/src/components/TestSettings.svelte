<script lang="ts">
  import { uitests as u } from '../lib/uitests.svelte'
  import { dataModeText } from '../lib/ui'
  import type { DataMode, TestSettings, UITestCase } from '../lib/types'

  let { test, locked, dirty = $bindable(false) }: { test: UITestCase; locked: boolean; dirty?: boolean } = $props()

  /** What the Host applies to a test without settings. */
  const DEFAULTS: TestSettings = { stepTimeout: 10, quiet: 0.3, selectGap: 0.3, launchTimeout: 30, focusRecheck: 15, waitIgnore: [] }
  /** The Host's lists when a test leaves them empty. */
  const EXCLUDE_DEFAULTS = ['iam.', 'identity-internal-api.']
  const VOLATILE_DEFAULTS = ['_', 't', 'ts', 'timestamp', 'nonce', 'cb', 'cachebuster', 'rand', 'random']
  const MODES: DataMode[] = ['real', 'recorded']
  const NUMBERS: { key: 'stepTimeout' | 'quiet' | 'selectGap' | 'launchTimeout' | 'focusRecheck'; text: string }[] = [
    { key: 'stepTimeout', text: 'รอหน้าจอนิ่งต่อ step' },
    { key: 'quiet', text: 'ถือว่านิ่งเมื่อไม่ขยับ' },
    { key: 'selectGap', text: 'เว้นก่อนกด select' },
    { key: 'launchTimeout', text: 'รอแอปเปิด' },
    { key: 'focusRecheck', text: 'รอหน้าจอถึงสภาพที่บันทึกไว้ได้นานสุด' },
  ]

  let draft = $state<Record<string, number | null>>({})
  let ignore = $state('')
  let mode = $state<DataMode>('real')
  let exclude = $state('')
  let volatile = $state('')

  const lines = (text: string) => text.split('\n').map((l) => l.trim()).filter(Boolean)
  /** Recorded needs data: a test without any plays on the real API. */
  const noData = $derived(u.dataCount === 0)

  /** Refill the form from the open test whenever it, or its stored settings, change. */
  $effect(() => {
    const st = test.settings ?? DEFAULTS
    draft = Object.fromEntries(NUMBERS.map((n) => [n.key, st[n.key]]))
    ignore = st.waitIgnore.join('\n')
    mode = st.dataMode ?? 'real'
    exclude = (st.dataExcludeHosts ?? []).join('\n')
    volatile = (st.volatileParams ?? []).join('\n')
  })

  /** Unsaved edits: the popover asks before closing over them. */
  $effect(() => {
    const st = test.settings ?? DEFAULTS
    dirty = NUMBERS.some((n) => draft[n.key] !== st[n.key]) || ignore !== st.waitIgnore.join('\n')
      || mode !== (st.dataMode ?? 'real') || exclude !== (st.dataExcludeHosts ?? []).join('\n')
      || volatile !== (st.volatileParams ?? []).join('\n')
  })

  const valid = $derived(NUMBERS.every((n) => typeof draft[n.key] === 'number'))

  function save() {
    const st = Object.fromEntries(NUMBERS.map((n) => [n.key, draft[n.key]])) as Pick<TestSettings, (typeof NUMBERS)[number]['key']>
    u.saveSettings({ ...st, waitIgnore: lines(ignore), dataMode: mode, dataExcludeHosts: lines(exclude), volatileParams: lines(volatile) })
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
  <fieldset class="data">
    <legend class="head">ข้อมูล API</legend>
    <div class="modes">
      {#each MODES as m (m)}
        <label class="mode">
          <input type="radio" name="data-mode" value={m} bind:group={mode} disabled={locked || (m === 'recorded' && noData)} />
          {dataModeText(m)}
        </label>
      {/each}
    </div>
    <p class="small muted hint">
      {noData ? 'อัด test ใหม่เพื่อเก็บข้อมูล' : 'ที่บันทึกไว้: ตอบ API จากข้อมูลตอนอัด หน้าจอจะเหมือนเดิมทุกรอบ'}
    </p>
    <details class="advanced">
      <summary class="small muted">ขั้นสูง</summary>
      <div class="grid">
        <label class="lbl">
          <span>ไม่ใช้ข้อมูลที่บันทึกกับ host ที่ขึ้นต้นด้วย</span>
          <textarea class="field mono" rows="3" bind:value={exclude} placeholder={EXCLUDE_DEFAULTS.join('\n')} disabled={locked}></textarea>
        </label>
        <label class="lbl">
          <span>ไม่สนใจ query parameter เหล่านี้ตอนจับคู่</span>
          <textarea class="field mono" rows="3" bind:value={volatile} placeholder={VOLATILE_DEFAULTS.join('\n')} disabled={locked}></textarea>
        </label>
      </div>
    </details>
  </fieldset>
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
  .data { margin: 12px 0 0; padding: 0; border: 0; }
  .modes { display: flex; gap: 16px; margin-top: 6px; font-size: 13px; }
  .mode { display: flex; align-items: center; gap: 6px; cursor: pointer; }
  .hint { margin: 4px 0 0; }
  .advanced { margin-top: 6px; }
  .advanced summary { cursor: pointer; width: fit-content; }
</style>
