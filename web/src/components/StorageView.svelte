<script lang="ts">
  import { tick, untrack } from 'svelte'
  import { api } from '../lib/api'
  import { t } from '../lib/i18n'
  import { isSdkKey, isSecretKey } from '../lib/prefs'
  import { session } from '../lib/session.svelte'
  import type { PrefChange, PrefEntry, PrefFile } from '../lib/types'
  import { COLS_DOCK_MIN } from '../lib/ui'
  import { uitests } from '../lib/uitests.svelte'
  import Icon from './Icon.svelte'
  import PrefDetail from './PrefDetail.svelte'

  let { udid, bundleId }: { udid: string; bundleId: string } = $props()

  let files = $state<PrefFile[]>([])
  let fileId = $state('')
  let entries = $state<PrefEntry[]>([])
  let loading = $state(false)
  let notInstalled = $state(false)
  let notBooted = $state(false)
  let error = $state('')
  let search = $state('')
  let selectedKey = $state<string | null>(null)
  let revealed = $state<Record<string, boolean>>({})
  /** Staged edits per file. */
  let staged = $state<Record<string, PrefChange>>({})
  let saving = $state(false)
  let saveError = $state('')
  /** The key whose editor holds text that can't be saved; Save waits for it. */
  let invalidKey = $state<string | null>(null)
  let sdkOpen = $state(false)
  /** Bumped on every reload so the detail pane rebuilds its editor from the fresh values. */
  let gen = $state(0)
  let loadId = 0

  const textOf = (e: PrefEntry) => e.json ?? e.value ?? ''
  const change = $derived(staged[fileId])
  const count = $derived(change ? Object.keys(change.set).length + change.delete.length : 0)
  const busyTest = $derived(!!uitests.recording || !!uitests.run)
  const canSave = $derived(!!udid && !!bundleId && !busyTest && !saving && invalidKey == null)
  const rkey = (key: string) => `${fileId}:${key}`

  const matching = $derived.by(() => {
    const q = search.toLowerCase()
    return entries.filter((e) => e.key.toLowerCase().includes(q)).sort((a, b) => a.key.localeCompare(b.key))
  })
  const appKeys = $derived(matching.filter((e) => !isSdkKey(e.key)))
  const sdkKeys = $derived(matching.filter((e) => isSdkKey(e.key)))
  /** The rows on screen in order, for the arrow keys; SDK keys only while their group is open. */
  const navRows = $derived(sdkOpen ? [...appKeys, ...sdkKeys] : appKeys)
  /** Folded SDK rows keep their ids: the index is in the full list, not the visible one. */
  const rowIndex = $derived(new Map([...appKeys, ...sdkKeys].map((e, i) => [e.key, i])))
  const rowId = (key: string) => `pref-row-${rowIndex.get(key) ?? -1}`
  const selected = $derived(entries.find((e) => e.key === selectedKey))

  function shortValue(e: PrefEntry): string {
    if (isSecretKey(e.key) && !revealed[rkey(e.key)]) return '••••'
    const edited = change?.set[e.key]
    const text = edited ?? textOf(e)
    if (edited === undefined && e.type === 'data' && e.json == null) return t('storage.bytes', { n: e.size ?? 0 })
    return text.replace(/\s+/g, ' ').slice(0, 60)
  }

  const isDeleted = (key: string) => !!change?.delete.includes(key)

  /** Asks before staged edits are thrown away; true when it is fine to go on. */
  function confirmDiscard(): boolean {
    if (count === 0) return true
    if (!window.confirm(t('storage.discardConfirm', { n: count }))) return false
    staged = {}
    invalidKey = null
    return true
  }

  async function loadEntries() {
    const id = ++loadId
    loading = true
    error = ''
    notInstalled = false
    notBooted = false
    try {
      const items = await api.prefs.read(udid, bundleId, fileId)
      if (id !== loadId) return
      entries = items
      gen++
      if (selectedKey && !items.some((e) => e.key === selectedKey)) selectedKey = null
    } catch (e) {
      if (id !== loadId) return
      entries = []
      selectedKey = null
      const message = e instanceof Error ? e.message : String(e)
      const status = (e as { status?: number }).status
      if (status === 404) notInstalled = true
      else if (status === 409) notBooted = true
      else error = message
    } finally {
      if (id === loadId) loading = false
    }
  }

  async function load(keepFile: boolean) {
    const id = ++loadId
    if (!udid || !bundleId) {
      files = []
      entries = []
      fileId = ''
      loading = false
      return
    }
    loading = true
    error = ''
    notInstalled = false
    notBooted = false
    try {
      const list = await api.prefs.files(udid, bundleId)
      if (id !== loadId) return
      files = list
      if (!keepFile || !list.some((f) => f.id === fileId)) fileId = list[0]?.id ?? ''
    } catch (e) {
      if (id !== loadId) return
      files = []
      entries = []
      loading = false
      const message = e instanceof Error ? e.message : String(e)
      const status = (e as { status?: number }).status
      if (status === 404) notInstalled = true
      else if (status === 409) notBooted = true
      else error = message
      return
    }
    await loadEntries()
  }

  let prev = untrack(() => ({ udid, bundleId, choice: session.choice }))
  $effect(() => {
    const next = { udid, bundleId, choice: untrack(() => session.choice) }
    untrack(() => {
      if (next.udid !== prev.udid || next.bundleId !== prev.bundleId) {
        if (!confirmDiscard()) {
          session.udid = prev.udid
          session.choice = prev.choice
          return
        }
        prev = next
        selectedKey = null
        invalidKey = null
        revealed = {}
        saveError = ''
        void load(false)
        return
      }
      prev = next
      void load(true)
    })
  })

  function pickFile(e: Event & { currentTarget: HTMLSelectElement }) {
    if (!confirmDiscard()) {
      e.currentTarget.value = fileId
      return
    }
    fileId = e.currentTarget.value
    selectedKey = null
    invalidKey = null
    saveError = ''
    void loadEntries()
  }

  function refresh() {
    if (!confirmDiscard()) return
    invalidKey = null
    saveError = ''
    void load(true)
  }

  function stage(): PrefChange {
    return (staged[fileId] ??= { set: {}, delete: [] })
  }
  function tidy() {
    const c = staged[fileId]
    if (c && !Object.keys(c.set).length && !c.delete.length) delete staged[fileId]
  }

  function edit(e: PrefEntry, text: string) {
    const c = stage()
    if (text === textOf(e)) delete c.set[e.key]
    else c.set[e.key] = text
    tidy()
  }

  function remove(e: PrefEntry) {
    if (!window.confirm(t('storage.deleteConfirm', { key: e.key }))) return
    const c = stage()
    delete c.set[e.key]
    if (!c.delete.includes(e.key)) c.delete.push(e.key)
    tidy()
  }

  function undelete(e: PrefEntry) {
    const c = stage()
    c.delete = c.delete.filter((k) => k !== e.key)
    tidy()
  }

  async function save() {
    if (!canSave || !change) return
    const saveFile = fileId
    const body = $state.snapshot(change)
    saving = true
    saveError = ''
    try {
      await api.prefs.save(udid, bundleId, saveFile, body)
    } catch (e) {
      saveError = e instanceof Error ? e.message : String(e)
      saving = false
      return
    }
    delete staged[saveFile]
    try {
      await api.launch({ udid, bundleId, clear: session.clearOnLaunch, firebaseDebug: session.firebaseDebug })
    } catch (e) {
      saveError = t('storage.launchFailed', { error: e instanceof Error ? e.message : String(e) })
    }
    saving = false
    await loadEntries()
  }

  function onlistkey(e: KeyboardEvent) {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return
    // Under the narrow detail overlay the list is inert; it must not change the selection.
    if ((e.currentTarget as HTMLElement).closest('[inert]')) return
    e.preventDefault()
    const i = navRows.findIndex((r) => r.key === selectedKey)
    const next = navRows[Math.min(navRows.length - 1, Math.max(0, i + (e.key === 'ArrowDown' ? 1 : -1)))]
    if (!next) return
    selectedKey = next.key
    tick().then(() => document.getElementById(rowId(next.key))?.scrollIntoView({ block: 'nearest' }))
  }

  let view = $state<DOMRectReadOnly>()
  const narrow = $derived((view?.width ?? 0) < COLS_DOCK_MIN)

  const emptyText = $derived(
    !udid || !bundleId ? t('storage.pickApp')
      : notInstalled ? t('storage.notInstalled')
      : notBooted ? t('storage.notBooted')
      : entries.length === 0 ? t('storage.empty')
      : t('storage.noMatch'),
  )
