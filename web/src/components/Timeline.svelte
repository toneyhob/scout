<script lang="ts">
  import { tick } from 'svelte'
  import { api } from '../lib/api'
  import { apiRows, type ApiBucket } from '../lib/apidiff'
  import { t } from '../lib/i18n'
  import { checkLine, failLine } from '../lib/addcheck'
  import { describeCheck, describeStep, duration, rerecordPrompt, RUN_STATUS } from '../lib/format'
  import { session as s } from '../lib/session.svelte'
  import { acceptable, anyAcceptable, baselineKey, readiness, screenLine, screenVersion, viewerMode } from '../lib/screen'
  import { joinRun, LAUNCH_ID, openingRow, recordingText, settleLabel, stepNode, type StepNode } from '../lib/ui'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { MessageKey } from '../lib/messages/index'
  import type { Check, CheckResult, RunLaunch, RunRequest, RunStep, ScreenResult, Step, TestRun, UITestCase } from '../lib/types'
  import AddCheck from './AddCheck.svelte'
  import Icon from './Icon.svelte'
  import PlayerEvents from './PlayerEvents.svelte'
  import ShotViewer from './ShotViewer.svelte'

  let { test, run = null, live }: {
    test: UITestCase
    /** The selected run, or the live one while this test plays. */
    run?: TestRun | null
    /** The recording's live steps, while this test records. */
    live?: Step[]
  } = $props()

  const isIOS = $derived(s.platform === 'iOS')
  /** Recording and replay exclude each other. */
  const locked = $derived(!!u.recording || !!u.run)

  /** While recording there is no run to show, and a re-record keeps only the saved steps in front of the live ones. */
  const joined = $derived(live ? joinRun(test.steps.slice(0, u.recording?.keep ?? test.steps.length)) : joinRun(test.steps, run))
  const rows = $derived.by((): { step: Step; result?: RunStep; saved: boolean }[] => {
    const saved = joined.rows.map((r) => ({ ...r, saved: true }))
    if (!live) return saved
    const ids = new Set(saved.map((r) => r.step.id))
    return [...saved, ...live.filter((x) => !ids.has(x.id)).map((step) => ({ step, saved: false }))]
  })
  const shown = $derived(live ? null : run)
  /** The step being played: the first one still pending. */
  const current = $derived(shown?.status === 'running' ? rows.findIndex((r) => r.result?.status === 'pending') : -1)

  const counts = $derived(shown && {
    passed: shown.steps.filter((x) => x.status === 'passed').length,
    failed: shown.steps.filter((x) => x.status === 'failed').length,
    unsettled: shown.steps.filter((x) => x.status === 'passed' && !x.settled).length,
  })
  const summary = $derived(shown ? u.runs.find((r) => r.id === shown.id) : undefined)
  const mismatch = $derived(!!shown && (shown.device !== test.device || shown.osVersion !== test.osVersion))
  const checkById = $derived(new Map<string, Check>([...test.launchChecks, ...test.steps.flatMap((x) => x.checks ?? [])].map((c) => [c.id, c])))

  // Follows everything that decides which recorded screens are on show.
  $effect(() => u.readPlayers())

  const opening = $derived(openingRow(test))
  const ready = $derived(live ? null : readiness(test, u.baselines, shown))
  /** The screens still missing a baseline, named as the timeline numbers them; the first five, then "…". */
  const missingText = $derived.by(() => {
    if (!ready) return ''
    const names = [...ready.missing].map((id) => id === LAUNCH_ID ? t('uitests.openingShort') : `#${test.steps.findIndex((x) => x.id === id) + 1}`)
    return names.length > 5 ? `${names.slice(0, 5).join(', ')}, …` : names.join(', ')
  })
  /** The opening screen's node: its checks and settling in the shown run, or a plain node with no run. */
  const launchNode = $derived.by((): StepNode => {
    if (!shown) return 'number'
    const l = shown.launch
    if (!l) return shown.status === 'running' ? 'playing' : 'missing'
    return l.checks.some((x) => !x.passed) ? 'failed' : l.settled ? 'passed' : 'unsettled'
  })

  type Node = StepNode | 'record'
  const NODE: Record<Node, { glyph: string; label?: MessageKey }> = {
    number: { glyph: '' },
    missing: { glyph: '●', label: 'uitests.nodeMissing' },
    pending: { glyph: '●', label: 'uitests.nodePending' },
    playing: { glyph: '●', label: 'common.playing' },
    passed: { glyph: '✓', label: 'common.passed' },
    unsettled: { glyph: '✓', label: 'uitests.nodeUnsettled' },
    failed: { glyph: '✗', label: 'common.failed' },
    skipped: { glyph: '○', label: 'uitests.nodeSkipped' },
    record: { glyph: '', label: 'common.recording' },
  }
  const nodeLabel = (n: Node) => { const k = NODE[n].label; return k ? t(k) : '' }

  /** The step error the Host gives when only the step's checks failed; the failed checks spell it out.
   *  The Thai text is what runs saved before the Host spoke English carry (data, not UI). */
  const CHECK_FAILED = ['A check failed', 'check ไม่ผ่าน']

  function rerecord(stepId: string) {
    const n = test.steps.findIndex((x) => x.id === stepId) + 1
    if (n > 0 && window.confirm(rerecordPrompt(n))) u.rerecord(stepId)
  }

  /** The saved step whose add-check panel is open. */
  let adding = $state<string | null>(null)

  /** The saved check being edited, with its draft values. */
  let editing = $state<{ stepId: string; checkId: string; text: string; api: string; params: Record<string, string> } | null>(null)

  const editable = (c: Check) => c.kind === 'textIs' || c.kind === 'textContains' || c.kind === 'apiCalled' || (c.kind === 'eventSent' && !!Object.keys(c.params ?? {}).length)

  /** The saved checks of a step, or of the opening screen for `LAUNCH_ID`; undefined for an unknown step. */
  function checksOf(stepId: string): Check[] | undefined {
    if (stepId === LAUNCH_ID) return test.launchChecks
    const step = test.steps.find((x) => x.id === stepId)
    return step && (step.checks ?? [])
  }

  async function saveEdit() {
    const e = editing
    const saved = e && checksOf(e.stepId)
    if (!e || !saved) return
    const checks = saved.map((c): Check => {
      if (c.id !== e.checkId) return c
      if (c.kind === 'apiCalled') return { ...c, api: e.api.trim() }
      if (c.kind === 'eventSent') return { ...c, params: e.params }
      return { ...c, text: e.text }
    })
    editing = null
    await u.saveChecks(e.stepId, checks)
  }

  function removeCheck(stepId: string, checkId: string) {
    const checks = checksOf(stepId)
    if (checks) u.saveChecks(stepId, checks.filter((c) => c.id !== checkId))
  }

  /** The check whose chip menu (edit / delete) is open. */
  let menuFor = $state<string | null>(null)
  let menuBtn: HTMLElement | undefined
  // The chips lose their menus while recording or playing; an open one must not come back afterwards.
  $effect(() => { if (locked) menuFor = null })

  async function toggleMenu(checkId: string, btn: HTMLElement) {
    menuFor = menuFor === checkId ? null : checkId
    menuBtn = btn
    if (!menuFor) return
    await tick()
    btn.parentElement?.querySelector<HTMLElement>('[role=menuitem]:not(:disabled)')?.focus()
  }
  function closeMenu(refocus: boolean) {
    menuFor = null
    if (refocus) menuBtn?.focus()
  }
  function onwindowkey(e: KeyboardEvent) {
    if (menuFor && e.key === 'Escape') closeMenu(true)
  }
  function onwindowpointer(e: Event) {
    if (menuFor && !(e.target as Element).closest?.('.chip-wrap[data-open]')) closeMenu(false)
  }

  /** The open image viewer and the control that opened it, which gets focus back. */
  let viewer = $state<{
    recorded?: string; played?: string; playedOnly: boolean; screen?: ScreenResult; stepId: string; opener: HTMLElement
  } | null>(null)

  /** `recorded` and `played` say which images exist; `stepId` may be `LAUNCH_ID`. */
  function openViewer(e: MouseEvent, stepId: string, recorded: boolean, played?: boolean, screen?: ScreenResult) {
    // A run that compared screens shows its baseline on the recorded side; the baseline is the recording until one is
    // accepted. A screen with no baseline yet shows its played frame alone.
    const mode = shown ? viewerMode(screen) : null
    const version = screenVersion(screen, u.accepts)
    viewer = {
      recorded: mode === 'compare' && shown
        ? api.tests.baselineImage(test.bundleId, test.id, baselineKey(shown.device, shown.osVersion), stepId, version)
        : recorded && !mode ? api.tests.stepImage(test.bundleId, test.id, stepId, u.images) : undefined,
      played: shown && played ? api.tests.runImage(shown.bundleId, shown.testId, shown.id, stepId) : undefined,
      playedOnly: mode === 'played',
      screen: mode ? screen : undefined,
      stepId,
      opener: e.currentTarget as HTMLElement,
    }
  }
  function closeViewer() {
    const opener = viewer?.opener
    viewer = null
    opener?.focus()
  }

  const chipTone = (cr?: CheckResult) => (!cr ? 'neutral' : cr.passed ? 'ok' : 'err')
