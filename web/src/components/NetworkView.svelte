<script lang="ts">
  import { tick } from 'svelte'
  import { api } from '../lib/api'
  import { isError } from '../lib/format'
  import { t } from '../lib/i18n'
  import type { MessageKey } from '../lib/messages/index.ts'
  import { CAPACITY, CATEGORY_CAPS, net } from '../lib/net.svelte'
  import type { Category, Row } from '../lib/types'
  import { COLS_DOCK_MIN } from '../lib/ui'
  import DetailPane from './DetailPane.svelte'
  import Icon from './Icon.svelte'
  import NetList from './NetList.svelte'

  let { udid, bundleId }: { udid: string; bundleId: string } = $props()

  const TABS: { id: Category | 'all'; label: string | null; key?: MessageKey }[] = [
    { id: 'all', label: null, key: 'inspect.tabAll' },
    { id: 'api', label: 'API' },
    { id: 'image', label: null, key: 'inspect.tabImage' },
    { id: 'analytics', label: 'Analytics' },
    { id: 'ads', label: null, key: 'inspect.tabAds' },
    { id: 'media', label: null, key: 'inspect.tabMedia' },
    { id: 'other', label: null, key: 'inspect.tabOther' },
  ]
  const ANY_METHOD = 'any'
  const METHODS = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE']
  const STATUSES = [
    { id: 'all', label: null },
    { id: '2', label: '2xx' },
    { id: '3', label: '3xx' },
    { id: '4', label: '4xx' },
    { id: '5', label: '5xx' },
  ]

  let tab = $state<Category | 'all'>('api')   // F-NET-11: API only by default
  let search = $state('')
  let method = $state(ANY_METHOD)
  let statusFilter = $state('all')
  let errorsOnly = $state(false)
  let selectedId = $state<number | null>(null)
  let mask = $state(true)
  /** Show only this host; null = every host. Clicking the selected host again clears it. */
  let hostFilter = $state<string | null>(null)
  let newestFirst = $state(localStorage.getItem('scout.netNewestFirst') === '1')
  let exportError = $state('')
  let infoOpen = $state(false)

  $effect(() => localStorage.setItem('scout.netNewestFirst', newestFirst ? '1' : '0'))
  // A host belongs to one app; switching app or simulator starts unfiltered.
  $effect(() => { udid; bundleId; hostFilter = null })

  /** Rows of the selected simulator + app. Recomputed when a batch lands. */
  const base = $derived.by(() => {
    net.version
    return net.rows.filter((r) => r.udid === udid && (!bundleId || r.bundleId === bundleId))
  })
  const probe = $derived(net.probes.find((p) => p.udid === udid && p.bundleId === bundleId))
  const netRows = $derived(base.filter((r) => r.kind === 'net'))
  const shown = $derived(hostFilter == null ? netRows : netRows.filter((r) => r.host === hostFilter))

  const counts = $derived.by(() => {
    const c: Record<string, number> = { all: shown.length }
    for (const r of shown) c[r.cat ?? 'other'] = (c[r.cat ?? 'other'] ?? 0) + 1
    return c
  })
  const errorCount = $derived(shown.filter(isError).length)
  const hosts = $derived.by(() => {
    const m = new Map<string, number>()
    for (const r of netRows) m.set(r.host ?? '', (m.get(r.host ?? '') ?? 0) + 1)
    return [...m].sort((a, b) => b[1] - a[1])
  })

  function matches(r: Row): boolean {
    if (hostFilter != null && r.host !== hostFilter) return false
    if (errorsOnly) {
      if (!isError(r)) return false
    } else if (tab !== 'all' && r.cat !== tab) return false
    if (method !== ANY_METHOD && r.method !== method) return false
    if (statusFilter !== 'all' && String(r.status ?? '')[0] !== statusFilter) return false
    if (search) {
      const q = search.toLowerCase()
      const hay = `${r.url} ${r.op ?? ''} ${r.status ?? ''} ${r.method}`.toLowerCase()
      if (!hay.includes(q)) return false
    }
    return true
  }

  /** Filtered rows with screen separators (F-NET-13).
      A group starts when a screen starts to appear (viewWillAppear, "nav" rows), because the
      app's screen_view comes later, after the screen has already fired its first requests, or
      never when the name has not changed. The group takes its name from the screen_view that
      follows it; a screen coming back (same view controller) keeps the name it had. A screen_view
      with no new screen (a panel inside the same screen) still starts a group of its own.
      Groups whose requests are all filtered out are dropped, except the current screen.
      Newest-first reverses the groups and the rows inside them, so the separator still sits on
      top of its own requests. */
  const visible = $derived.by(() => {
    type Group = { anchor: Row | null; name?: string; route?: string; rows: Row[] }
    const groups: Group[] = [{ anchor: null, rows: [] }]
    const names = new Map<string, string>()
    // Rows arrive when the response finishes; order them by when the request was fired,
    // so a slow call sits where the app made it, under the screen it was made on.
    const byStart = base.slice().sort((a, b) => a.ts - b.ts)
    for (const r of byStart) {
      const last = groups[groups.length - 1]
      if (r.kind === 'nav') {
        const group = { anchor: r, route: r.screen, name: r.vc ? names.get(r.vc) : undefined }
        // A container and its content appear a few ms apart (navigation stack, then the tab
        // inside it); they are one screen change, and the content is the screen.
        if (last.anchor?.kind === 'nav' && r.ts - last.anchor.ts < 0.05) Object.assign(last, group)
        else groups.push({ ...group, rows: [] })
      } else if (r.kind === 'screen') {
        if (last.anchor?.kind === 'nav' && last.name == null) {
          last.name = r.screen
          if (last.anchor.vc && r.screen) names.set(last.anchor.vc, r.screen)
        } else {
          groups.push({ anchor: r, name: r.screen, rows: [] })
        }
      } else if (matches(r)) {
        last.rows.push(r)
      }
    }
    const current = groups[groups.length - 1]
    const kept: Group[] = []
    for (const g of groups) {
      if (!(g.rows.length || (g === current && g.anchor))) continue
      // Returning to a screen fires viewWillAppear on the container and the content a few ms
      // apart; two neighbouring groups with the same name are one screen.
      const prev = kept[kept.length - 1]
      if (prev?.anchor && g.name != null && prev.name === g.name) prev.rows.push(...g.rows)
      else kept.push(g)
    }
    if (newestFirst) kept.reverse()
    const out: Row[] = []
    for (const g of kept) {
      if (g.anchor) {
        out.push({
          ...g.anchor,
          kind: 'screen',
          screen: g.name ?? t('inspect.screenNew'),
          hint: g.name ? undefined : `${g.route ?? ''} · ${t('inspect.noScreenView')}`,
        })
      }
      out.push(...(newestFirst ? g.rows.slice().reverse() : g.rows))
    }
    return out
  })
  const visibleCount = $derived(visible.filter((r) => r.kind === 'net').length)

  const emptyText = $derived(
    !udid || !bundleId ? t('inspect.emptyNoApp')
      : netRows.length === 0 ? t('inspect.emptyNoRequests')
      : errorsOnly ? t('inspect.emptyNoErrors')
      : t('inspect.emptyNoMatch'),
  )

  /** The view's width, as the `cols` container query in app.css reads it. Below COLS_DOCK_MIN the detail covers
      the list; move focus into it so keyboard users are not left behind it. */
  let view = $state<DOMRectReadOnly>()
  const narrow = $derived((view?.width ?? 0) < COLS_DOCK_MIN)
  $effect(() => {
    if (selectedId != null && narrow) {
      tick().then(() => document.querySelector<HTMLElement>('.col-detail .close-btn')?.focus())
    }
  })

  function onwindowkey(e: KeyboardEvent) {
    if (e.key !== 'Escape' || !infoOpen) return
    infoOpen = false
    // The button exists twice (hosts column, count line); one is hidden at the current width.
    const buttons = [...document.querySelectorAll<HTMLElement>('.info-wrap > button')]
    buttons.find((b) => b.offsetParent)?.focus()
  }
  function onwindowpointer(e: Event) {
    if (infoOpen && !(e.target as Element).closest('.info-wrap')) infoOpen = false
  }

  async function clear() {
    selectedId = null
    await api.clear(udid)
  }

  async function exportHar() {
    exportError = ''
    try {
      const ids = visible.filter((r) => r.kind === 'net').map((r) => r.id)
      const blob = await api.har(ids, mask)
      const a = document.createElement('a')
      a.href = URL.createObjectURL(blob)
      a.download = `scout-${bundleId || 'app'}-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '')}.har`
      a.click()
      URL.revokeObjectURL(a.href)
    } catch (e) {
      exportError = t('inspect.exportHarFailed', { error: e instanceof Error ? e.message : String(e) })
    }
  }