</script>

{#snippet row(e: PrefEntry)}
  <!-- svelte-ignore a11y_click_events_have_key_events -->
  <div id={rowId(e.key)} class="row item" class:selected={e.key === selectedKey} class:gone={isDeleted(e.key)} role="row" tabindex="-1"
       aria-selected={e.key === selectedKey} onclick={() => (selectedKey = selectedKey === e.key ? null : e.key)}>
    <span class="mono key" title={e.key}>{e.key}</span>
    <span class="chip mono">{e.type}</span>
    <span class="mono val" title={isSecretKey(e.key) && !revealed[rkey(e.key)] ? '' : shortValue(e)}>{shortValue(e)}</span>
    {#if isDeleted(e.key)}<span class="tag del">{t('storage.deleted')}</span>
    {:else if change && e.key in change.set}<span class="tag">{t('storage.edited')}</span>{/if}
  </div>
{/snippet}

<div class="st cols-area" bind:contentRect={view}>
  <div class="tbar">
    <select class="field file" aria-label={t('storage.file')} value={fileId} onchange={pickFile} disabled={!files.length || saving}>
      {#each files as f (f.id)}<option value={f.id}>{f.label}</option>{/each}
    </select>
    <label class="search">
      <Icon name="search" size={16} />
      <input class="field" type="search" placeholder={t('storage.search')} aria-label={t('storage.search')} bind:value={search} />
    </label>
    <button class="btn sm" onclick={refresh} disabled={!udid || !bundleId || loading || saving}>{t('storage.refresh')}</button>
  </div>

  <div class="cols">
    <div class="col-main" inert={narrow && selected != null}>
      <div class="row head" role="row">
        <span role="columnheader">{t('storage.key')}</span><span role="columnheader">{t('storage.type')}</span><span role="columnheader">{t('storage.value')}</span>
      </div>
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <div class="rows" role="grid" tabindex="0" onkeydown={onlistkey} aria-activedescendant={selectedKey && navRows.some((r) => r.key === selectedKey) ? rowId(selectedKey) : undefined}
           aria-label={t('storage.listLabel')}>
        {#if error}
          <p class="note err" role="alert">{error}</p>
        {:else if loading && !entries.length}
          <p class="empty muted">{t('storage.loading')}</p>
        {:else if !matching.length}
          <p class="empty muted">{emptyText}</p>
        {:else}
          {#each appKeys as e (e.key)}{@render row(e)}{/each}
          {#if sdkKeys.length}
            <details class="sdk" open={sdkOpen} ontoggle={(e) => (sdkOpen = e.currentTarget.open)}>
              <summary>{t('storage.sdkKeys', { n: sdkKeys.length })}</summary>
              {#each sdkKeys as e (e.key)}{@render row(e)}{/each}
            </details>
          {/if}
        {/if}
      </div>
    </div>

    {#if selected}
      <div class="col-detail">
        {#key `${selected.key}:${gen}`}
          <PrefDetail entry={selected} staged={change?.set[selected.key]} deleted={isDeleted(selected.key)} revealed={!!revealed[rkey(selected.key)]}
                      onedit={(text) => edit(selected, text)} onvalid={(k, ok) => { if (!ok) invalidKey = k; else if (invalidKey === k) invalidKey = null }} ondelete={() => remove(selected)} onundelete={() => undelete(selected)}
                      ontoggle={() => (revealed[rkey(selected.key)] = !revealed[rkey(selected.key)])} onclose={() => (selectedKey = null)} />
        {/key}
      </div>
    {/if}
  </div>

  {#if count > 0 || saveError}
    <div class="bar">
      {#if count > 0}<strong>{t('storage.changes', { n: count })}</strong>{/if}
      {#if invalidKey && count > 0}<span class="msg" role="alert">{t('storage.fixFirst', { key: invalidKey })}</span>{/if}
      {#if saveError}<span class="msg" role="alert">{saveError}</span>{/if}
      <span class="spacer"></span>
      {#if count > 0}
        <button class="btn sm" onclick={() => { staged = {}; invalidKey = null; gen++ }} disabled={saving}>{t('storage.discard')}</button>
        <button class="btn sm primary" onclick={save} disabled={!canSave} title={busyTest ? t('storage.busyTest') : ''}>
          {t(saving ? 'storage.saving' : 'storage.save')}
        </button>
      {:else}
        <button class="btn sm" onclick={() => (saveError = '')}>{t('storage.dismiss')}</button>
      {/if}
    </div>
  {/if}
</div>

<style>
  .st { flex: 1 1 0; min-height: 480px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
  .tbar select.field.file { flex: 0 1 280px; min-width: 0; }

  .row {
    display: grid;
    grid-template-columns: minmax(120px, 300px) 80px minmax(0, 1fr) auto;
    gap: 8px;
    align-items: center;
    padding: 0 12px;
    min-height: 32px;
    white-space: nowrap;
  }
  .row > span { overflow: hidden; text-overflow: ellipsis; }
  .head { flex: none; background: var(--surface-raised); font-size: 12px; font-weight: 600; color: var(--text-2); border-bottom: 1px solid var(--border); }
  .rows { flex: 1 1 0; min-height: 0; overflow-y: auto; }
  .rows > .note { margin: 12px; }
  .item { border-bottom: 1px solid var(--border); color: var(--text-1); cursor: pointer; transition: background 120ms; }
  .item:hover { background: var(--surface-raised); }
  .item.selected { background: var(--accent-soft); box-shadow: inset 3px 0 0 var(--accent); }
  .item.gone .key, .item.gone .val { text-decoration: line-through; color: var(--text-2); }
  .key { color: var(--accent-fg); font-weight: 600; }
  .val { color: var(--text-1b); }
  .chip { justify-self: start; padding: 1px 6px; border-radius: var(--radius-sm); background: var(--surface-raised); color: var(--text-2); font-size: 11px; }
  .tag { padding: 1px 6px; border-radius: var(--radius-sm); background: var(--warn-bg); color: var(--warn-fg); font-size: 11px; }
  .tag.del { background: var(--err-bg); color: var(--err-fg); }
  .sdk > summary { padding: 8px 12px; font-size: 13px; font-weight: 600; color: var(--text-2); cursor: pointer; border-bottom: 1px solid var(--border); background: var(--surface-raised); }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }

  /* Sticks to the bottom of the view while the list scrolls above it. */
  .bar {
    flex: none;
    display: flex;
    flex-wrap: wrap;
    gap: 8px 12px;
    align-items: center;
    padding: 8px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    box-shadow: var(--shadow-pop);
  }
  .bar .msg { color: var(--err-fg); font-size: 13px; min-width: 0; overflow-wrap: anywhere; }
  .spacer { flex: 1 1 0; }
</style>