</script>

<svelte:window onkeydown={onwindowkey} onpointerdown={onwindowpointer} />

<!-- API calls only: the step's Firebase events are analytics noise here (eventSent checks still show theirs). -->
{#snippet apiLine(r: RunRequest, extra = false)}
  <li>{#if extra}<span class="chip err api-tag">{t('uitests.apiExtra')}</span>{/if}{r.method ?? ''} {r.path ?? r.op ?? ''} {r.status ?? r.error ?? ''}</li>
{/snippet}

{#snippet checkBody(c: Check, cr?: CheckResult)}
  {@const line = checkLine(c)}
  {#if cr}<span aria-hidden="true">{cr.passed ? '✓' : '✗'}</span>{/if}
  <span class="tag">{line.tag}</span>
  <span class="sentence">{line.text}</span>
  {#if line.value != null}<span class="box new mono">{line.value}</span>{/if}
{/snippet}

{#snippet checkChips(stepId: string, checks: Check[], results: Map<string, CheckResult>, saved: boolean)}
  {#if checks.length}
    <div class="chips">
      {#each checks as c (c.id)}
        {@const cr = results.get(c.id)}
        {#if editing?.checkId === c.id}
          <div class="edit">
            <span class="mono small">{describeCheck(c)}</span>
            {#if c.kind === 'apiCalled'}
              <input class="field mono" aria-label="API" bind:value={editing.api} />
            {:else if c.kind === 'eventSent'}
              {#each Object.keys(editing.params).sort() as k}
                <input class="field mono" aria-label={t('uitests.paramValue', { name: k })} placeholder={k} bind:value={editing.params[k]} />
              {/each}
            {:else}
              <input class="field" aria-label={t('uitests.checkTextLabel')} bind:value={editing.text} />
            {/if}
            <button class="btn sm primary" onclick={saveEdit} disabled={c.kind === 'apiCalled' && !editing.api.trim()}>{t('uitests.save')}</button>
            <button class="btn sm" onclick={() => (editing = null)}>{t('uitests.cancel')}</button>
          </div>
        {:else if saved && !locked}
          <span class="chip-wrap" data-open={menuFor === c.id || undefined}>
            <button class="chip {chipTone(cr)}" aria-haspopup="menu" aria-expanded={menuFor === c.id} onclick={(e) => toggleMenu(c.id, e.currentTarget)}>
              {@render checkBody(c, cr)}
            </button>
            {#if menuFor === c.id}
              <div class="menu" role="menu" aria-label={t('uitests.checkMenuLabel', { check: describeCheck(c) })}>
                <button role="menuitem" class="item" disabled={!editable(c)}
                        onclick={() => { closeMenu(false); editing = { stepId, checkId: c.id, text: c.text ?? '', api: c.api ?? '', params: { ...c.params } } }}>{t('uitests.edit')}</button>
                <button role="menuitem" class="item danger" onclick={() => { closeMenu(false); removeCheck(stepId, c.id) }}>
                  <Icon name="trash" size={16} />{t('uitests.delete')}
                </button>
              </div>
            {/if}
          </span>
        {:else}
          <span class="chip {chipTone(cr)}">{@render checkBody(c, cr)}</span>
        {/if}
      {/each}
    </div>
  {/if}
{/snippet}

{#snippet badChecks(crs: CheckResult[])}
  {#each crs.filter((cr) => !cr.passed) as cr (cr.checkId)}
    {@const c = checkById.get(cr.checkId)}
    {#if c}
      {@const fl = failLine(c, cr)}
      {@const line = checkLine(c)}
      <div class="bad-check">
        <span class="err-text">✗ {line.tag} · {line.text}</span>
        <div>{t('uitests.failExpected')} <span class="box new mono">{fl.expected}</span> {fl.screen ? t('uitests.failScreenShows') : t('uitests.failGot')} <span class="box mono">{fl.actual}</span></div>
      </div>
    {:else}
      <div class="bad-check">
        <span class="mono err-text">✗ {cr.checkId}</span>
        <div>{t('uitests.expected')} <span class="mono">{cr.expected}</span></div>
        <div>{t('uitests.actual')} <span class="mono">{cr.actual}</span></div>
      </div>
    {/if}
  {/each}
{/snippet}

{#snippet traffic(b: ApiBucket & { dataMisses?: RunRequest[]; played: boolean })}
  {@const rows = apiRows(b)}
  {@const compared = rows.filter((x) => x.mark === null || x.mark === 'extra')}
  {@const background = rows.filter((x) => x.mark === 'background')}
  {@const after = rows.filter((x) => x.mark === 'after')}
  {@const missing = b.api?.missing ?? []}
  {#if b.requests.length || missing.length}
    <details class="traffic">
      <summary class="small muted">API {b.requests.length}</summary>
      <ul class="mono">
        {#each compared as x}{@render apiLine(x.r, x.mark === 'extra')}{/each}
        {#each missing as key}<li><span class="chip err api-tag">{t('uitests.apiMissing')}</span>{key}</li>{/each}
      </ul>
      {#if background.length}
        <p class="small muted api-head">{t('uitests.apiBackground')}</p>
        <ul class="mono">{#each background as x}{@render apiLine(x.r)}{/each}</ul>
      {/if}
      {#if after.length}
        <p class="small muted api-head">{t('uitests.apiAfterSettle')}</p>
        <ul class="mono">{#each after as x}{@render apiLine(x.r)}{/each}</ul>
      {/if}
    </details>
  {:else if b.played}
    <p class="small muted no-api">{t('uitests.noApiCalls')}</p>
  {/if}
  {#if b.played}
    {#if !b.api}
      <p class="small muted no-api">{t('uitests.apiNoBaseline')}</p>
    {:else}
      {#if !b.api.extra.length && !b.api.missing.length}<p class="small muted no-api">{t('uitests.apiSame')}</p>{/if}
      {#if b.api.cut === false}<p class="small muted no-api">{t('uitests.apiNoCut')}</p>{/if}
    {/if}
  {/if}
  {#if b.dataMisses?.length}
    <div class="note warn misses">
      <strong>{t('uitests.dataMiss')}</strong>
      <ul class="mono">
        {#each b.dataMisses as r}
          <li>{r.method ?? ''} {r.host ?? ''}{r.path ?? ''} {r.status ?? r.error ?? ''}</li>
        {/each}
      </ul>
    </div>
  {/if}
{/snippet}

{#snippet screenRow(screen: ScreenResult | undefined, played: boolean, stepId: string, recorded: boolean)}
  {@const line = screenLine(screen, !!shown?.screensPending && !screen && played)}
  {#if line}
    {#if screen && shown && viewerMode(screen)}
      <button class="screen {line.tone}" onclick={(e) => openViewer(e, stepId, recorded, played, screen)}>{t(line.key, { n: line.n ?? 0 })}</button>
      {#if screen.status === 'differs' && screen.realApi}<p class="small muted no-api">{t('uitests.screenRealApi')}</p>{/if}
    {:else}
      <span class="screen {line.tone}">{t(line.key, { n: line.n ?? 0 })}</span>
    {/if}
  {/if}
{/snippet}

<!-- The shown run's player, or the recording's when no run is shown. -->
{#snippet playerRow(stepId: string, result: RunStep | RunLaunch | undefined, from: number | undefined)}
  {@const data = shown ? result : u.players[stepId]}
  <!-- The opening row stays when another test opens; its list does not. -->
  {#key test.id}
    <PlayerEvents player={data?.player} events={data?.playerEvents} {from} since={stepId === LAUNCH_ID ? 'launch' : 'press'}
                  failed={!shown && u.players[stepId]?.failed} />
  {/key}
{/snippet}

<div class="tl">
  {#if live}
    <div class="banner" role="status">
      <span class="rec-dot" aria-hidden="true"><Icon name="record" size={16} /></span>
      <div class="banner-text">
        <strong>{recordingText(!!u.recording?.connected)}</strong>
        {#if u.leadNote}<span>{u.leadNote}</span>{/if}
      </div>
      <button class="btn sm stop" onclick={() => u.stopRecording()} disabled={u.busy}>{t('uitests.stopRecordingBtn')}</button>
    </div>
  {/if}

  {#if ready && ready.total}
    {@const done = !ready.missing.size}
    <section class="ready" class:done role="status">
      <span class="ready-icon" aria-hidden="true">{done ? '✓' : `${ready.ready}/${ready.total}`}</span>
      <div class="ready-text">
        <strong>{done ? t('uitests.readyTitle') : t('uitests.settingUpTitle', { ready: ready.ready, total: ready.total })}</strong>
        <span class="ready-bar" aria-hidden="true"><span style="width: {(ready.ready / ready.total) * 100}%"></span></span>
        <span class="small">{done ? t('uitests.readyBody', { total: ready.total }) : t('uitests.settingUpBody', { list: missingText })}</span>
      </div>
    </section>
  {/if}

  {#if shown && counts}
    <div class="run-meta">
      <span class="pill {RUN_STATUS[shown.status].pill}">{RUN_STATUS[shown.status].text}</span>
      <span class="small muted">{t('uitests.runCounts', { passed: counts.passed, failed: counts.failed, unsettled: counts.unsettled })}</span>
      {#if launchNode === 'failed'}<span class="small err-text">{t('uitests.launchFailed')}</span>{/if}
      {#if summary && (summary.screensMatch || summary.screensDiffer)}
        <span class="small muted">{t('uitests.screensSummary', { match: summary.screensMatch ?? 0, differ: summary.screensDiffer ?? 0 })}</span>
      {/if}
      {#if anyAcceptable(shown)}
        <button class="btn sm" onclick={() => u.accept()} disabled={u.busy || u.accepting || shown.status === 'running' || shown.screensPending}>{t('uitests.acceptAll')}</button>
      {/if}
    </div>
    {#if mismatch}
      <div class="note warn">{t('uitests.deviceMismatch', { recorded: `${test.device} ${test.osVersion}`, played: `${shown.device} ${shown.osVersion}` })}</div>
    {/if}
    {#if shown.error}
      <div class="note err">{shown.error}</div>
    {/if}
    {#if shown.warning}
      <div class="note warn">{shown.warning}</div>
    {/if}
  {/if}
  {#if joined.stale}
    <p class="small muted stale">{t('uitests.stale')}</p>
  {/if}

  {#if shown?.launch && opening === 'none'}
    <div class="launch">
      <strong class="small">{t('uitests.launchBucket')}</strong>
      {@render playerRow(LAUNCH_ID, shown.launch, shown.launch.launchedAt)}
      {@render traffic({ ...shown.launch, played: true })}
    </div>
  {/if}

  {#if rows.length || opening !== 'none'}
    <ol class="rows">
      {#if opening !== 'none'}
        {@const l = shown?.launch}
        {@const results = new Map((l?.checks ?? []).map((cr) => [cr.checkId, cr]))}
        {@const failed = launchNode === 'failed'}
        {@const played = !!l?.screenshot}
        <li class="row" class:failed>
          <span class="node {launchNode}" class:pulse={launchNode === 'playing'}
                role={launchNode === 'number' ? undefined : 'img'} aria-label={nodeLabel(launchNode) || undefined} title={nodeLabel(launchNode) || undefined}>
            {#if launchNode === 'playing'}<span class="dot"></span>{:else}{NODE[launchNode].glyph}{/if}
          </span>

          {#if test.launchScreenshot || played}
            <button class="thumb" aria-label={t('uitests.viewShotShort')} title={t('uitests.viewShotShort')} onclick={(e) => openViewer(e, LAUNCH_ID, test.launchScreenshot, played)}>
              {#if test.launchScreenshot}
                <img src={api.tests.stepImage(test.bundleId, test.id, LAUNCH_ID, u.images)} alt="" loading="lazy" />
              {:else}
                <span class="no-img">{t('uitests.shotNone')}</span>
              {/if}
            </button>
          {:else}
            <span class="thumb" aria-hidden="true"></span>
          {/if}

          <div class="body">
            <div class="line">
              <span class="desc">{t('uitests.launchBucket')}</span>
              {#if launchNode === 'unsettled' && l}<span class="pill warn small">{settleLabel(l)}</span>{/if}
              {#if ready?.missing.has(LAUNCH_ID)}<span class="pill neutral small">{t('uitests.noBaselineYet')}</span>{/if}
            </div>

            {@render checkChips(LAUNCH_ID, test.launchChecks, results, true)}

            {@render screenRow(l?.screen, played, LAUNCH_ID, test.launchScreenshot)}
            {@render playerRow(LAUNCH_ID, l, shown ? l?.launchedAt : u.players[LAUNCH_ID]?.launchedAt)}

            {#if l && !failed}{@render traffic({ ...l, played: true })}{/if}

            <div class="acts">
              {#if opening === 'ready'}
                <button class="btn sm" onclick={() => (adding = adding === LAUNCH_ID ? null : LAUNCH_ID)} disabled={locked}>{t('uitests.addCheckBtn')}</button>
              {:else}
                <span class="small muted">{t('uitests.launchRecordAgain')}</span>
              {/if}
            </div>
          </div>

          {#if l && failed}
            <div class="fail">
              {@render badChecks(l.checks)}
              {@render traffic({ ...l, played: true })}
            </div>
          {/if}

          {#if adding === LAUNCH_ID && !locked}
            <div class="adding"><AddCheck n={0} stepId={LAUNCH_ID} onclose={() => (adding = null)} /></div>
          {/if}
        </li>
      {/if}
      {#each rows as { step, result, saved }, i (step.id)}
        {@const node = saved ? stepNode(result, !!shown, i === current) : ('record' as Node)}
        {@const results = new Map((result?.checks ?? []).map((cr) => [cr.checkId, cr]))}
        {@const failed = result?.status === 'failed' || !!result?.error}
        {@const hasShot = step.screenshot || (!!shown && !!result?.screenshot)}
        <li class="row" class:failed class:skipped={node === 'skipped'}>
          <span class="node {node}" class:pulse={node === 'playing' || (node === 'record' && i === rows.length - 1)}
                role={node === 'number' ? undefined : 'img'} aria-label={nodeLabel(node) || undefined} title={nodeLabel(node) || undefined}>
            {#if node === 'number'}{i + 1}{:else if node === 'record' || node === 'playing'}<span class="dot"></span>{:else}{NODE[node].glyph}{/if}
          </span>

          {#if hasShot}
            <button class="thumb" aria-label={t('uitests.viewShot', { n: i + 1 })} title={t('uitests.viewShotShort')} onclick={(e) => openViewer(e, step.id, step.screenshot, result?.screenshot)}>
              {#if step.screenshot}
                <img src={api.tests.stepImage(test.bundleId, test.id, step.id, u.images)} alt="" loading="lazy" />
              {:else}
                <span class="no-img">{t('uitests.shotNone')}</span>
              {/if}
            </button>
          {:else}
            <span class="thumb" aria-hidden="true"></span>
          {/if}

          <div class="body">
            <div class="line">
              <span class="mono desc">{node === 'number' ? '' : `#${i + 1} `}{describeStep(step)}</span>
              {#if node === 'skipped' || node === 'unsettled'}<span class="pill {node === 'skipped' ? 'neutral' : 'warn'} small">{node === 'unsettled' && result ? settleLabel(result) : nodeLabel(node)}</span>{/if}
              {#if saved && ready?.missing.has(step.id)}<span class="pill neutral small">{t('uitests.noBaselineYet')}</span>{/if}
              {#if result?.durationMs != null}<span class="mono small muted dur">{duration(result.durationMs)}</span>{/if}
            </div>

            {@render checkChips(step.id, step.checks ?? [], results, saved)}

            {@render screenRow(result?.screen, !!result?.screenshot, step.id, step.screenshot)}
            {@render playerRow(step.id, result, shown ? result?.pressedAt : step.ts)}

            {#if result && !failed}{@render traffic({ ...result, played: result.status === 'passed' || result.status === 'failed' })}{/if}

            {#if saved}
              <div class="acts">
                <button class="btn sm" onclick={() => (adding = adding === step.id ? null : step.id)} disabled={locked || !step.screen} title={step.screen ? undefined : t('uitests.noScreen')}>{t('uitests.addCheckBtn')}</button>
                <button class="btn sm" onclick={() => rerecord(step.id)} disabled={isIOS || u.busy || locked}>{t('uitests.rerecordHere')}</button>
                <button class="btn sm" onclick={() => u.deleteStep(step.id)} disabled={locked}>{t('uitests.delete')}</button>
              </div>
            {/if}
          </div>

          {#if result && failed}
            <div class="fail">
              {#if result.error && !CHECK_FAILED.includes(result.error)}<div class="err-text">{result.error}</div>{/if}
              {#if result.expected != null}<div>{t('uitests.expected')} <span class="mono">{result.expected}</span></div>{/if}
              {#if result.actual != null}<div>{t('uitests.actual')} <span class="mono">{result.actual}</span></div>{/if}
              {@render badChecks(result.checks ?? [])}
              {@render traffic({ ...result, played: result.status === 'passed' || result.status === 'failed' })}
              {#if result.status === 'failed'}
                <div class="fail-btns">
                  {#if shown && result.screenshot}
                    <button class="btn sm" onclick={(e) => openViewer(e, step.id, step.screenshot, result?.screenshot)}>{t('uitests.viewPlayedShot')}</button>
                  {/if}
                  <button class="btn sm" onclick={() => rerecord(step.id)} disabled={isIOS || u.busy || locked}>{t('uitests.rerecordHere')}</button>
                </div>
              {/if}
            </div>
          {/if}

          {#if adding === step.id && !locked}
            <div class="adding"><AddCheck n={i + 1} stepId={step.id} onclose={() => (adding = null)} /></div>
          {/if}
        </li>
      {/each}
    </ol>
  {:else}
    <div class="empty muted">
      <span>{t('uitests.emptyRecordHint')}</span>
      {#if !live}
        <button class="btn rec-btn" onclick={() => u.startRecording()} disabled={isIOS || u.busy || locked}>
          <Icon name="record" size={16} />{t('uitests.record')}
        </button>
      {/if}
    </div>
  {/if}
</div>

{#if viewer}
  {@const v = viewer}
  <ShotViewer recorded={v.recorded} played={v.played} playedOnly={v.playedOnly} spots={v.screen?.spots ?? []}
              overlay={v.screen?.status === 'differs' && shown ? api.tests.overlayImage(shown.bundleId, shown.testId, shown.id, v.stepId, screenVersion(v.screen, u.accepts)) : undefined}
              onAccept={acceptable(v.screen) ? () => u.accept(v.stepId) : undefined} onclose={closeViewer} />
{/if}

<style>
  .tl { display: flex; flex-direction: column; gap: 8px; }

  .banner {
    display: flex; align-items: center; gap: 12px; padding: 10px 12px;
    border: 1px solid var(--err-line); border-radius: var(--radius-lg); background: var(--err-bg); color: var(--err-fg); font-size: 13px;
  }
  .rec-dot { flex: none; display: grid; }
  .banner-text { flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; gap: 2px; overflow-wrap: anywhere; }
  .btn.stop { flex: none; border-color: var(--err-fg); color: var(--err-fg); }
  .btn.stop:hover:not(:disabled) { background: var(--surface); border-color: var(--err-fg); }

  .run-meta { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
  .ready {
    display: flex; align-items: center; gap: 14px; padding: 12px 16px;
    border: 1px solid var(--accent-fg); border-radius: 10px; background: var(--accent-soft); color: var(--text-1);
  }
  .ready.done { border-color: var(--ok-fg); background: var(--ok-bg); }
  .ready-icon {
    flex: none; display: grid; place-items: center; min-width: 44px; height: 44px; padding: 0 6px; border-radius: 22px;
    background: var(--accent-fg); color: var(--surface); font-weight: 700; font-size: 14px; font-variant-numeric: tabular-nums;
  }
  .ready.done .ready-icon { background: var(--ok-fg); font-size: 20px; }
  .ready-text { display: flex; flex-direction: column; gap: 6px; min-width: 0; flex: 1; }
  .ready-text strong { font-size: 15px; }
  .ready-bar { display: block; height: 6px; border-radius: 3px; background: var(--border); overflow: hidden; }
  .ready-bar > span { display: block; height: 100%; background: var(--accent-fg); }
  .ready.done .ready-bar > span { background: var(--ok-fg); }
  .stale { margin: 0; }
  .screen { align-self: flex-start; padding: 2px 8px; border: 0; border-radius: var(--radius-md); font-size: 12px; text-align: left; }
  .screen.ok { background: var(--ok-bg); color: var(--ok-fg); }
  .screen.warn { background: var(--warn-bg); color: var(--warn-fg); }
  .screen.muted { background: transparent; padding-left: 0; color: var(--fg-3); }
  button.screen { cursor: pointer; text-decoration: underline; }

  .rows { margin: 0; padding: 0; list-style: none; border: 1px solid var(--border); border-radius: var(--radius-lg); background: var(--surface); }
  .row {
    position: relative; display: grid; grid-template-columns: 28px 120px minmax(0, 1fr); gap: 6px 12px; align-items: start;
    padding: 10px 12px; border-bottom: 1px solid var(--border); transition: background 140ms;
  }
  .row:last-child { border-bottom: 0; border-radius: 0 0 var(--radius-lg) var(--radius-lg); }
  .row:first-child { border-radius: var(--radius-lg) var(--radius-lg) 0 0; }
  .row:only-child { border-radius: var(--radius-lg); }
  /* The rail joining the nodes. */
  .row::before { content: ''; position: absolute; left: 25px; top: 0; bottom: 0; width: 2px; background: var(--border); }
  .row:first-child::before { top: 24px; }
  .row:last-child::before { bottom: auto; height: 24px; }
  .row:only-child::before { display: none; }
  .row.failed { background: var(--err-bg); }

  .node {
    position: relative; grid-column: 1; width: 28px; height: 28px; display: grid; place-items: center;
    border: 2px solid var(--border-strong); border-radius: 50%; background: var(--surface); color: var(--text-2);
    font-size: 13px; font-weight: 700; line-height: 1; font-variant-numeric: tabular-nums;
  }
  .node.number { font-size: 12px; font-weight: 600; }
  .node.pending, .node.missing { color: var(--text-3); font-size: 10px; }
  .node.passed { border-color: var(--ok-fg); background: var(--ok-bg); color: var(--ok-fg); }
  .node.unsettled { border-color: var(--warn-fg); background: var(--warn-bg); color: var(--warn-fg); }
  .node.failed { border-color: var(--err-fg); background: var(--err-bg); color: var(--err-fg); }
  .node.skipped { background: var(--surface-raised); }
  .node.playing { border-color: var(--accent-fg); background: var(--accent-soft); color: var(--accent-fg); }
  .node.record { border-color: var(--err-fg); background: var(--err-bg); color: var(--err-fg); }
  .dot { width: 10px; height: 10px; border-radius: 50%; background: currentColor; }
  .node.pulse .dot { animation: blink 1.4s ease-in-out infinite; }
  @keyframes blink { 50% { opacity: 0.3; } }

  .thumb {
    grid-column: 2; width: 120px; height: 68px; padding: 0; overflow: hidden;
    border: 1px solid var(--border); border-radius: var(--radius-md); background: var(--surface-raised);
  }
  button.thumb { cursor: zoom-in; transition: border-color 140ms; }
  button.thumb:hover { border-color: var(--text-2); }
  .thumb img { display: block; width: 100%; height: 100%; object-fit: cover; }
  .no-img { display: grid; place-items: center; height: 100%; font-size: 12px; color: var(--text-2); }
  .row.skipped .thumb { opacity: 0.55; }

  .body { grid-column: 3; min-width: 0; display: flex; flex-direction: column; gap: 6px; }
  .line { display: flex; align-items: baseline; gap: 8px; min-height: 28px; padding-top: 4px; }
  .desc { flex: 1 1 0; min-width: 0; overflow-wrap: anywhere; color: var(--text-1); }
  .row.skipped .desc { color: var(--text-2); }
  .dur { flex: none; }

  .chips { display: flex; flex-wrap: wrap; gap: 6px; }
  .chip {
    display: inline-flex; align-items: center; gap: 4px; min-height: 28px; max-width: 100%; padding: 2px 10px;
    border: 1px solid var(--border-strong); border-radius: 14px; background: var(--surface-raised); color: var(--text-1b);
    font-family: var(--mono); font-size: 12px; text-align: left; overflow-wrap: anywhere;
  }
  button.chip { cursor: pointer; transition: background 140ms, border-color 140ms; }
  button.chip:hover { border-color: var(--text-2); }
  .chip.ok { border-color: var(--ok-fg); background: var(--ok-bg); color: var(--ok-fg); }
  .chip.err { border-color: var(--err-fg); background: var(--err-bg); color: var(--err-fg); }
  .chip .tag { font-size: 11px; font-weight: 600; color: var(--text-2); background: var(--surface-raised); border-radius: 5px; padding: 1px 6px; }
  .chip .sentence { font-family: var(--font); font-size: 13px; }
  .box { border: 1px solid var(--border-strong); border-radius: 6px; padding: 0 8px; overflow-wrap: anywhere; }
  .box.new { border-color: var(--accent-fg); background: var(--accent-tint); color: var(--accent-fg); font-weight: 600; }
  .chip-wrap { position: relative; max-width: 100%; }
  .menu {
    position: absolute; top: calc(100% + 4px); left: 0; z-index: 6; min-width: 120px; padding: 4px;
    border: 1px solid var(--border-strong); border-radius: var(--radius-lg); background: var(--surface); box-shadow: var(--shadow-pop);
    animation: menu-in 180ms cubic-bezier(0.2, 0, 0, 1);
  }
  @keyframes menu-in { from { opacity: 0; transform: translateY(-4px); } to { opacity: 1; transform: none; } }
  .item {
    display: flex; align-items: center; gap: 8px; width: 100%; height: 36px; padding: 0 10px;
    border: 0; border-radius: var(--radius-md); background: transparent; color: var(--text-1); font-size: 13px; cursor: pointer;
  }
  .item:hover:not(:disabled) { background: var(--surface-raised); }
  .item:disabled { color: var(--text-3); cursor: default; }
  .item.danger { color: var(--err-fg); }
  .item.danger:hover { background: var(--err-bg); }
  .edit { flex-basis: 100%; display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
  .edit .field { flex: 1 1 160px; height: 36px; }

  .traffic summary { cursor: pointer; width: fit-content; }
  .no-api { margin: 0; }
  .api-head { margin: 6px 0 0; }
  .api-tag { margin-right: 6px; }
  .launch { display: flex; flex-direction: column; gap: 4px; margin-bottom: 10px; }
  .misses { margin-top: 6px; font-size: 12px; }
  .misses ul { margin: 4px 0 0; padding-left: 16px; word-break: break-all; }
  .traffic ul { margin: 4px 0 0; padding-left: 16px; word-break: break-all; color: var(--text-1b); }

  /* The last line of the description column, beside the thumbnail, so they never cover the thumbnail or the
     row's text; they wrap in a narrow column. Shown on row hover and while one of the buttons has focus; opacity
     (not visibility) keeps them in the tab order and their space reserved, so nothing moves on hover. */
  .acts { display: flex; flex-wrap: wrap; gap: 6px; opacity: 0; pointer-events: none; transition: opacity 140ms; }
  .row:hover .acts, .acts:focus-within { opacity: 1; pointer-events: auto; }
  @media (hover: none) {
    .acts { opacity: 1; pointer-events: auto; }
  }

  .fail { grid-column: 2 / -1; display: flex; flex-direction: column; gap: 4px; font-size: 13px; color: var(--text-1); }
  .err-text { color: var(--err-fg); font-weight: 500; }
  .bad-check { display: flex; flex-direction: column; gap: 2px; }
  .fail-btns { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 4px; }
  .adding { grid-column: 2 / -1; }

  .empty { display: flex; flex-direction: column; align-items: flex-start; gap: 12px; padding: 24px 16px; font-size: 13px; }

  @media (prefers-reduced-motion: reduce) {
    .node.pulse .dot { animation: none; }
  }
</style>
