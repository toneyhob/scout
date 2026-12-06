<script lang="ts">
  import { untrack } from 'svelte'
  import { shortDate } from '../lib/format'
  import { session as s } from '../lib/session.svelte'
  import { recordingText } from '../lib/ui'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { RunSummary, TestSummary } from '../lib/types'
  import DataPanel from './DataPanel.svelte'
  import Icon from './Icon.svelte'
  import RunHistory from './RunHistory.svelte'
  import TestCard from './TestCard.svelte'
  import TestSettings from './TestSettings.svelte'
  import Timeline from './Timeline.svelte'

  const isIOS = $derived(s.platform === 'iOS')
  const ready = $derived(!!s.udid && !!s.bundleId)

  $effect(() => { const [b, d] = [s.bundleId, s.udid]; untrack(() => u.load(b, d)) })

  /** The running recording belongs to the open test: its live steps follow the saved ones. */
  const live = $derived(u.recording && u.current && u.recording.testId === u.current.id ? u.recording : null)

  /** Recording and replay exclude each other. */
  const locked = $derived(!!u.recording || !!u.run)
  /** The open test is being played: its steps show their live status. */
  const playing = $derived(u.run?.current && u.current && u.run.current.testId === u.current.id ? u.run.current : null)

  const runText = $derived.by(() => {
    const r = u.run
    if (!r) return ''
    const name = r.queue.length > 1 ? `${u.list.find((t) => t.id === r.queue[r.index])?.name ?? ''} (${r.index + 1}/${r.queue.length}) · ` : ''
    if (r.phase === 'preparing') return 'กำลังเตรียมตัวควบคุม… (ครั้งแรกอาจใช้เวลาราว 15–30 วินาที)'
    if (r.phase === 'launching' || !r.current) return name + 'กำลังเปิดแอป…'
    const n = r.current.steps.length
    const pending = r.current.steps.findIndex((x) => x.status === 'pending')
    return name + `กำลังเล่น step ${pending < 0 ? n : pending + 1} จาก ${n}`
  })

  /** The step number a test is on while it plays; undefined for the others. */
  function playingStep(t: TestSummary): number | undefined {
    const cur = u.run?.current
    if (cur?.testId !== t.id) return undefined
    const pending = cur.steps.findIndex((x) => x.status === 'pending')
    return pending < 0 ? cur.steps.length : pending + 1
  }

  const liveRun = $derived.by((): RunSummary | undefined => {
    const t = playing && u.list.find((x) => x.id === u.current?.id)
    const r = t ? u.lastResult(t) : undefined
    return r?.status === 'running' ? r : undefined
  })
  /** The run the header summary and the history strip point at: the live one while this test plays. */
  const shown = $derived(u.report && u.current && u.report.testId === u.current.id ? u.report : null)
  const selectedRunId = $derived(liveRun?.id ?? shown?.id)

  function span(sec: number): string {
    const s = Math.max(1, Math.round(sec))
    return s >= 60 ? `${Math.floor(s / 60)} นาที ${s % 60} วินาที` : `${s} วินาที`
  }
  const summary = $derived.by(() => {
    if (u.run) return runText
    if (!shown) return 'ยังไม่เคยเล่น'
    const dur = shown.finishedAt ? ` · ${span(shown.finishedAt - shown.startedAt)}` : ''
    const passed = shown.steps.filter((x) => x.status === 'passed').length
    return `เล่นล่าสุด ${shortDate(shown.finishedAt ?? shown.startedAt)}${dur} · ผ่าน ${passed} ใน ${shown.steps.length}`
  })

  /** The test whose recorded API data is open. */
  let dataOf = $state<TestSummary | null>(null)
  /** Its data cannot change while it records or plays. */
  const dataLocked = $derived(!!dataOf && (u.recording?.testId === dataOf.id || !!u.run?.queue.includes(dataOf.id)))

  function removeTest(t: { id: string; name: string }) {
    if (window.confirm(`ลบ test "${t.name}"? step รูป และผลการเล่นทั้งหมดจะหายไป กู้คืนไม่ได้`)) u.remove(t.id)
  }

  /** The settings popover; closing it over unsaved edits asks first. */
  let settingsOpen = $state(false)
  let settingsDirty = $state(false)
  let settingsBtn = $state<HTMLButtonElement>()
  let settingsWrap = $state<HTMLElement>()

  /** False when the user chose to keep editing. */
  function closeSettings(refocus: boolean): boolean {
    if (!settingsOpen) return true
    if (settingsDirty && !window.confirm('ยังไม่ได้บันทึกการตั้งค่า — ปิดและทิ้งการแก้ไข?')) return false
    settingsOpen = false
    if (refocus) settingsBtn?.focus()
    return true
  }

  $effect(() => { u.current?.id; untrack(() => { settingsOpen = false }) })
  $effect(() => {
    if (!settingsOpen) return
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') closeSettings(true) }
    // Capture phase: a declined close also stops the click from reaching whatever lies outside.
    const click = (e: MouseEvent) => {
      if (settingsWrap?.contains(e.target as Node)) return
      if (!closeSettings(false)) { e.stopPropagation(); e.preventDefault() }
    }
    window.addEventListener('keydown', key)
    window.addEventListener('click', click, true)
    return () => { window.removeEventListener('keydown', key); window.removeEventListener('click', click, true) }
  })

  function newTest() {
    const name = window.prompt('ชื่อ test')?.trim()
    if (name) u.create(name)
  }