</script>

<svelte:window onkeydown={onwindowkey} onpointerdown={onwindowpointer} />

{#snippet info()}
  <span class="info-wrap">
    <button class="icon-btn" aria-label={t('inspect.captureInfo')} title={t('inspect.captureInfo')} aria-expanded={infoOpen} onclick={() => (infoOpen = !infoOpen)}>
      <Icon name="info" size={20} />
    </button>
    {#if infoOpen}
      <div class="popover" role="note">
        {t('inspect.captureNote')}
      </div>
    {/if}
  </span>
{/snippet}

<div class="net cols-area" bind:contentRect={view}>
  <div class="tbar">
    <select class="field only-narrow side-select" aria-label={t('inspect.filterByHost')} value={hostFilter == null ? '' : `h:${hostFilter}`}
            onchange={(e) => { const v = e.currentTarget.value; hostFilter = v ? v.slice(2) : null }}>
      <option value="">{t('inspect.allHostsCount', { n: netRows.length })}</option>
      {#each hosts as [host, n] (host)}<option value="h:{host}">{host || t('inspect.noHost')} ({n})</option>{/each}
    </select>
    <label class="search">
      <Icon name="search" size={16} />
      <input class="field" type="search" placeholder={t('inspect.netSearchPlaceholder')} aria-label={t('inspect.search')} bind:value={search} />
    </label>
    <div class="seg" role="group" aria-label={t('inspect.requestType')}>
      {#each TABS as tab_}
        <button aria-pressed={!errorsOnly && tab === tab_.id} onclick={() => { tab = tab_.id; errorsOnly = false }}>
          {tab_.key ? t(tab_.key) : tab_.label} <span class="n">{counts[tab_.id] ?? 0}</span>
        </button>
      {/each}
    </div>
    <button class="btn errors" class:has={errorCount > 0} aria-pressed={errorsOnly} onclick={() => (errorsOnly = !errorsOnly)}
            title={t('inspect.errorsTitle')}>
      Errors {errorCount}
    </button>
    <select class="field" bind:value={method} aria-label="Method">
      <option value={ANY_METHOD}>{t('inspect.anyMethod')}</option>
      {#each METHODS as m}<option>{m}</option>{/each}
    </select>
    <select class="field" bind:value={statusFilter} aria-label="Status">
      {#each STATUSES as st}<option value={st.id}>{st.label ?? t('inspect.anyStatus')}</option>{/each}
    </select>
    <span class="tool-gap">
      <button class="tool" onclick={() => net.setPaused(!net.paused)}
              aria-label={net.paused ? t('inspect.resume', { n: net.held }) : t('inspect.pause')}
              title={net.paused ? t('inspect.resume', { n: net.held }) : t('inspect.pause')}>
        <Icon name={net.paused ? 'play' : 'pause'} size={20} />
        {#if net.paused}<span class="badge" aria-hidden="true">{net.held}</span>{/if}
      </button>
      <button class="tool" onclick={clear} disabled={!netRows.length} aria-label={t('inspect.clear')} title={t('inspect.clear')}><Icon name="trash" size={20} /></button>
      <button class="tool" onclick={exportHar} disabled={!visibleCount}
              aria-label={`Export HAR (${visibleCount})`} title={t('inspect.exportHarTitle', { n: visibleCount })}>
        <Icon name="download" size={20} />
      </button>
    </span>
  </div>

  {#if net.paused}
    <div class="note warn">{t('inspect.pausedNote', { n: net.held })}</div>
  {/if}
  {#if exportError}
    <div class="note err">{exportError}</div>
  {/if}

  <div class="cols">
    <div class="col-side" role="group" aria-label={t('inspect.filterByHost')}>
      <div class="side-scroll">
        <span class="small muted hosts-head">{t('inspect.hostsHead')}</span>
        {#if hosts.length}
          <button class="host" aria-pressed={hostFilter == null} onclick={() => (hostFilter = null)}>
            <span class="host-name">{t('inspect.allHosts')}</span>
            <span class="n">{netRows.length}</span>
          </button>
        {/if}
        {#each hosts as [host, n] (host)}
          <button class="host mono" aria-pressed={hostFilter === host} onclick={() => (hostFilter = hostFilter === host ? null : host)} title={host}>
            <span class="host-name">{host}</span>
            <span class="n">{n}</span>
          </button>
        {:else}
          <span class="small muted hosts-head">{t('inspect.noRequestsYet')}</span>
        {/each}
      </div>
      <div class="side-foot">{@render info()}</div>
    </div>

    <div class="col-main" inert={narrow && selectedId != null}>
      <NetList rows={visible} bind:selectedId bind:newestFirst compact={selectedId != null} showHost={hostFilter == null} empty={emptyText} />

      <div class="count small muted">
        <span class="only-narrow">{@render info()}</span>
        <span>
          {t('inspect.showing', { shown: visibleCount.toLocaleString(), total: netRows.length.toLocaleString() })}
          <span title={t('inspect.capacityTitle', { cap: CAPACITY.toLocaleString(), media: CATEGORY_CAPS.media, ads: CATEGORY_CAPS.ads })}>
            ({t('inspect.keepLast', { cap: CAPACITY.toLocaleString() })})
          </span>
          {#if hostFilter}· {t('inspect.onlyHost')} <span class="mono">{hostFilter}</span>{/if}
          {#if probe?.dropped}
            · <span class="dropped" title={t('inspect.droppedTitle')}>
              {t('inspect.dropped', { n: probe.dropped.toLocaleString() })}
            </span>
          {/if}
        </span>
      </div>
    </div>

    {#if selectedId != null}
      <div class="col-detail">
        <DetailPane id={selectedId} bind:mask onclose={() => (selectedId = null)} />
      </div>
    {/if}
  </div>
</div>

<style>
  .net { flex: 1 1 0; min-height: 480px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
  .errors { flex: none; padding: 0 10px; font-weight: 600; }
  .errors.has { border-color: var(--err-line); background: var(--err-bg); color: var(--err-fg); }
  .errors[aria-pressed='true'] { border-color: var(--err-fg); background: var(--err-fg); color: var(--err-bg); }

  .side-scroll { flex: 1 1 0; min-height: 0; overflow-y: auto; padding: 8px; display: flex; flex-direction: column; gap: 2px; }
  .side-foot { flex: none; padding: 4px 8px; border-top: 1px solid var(--border); }
  .hosts-head { padding: 4px 6px; }
  .host {
    flex: none;
    display: flex;
    gap: 8px;
    align-items: center;
    min-height: 32px;
    padding: 0 8px;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    text-align: left;
    cursor: pointer;
    transition: background 120ms;
  }
  .host:hover:not([aria-pressed='true']) { background: var(--surface-raised); }
  .host[aria-pressed='true'] { background: var(--accent-soft); color: var(--accent-fg); font-weight: 600; }
  .host-name { flex-grow: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .n { flex: none; color: var(--text-2); font-size: 12px; font-variant-numeric: tabular-nums; }
  .host[aria-pressed='true'] .n { color: inherit; }

  .count { flex: none; display: flex; align-items: center; gap: 8px; padding: 6px 12px; border-top: 1px solid var(--border); }
  .dropped { color: var(--warn-fg); font-weight: 600; }
</style>
