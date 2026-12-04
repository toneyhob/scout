<script lang="ts">
  import { tick } from 'svelte'
  import { isError, size, statusText, time } from '../lib/format'
  import type { Row } from '../lib/types'

  let { rows, selectedId = $bindable(), compact, empty }: { rows: Row[]; selectedId: number | null; compact: boolean; empty: string } = $props()

  // Fixed row height keeps virtualisation trivial: only the visible rows are in the DOM.
  const ROW_H = 32
  const OVERSCAN = 10

  let viewport: HTMLDivElement
  let scrollTop = $state(0)
  let height = $state(420)
  /** Stick to the newest request while QA is at the bottom, like Proxyman. */
  let follow = true

  const start = $derived(Math.max(0, Math.floor(scrollTop / ROW_H) - OVERSCAN))
  const end = $derived(Math.min(rows.length, Math.ceil((scrollTop + height) / ROW_H) + OVERSCAN))
  const slice = $derived(rows.slice(start, end))

  function onscroll() {
    scrollTop = viewport.scrollTop
    follow = viewport.scrollTop + viewport.clientHeight >= viewport.scrollHeight - ROW_H
  }

  $effect(() => {
    rows.length
    if (!follow || !viewport) return
    tick().then(() => {
      viewport.scrollTop = viewport.scrollHeight
      scrollTop = viewport.scrollTop
    })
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
    <div class="row head">
      <span>Method</span><span>Host · Path</span><span>Status</span><span class="r">Time</span><span class="r">Size</span>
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
                <span class="rule short"></span>หน้า {r.screen}<span class="rule"></span>
              </div>
            {:else}
              <!-- svelte-ignore a11y_click_events_have_key_events -->
              <div class="row item mono" class:selected={r.id === selectedId} style:top="{(start + i) * ROW_H}px"
                   role="row" tabindex="-1" aria-selected={r.id === selectedId} title={time(r.ts)}
                   onclick={() => (selectedId = r.id)}>
                <span>{r.method}</span>
                <span class="url">
                  <span class="muted">{r.host}</span>{r.path}{#if r.op}<span class="op"> · {r.op}</span>{/if}
                </span>
                <span><span class="pill {statusClass(r)}">{statusText(r)}</span></span>
                <span class="r">{r.durationMs ?? ''} ms</span>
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
  .list { overflow-x: auto; border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: #fff; }
  .inner { min-width: 560px; display: flex; flex-direction: column; }
  .row {
    display: grid;
    grid-template-columns: 52px minmax(0, 1fr) 64px 72px 72px;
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
  .op { color: var(--brand-blue); font-weight: 500; }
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
  .rule { flex: 1; border-top: 1px solid #b9c4f2; }
  .rule.short { flex: 0 0 12px; }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }
</style>
