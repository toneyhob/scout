<script lang="ts">
  import { untrack } from 'svelte'
  import { shortDate } from '../lib/format'
  import { t } from '../lib/i18n'
  import { session as s } from '../lib/session.svelte'
  import { sameVideo, storedVideo, videoReady, videoText } from '../lib/player'
  import { reportBlocked, type ReportRun } from '../lib/report'
  import { launchFailedNote, recordingText } from '../lib/ui'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { PlayerSettings, RunSummary, TestSummary } from '../lib/types'
  import DataPanel from './DataPanel.svelte'
  import ExportDialog from './ExportDialog.svelte'
  import Icon from './Icon.svelte'
  import ImportDialog from './ImportDialog.svelte'
  import RunHistory from './RunHistory.svelte'
  import TestCard from './TestCard.svelte'
  import TestSettings from './TestSettings.svelte'
  import Timeline from './Timeline.svelte'
  import VideoChoice from './VideoChoice.svelte'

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
    const name = r.queue.length > 1 ? `${u.list.find((x) => x.id === r.queue[r.index])?.name ?? ''} (${r.index + 1}/${r.queue.length}) · ` : ''
    if (r.phase === 'preparing') return t('uitests.runPreparing')
    if (r.phase === 'launching' || !r.current) return name + t('common.openingApp')
    const n = r.current.steps.length
    const pending = r.current.steps.findIndex((x) => x.status === 'pending')
    return name + t('uitests.runStepOf', { n: pending < 0 ? n : pending + 1, total: n })
  })

  /** The step number a test is on while it plays; undefined for the others. */
  function playingStep(test: TestSummary): number | undefined {
    const cur = u.run?.current
    if (cur?.testId !== test.id) return undefined
    const pending = cur.steps.findIndex((x) => x.status === 'pending')
    return pending < 0 ? cur.steps.length : pending + 1
  }

  const liveRun = $derived.by((): RunSummary | undefined => {
    const cur = playing && u.list.find((x) => x.id === u.current?.id)
    const r = cur ? u.lastResult(cur) : undefined
    return r?.status === 'running' ? r : undefined
  })
  /** The run the header summary and the history strip point at: the live one while this test plays. */
  const shown = $derived(u.report && u.current && u.report.testId === u.current.id ? u.report : null)
  const selectedRunId = $derived(liveRun?.id ?? shown?.id)

  /** Tests of the last queue whose screens are still being compared. */
  const comparing = $derived(u.lastPlayed?.runs.filter((r) => u.lastPlayed!.comparing.has(r.runId!)).map((r) => r.testId) ?? [])
  /** Why the run on show can't be reported yet. The Host refuses every run of a test that is queued or being compared. */
  const blocked = $derived.by(() => {
    const id = u.current?.id
    if (!id) return null
    return reportBlocked(shown, !!u.run?.queue.includes(id)) ?? (comparing.includes(id) ? 'comparing' : null)
  })
  const blockedText = (why: typeof blocked) => (why ? t(why === 'playing' ? 'uitests.reportPlaying' : 'uitests.reportComparing') : undefined)

  function span(sec: number): string {
    const s = Math.max(1, Math.round(sec))
    return s >= 60 ? t('uitests.spanMinSec', { m: Math.floor(s / 60), s: s % 60 }) : t('uitests.spanSec', { s })
  }
  const summary = $derived.by(() => {
    if (u.run) return runText
    if (!shown) return t('uitests.neverPlayed')
    const dur = shown.finishedAt ? ` · ${span(shown.finishedAt - shown.startedAt)}` : ''
    const passed = shown.steps.filter((x) => x.status === 'passed').length
    return t('uitests.lastPlayed', { date: shortDate(shown.finishedAt ?? shown.startedAt), dur, passed, n: shown.steps.length })
      + launchFailedNote(shown)
  })

  /** The test whose recorded API data is open. */
  let dataOf = $state<TestSummary | null>(null)
  /** Its data cannot change while it records or plays. */
  const dataLocked = $derived(!!dataOf && (u.recording?.testId === dataOf.id || !!u.run?.queue.includes(dataOf.id)))

  function removeTest(test: { id: string; name: string }) {
    if (window.confirm(t('uitests.confirmDelete', { name: test.name }))) u.remove(test.id)
  }

  /** The open popover: all the test's settings, or the video beside Record. Closing it over unsaved edits asks first. */
  let popover = $state<'settings' | 'video' | null>(null)
  let settingsDirty = $state(false)
  let settingsBtn = $state<HTMLButtonElement>()
  let settingsWrap = $state<HTMLElement>()
  let videoBtn = $state<HTMLButtonElement>()
  let videoWrap = $state<HTMLElement>()
  let recordBtn = $state<HTMLButtonElement>()

  /** The choice being made beside Record. */
  let video = $state.raw<PlayerSettings>({ video: 'app' })
  const videoDirty = $derived(popover === 'video' && !sameVideo(video, u.current?.settings?.player))

  /** False when the user chose to keep editing. */
  function closePopover(refocus: boolean): boolean {
    if (!popover) return true
    if ((popover === 'settings' ? settingsDirty : videoDirty) && !window.confirm(t('uitests.confirmDiscardSettings'))) return false
    const btn = popover === 'settings' ? settingsBtn : videoBtn
    popover = null
    if (refocus) btn?.focus()
    return true
  }

  function openVideo() {
    video = u.current?.settings?.player ?? { video: 'app' }
    popover = 'video'
  }

  async function saveVideo() {
    const id = u.current?.id
    const saved = await u.saveSettings({ player: storedVideo(video) })
    // The saved test closed the popover, which held the focus.
    if (saved && u.current?.id === id && document.activeElement === document.body) videoBtn?.focus()
  }

  /** Records with the choice in the open popover, which is saved first. When that fails the popover stays open. */
  const record = () => u.startRecording(videoDirty ? { player: storedVideo(video) } : undefined)

  $effect(() => { u.current?.id; untrack(() => { popover = null }) })
  // Record and its video choice are not on the page while recording or playing.
  $effect(() => { if (locked && untrack(() => popover) === 'video') popover = null })
  $effect(() => {
    if (!popover) return
    const wrap = popover === 'settings' ? settingsWrap : videoWrap
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') closePopover(true) }
    // Capture phase: a declined close also stops the click from reaching whatever lies outside.
    const click = (e: MouseEvent) => {
      if (wrap?.contains(e.target as Node)) return
      // Record takes the open video choice with it.
      if (popover === 'video' && recordBtn?.contains(e.target as Node)) return
      if (!closePopover(false)) { e.stopPropagation(); e.preventDefault() }
    }
    window.addEventListener('keydown', key)
    window.addEventListener('click', click, true)
    return () => { window.removeEventListener('keydown', key); window.removeEventListener('click', click, true) }
  })

  let exporting = $state<TestSummary | null>(null)

  /** The `.scout` file being imported. */
  let importing = $state<File | null>(null)
  let fileInput = $state<HTMLInputElement>()
  /** A file is being dragged over the tab. */
  let dragging = $state(false)

  const hasFiles = (e: DragEvent) => !!e.dataTransfer?.types.includes('Files')

  function ondragfile(e: DragEvent) {
    if (!hasFiles(e)) return
    e.preventDefault()
    e.dataTransfer!.dropEffect = 'copy'
    dragging = true
  }
  function ondragleave(e: DragEvent) {
    if (!(e.currentTarget as HTMLElement).contains(e.relatedTarget as Node | null)) dragging = false
  }
  function ondrop(e: DragEvent) {
    if (!hasFiles(e)) return
    e.preventDefault()
    dragging = false
    importing = e.dataTransfer!.files[0] ?? null
  }
  /** A file let go outside the tab, or over a dialog, must not make the browser open it and leave SCOUT. */
  function refuseFile(e: DragEvent) {
    if (!hasFiles(e) || e.defaultPrevented) return
    e.preventDefault()
    e.dataTransfer!.dropEffect = 'none'
  }

  function onpick() {
    importing = fileInput?.files?.[0] ?? null
    // So choosing the same file again is a change.
    if (fileInput) fileInput.value = ''
  }

  const appName = (bundleId: string) => s.apps.find((a) => a.bundleId === bundleId)?.name ?? bundleId

  function newTest() {
    const name = window.prompt(t('uitests.promptName'))?.trim()
    if (name) u.create(name)
  }
