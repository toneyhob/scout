<script lang="ts">
  import { tick } from 'svelte'
  import { duration, isError, size, statusText, time } from '../lib/format'
  import type { Row } from '../lib/types'

  let { rows, selectedId = $bindable(), newestFirst = $bindable(), compact, empty }:
    { rows: Row[]; selectedId: number | null; newestFirst: boolean; compact: boolean; empty: string } = $props()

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

  function statusClass(r: Row): string {
    if (r.error === 'cancelled' || (r.status == null && !r.error)) return 'muted'
    if (isError(r)) return 'err'
    if ((r.status ?? 0) >= 300) return 'warn'
    return 'ok'
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return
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

<div class="list">
  <div class="inner">
    <div class="row head" role="row">
      <span role="columnheader" aria-sort={newestFirst ? 'descending' : 'ascending'}>
        <button class="sort" onclick={toggleSort} title={newestFirst ? 'ล่าสุดอยู่บน — กดเพื่อให้ล่าสุดอยู่ล่าง' : 'ล่าสุดอยู่ล่าง — กดเพื่อให้ล่าสุดอยู่บน'}>
          Time
          <svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true" class:flip={!newestFirst}>
            <path d="M5 1.5v7M2 5.5l3 3 3-3" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" />
          </svg>
          <span class="sort-label">{newestFirst ? 'ล่าสุดบน' : 'ล่าสุดล่าง'}</span>
        </button>
      </span>
      <span role="columnheader">Method</span><span role="columnheader">Host · Path</span><span role="columnheader">Status</span>
      <span role="columnheader" class="r">Duration</span><span role="columnheader" class="r">Size</span>
    </div>
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <div class="viewport" class:compact bind:this={viewport} bind:clientHeight={height} {onscroll} {onkeydown} tabindex="0"
         role="grid" aria-rowcount={rows.length} aria-label="รายการ request — ใช้ลูกศรขึ้นลงเพื่อเลือก">
      {#if rows.length === 0}
        <p class="empty muted">{empty}</p>
      {:else}
        <div style:height="{rows.length * ROW_H}px" class="spacer">
          {#each slice as r, i (r.id)}
            {#if r.kind === 'screen'}
              <div class="sep" style:top="{(start + i) * ROW_H}px">
                <span class="rule short"></span>หน้า {r.screen}{#if r.hint}<span class="hint">{r.hint}</span>{/if}<span class="rule"></span>
              </div>
            {:else}
              <!-- svelte-ignore a11y_click_events_have_key_events -->
              <div class="row item mono" class:selected={r.id === selectedId} style:top="{(start + i) * ROW_H}px"
                   role="row" tabindex="-1" aria-selected={r.id === selectedId}
                   onclick={() => (selectedId = r.id)}>
                <span class="ts">{time(r.ts)}</span>
                <span>{r.method}</span>
                <span class="url"><span class="host">{r.host}</span><span class="path">{r.path}</span>{#if r.op}<span class="op">{r.op}</span>{/if}</span>
                <span><span class="pill {statusClass(r)}">{statusText(r)}</span></span>
                <span class="r">{duration(r.durationMs)}</span>
                <span class="r">{size(r.bytesIn)}</span>
              </div>
            {/if}
          {/each}
        </div>
      {/if}
    </div>
  </div>
</div>

<style>
  .list { overflow-x: auto; border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); }
  .inner { min-width: 680px; display: flex; flex-direction: column; }
  .row {
    display: grid;
    grid-template-columns: 150px 52px minmax(0, 1fr) 64px 80px 72px;
    gap: 8px;
    align-items: center;
    padding: 0 12px;
    height: 32px;
    white-space: nowrap;
  }
  .row > span { overflow: hidden; text-overflow: ellipsis; }
  .head { background: var(--ink-050); font-size: 12px; font-weight: 600; color: var(--fg-3); border-bottom: 1px solid var(--ink-200); }
  .r { text-align: right; }
  .viewport { position: relative; overflow-y: auto; height: clamp(320px, calc(100vh - 400px), 720px); }
  .viewport.compact { height: 320px; }
  .viewport:focus-visible { outline-offset: -2px; }
  .spacer { position: relative; }
  .item, .sep { position: absolute; left: 0; right: 0; }
  .item { border-bottom: 1px solid var(--ink-100); color: var(--fg-1); cursor: pointer; }
  .item:hover { background: var(--ink-050); }
  .item.selected { background: var(--accent-soft); }
  .ts { color: var(--fg-3); font-variant-numeric: tabular-nums; }
  /* Host and path are told apart by colour and weight: host is the blue, quieter part,
     path is the dark part QA usually reads. */
  .host { color: var(--brand-blue); }
  .path { color: var(--fg-1); font-weight: 500; }
  .op {
    margin-left: 8px;
    padding: 1px 6px;
    border-radius: var(--radius-sm);
    background: var(--ink-100);
    color: var(--fg-2);
    font-family: var(--font);
    font-weight: 600;
  }
  .sort {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    height: 24px;
    margin-left: -6px;
    padding: 0 6px;
    border: 0;
    border-radius: var(--radius-sm);
    background: transparent;
    color: var(--brand-blue);
    font: inherit;
    font-weight: 600;
    cursor: pointer;
  }
  .sort:hover { background: var(--accent-soft); }
  .sort svg.flip { transform: rotate(180deg); }
  .sort-label { font-weight: 500; color: var(--fg-3); }
  .sep {
    height: 32px;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 0 12px;
    background: var(--accent-tint);
    border-bottom: 1px solid var(--ink-200);
    font-size: 12px;
    font-weight: 600;
    color: var(--brand-blue);
  }
  .hint { font-weight: 400; color: var(--fg-3); font-family: var(--mono); }
  .rule { flex: 1; border-top: 1px solid var(--rule-info); }
  .rule.short { flex: 0 0 12px; }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }
</style>
