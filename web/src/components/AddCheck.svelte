<script lang="ts">
  import { untrack } from 'svelte'
  import { api as host } from '../lib/api'
  import { eventText } from '../lib/format'
  import { t } from '../lib/i18n'
  import type { MessageKey } from '../lib/messages/index'
  import { looksLikeImage, NODE_GROUPS, nodeGroup, nodeGroupText } from '../lib/ui'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { AXNode, Check, CheckKind, StepScreen } from '../lib/types'

  let { n, stepId, onclose }: { n: number; stepId: string; onclose: () => void } = $props()

  const EMPTY: StepScreen = { snapshot: null, focused: null, requests: [], events: [] }
  let loaded = $state<StepScreen | null>(null)
  let loadError = $state('')
  const screen = $derived(loaded ?? EMPTY)

  // Read once: the panel is created when it opens, and reassigning `u.current` (a save) must not re-fetch.
  const { bundleId, testId, hasShot } = untrack(() => ({
    bundleId: u.current?.bundleId ?? '',
    testId: u.current?.id ?? '',
    hasShot: u.current?.steps.find((x) => x.id === stepId)?.screenshot === true,
  }))

  $effect(() => {
    loadError = ''
    host.tests.stepScreen(bundleId, testId, stepId).then((r) => (loaded = r), (e) => (loadError = e instanceof Error ? e.message : String(e)))
  })

  let saving = $state(false)
  async function add() {
    const c = build()
    if (!c || saving) return
    saving = true
    try {
      if (await u.addCheckTo(stepId, c)) onclose()
    } finally {
      saving = false
    }
  }

  type Pick = { type: 'node'; i: number } | { type: 'request'; i: number } | { type: 'noErrors' } | { type: 'event'; i: number }

  const nodeText = (x: AXNode) => x.label || x.value || ''
  const nodes = $derived((screen.snapshot?.nodes ?? []).filter((x) => nodeText(x)))
  const KINDS: { kind: CheckKind; text: MessageKey }[] = [
    { kind: 'textIs', text: 'uitests.kindTextIs' },
    { kind: 'textContains', text: 'uitests.kindTextContains' },
    { kind: 'visible', text: 'uitests.kindVisible' },
    { kind: 'focusIs', text: 'uitests.kindFocusIs' },
  ]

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
      still possible), grouped by component type. `i` stays the index into `nodes`, which `pick` and `focusedIndex` use. */
  const groups = $derived.by(() => {
    const shown = nodes.map((x, i) => ({ x, i })).filter(({ x, i }) => i === focusedIndex || !looksLikeImage(nodeText(x), x.traits))
    return NODE_GROUPS.map((name) => ({ name, items: shown.filter(({ x }) => nodeGroup(x.traits) === name) })).filter((g) => g.items.length)
  })

  const requestText = (r: StepScreen['requests'][number]) => `${r.method ?? ''} ${r.op ?? r.path ?? ''} ${r.status ?? r.error ?? ''}`.trim()

  let pick = $state<Pick | null>(null)
  let kind = $state<CheckKind>('textIs')
  let text = $state('')
  let api = $state('')
  let on = $state<Record<string, boolean>>({})
  let values = $state<Record<string, string>>({})

  function choose(p: Pick) {
    pick = p
    on = {}
    values = {}
    if (p.type === 'node') { kind = 'textIs'; text = nodeText(nodes[p.i]) }
    if (p.type === 'request') { const r = screen.requests[p.i]; api = r.op ?? r.path ?? '' }
    if (p.type === 'event') values = { ...screen.events[p.i].params }
  }

  const textKind = $derived(kind === 'textIs' || kind === 'textContains')
  const canAdd = $derived(!!pick && !(pick.type === 'request' && !api.trim()))

  function build(): Check | null {
    if (!pick) return null
    switch (pick.type) {
      case 'node': {
        const x = nodes[pick.i]
        const element = { identifier: x.identifier || undefined, label: x.label || undefined, frame: x.frame }
        if (kind === 'textIs' || kind === 'textContains') return { id: '', kind, element, onFocus: pick.i === focusedIndex, text }
        // The Host compares focus against its own focused target; a value-only node's frame would never match it.
        if (kind === 'focusIs' && pick.i === focusedIndex && screen.focused) return { id: '', kind, element: screen.focused }
        return { id: '', kind, element }
      }
      case 'request': return { id: '', kind: 'apiCalled', api: api.trim() }
      case 'noErrors': return { id: '', kind: 'noApiErrors' }
      case 'event': {
        const e = screen.events[pick.i]
        const params = Object.fromEntries(Object.keys(e.params).filter((k) => on[k]).map((k) => [k, values[k] ?? '']))
        return { id: '', kind: 'eventSent', event: e.name, params }
      }
    }
  }
</script>

