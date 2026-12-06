<script lang="ts">
  import { tick } from 'svelte'
  import { duration, size, statusText, time } from '../lib/format'
  import { t } from '../lib/i18n'
  import type { Row } from '../lib/types'
  import { durationWidth, methodTone, statusTone } from '../lib/ui'

  let { rows, selectedId = $bindable(), newestFirst = $bindable(), compact, showHost, empty }:
    { rows: Row[]; selectedId: number | null; newestFirst: boolean; compact: boolean; showHost: boolean; empty: string } = $props()

  // Fixed row height keeps virtualisation trivial: only the visible rows are in the DOM.
  const ROW_H = 32
  const OVERSCAN = 10

  let viewport: HTMLDivElement
  let scrollTop = $state(0)
  let height = $state(420)
  /** Stick to the newest request while QA is at the newest end (bottom, or top when newest-first). */
  let follow = true
  /** First row before the last update; used to keep the view still when rows are added above it. */
  let prevFirst: number | undefined

  const start = $derived(Math.max(0, Math.floor(scrollTop / ROW_H) - OVERSCAN))
  const end = $derived(Math.min(rows.length, Math.ceil((scrollTop + height) / ROW_H) + OVERSCAN))
  const slice = $derived(rows.slice(start, end))

  function atNewestEnd(): boolean {
    return newestFirst
      ? viewport.scrollTop <= ROW_H
      : viewport.scrollTop + viewport.clientHeight >= viewport.scrollHeight - ROW_H
  }

  function onscroll() {
    scrollTop = viewport.scrollTop
    follow = atNewestEnd()
  }

  function scrollToNewest() {
    tick().then(() => {
      viewport.scrollTop = newestFirst ? 0 : viewport.scrollHeight
      scrollTop = viewport.scrollTop
    })
  }

  function toggleSort() {
    newestFirst = !newestFirst
    follow = true
    prevFirst = undefined
    scrollToNewest()
  }

  $effect(() => {
    const first = rows[0]?.id
    const before = prevFirst
    prevFirst = first
    if (!viewport) return
    if (!newestFirst) {
      if (follow) scrollToNewest()
    } else if (!follow && before != null && first !== before) {
      // Rows arrived above what QA is reading: shift by the same amount so the view stays put.
      const added = rows.findIndex((r) => r.id === before)
      if (added > 0) tick().then(() => {
        viewport.scrollTop += added * ROW_H
        scrollTop = viewport.scrollTop
      })
    }
  })

  /** Slowest finished request in the list, computed once per update; the bars scale against it. */
  const slowest = $derived.by(() => {
    let m = 0
    for (const r of rows) if (r.kind === 'net' && (r.durationMs ?? 0) > m) m = r.durationMs ?? 0
    return m
  })

  function onkeydown(e: KeyboardEvent) {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return
    // Under the narrow detail overlay the list is inert; it must not change the selection.
    if ((e.currentTarget as HTMLElement).closest('[inert]')) return
    e.preventDefault()
    const nets = rows.filter((r) => r.kind === 'net')
    const i = nets.findIndex((r) => r.id === selectedId)
    const next = nets[Math.min(nets.length - 1, Math.max(0, i + (e.key === 'ArrowDown' ? 1 : -1)))]
    if (!next) return
    selectedId = next.id
    const top = rows.indexOf(next) * ROW_H
    if (top < viewport.scrollTop) viewport.scrollTop = top
    else if (top + ROW_H > viewport.scrollTop + viewport.clientHeight) viewport.scrollTop = top + ROW_H - viewport.clientHeight
  }
</script>