</script>

<svelte:window ondragover={refuseFile} ondrop={refuseFile} />

{#snippet importButton()}
  <button class="btn" onclick={() => fileInput?.click()}>{t('uitests.import')}</button>
{/snippet}

{#snippet actions()}
  <button class="btn" onclick={newTest} disabled={isIOS || locked}>{t('uitests.newTestPlus')}</button>
  <button class="btn" onclick={() => u.play()} disabled={isIOS || u.busy || locked || !u.list.length}>{t('uitests.playAllBtn')}</button>
  {@render importButton()}
  {#if u.lastPlayed}
    {@render reportButton(u.lastPlayed.runs, comparing.length ? 'comparing' : null)}
  {/if}
{/snippet}

{#snippet reportButton(runs: ReportRun[], why: typeof blocked)}
  <button class="btn" onclick={() => u.exportReport(runs)} disabled={u.reporting || !!why || !runs.length} title={blockedText(why)}>
    {t(u.reporting ? 'uitests.reporting' : 'uitests.report')}
  </button>
{/snippet}

<!-- svelte-ignore a11y_no_static_element_interactions (the Import button does the same from the keyboard) -->
<div class="ut" ondragenter={ondragfile} ondragover={ondragfile} {ondragleave} {ondrop}>
<input type="file" accept=".scout" hidden bind:this={fileInput} onchange={onpick} />
{#if dragging}
  <div class="drop">{t('uitests.importDrop')}</div>
{/if}
{#if u.importNote && !(ready && u.importNote.bundleId === s.bundleId)}
  <div class="note info rec" role="status">
    <span class="wrap">{t(u.importNote.kind === 'select' ? 'uitests.importedSelect' : 'uitests.importedInstall', { name: u.importNote.name, app: appName(u.importNote.bundleId) })}</span>
    <button class="icon-btn" aria-label={t('common.close')} title={t('common.close')} onclick={() => (u.importNote = null)}><Icon name="x" size={16} /></button>
  </div>
{/if}
{#if u.run && !u.current}
  <div class="note info rec">
    <span>{runText}</span>
    <button class="btn sm primary" onclick={() => u.stopRun()} disabled={u.busy && !u.leading}>{t('uitests.stopBtn')}</button>
  </div>
{/if}
{#if u.recording && !live}
  <div class="note info rec">
    <span>{recordingText(u.recording.connected)}{u.leadNote ? ` — ${u.leadNote}` : ''}</span>
    <button class="btn sm primary" onclick={() => u.stopRecording()} disabled={u.busy}>{t('uitests.stopRecordingBtn')}</button>
  </div>
{/if}
{#if !ready}
  <div class="noapp">
    <p class="empty muted">{t('uitests.pickApp')}</p>
    {@render importButton()}
  </div>
{:else}
  {#if isIOS}
    <div class="note info">{t('uitests.tvosOnly')}</div>
  {/if}
  {#if u.error}
    <div class="note err" role="alert">{u.error}</div>
  {/if}

  <div class="pick tbar">
    <select class="field side-select" aria-label={t('uitests.pickTest')} value={u.current?.id ?? ''} onchange={(e) => { if (e.currentTarget.value) u.open(e.currentTarget.value) }}>
      <option value="" disabled>{u.list.length ? t('uitests.pickTest') : t('uitests.noTests')}</option>
      {#each u.list as x (x.id)}<option value={x.id}>{x.name}</option>{/each}
    </select>
    {@render actions()}
  </div>

  <div class="layout">
    <div class="side">
      <div class="actions">{@render actions()}</div>
      <ul class="tests" aria-label={t('uitests.testList')}>
        {#each u.list as x (x.id)}
          <li>
            <TestCard test={x} result={u.lastResult(x)} selected={u.current?.id === x.id} {locked} playingStep={playingStep(x)}
                      onopen={() => u.open(x.id)} ondelete={() => removeTest(x)} onduplicate={() => u.duplicate(x)}
                      onexport={() => (exporting = x)}
                      ondata={() => (dataOf = x)} />
          </li>
        {:else}
          <li class="empty muted">{t('uitests.emptyList')}</li>
        {/each}
      </ul>
    </div>

    <div class="main">
      {#if u.current}
        <div class="head">
          <div class="top">
            <strong class="title" title={u.current.name}>{u.current.name}</strong>
            <div class="head-btns">
              {#if u.run}
                <button class="btn primary" onclick={() => u.stopRun()} disabled={u.busy && !u.leading}>{t('uitests.stopBtn')}</button>
              {:else if live}
                <button class="btn primary" onclick={() => u.stopRecording()} disabled={u.busy}>{t('uitests.stopRecordingBtn')}</button>
              {:else}
                {@const choice = videoText(u.current.settings?.player, t)}
                <span class="video" bind:this={videoWrap}>
                  <button bind:this={videoBtn} class="btn" title={t('uitests.videoButton', { choice })} aria-haspopup="dialog" aria-expanded={popover === 'video'}
                          onclick={() => (popover === 'video' ? closePopover(false) : openVideo())} disabled={isIOS || locked}>
                    <span class="choice">{t('uitests.videoButton', { choice })}</span>
                  </button>
                  {#if popover === 'video'}
                    <div class="popover pop" role="dialog" aria-label={t('uitests.video')}>
                      <VideoChoice bind:value={video} locked={u.busy} />
                      <button class="btn sm primary save" onclick={saveVideo} disabled={u.busy || !videoDirty || !videoReady(video)}>{t('uitests.videoSave')}</button>
                    </div>
                  {/if}
                </span>
                <button bind:this={recordBtn} class="btn rec-btn" onclick={record} disabled={isIOS || u.busy || locked || (videoDirty && !videoReady(video))}>
                  <Icon name="record" size={16} />{t('uitests.record')}
                </button>
                <button class="btn primary" onclick={() => u.play([u.current!.id])} disabled={isIOS || u.busy || locked || !u.current.steps.length}>
                  <Icon name="play" size={16} />{t('uitests.play')}
                </button>
              {/if}
              <!-- The card list (and its ⋯ menu) is hidden below 900 px, so the open test gets its own delete button there. -->
              <button class="icon-btn bordered only-fold" aria-label={t('uitests.deleteTestLabel', { name: u.current.name })} title={t('uitests.deleteTest')}
                      onclick={() => removeTest(u.current!)} disabled={locked}>
                <Icon name="trash" size={20} />
              </button>
              <span class="settings" bind:this={settingsWrap}>
                <button bind:this={settingsBtn} class="icon-btn bordered" aria-label={t('uitests.testSettings')} title={t('uitests.testSettings')} aria-haspopup="dialog"
                        aria-expanded={popover === 'settings'} onclick={() => (popover === 'settings' ? closePopover(false) : (popover = 'settings'))}>
                  <Icon name="settings" size={20} />
                </button>
                {#if popover === 'settings'}
                  <div class="popover pop" role="dialog" aria-label={t('uitests.testSettings')}>
                    <TestSettings test={u.current} {locked} bind:dirty={settingsDirty} />
                  </div>
                {/if}
              </span>
            </div>
          </div>
          <div class="small muted summary" aria-live="polite">{summary}</div>
          {#if !live && (u.runs.length || liveRun)}
            <div class="runs">
              <RunHistory runs={u.runs} live={liveRun} selectedId={selectedRunId} onselect={(id) => u.openRun(id)} />
              {@render reportButton(selectedRunId ? [{ testId: u.current.id, runId: selectedRunId }] : [], blocked)}
            </div>
          {/if}
        </div>
        <div class="scroll">
          <!-- What is open in a row belongs to its test. -->
          {#key u.current.id}
            <Timeline test={u.current} run={playing ?? shown} live={live?.steps} />
          {/key}
        </div>
      {:else if !u.list.length}
        <div class="empty muted nosteps">
          <span>{t('uitests.emptyHint')}</span>
          <button class="btn primary" onclick={newTest} disabled={isIOS || locked}><Icon name="plus" size={16} />{t('uitests.newTest')}</button>
        </div>
      {:else}
        <p class="empty muted">{t('uitests.pickOrCreate')}</p>
      {/if}
    </div>
  </div>
{/if}
</div>

{#if exporting}
  <ExportDialog test={exporting} onclose={() => (exporting = null)} />
{/if}

{#if importing}
  <ImportDialog file={importing} onimported={(x) => u.imported(x)} onclose={() => (importing = null)} />
{/if}

{#if dataOf}
  <DataPanel bundleId={dataOf.bundleId} testId={dataOf.id} name={dataOf.name} locked={dataLocked}
             onchange={() => u.loadDataCount()} onclose={() => (dataOf = null)} />
{/if}

<style>
  .ut { position: relative; flex: 1 1 0; min-height: 0; display: flex; flex-direction: column; gap: 12px; }
  /* Lets the drag events through, so moving over it doesn't count as leaving the tab. */
  .drop {
    position: absolute; inset: 0; z-index: 7; display: grid; place-items: center; padding: 16px; pointer-events: none;
    border: 2px dashed var(--accent); border-radius: var(--radius-lg); background: var(--accent-soft); color: var(--text-1);
    font-weight: 600; text-align: center;
  }
  .noapp { display: flex; flex-direction: column; align-items: flex-start; }
  .noapp > .btn { margin-left: 16px; }
  .wrap { min-width: 0; overflow-wrap: anywhere; }
  .layout { flex: 1 1 0; min-height: 0; display: flex; gap: 12px; align-items: stretch; }
  .actions { display: flex; flex-wrap: wrap; gap: 8px; }
  .actions > .btn { flex: 1 1 auto; }
  .side { flex: 0 0 240px; min-width: 0; min-height: 0; display: flex; flex-direction: column; gap: 8px; }
  .tests { flex: 1 1 0; min-height: 0; margin: 0; padding: 0 0 48px; list-style: none; display: flex; flex-direction: column; gap: 8px; overflow-y: auto; }
  .pick { display: none; }

  .main { flex: 1 1 0; min-width: 0; min-height: 0; display: flex; flex-direction: column; gap: 12px; }
  .rec { flex: none; display: flex; gap: 12px; align-items: center; justify-content: space-between; }
  .head { flex: none; display: flex; flex-direction: column; gap: 6px; }
  /* In a narrow column the buttons wrap below the title. The video popover lines up with the row, not with its button. */
  .top { position: relative; display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 8px; align-items: center; }
  .head-btns { flex: 0 1 auto; min-width: 0; display: flex; gap: 8px; align-items: center; }
  .head-btns > .btn { flex: none; }
  .title { flex: 1 1 160px; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 16px; }
  .runs { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 8px; }
  .summary { overflow-wrap: anywhere; }
  .head-btns > .btn.primary { display: inline-flex; align-items: center; gap: 6px; }
  .icon-btn.bordered { width: 40px; height: 40px; border: 1px solid var(--border-strong); border-radius: var(--radius-lg); }
  .settings { position: relative; flex: none; }
  .video { flex: 0 1 auto; min-width: 0; }
  .video > .btn { display: block; max-width: 100%; }
  .choice { display: block; overflow: hidden; text-overflow: ellipsis; }
  .save { margin-top: 12px; }
  .only-fold { display: none; color: var(--err-fg); }
  .popover.pop { top: calc(100% + 6px); bottom: auto; left: auto; right: 0; width: min(480px, 92vw); max-height: calc(100dvh - 200px); overflow-y: auto; font-size: 13px; }
  .scroll { flex: 1 1 0; min-height: 0; overflow-y: auto; display: flex; flex-direction: column; gap: 12px; }
  .nosteps { display: flex; flex-direction: column; align-items: flex-start; gap: 12px; }

  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }

  /* Below 900 px the list folds into a select above the header; the page scrolls, as the shell does. */
  @media (max-width: 899.98px) {
    .ut { flex: 1 0 auto; }
    .pick { display: flex; }
    .icon-btn.only-fold { display: grid; }
    .side { display: none; }
    .layout { flex: none; }
    /* .main sits in the row-direction .layout: it fills the width; its height follows the content. */
    .main { flex: 1 1 0; }
    .scroll { flex: none; overflow: visible; }
  }
</style>