</script>

{#snippet actions()}
  <button class="btn" onclick={newTest} disabled={isIOS || locked}>+ Test ใหม่</button>
  <button class="btn" onclick={() => u.play()} disabled={isIOS || u.busy || locked || !u.list.length}>▶ เล่นทั้งหมด</button>
{/snippet}

<div class="ut">
{#if u.run && !u.current}
  <div class="note info rec">
    <span>{runText}</span>
    <button class="btn sm primary" onclick={() => u.stopRun()} disabled={u.busy && !u.leading}>■ หยุด</button>
  </div>
{/if}
{#if u.recording && !live}
  <div class="note info rec">
    <span>{recordingText(u.recording.connected)}{u.leadNote ? ` — ${u.leadNote}` : ''}</span>
    <button class="btn sm primary" onclick={() => u.stopRecording()} disabled={u.busy}>■ หยุดบันทึก</button>
  </div>
{/if}
{#if !ready}
  <p class="empty muted">เลือก Simulator และแอปก่อน</p>
{:else}
  {#if isIOS}
    <div class="note info">UI Tests รองรับ tvOS ก่อน — iOS ตามมาเร็วๆ นี้</div>
  {/if}
  {#if u.error}
    <div class="note err" role="alert">{u.error}</div>
  {/if}

  <div class="pick tbar">
    <select class="field side-select" aria-label="เลือก test" value={u.current?.id ?? ''} onchange={(e) => { if (e.currentTarget.value) u.open(e.currentTarget.value) }}>
      <option value="" disabled>{u.list.length ? 'เลือก test' : 'ยังไม่มี test'}</option>
      {#each u.list as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
    </select>
    {@render actions()}
  </div>

  <div class="layout">
    <div class="side">
      <div class="actions">{@render actions()}</div>
      <ul class="tests" aria-label="รายการ test">
        {#each u.list as t (t.id)}
          <li>
            <TestCard test={t} result={u.lastResult(t)} selected={u.current?.id === t.id} {locked} playingStep={playingStep(t)}
                      onopen={() => u.open(t.id)} ondelete={() => removeTest(t)} onduplicate={() => u.duplicate(t)}
                      ondata={() => (dataOf = t)} />
          </li>
        {:else}
          <li class="empty muted">ยังไม่มี test — กด + Test ใหม่</li>
        {/each}
      </ul>
    </div>

    <div class="main">
      {#if u.current}
        <div class="head">
          <div class="top">
            <strong class="title" title={u.current.name}>{u.current.name}</strong>
            {#if u.run}
              <button class="btn primary" onclick={() => u.stopRun()} disabled={u.busy && !u.leading}>■ หยุด</button>
            {:else if live}
              <button class="btn primary" onclick={() => u.stopRecording()} disabled={u.busy}>■ หยุดบันทึก</button>
            {:else}
              <button class="btn rec-btn" onclick={() => u.startRecording()} disabled={isIOS || u.busy || locked}>
                <Icon name="record" size={16} />บันทึก
              </button>
              <button class="btn primary" onclick={() => u.play([u.current!.id])} disabled={isIOS || u.busy || locked || !u.current.steps.length}>
                <Icon name="play" size={16} />เล่น
              </button>
            {/if}
            <!-- The card list (and its ⋯ menu) is hidden below 900 px, so the open test gets its own delete button there. -->
            <button class="icon-btn bordered only-fold" aria-label="ลบ test {u.current.name}" title="ลบ test"
                    onclick={() => removeTest(u.current!)} disabled={locked}>
              <Icon name="trash" size={20} />
            </button>
            <span class="settings" bind:this={settingsWrap}>
              <button bind:this={settingsBtn} class="icon-btn bordered" aria-label="ตั้งค่า test" title="ตั้งค่า test" aria-haspopup="dialog"
                      aria-expanded={settingsOpen} onclick={() => (settingsOpen ? closeSettings(false) : (settingsOpen = true))}>
                <Icon name="settings" size={20} />
              </button>
              {#if settingsOpen}
                <div class="popover pop" role="dialog" aria-label="ตั้งค่า test">
                  <TestSettings test={u.current} {locked} bind:dirty={settingsDirty} />
                </div>
              {/if}
            </span>
          </div>
          <div class="small muted summary" aria-live="polite">{summary}</div>
          {#if !live && (u.runs.length || liveRun)}
            <RunHistory runs={u.runs} live={liveRun} selectedId={selectedRunId} onselect={(id) => u.openRun(id)} />
          {/if}
        </div>
        <div class="scroll">
          <Timeline test={u.current} run={playing ?? shown} live={live?.steps} />
        </div>
      {:else if !u.list.length}
        <div class="empty muted nosteps">
          <span>ยังไม่มี test — บันทึกการกดรีโมตใน Simulator แล้วเล่นซ้ำเพื่อตรวจว่าผ่านหรือไม่</span>
          <button class="btn primary" onclick={newTest} disabled={isIOS || locked}><Icon name="plus" size={16} />Test ใหม่</button>
        </div>
      {:else}
        <p class="empty muted">เลือก test ทางซ้าย หรือสร้างใหม่</p>
      {/if}
    </div>
  </div>
{/if}
</div>

{#if dataOf}
  <DataPanel bundleId={dataOf.bundleId} testId={dataOf.id} name={dataOf.name} locked={dataLocked}
             onchange={() => u.loadDataCount()} onclose={() => (dataOf = null)} />
{/if}

<style>
  .ut { flex: 1 1 0; min-height: 0; display: flex; flex-direction: column; gap: 12px; }
  .layout { flex: 1 1 0; min-height: 0; display: flex; gap: 12px; align-items: stretch; }
  .actions { display: flex; flex-wrap: wrap; gap: 8px; }
  .actions > .btn { flex: 1 1 auto; }
  .side { flex: 0 0 240px; min-width: 0; min-height: 0; display: flex; flex-direction: column; gap: 8px; }
  .tests { flex: 1 1 0; min-height: 0; margin: 0; padding: 0 0 48px; list-style: none; display: flex; flex-direction: column; gap: 8px; overflow-y: auto; }
  .pick { display: none; }

  .main { flex: 1 1 0; min-width: 0; min-height: 0; display: flex; flex-direction: column; gap: 12px; }
  .rec { flex: none; display: flex; gap: 12px; align-items: center; justify-content: space-between; }
  .head { flex: none; display: flex; flex-direction: column; gap: 6px; }
  .top { display: flex; gap: 8px; align-items: center; }
  .title { flex: 1 1 0; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 16px; }
  .summary { overflow-wrap: anywhere; }
  .top > .btn.primary { display: inline-flex; align-items: center; gap: 6px; }
  .icon-btn.bordered { width: 40px; height: 40px; border: 1px solid var(--border-strong); border-radius: var(--radius-lg); }
  .settings { position: relative; flex: none; }
  .only-fold { display: none; color: var(--err-fg); }
  .popover.pop { top: calc(100% + 6px); bottom: auto; left: auto; right: 0; width: min(480px, 92vw); max-height: calc(100dvh - 200px); overflow-y: auto; font-size: 13px; }
  .scroll { flex: 1 1 0; min-height: 0; overflow-y: auto; display: flex; flex-direction: column; gap: 12px; }
  .nosteps { display: flex; flex-direction: column; align-items: flex-start; gap: 12px; }

  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }

  /* Below 900 px the list folds into a select above the header; the page scrolls, as the shell does. */
  @media (max-width: 899.98px) {
    .ut { flex: none; }
    .pick { display: flex; }
    .icon-btn.only-fold { display: grid; }
    .side { display: none; }
    .layout { flex: none; }
    /* .main sits in the row-direction .layout: it fills the width; its height follows the content. */
    .main { flex: 1 1 0; }
    .scroll { flex: none; overflow: visible; }
  }
</style>