<div class="list" class:compact>
  <div class="row head" role="row">
    <span role="columnheader" class="ts">Time</span>
    <span role="columnheader">Method</span><span role="columnheader">Status</span>
    <span role="columnheader" aria-sort={newestFirst ? 'descending' : 'ascending'}>
      {showHost ? 'Host · Path' : 'Path'}
      <button class="sort" onclick={toggleSort} title={newestFirst ? t('inspect.sortToOldestFirst') : t('inspect.sortToNewestFirst')}>
        <svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true" class:flip={!newestFirst}>
          <path d="M5 1.5v7M2 5.5l3 3 3-3" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" />
        </svg>
        <span class="sort-label">{t('inspect.sortByTime')} · {newestFirst ? t('inspect.newestTop') : t('inspect.newestBottom')}</span>
      </button>
    </span>
    <span role="columnheader" class="dur-h">Duration</span><span role="columnheader" class="r size">Size</span>
  </div>
  <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
  <div class="viewport" bind:this={viewport} bind:clientHeight={height} {onscroll} {onkeydown} tabindex="0"
       role="grid" aria-rowcount={rows.length} aria-label={t('inspect.listLabel')}>
    {#if rows.length === 0}
      <p class="empty muted">{empty}</p>
    {:else}
      <div style:height="{rows.length * ROW_H}px" class="spacer">
        {#each slice as r, i (r.id)}
          {#if r.kind === 'screen'}
            <div class="sep" style:top="{(start + i) * ROW_H}px">
              <span class="rule short"></span>{t('inspect.screenLabel', { screen: r.screen ?? '' })}{#if r.hint}<span class="hint">{r.hint}</span>{/if}<span class="rule"></span>
            </div>
          {:else}
            <!-- svelte-ignore a11y_click_events_have_key_events -->
            <div class="row item" class:selected={r.id === selectedId} style:top="{(start + i) * ROW_H}px"
                 role="row" tabindex="-1" aria-selected={r.id === selectedId}
                 onclick={() => (selectedId = r.id)}>
              <span class="ts mono">{time(r.ts)}</span>
              <span><span class="pill mono {methodTone(r.method)}">{r.method}</span></span>
              <span><span class="pill mono {statusTone(r.status, r.error)}">{statusText(r)}</span></span>
              <span class="url mono" title={r.url}>{#if r.served}<span class="pill neutral served">{t('inspect.recorded')}</span>{/if}{#if showHost}<span class="host">{r.host}</span>{/if}<span class="path">{r.path}</span>{#if r.op}<span class="op">{r.op}</span>{/if}</span>
              <span class="dur mono">
                <span class="track"><i class:fail={statusTone(r.status, r.error) === 'err'} style:width="{durationWidth(r.durationMs, slowest)}%"></i></span>
                <span class="num">{duration(r.durationMs)}</span>
              </span>
              <span class="r size mono">{size(r.bytesIn)}</span>
            </div>
          {/if}
        {/each}
      </div>
    {/if}
  </div>
</div>

<style>
  .list { --cols: 96px 68px 52px minmax(0, 1fr) 130px 68px; flex: 1 1 0; min-height: 0; min-width: 0; display: flex; flex-direction: column; overflow-x: auto; }
  .row {
    display: grid;
    grid-template-columns: var(--cols);
    gap: 8px;
    align-items: center;
    padding: 0 12px;
    height: 32px;
    min-width: 560px;
    white-space: nowrap;
  }
  .row > span { overflow: hidden; text-overflow: ellipsis; }
  .head { flex: none; background: var(--surface-raised); font-size: 12px; font-weight: 600; color: var(--text-2); border-bottom: 1px solid var(--border); }
  .r { text-align: right; }
  .viewport { position: relative; flex: 1 1 0; min-height: 0; min-width: 560px; overflow-y: auto; }
  .viewport:focus-visible { outline-offset: -2px; }
  .spacer { position: relative; }
  .item, .sep { position: absolute; left: 0; right: 0; }
  .item { border-bottom: 1px solid var(--border); color: var(--text-1); cursor: pointer; transition: background 120ms; }
  .item:hover { background: var(--surface-raised); }
  .item.selected { background: var(--accent-soft); box-shadow: inset 3px 0 0 var(--accent); }
  .ts { color: var(--text-2); font-variant-numeric: tabular-nums; }
  .pill { font-size: 11px; font-weight: 600; }
  /* The host is the quieter part; the path is what QA reads. */
  .url { display: flex; align-items: baseline; }
  .served { flex: none; margin-right: 6px; font-family: var(--font); font-size: 11px; }
  .host { flex: 0 1 auto; max-width: 45%; min-width: 0; overflow: hidden; text-overflow: ellipsis; color: var(--text-2); }
  .path { flex: 0 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; color: var(--text-1); font-weight: 500; }
  .op {
    flex: none;
    margin-left: 8px;
    padding: 1px 6px;
    border-radius: var(--radius-sm);
    background: var(--surface-raised);
    color: var(--text-1b);
    font-family: var(--font);
    font-weight: 600;
  }
  .dur { display: flex; align-items: center; gap: 8px; }
  .track { flex: 1 1 0; min-width: 24px; height: 4px; border-radius: 2px; background: var(--surface-raised); overflow: hidden; }
  .track i { display: block; height: 100%; border-radius: 2px; background: var(--accent); }
  .track i.fail { background: var(--err-fg); }
  .num { flex: none; min-width: 58px; text-align: right; font-variant-numeric: tabular-nums; }
  .sort {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    height: 24px;
    margin-left: 6px;
    padding: 0 6px;
    border: 0;
    border-radius: var(--radius-sm);
    background: transparent;
    color: var(--accent-fg);
    font: inherit;
    font-weight: 600;
    cursor: pointer;
  }
  .sort:hover { background: var(--accent-soft); }
  .sort svg.flip { transform: rotate(180deg); }
  .sort-label { font-weight: 500; color: var(--text-2); }
  .sep {
    height: 32px;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 0 12px;
    background: var(--accent-tint);
    border-bottom: 1px solid var(--border);
    font-size: 12px;
    font-weight: 600;
    color: var(--accent-fg);
  }
  .hint { font-weight: 400; color: var(--text-2); font-family: var(--mono); }
  .rule { flex: 1; border-top: 1px solid var(--rule-info); }
  .rule.short { flex: 0 0 12px; }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }

  /* A docked detail leaves the list a narrow column: drop the time, the bar and the size (`cols` is the view, app.css). */
  @container cols (width >= 1000px) {
    .compact { --cols: 72px 56px minmax(0, 1fr) 64px; }
    .compact .ts, .compact .size, .compact .track { display: none; }
    .compact .dur-h { text-align: right; }
    .compact .row, .compact .viewport { min-width: 0; }
  }
</style>
