<script lang="ts">
  import { api } from '../lib/api'
  import { t } from '../lib/i18n'
  import { bgChoice, canRestore, entryTitle, groupEntries, isBackground, methodTone, prettyJson, setBgChoice, statusTone, type BgChoice } from '../lib/ui'
  import { endpointKey, endpointsOf, isExcludedHost, setMocked } from '../lib/endpoint'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { DataEntrySummary, RecordedEntry, UITestCase } from '../lib/types'
  import { HIGHLIGHT_LIMIT, highlightJson } from '../lib/format'
  import Icon from './Icon.svelte'

  /** The recorded API data of one test: which endpoints it mocks, the list grouped by step, and an editor for the chosen response. */
  let { bundleId, testId, name, locked, onchange, onclose }: {
    bundleId: string
    testId: string
    name: string
    /** The test is recording or playing: the data can be read, not changed. */
    locked: boolean
    /** After an entry was saved or removed. */
    onchange: () => void
    onclose: () => void
  } = $props()

  let dlg = $state<HTMLDialogElement>()
  let test = $state<UITestCase | null>(null)
  let entries = $state<DataEntrySummary[]>([])
  /** Endpoints the Host treats as background before the test's overrides. */
  let autoBg = $state<string[]>([])
  /** The data is in; stays false when it couldn't be loaded. */
  let loaded = $state(false)
  let error = $state('')
  let chosen = $state<RecordedEntry | null>(null)
  /** The entry picked last: an answer that comes in for another one is late. */
  let picked = ''
  let status = $state<number | null>(null)
  let body = $state('')
  let saving = $state(false)

  const message = (e: unknown) => (e instanceof Error ? e.message : String(e))
  const groups = $derived(groupEntries(entries, test?.steps ?? []))
  const overrides = $derived(test?.settings?.backgroundOverrides)
  const mocked = $derived(test?.settings?.mockEndpoints ?? [])
  const excludeList = $derived(test?.settings?.dataExcludeHosts ?? [])
  const endpoints = $derived(endpointsOf(entries))
  const uses = $derived(new Map(endpoints.map((e) => [e.key, e.uses])))
  /** Endpoints a switch can change; login and token hosts always use the real API. */
  const switchable = $derived(
    endpointsOf(entries.filter((e) => !isExcludedHost(e.host, excludeList))).map((e) => e.key),
  )
  const mockedCount = $derived(switchable.filter((k) => mocked.includes(k)).length)
  const keyOf = (e: DataEntrySummary) => endpointKey(e.method, e.host, e.path, e.op)
  let area = $state<HTMLTextAreaElement>()
  let shade = $state<HTMLPreElement>()
  const colored = $derived(body.length <= HIGHLIGHT_LIMIT)
  /** Keeps the coloured copy lined up with the textarea as it scrolls. */
  function syncScroll() {
    if (area && shade) shade.scrollTop = area.scrollTop
  }
  // A new entry or an edit may move the textarea's scroll without a scroll event.
  $effect(() => { void body; void shade; syncScroll() })
  const validStatus = $derived(typeof status === 'number' && Number.isInteger(status) && status >= 100 && status <= 599)

  $effect(() => { dlg?.showModal() })
  $effect(() => { load(bundleId, testId) })

  async function load(b: string, id: string) {
    error = ''
    try {
      const [tc, items, auto] = await Promise.all([api.tests.get(b, id), api.tests.data(b, id), api.tests.background(b, id)])
      test = tc
      entries = items
      autoBg = auto
      loaded = true
    } catch (e) {
      error = message(e)
    }
  }

  /** Saves a settings change, showing the Host's refusal in the panel's own banner. */
  async function saveSettings(change: Parameters<typeof u.saveEndpointSettings>[1]) {
    if (!test) return
    saving = true
    error = ''
    try {
      test = await u.saveEndpointSettings(test, change)
      onchange()
    } catch (e) {
      // It may have been changed elsewhere.
      test = await api.tests.get(bundleId, testId).catch(() => test)
      error = message(e)
    } finally {
      saving = false
    }
  }

  /** Mocks or un-mocks `keys`. */
  const mock = (keys: string[], on: boolean) => saveSettings((s) => ({ mockEndpoints: setMocked(s.mockEndpoints, keys, on) }))
  const setBackground = (key: string, choice: BgChoice) => saveSettings((s) => ({ backgroundOverrides: setBgChoice(s.backgroundOverrides, key, choice) }))

  async function choose(id: string) {
    picked = id
    error = ''
    try {
      const full = await api.tests.dataEntry(bundleId, testId, id)
      if (picked !== id) return
      chosen = full
      status = full.status
      body = prettyJson(full.body).text
    } catch (e) {
      if (picked === id) error = message(e)
    }
  }

  async function save() {
    if (!chosen || !validStatus) return
    if (!prettyJson(body).ok && !window.confirm(t('uitests.dataInvalidJson'))) return
    saving = true
    error = ''
    try {
      await api.tests.saveEntry(bundleId, testId, chosen.id, { status: status!, body })
      const id = chosen.id
      entries = await api.tests.data(bundleId, testId)
      chosen = { ...chosen, status: status!, body, edited: true }
      if (!entries.some((e) => e.id === id)) chosen = null
      onchange()
    } catch (e) {
      error = message(e)
    } finally {
      saving = false
    }
  }

  async function restore() {
    if (!chosen || !window.confirm(t('uitests.dataConfirmRestore'))) return
    saving = true
    error = ''
    try {
      const id = chosen.id
      picked = id
      await api.tests.restoreEntry(bundleId, testId, id)
      // The old edit must not stay in the editor, whatever fails next. Another entry picked meanwhile stays open.
      if (chosen?.id === id) chosen = null
      if (picked === id) await choose(id)
      entries = await api.tests.data(bundleId, testId)
      onchange()
    } catch (e) {
      error = message(e)
    } finally {
      saving = false
    }
  }

  async function remove() {
    if (!chosen || !window.confirm(t('uitests.dataConfirmRemove'))) return
    saving = true
    error = ''
    try {
      await api.tests.removeEntry(bundleId, testId, chosen.id)
      chosen = null
      entries = await api.tests.data(bundleId, testId)
      onchange()
    } catch (e) {
      error = message(e)
    } finally {
      saving = false
    }
  }