<section class="panel" aria-label={t('uitests.addCheck')}>
  <strong>{t('uitests.addCheckTo', { n })}</strong>
  {#if loadError}
    <div class="note err" role="alert">{loadError}</div>
  {:else if !loaded}
    <span class="small muted">{t('uitests.loading')}</span>
  {:else}
  <div class="body">
  {#if hasShot}
    <img class="shot" src={host.tests.stepImage(bundleId, testId, stepId)} alt={t('uitests.screenAfter', { n })} />
  {/if}
  <div class="col">
  <h4>{t('uitests.onScreen')}</h4>
  {#if screen.snapshot}
    <div class="groups">
      {#each groups as g (g.name)}
        <div class="group" role="group" aria-label={nodeGroupText(g.name)}>
          <span class="group-h" aria-hidden="true">{nodeGroupText(g.name)}</span>
          <div class="list">
            {#each g.items as { x, i } (i)}
              <button class="item" aria-pressed={pick?.type === 'node' && pick.i === i} onclick={() => choose({ type: 'node', i })}>
                {nodeText(x)}{#if i === focusedIndex} <span class="muted">{t('uitests.focusMark')}</span>{/if}
              </button>
            {/each}
          </div>
        </div>
      {:else}
        <span class="small muted">{t('uitests.noTextElements')}</span>
      {/each}
    </div>
    {#if pick?.type === 'node'}
      <div class="opts">
        {#each KINDS as k}
          <label><input type="radio" name="check-kind" value={k.kind} bind:group={kind} /> {t(k.text)}</label>
        {/each}
      </div>
      {#if textKind}
        <input class="field" aria-label={t('uitests.checkTextLabel')} bind:value={text} />
      {/if}
    {/if}
  {:else}
    <div class="note warn">{t('uitests.screenUnreadable')}</div>
  {/if}

  <h4>{t('uitests.afterStep')}</h4>
  <div class="list">
    {#each screen.requests as r, i}
      <button class="item mono" aria-pressed={pick?.type === 'request' && pick.i === i} onclick={() => choose({ type: 'request', i })}>{requestText(r)}</button>
    {/each}
    <button class="item" aria-pressed={pick?.type === 'noErrors'} onclick={() => choose({ type: 'noErrors' })}>{t('common.checkNoApiErrors')}</button>
  </div>
  {#if pick?.type === 'request'}
    <input class="field mono" aria-label={t('uitests.checkApiLabel')} bind:value={api} />
  {/if}
  <div class="list">
    {#each screen.events as e, i}
      <button class="item mono" aria-pressed={pick?.type === 'event' && pick.i === i} onclick={() => choose({ type: 'event', i })} title={eventText(e.name, e.params)}>{e.name}</button>
    {/each}
  </div>
  {#if pick?.type === 'event'}
    {#each Object.keys(screen.events[pick.i].params).sort() as k}
      <div class="param">
        <label class="mono"><input type="checkbox" bind:checked={on[k]} /> {k}</label>
        <input class="field mono" aria-label={t('uitests.paramValue', { name: k })} bind:value={values[k]} disabled={!on[k]} />
      </div>
    {/each}
  {/if}
  </div>
  </div>
  {/if}

  <div class="btns">
    <button class="btn sm primary" onclick={add} disabled={u.busy || saving || !loaded || !canAdd}>{t('uitests.add')}</button>
    <button class="btn sm" onclick={onclose}>{t('uitests.cancel')}</button>
  </div>
</section>

<style>
  .panel { display: flex; flex-direction: column; gap: 8px; border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); padding: 12px; }
  .body { display: flex; flex-wrap: wrap; gap: 12px; align-items: flex-start; }
  .shot { width: 320px; max-width: 100%; flex: none; border: 1px solid var(--ink-200); border-radius: var(--radius-md); background: var(--ink-100); }
  .col { flex: 1 1 280px; min-width: 0; display: flex; flex-direction: column; gap: 8px; }
  h4 { margin: 4px 0 0; font-size: 12px; color: var(--fg-3); font-weight: 600; }
  .list { display: flex; flex-wrap: wrap; gap: 6px; max-height: 160px; overflow-y: auto; }
  /* The element groups scroll together; each group's own list does not. */
  .groups { display: flex; flex-direction: column; gap: 8px; max-height: 240px; overflow-y: auto; }
  .group { display: flex; flex-direction: column; gap: 4px; }
  .group .list { max-height: none; overflow: visible; }
  .group-h { font-size: 11px; font-weight: 600; color: var(--text-2); }
  .item { min-height: 32px; padding: 2px 10px; border: 1px solid var(--ink-200); border-radius: var(--radius-md); background: var(--surface); cursor: pointer; text-align: left; font-size: 13px; overflow-wrap: anywhere; }
  .item:hover:not([aria-pressed='true']) { background: var(--ink-050); }
  .item[aria-pressed='true'] { background: var(--accent-soft); color: var(--brand-blue); border-color: var(--brand-blue); }
  .opts { display: flex; flex-wrap: wrap; gap: 12px; font-size: 13px; }
  .param { display: flex; gap: 8px; align-items: center; }
  .param label { flex: none; min-width: 120px; }
  .param .field { flex: 1; min-width: 0; }
  .btns { display: flex; gap: 8px; }
</style>
