<script lang="ts">
  import { tick } from 'svelte'
  import { isError, size, statusText, time } from '../lib/format'
  import type { Row } from '../lib/types'

  let { rows, selectedId = $bindable(), empty }: { rows: Row[]; selectedId: number | null; empty: string } = $props()

  // Fixed row height keeps virtualisation trivial: only the ~40 visible rows are in the DOM.
  const ROW_H = 24
  const OVERSCAN = 10

  let viewport: HTMLDivElement
  let scrollTop = $state(0)
  let height = $state(600)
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
  <div class="head row">
    <span>เวลา</span><span>Status</span><span>Method</span><span>URL</span><span class="r">เวลาที่ใช้</span><span class="r">ขนาด</span>
  </div>
  <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
  <div class="viewport" bind:this={viewport} bind:clientHeight={height} {onscroll} {onkeydown} tabindex="0"
       role="grid" aria-rowcount={rows.length}>
    {#if rows.length === 0}
      <p class="empty muted">{empty}</p>
    {:else}
      <div style:height="{rows.length * ROW_H}px" class="spacer">
        {#each slice as r, i (r.id)}
          {#if r.kind === 'screen'}
            <div class="screen" style:top="{(start + i) * ROW_H}px">หน้าจอ: {r.screen}</div>
          {:else}
            <!-- svelte-ignore a11y_click_events_have_key_events -->
            <div class="row item" class:selected={r.id === selectedId} class:alt={(start + i) % 2 === 1}
                 style:top="{(start + i) * ROW_H}px" role="row" tabindex="-1" aria-selected={r.id === selectedId}
                 onclick={() => (selectedId = r.id)}>
              <span class="mono muted">{time(r.ts)}</span>
              <span class="mono" class:err={isError(r)} class:warn={(r.status ?? 0) >= 300 && (r.status ?? 0) < 400}
                    class:muted={r.error === 'cancelled'}>{statusText(r)}</span>
              <span class="mono">{r.method}</span>
              <span class="url mono">
                {#if r.op}<span class="op">{r.op}</span>{/if}
                <span class="host">{r.host}</span><span>{r.path}</span>
              </span>
              <span class="mono r muted">{r.durationMs ?? ''} ms</span>
              <span class="mono r muted">{size(r.bytesIn)}</span>
            </div>
          {/if}
        {/each}
      </div>
    {/if}
  </div>
</div>

<style>
  .list {
    display: flex;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
  }
  .row {
    display: grid;
    grid-template-columns: 96px 52px 58px minmax(0, 1fr) 76px 76px;
    gap: 8px;
    align-items: center;
    padding: 0 10px;
    height: 24px;
    white-space: nowrap;
  }
  .row > span { overflow: hidden; text-overflow: ellipsis; }
  .head {
    border-bottom: 1px solid var(--line);
    color: var(--muted);
    font-size: 12px;
    background: var(--panel);
  }
  .r { text-align: right; }
  .viewport { flex: 1; overflow: auto; position: relative; }
  .viewport:focus-visible { outline-offset: -2px; }
  .spacer { position: relative; }
  .item, .screen { position: absolute; left: 0; right: 0; }
  .item { cursor: default; }
  .item.alt { background: var(--row-alt); }
  .item:hover { background: var(--hover); }
  .item.selected { background: var(--selected); }
  .screen {
    height: 24px;
    line-height: 24px;
    padding: 0 10px;
    font-size: 12px;
    color: var(--accent);
    border-top: 1px solid var(--accent);
  }
  .host { color: var(--muted); }
  .op {
    font-family: var(--font);
    font-weight: 600;
    margin-right: 6px;
  }
  .empty { padding: 24px; text-align: center; }
</style>