</script>

<!-- A click on the scrim (the dialog itself, outside the panel) closes it, as Esc does. -->
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
<dialog bind:this={dlg} aria-label={t('uitests.dataPanelLabel', { name })} onclose={onclose} onclick={(e) => { if (e.target === dlg) dlg?.close() }}>
  <div class="panel">
    <div class="bar">
      <strong class="title">{t('uitests.dataPanelTitle', { name })}</strong>
      <button class="icon-btn" aria-label={t('common.close')} title={t('common.close')} onclick={() => dlg?.close()}><Icon name="x" size={20} /></button>
    </div>
    {#if error}<div class="note err" role="alert">{error}</div>{/if}
    {#if loaded && entries.length}
      <div class="mockbar">
        <span class="small">{t('uitests.mockCount', { n: mockedCount, m: switchable.length })}</span>
        <button class="btn sm" onclick={() => mock(switchable, true)} disabled={locked || saving || mockedCount === switchable.length}>{t('uitests.mockAll')}</button>
        <button class="btn sm" onclick={() => mock(switchable, false)} disabled={locked || saving || mockedCount === 0}>{t('uitests.realAll')}</button>
      </div>
    {/if}
    {#if loaded && !entries.length}
      <p class="empty muted">{t('uitests.dataEmpty')}</p>
    {:else if loaded}
      <div class="body">
        <div class="list">
          {#each groups as g (g.title)}
            <section>
              <h3 class="small muted">{g.title}</h3>
              <ul>
                {#each g.items as e (e.id)}
                  {@const bgKey = keyOf(e)}
                  <li class="item">
                    <button class="row" class:selected={chosen?.id === e.id} aria-current={chosen?.id === e.id ? 'true' : undefined}
                            onclick={() => choose(e.id)}>
                      <span class="pill mono {methodTone(e.method)}">{e.method}</span>
                      <span class="name mono" title={e.host + e.path}>{entryTitle(e)}</span>
                      <span class="pill mono {statusTone(e.status)}">{e.status}</span>
                      {#if e.edited}<span class="pill neutral">{t('uitests.dataEdited')}</span>{/if}
                    </button>
                    <div class="ctrl">
                    <select class="bg field" aria-label={t('uitests.bgLabel', { endpoint: bgKey })} title={t('uitests.bgHint')}
                            value={bgChoice(overrides, bgKey)} disabled={locked || saving}
                            onchange={(ev) => setBackground(bgKey, ev.currentTarget.value as BgChoice)}>
                      <option value="auto">{t('uitests.bgAuto', { state: t(isBackground(undefined, autoBg, bgKey) ? 'uitests.bgAutoYes' : 'uitests.bgAutoNo') })}</option>
                      <option value="on">{t('uitests.bgOn')}</option>
                      <option value="off">{t('uitests.bgOff')}</option>
                    </select>
                    {#if isExcludedHost(e.host, excludeList)}
                      <span class="lock" title={t('uitests.mockLocked')} aria-label={t('uitests.mockLocked')} role="img"><Icon name="lock" size={16} /></span>
                    {:else}
                      {@const key = keyOf(e)}
                      {@const n = uses.get(key) ?? 0}
                      {#if n > 1}<span class="small muted calls">{t('uitests.mockUses', { n })}</span>{/if}
                      <button class="switch" role="switch" aria-checked={mocked.includes(key)} aria-label={t('uitests.mockSwitchFor', { key })} title={key}
                              disabled={locked || saving} onclick={() => mock([key], !mocked.includes(key))}><span class="knob"></span></button>
                    {/if}
                    </div>
                  </li>
                {/each}
              </ul>
            </section>
          {/each}
        </div>
        <div class="editor">
          {#if chosen}
            <div class="url mono small muted" title={chosen.url}>{chosen.method} {chosen.url}</div>
            <label class="lbl">
              <span>status</span>
              <input class="field mono status" type="number" min="100" max="599" step="1" bind:value={status} disabled={locked} />
            </label>
            <label class="lbl grow">
              <span>body</span>
              <!-- The coloured copy lies over the textarea and lets clicks through; the textarea's own text is transparent,
                   so its caret and selection show beneath the colours. Big bodies stay plain to keep typing fast. -->
              <div class="code-edit" class:plain={!colored}>
                <textarea class="mono" bind:value={body} bind:this={area} disabled={locked} spellcheck="false"
                          onscroll={syncScroll}></textarea>
                {#if colored}<pre class="mono" aria-hidden="true" bind:this={shade}>{@html highlightJson(body)}{'\n'}</pre>{/if}
              </div>
            </label>
            <div class="btns">
              <button class="btn sm primary" onclick={save} disabled={locked || saving || !validStatus}>{t('uitests.dataSave')}</button>
              {#if canRestore(entries, chosen.id)}
                <button class="btn sm" onclick={restore} disabled={locked || saving}>{t('uitests.dataRestore')}</button>
              {/if}
              <button class="btn sm" onclick={remove} disabled={locked || saving}>{t('uitests.dataDelete')}</button>
            </div>
          {:else}
            <p class="pick muted small">{t('uitests.dataPick')}</p>
          {/if}
        </div>
      </div>
    {/if}
  </div>
</dialog>

<style>
  dialog {
    position: fixed; inset: 0; width: 100%; height: 100%; max-width: none; max-height: none;
    margin: 0; padding: 24px; border: 0; background: var(--scrim); color: var(--text-1);
  }
  dialog[open] { display: flex; align-items: center; justify-content: center; }
  dialog::backdrop { background: transparent; }
  .panel {
    display: flex; flex-direction: column; gap: 8px;
    width: min(1200px, 100%); height: min(800px, 100%); padding: 8px 12px 12px;
    border: 1px solid var(--border-strong); border-radius: var(--radius-lg); background: var(--surface); box-shadow: var(--shadow-pop);
    animation: panel-in 200ms cubic-bezier(0.2, 0, 0, 1);
  }
  @keyframes panel-in { from { opacity: 0; transform: scale(0.98); } to { opacity: 1; transform: none; } }
  .bar { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
  .title { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 14px; }
  .empty { margin: auto; }
  .body { flex: 1; min-height: 0; display: grid; grid-template-columns: minmax(260px, 2fr) minmax(0, 3fr); gap: 12px; }
  .list { min-height: 0; overflow: auto; border-right: 1px solid var(--border); padding-right: 8px; }
  h3 { margin: 8px 0 4px; font-weight: 600; }
  ul { margin: 0; padding: 0; list-style: none; }
  .mockbar { display: flex; align-items: center; gap: 8px; }
  .mockbar span { flex: 1; }
  .item { display: flex; flex-wrap: wrap; align-items: center; gap: 2px 6px; }
  /* The controls wrap under the name when the list is too narrow for both on one line. */
  .ctrl { display: flex; align-items: center; gap: 6px; margin-left: auto; padding-right: 4px; }
  .calls, .lock { flex: none; }
  .bg { flex: none; width: auto; height: 28px; padding: 0 26px 0 8px; background-position: right 8px center; font-size: 12px; }
  .lock { display: inline-flex; color: var(--text-2); }
  .switch {
    flex: none; position: relative; width: 32px; height: 18px; padding: 0; border: 0; border-radius: 9px;
    background: var(--ink-300); cursor: pointer; transition: background 120ms;
  }
  .switch[aria-checked='true'] { background: var(--accent); }
  .switch:disabled { opacity: 0.5; cursor: default; }
  .switch:focus-visible { outline: 2px solid var(--focus); outline-offset: 2px; }
  .knob { position: absolute; top: 2px; left: 2px; width: 14px; height: 14px; border-radius: 50%; background: var(--on-accent); transition: transform 120ms; }
  .switch[aria-checked='true'] .knob { transform: translateX(14px); }
  .row {
    display: flex; align-items: center; gap: 6px; flex: 1 1 220px; min-width: 0; min-height: 36px; padding: 4px 8px;
    border: 0; border-radius: var(--radius-md); background: transparent; color: var(--text-1); text-align: left; cursor: pointer;
  }
  .row:hover:not(.selected) { background: var(--surface-raised); }
  .row.selected { background: var(--accent-soft); }
  .name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 12px; }
  .pill { flex: none; font-size: 11px; font-weight: 600; }
  .editor { min-width: 0; min-height: 0; display: flex; flex-direction: column; gap: 8px; }
  .url { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .lbl { display: flex; flex-direction: column; gap: 4px; font-size: 12px; color: var(--text-2); }
  .status { width: 120px; }
  .grow { flex: 1; min-height: 0; }
  .code-edit {
    position: relative; flex: 1; min-height: 160px;
    border: 1px solid var(--ink-300); border-radius: var(--radius-lg); background: var(--surface); overflow: hidden;
  }
  .code-edit:hover { border-color: var(--text-2); }
  .code-edit:focus-within { outline: 2px solid var(--focus); outline-offset: 2px; }
  .code-edit textarea, .code-edit pre {
    position: absolute; inset: 0; width: 100%; height: 100%; margin: 0; padding: 8px 10px; box-sizing: border-box;
    border: 0; font: 12px/1.5 var(--mono); white-space: pre-wrap; word-break: break-all; tab-size: 2;
    overflow-y: auto; scrollbar-gutter: stable;
  }
  .code-edit textarea { resize: none; background: transparent; color: transparent; caret-color: var(--text-1); outline: none; }
  .code-edit.plain textarea { color: var(--text-1); }
  .code-edit pre { pointer-events: none; overflow-y: hidden; color: var(--text-1b); }
  .btns { display: flex; gap: 8px; }
  .pick { margin: auto; }
  @media (max-width: 760px) {
    .body { grid-template-columns: 1fr; grid-template-rows: minmax(160px, 1fr) 2fr; }
    .list { border-right: 0; border-bottom: 1px solid var(--border); padding: 0 0 8px; }
  }
</style>
