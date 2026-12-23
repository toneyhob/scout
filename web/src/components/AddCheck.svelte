<script lang="ts">
  import { untrack } from 'svelte'
  import { api as host } from '../lib/api'
  import { requestKey } from '../lib/apidiff'
  import { CHECK_MENU, checkSummary, elementWhat, hasApiError, highlightBox, isScreenKind, kindsFor, textVerdict } from '../lib/addcheck'
  import { eventText } from '../lib/format'
  import { t } from '../lib/i18n'
  import { draftCheck, formatTime, isPlayerKind, parseTime, playerCheck, signedSeconds, withinOk } from '../lib/player'
  import { isBackground, LAUNCH_ID, looksLikeImage, NODE_GROUPS, nodeGroup, nodeGroupText } from '../lib/ui'
  import type { MessageKey } from '../lib/messages/index'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { AXNode, Check, CheckCompare, CheckKind, PlayerOption, StepScreen } from '../lib/types'

  /** `stepId` is `LAUNCH_ID` for the opening screen; `n` is then not shown. */
  let { n, stepId, onclose }: { n: number; stepId: string; onclose: () => void } = $props()
  const launch = $derived(stepId === LAUNCH_ID)

  const EMPTY: StepScreen = { snapshot: null, focused: null, requests: [], events: [] }
  let loaded = $state<StepScreen | null>(null)
  let loadError = $state('')
  const screen = $derived(loaded ?? EMPTY)

  // Read once: the panel is created when it opens, and reassigning `u.current` (a save) must not re-fetch.
  const { bundleId, testId, hasShot, overrides } = untrack(() => ({
    overrides: u.current?.settings?.backgroundOverrides,
    bundleId: u.current?.bundleId ?? '',
    testId: u.current?.id ?? '',
    hasShot: stepId === LAUNCH_ID ? u.current?.launchScreenshot === true : u.current?.steps.find((x) => x.id === stepId)?.screenshot === true,
  }))

  const nodeText = (x: AXNode) => x.label || x.value || ''
  const nodes = $derived((screen.snapshot?.nodes ?? []).filter((x) => nodeText(x)))

  /** Same rule as StepTarget.sameElement on the Host; only the first match counts. */
  const focusedIndex = $derived.by(() => {
    const f = screen.focused
    if (!f) return -1
    const close = (a: number, b: number) => Math.abs(a - b) <= 4
    return nodes.findIndex((x) => {
      if (f.identifier && x.identifier) return f.identifier === x.identifier
      if (f.label) return f.label === x.label
      return close(f.frame.x, x.frame.x) && close(f.frame.y, x.frame.y) && close(f.frame.w, x.frame.w) && close(f.frame.h, x.frame.h)
    })
  })

  /** The element list: images and icons hidden (the focused node stays, so a focus check on an icon button is
      still possible), grouped by component type. `i` stays the index into `nodes`. */
  const groups = $derived.by(() => {
    const shown = nodes.map((x, i) => ({ x, i })).filter(({ x, i }) => i === focusedIndex || !looksLikeImage(nodeText(x), x.traits))
    return NODE_GROUPS.map((name) => ({ name, items: shown.filter(({ x }) => nodeGroup(x.traits) === name) })).filter((g) => g.items.length)
  })

  const kinds = $derived(new Map(kindsFor(screen).map((k) => [k.kind, k.disabled])))

  let kind = $state<CheckKind>('textIs')
  let elementIdx = $state(-1)
  let text = $state('')
  let apiIdx = $state(0)
  let api = $state('')
  let eventIdx = $state(0)
  let on = $state<Record<string, boolean>>({})
  let values = $state<Record<string, string>>({})

  /** The fields of a player check, filled in from the recording when its kind is chosen. */
  let draft = $state<Partial<Check>>({})
  /** The position or the skip as typed. */
  let time = $state('')
  /** Fields the user has left: a wrong value is pointed out only then. */
  let left = $state<Record<string, boolean>>({})

  function chooseKind(k: CheckKind) {
    kind = k
    draft = draftCheck(k, screen)
    time = draft.seconds == null ? '' : k === 'playerSkipped' ? signedSeconds(draft.seconds) : formatTime(draft.seconds)
    left = {}
  }

  const COMPARE: Partial<Record<CheckKind, [CheckCompare, MessageKey][]>> = {
    playerPosition: [['at', 'uitests.compareAt'], ['atLeast', 'uitests.compareAtLeast']],
    playerPicture: [['atLeast', 'uitests.compareAtLeast'], ['atMost', 'uitests.compareAtMost']],
    playerLoads: [['exactly', 'uitests.compareExactly'], ['atLeast', 'uitests.compareAtLeast'], ['atMost', 'uitests.compareAtMost']],
  }
  /** The recording's audio or subtitles; the one in use is always among them. */
  const options = $derived.by((): PlayerOption[] => {
    const p = screen.player
    return (kind === 'playerAudio' ? p?.audioOptions : kind === 'playerSubtitles' ? p?.subtitleOptions : undefined) ?? []
  })
  const subtitlesUnknown = $derived(draftCheck('playerSubtitles', screen).option === undefined)
  const optionIdx = $derived(options.findIndex((o) => o.name === draft.option?.name && o.language === draft.option?.language))

  /** The ids `hints` puts on the page for this field. */
  const describedBy = (id: string, bad: string | null, hint: boolean) =>
    [left[id] && bad && `${id}-error`, hint && `${id}-hint`].filter(Boolean).join(' ') || undefined

  const requestName = (r: StepScreen['requests'][number]) => r.op ?? r.path ?? ''
  const requestText = (r: StepScreen['requests'][number]) => `${r.method ?? ''}  ${requestName(r)}  · ${r.status ?? r.error ?? ''}`

  function chooseElement(i: number) {
    elementIdx = i
    text = nodes[i] ? nodeText(nodes[i]) : ''
  }
  function chooseApi(i: number) {
    apiIdx = i
    api = screen.requests[i] ? requestName(screen.requests[i]) : ''
  }
  function chooseEvent(i: number) {
    eventIdx = i
    const params = screen.events[i]?.params ?? {}
    on = Object.fromEntries(Object.keys(params).map((k) => [k, true]))
    values = { ...params }
  }

  /** The Host's automatic background list; without it only the test's overrides apply. */
  let auto = $state<string[]>([])
  $effect(() => {
    host.tests.background(bundleId, testId).then((a) => (auto = a), () => {})
  })

  $effect(() => {
    loadError = ''
    host.tests.stepScreen(bundleId, testId, stepId).then(
      (r) => {
        loaded = r
        const first = kindsFor(r).find((k) => !k.disabled)
        chooseKind(first ? first.kind : 'textIs')
        // Deriveds recompute on read, so `focusedIndex` and `groups` already follow the screen just set.
        chooseElement(focusedIndex >= 0 ? focusedIndex : (groups[0]?.items[0]?.i ?? -1))
        chooseApi(0)
        chooseEvent(0)
      },
      (e) => (loadError = e instanceof Error ? e.message : String(e)),
    )
  })

  const node = $derived(nodes[elementIdx] as AXNode | undefined)
  const onScreen = $derived(isScreenKind(kind))
  const textKind = $derived(kind === 'textIs' || kind === 'textContains')
  const current = $derived(node ? nodeText(node) : '')
  const passes = $derived(textKind && textVerdict(kind as 'textIs' | 'textContains', current, text))
  const event = $derived(screen.events[eventIdx])
  const eventParams = $derived(Object.keys(event?.params ?? {}).sort())

  const failing = $derived(screen.requests.filter(hasApiError).length)
  /** The recording's endpoints inside the compared window: up to the settle time, or the whole step without one. */
  const recorded = $derived(
    [...new Set(screen.requests.filter((r) => r.ts == null || screen.settledAt == null || r.ts <= screen.settledAt).map(requestKey))]
      .filter((key) => !isBackground(overrides, auto, key))
      .sort(),
  )

  const player = $derived(
    isPlayerKind(kind)
      ? playerCheck(kind, { ...$state.snapshot(draft), ...((kind === 'playerPosition' || kind === 'playerSkipped') && { seconds: parseTime(time) ?? undefined }) })
      : null,
  )

  const box = $derived(onScreen && hasShot && node ? highlightBox(node.frame) : null)

  /** Empty while a player check is not filled in. */
  const summary = $derived(
    isPlayerKind(kind) && !player ? '' : checkSummary(launch ? LAUNCH_ID : n, kind, {
      check: player ?? undefined,
      what: node ? elementWhat(node) : '',
      text,
      api: api.trim(),
      event: event ? eventText(event.name, Object.fromEntries(eventParams.filter((k) => on[k]).map((k) => [k, values[k] ?? '']))) : '',
    }),
  )

  const canAdd = $derived(
    onScreen ? !!node : kind === 'apiCalled' ? !!api.trim() : kind === 'eventSent' ? !!event : isPlayerKind(kind) ? !!player : true,
  )

  function build(): Check | null {
    switch (kind) {
      case 'textIs':
      case 'textContains':
      case 'visible':
      case 'focusIs': {
        if (!node) return null
        const element = { identifier: node.identifier || undefined, label: node.label || undefined, frame: node.frame }
        if (kind === 'textIs' || kind === 'textContains') return { id: '', kind, element, onFocus: elementIdx === focusedIndex, text }
        // The Host compares focus against its own focused target; a value-only node's frame would never match it.
        if (kind === 'focusIs' && elementIdx === focusedIndex && screen.focused) return { id: '', kind, element: screen.focused }
        return { id: '', kind, element }
      }
      case 'apiCalled': return { id: '', kind, api: api.trim() }
      case 'noApiErrors':
      case 'apiMatchesRecording': return { id: '', kind }
      case 'eventSent': {
        if (!event) return null
        const params = Object.fromEntries(eventParams.filter((k) => on[k]).map((k) => [k, values[k] ?? '']))
        return { id: '', kind, event: event.name, params }
      }
      default: return player
    }
  }

  let saving = $state(false)
  async function add() {
    const c = build()
    if (!c || saving) return
    saving = true
    try {
      if (await u.addCheckTo(testId, stepId, c)) onclose()
    } finally {
      saving = false
    }
  }
</script>

<!-- A field of a player check. `bad` is the text to show for a wrong value, once the user has left the field. -->
{#snippet hints(id: string, bad: string | null, hint?: string)}
  {#if left[id] && bad}<span id="{id}-error" class="note-line bad" role="alert">{bad}</span>{/if}
  {#if hint}<span id="{id}-hint" class="note-line">{hint}</span>{/if}
{/snippet}

{#snippet numberField(id: 'number' | 'code' | 'within', num: number, label: string, bad: string | null, hint?: string)}
  <div class="f">
    <label class="lbl" for="ac-{id}">{#if num}<span class="num">{num}</span>{/if}{label}</label>
    <input id="ac-{id}" class="field" type="number" step={id === 'within' ? 'any' : 1} bind:value={draft[id]} onblur={() => (left[`ac-${id}`] = true)}
           aria-invalid={!!left[`ac-${id}`] && !!bad} aria-describedby={describedBy(`ac-${id}`, bad, !!hint)} />
    {@render hints(`ac-${id}`, bad, hint)}
  </div>
{/snippet}

<section class="panel" aria-label={t('uitests.addCheck')}>
  <strong class="title">{launch ? t('uitests.addCheckToLaunch') : t('uitests.addCheckTo', { n })}</strong>
  {#if loadError}
    <div class="note err title" role="alert">{loadError}</div>
  {:else if !loaded}
    <span class="small muted title">{t('uitests.loading')}</span>
  {:else}
    <div class="shot-col">
      {#if hasShot}
        <div class="shot">
          <img src={host.tests.stepImage(bundleId, testId, stepId, u.images)} alt="" />
          {#if box}<div class="hl" style="left: {box.left}%; top: {box.top}%; width: {box.width}%; height: {box.height}%"></div>{/if}
        </div>
        <div class="cap">{launch ? t('uitests.whenLaunch') : t('uitests.screenAfter', { n })}</div>
      {:else}
        <div class="cap">{t('uitests.shotNone')}</div>
      {/if}
    </div>

    <div class="form">
      <div class="f">
        <label class="lbl" for="ac-kind"><span class="num">1</span>{t('uitests.whatToCheck')}</label>
        <select id="ac-kind" class="field" value={kind} onchange={(e) => chooseKind(e.currentTarget.value as CheckKind)}>
          {#each CHECK_MENU.filter((g) => g.kinds.some((k) => kinds.has(k.kind))) as g (g.group)}
            <optgroup label={t(g.group)}>
              {#each g.kinds as k (k.kind)}
                <option value={k.kind} disabled={kinds.get(k.kind)}>{t(k.text)}</option>
              {/each}
            </optgroup>
          {/each}
        </select>
      </div>

      {#if !screen.snapshot}
        <div class="note warn">{t('uitests.screenUnreadable')}</div>
      {/if}

      {#if onScreen}
        <div class="f">
          <label class="lbl" for="ac-element"><span class="num">2</span>{t('uitests.whichElement')}</label>
          {#if groups.length}
            <select id="ac-element" class="field" value={elementIdx} onchange={(e) => chooseElement(Number(e.currentTarget.value))}>
              {#each groups as g (g.name)}
                <optgroup label={nodeGroupText(g.name)}>
                  {#each g.items as { x, i } (i)}
                    <option value={i}>{nodeText(x)}{i === focusedIndex ? `  ${t('uitests.focusMark')}` : ''}</option>
                  {/each}
                </optgroup>
              {/each}
            </select>
          {:else}
            <span class="small muted">{t('uitests.noTextElements')}</span>
          {/if}
        </div>
      {/if}

      {#if textKind && node}
        <div class="f">
          <span class="lbl"><span class="num">3</span>{kind === 'textIs' ? t('uitests.mustShow') : t('uitests.mustContain')}</span>
          <div class="compare">
            <div class="f">
              <span class="lbl light">{t('uitests.showsNow')}</span>
              <div class="cur">{current}</div>
            </div>
            <div class="arrow" aria-hidden="true">→</div>
            <div class="f">
              <label class="lbl light" for="ac-text">{kind === 'textIs' ? t('uitests.mustBe') : t('uitests.mustContain')}</label>
              <input id="ac-text" class="field" bind:value={text} />
            </div>
          </div>
          <div class="verdict {passes ? 'ok' : 'warn'}">{passes ? t('uitests.verdictPass') : t('uitests.verdictFail', { text: current })}</div>
        </div>
      {/if}

      {#if kind === 'apiCalled'}
        <div class="f">
          <label class="lbl" for="ac-api"><span class="num">2</span>{t('uitests.whichApi')}</label>
          <select id="ac-api" class="field mono" value={apiIdx} onchange={(e) => chooseApi(Number(e.currentTarget.value))}>
            {#each screen.requests as r, i}<option value={i}>{requestText(r)}</option>{/each}
          </select>
          <input class="field mono" aria-label={t('uitests.checkApiLabel')} bind:value={api} />
          <div class="note-line">{t('uitests.apiAnyOrder')}</div>
        </div>
      {:else if kind === 'noApiErrors'}
        <div class="verdict {failing ? 'warn' : 'ok'}">
          {failing ? t('uitests.errorsNow', { n: failing }) : screen.requests.length ? t('uitests.noErrorsNow', { n: screen.requests.length }) : t('uitests.noRequestsNow')}
        </div>
      {:else if kind === 'apiMatchesRecording'}
        <div class="f">
          <span class="lbl light">{recorded.length ? t('uitests.matchesList') : t('uitests.matchesNone')}</span>
          {#if recorded.length}<ul class="keys mono">{#each recorded as key}<li>{key}</li>{/each}</ul>{/if}
          {#if screen.settledAt == null}<div class="note-line">{t('uitests.apiNoCut')}</div>{/if}
        </div>
      {:else if kind === 'eventSent'}
        <div class="f">
          <label class="lbl" for="ac-event"><span class="num">2</span>{t('uitests.whichEvent')}</label>
          <select id="ac-event" class="field mono" value={eventIdx} onchange={(e) => chooseEvent(Number(e.currentTarget.value))}>
            {#each screen.events as e, i}<option value={i}>{e.name}</option>{/each}
          </select>
          {#if eventParams.length}
            <span class="lbl sub"><span class="num">3</span>{t('uitests.paramsToMatch')}</span>
            <table class="params">
              <thead><tr><th></th><th>{t('uitests.paramCol')}</th><th>{t('uitests.nowCol')}</th><th></th><th>{t('uitests.mustBe')}</th></tr></thead>
              <tbody>
                {#each eventParams as k (k)}
                  <tr>
                    <td><input type="checkbox" aria-label={k} bind:checked={on[k]} /></td>
                    <td class="mono">{k}</td>
                    <td><div class="cur mono">{event.params[k]}</div></td>
                    <td aria-hidden="true">→</td>
                    <td><input class="field mono" aria-label={t('uitests.paramValue', { name: k })} bind:value={values[k]} disabled={!on[k]} /></td>
                  </tr>
                {/each}
              </tbody>
            </table>
          {/if}
        </div>
      {/if}

      {#if isPlayerKind(kind)}
        {#if kind === 'playerStatus'}
          <div class="f">
            <label class="lbl" for="ac-status"><span class="num">2</span>{t('uitests.playerStatusField')}</label>
            <select id="ac-status" class="field" bind:value={draft.status}>
              <option value="playing">{t('uitests.playerStatusPlaying')}</option>
              <option value="paused">{t('uitests.playerStatusPaused')}</option>
              <option value="ended">{t('uitests.playerStatusEnded')}</option>
            </select>
          </div>
        {/if}
        {#if COMPARE[kind]}
          <div class="f">
            <label class="lbl" for="ac-compare"><span class="num">2</span>{t('uitests.playerCompareField')}</label>
            <select id="ac-compare" class="field" bind:value={draft.compare}>
              {#each COMPARE[kind] ?? [] as [value, text] (value)}<option {value}>{t(text)}</option>{/each}
            </select>
          </div>
        {/if}
        {#if kind === 'playerPosition' || kind === 'playerSkipped'}
          {@const bad = playerCheck(kind, { seconds: parseTime(time) ?? undefined }) ? null : t(kind === 'playerSkipped' ? 'uitests.playerSkipBad' : 'uitests.playerPositionBad')}
          <div class="f">
            <label class="lbl" for="ac-time"><span class="num">{COMPARE[kind] ? 3 : 2}</span>{t(kind === 'playerSkipped' ? 'uitests.playerSkipField' : 'uitests.playerPositionField')}</label>
            <input id="ac-time" class="field" autocomplete="off" bind:value={time} onblur={() => (left['ac-time'] = true)}
                   aria-invalid={!!left['ac-time'] && !!bad} aria-describedby={describedBy('ac-time', bad, true)} />
            {@render hints('ac-time', bad, `${t('uitests.playerTimeHint')}${kind === 'playerPosition' && draft.compare === 'atLeast' ? '' : ` ${t('uitests.playerToleranceHint')}`}`)}
          </div>
        {:else if kind === 'playerAudio' || kind === 'playerSubtitles'}
          <div class="f">
            <label class="lbl" for="ac-option"><span class="num">2</span>{t(kind === 'playerAudio' ? 'uitests.playerAudioField' : 'uitests.playerSubtitlesField')}</label>
            <select id="ac-option" class="field" value={draft.option === undefined ? '' : optionIdx}
                    aria-describedby={kind === 'playerSubtitles' && subtitlesUnknown ? 'ac-option-hint' : undefined}
                    onchange={(e) => (draft.option = options[Number(e.currentTarget.value)] ?? null)}>
              {#if draft.option === undefined}<option value="" disabled>{t('uitests.playerChoose')}</option>{/if}
              {#if kind === 'playerSubtitles'}<option value={-1}>{t('uitests.playerOff')}</option>{/if}
              {#each options as o, i (i)}<option value={i}>{o.name}</option>{/each}
            </select>
            {@render hints('ac-option', null, kind === 'playerSubtitles' && subtitlesUnknown ? t('uitests.playerSubtitlesUnknown') : undefined)}
          </div>
        {:else if kind === 'playerSubtitleText'}
          <div class="f">
            <label class="lbl" for="ac-subtitle"><span class="num">2</span>{t('uitests.playerSubtitleTextField')}</label>
            <input id="ac-subtitle" class="field" bind:value={draft.text} onblur={() => (left['ac-subtitle'] = true)}
                   aria-invalid={!!left['ac-subtitle'] && !draft.text} aria-describedby={describedBy('ac-subtitle', draft.text ? null : 'bad', false)} />
            {@render hints('ac-subtitle', draft.text ? null : t('uitests.playerSubtitleTextBad'))}
          </div>
        {:else if kind === 'playerPicture'}
          {@render numberField('number', 3, t('uitests.playerLinesField'), playerCheck(kind, { number: draft.number }) ? null : t('uitests.numberMin1'))}
        {:else if kind === 'playerLoads'}
          {@render numberField('number', 3, t('uitests.playerLoadsField'), playerCheck(kind, { number: draft.number }) ? null : t('uitests.playerLoadsBad'))}
        {:else if kind === 'playerError'}
          {@render numberField('code', 2, t('uitests.playerCodeField'), playerCheck(kind, { code: draft.code }) ? null : t('uitests.playerCodeBad'))}
        {/if}
        {#if kind === 'playerStatus' || kind === 'playerError'}
          <div class="note info">{t('uitests.playerConflict')}</div>
        {/if}
        {@render numberField('within', 0, t('uitests.playerWithinField'), withinOk(draft.within) ? null : t('uitests.playerWithinBad'), t('uitests.playerWithinHint'))}
      {/if}

      {#if summary}<div class="summary">{summary}</div>{/if}

      <div class="btns">
        <button class="btn sm primary" onclick={add} disabled={u.busy || saving || !loaded || !canAdd}>{t('uitests.add')}</button>
        <button class="btn sm" onclick={onclose}>{t('uitests.cancel')}</button>
      </div>
    </div>
  {/if}
</section>

<style>
  .panel { display: grid; grid-template-columns: minmax(0, 420px) minmax(240px, 1fr); gap: 14px 18px; border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); padding: 14px; }
  @media (max-width: 1100px) { .panel { grid-template-columns: 1fr; } }
  .title { grid-column: 1 / -1; }
  .shot-col { min-width: 0; max-width: 420px; }
  .shot { position: relative; border-radius: var(--radius-md); overflow: hidden; background: var(--ink-100); }
  .shot img { display: block; width: 100%; }
  .hl {
    position: absolute; box-sizing: border-box; border: 2px solid var(--dot-running); border-radius: 7px; pointer-events: none;
    box-shadow: 0 0 0 3px color-mix(in srgb, var(--dot-running) 35%, transparent); transition: all 150ms;
  }
  .cap { margin-top: 6px; font-size: 12px; color: var(--text-2); }

  .form { display: flex; flex-direction: column; gap: 14px; min-width: 0; }
  .f { display: flex; flex-direction: column; gap: 4px; min-width: 0; }
  .lbl { font-size: 12px; font-weight: 600; color: var(--text-2); }
  .lbl.light { font-weight: 400; }
  .lbl.sub { margin-top: 8px; }
  .num { display: inline-grid; place-items: center; width: 18px; height: 18px; margin-right: 6px; border-radius: 50%; background: var(--accent); color: var(--on-accent); font-size: 11px; }
  .field { width: 100%; height: 36px; }
  .field:focus-visible { outline: 2px solid var(--focus); outline-offset: 1px; }
  .compare { display: grid; grid-template-columns: 1fr auto 1fr; gap: 8px; align-items: end; }
  .cur {
    display: flex; align-items: center; min-height: 36px; padding: 4px 10px; border: 1px dashed var(--border-strong); border-radius: var(--radius-md);
    background: var(--surface-raised); overflow-wrap: anywhere;
  }
  .arrow { padding-bottom: 4px; font-size: 20px; color: var(--text-2); }
  .verdict { padding: 6px 10px; border-radius: var(--radius-md); font-size: 12.5px; }
  .verdict.ok { background: var(--ok-bg); color: var(--ok-fg); }
  .verdict.warn { background: var(--warn-bg); color: var(--warn-fg); }
  .note-line { font-size: 12px; color: var(--text-2); }
  .note-line.bad { color: var(--err-fg); }
  .field[aria-invalid='true'] { border-color: var(--err-fg); }
  .keys { margin: 0; padding-left: 18px; display: flex; flex-direction: column; gap: 2px; overflow-wrap: anywhere; }
  .params { width: 100%; border-collapse: collapse; font-size: 13px; }
  .params th { padding: 4px 6px; text-align: left; font-size: 12px; font-weight: 600; color: var(--text-2); }
  .params td { padding: 4px 6px; border-top: 1px solid var(--border); vertical-align: middle; }
  .params .field { height: 30px; }
  .params .cur { min-height: 30px; }
  .summary { padding: 8px 12px; border-left: 3px solid var(--accent); border-radius: 0 var(--radius-md) var(--radius-md) 0; background: var(--accent-tint); font-size: 13.5px; overflow-wrap: anywhere; }
  .btns { display: flex; gap: 8px; }
</style>
