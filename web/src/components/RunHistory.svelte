<script lang="ts">
  import { tick } from 'svelte'
  import { shortDate } from '../lib/format'
  import { t } from '../lib/i18n'
  import { historyOrder, testBadge } from '../lib/ui'
  import type { RunSummary } from '../lib/types'
  import Icon from './Icon.svelte'

  let { runs, live, selectedId, onselect }: {
    /** Newest first, as the Host returns them. */
    runs: RunSummary[]
    /** The run being played; it is the newest square until the runs reload. */
    live?: RunSummary
    selectedId?: string
    onselect: (id: string) => void
  } = $props()

  const LIMIT = 20
  const GLYPH = { ok: '✓', err: '✗', warn: '!', neutral: '–' } as const

  /** The newest-first list with the live run in front, so the strip's newest square is the live one. */
  const all = $derived(live && !runs.some((r) => r.id === live.id) ? [live, ...runs] : runs)
  const squares = $derived(historyOrder(all, LIMIT))

  const glyph = (r: RunSummary) => (r.status === 'running' ? '…' : GLYPH[testBadge(r).tone])
  const text = (r: RunSummary) => `${shortDate(r.startedAt)} · ${testBadge(r).label}`

  let menuOpen = $state(false)
  let wrap = $state<HTMLElement>()
  let menuBtn = $state<HTMLButtonElement>()

  async function toggle() {
    menuOpen = !menuOpen
    if (!menuOpen) return
    await tick()
    const item = wrap?.querySelector<HTMLElement>('[aria-checked=true]') ?? wrap?.querySelector<HTMLElement>('[role=menuitemradio]')
    item?.focus()
  }
  function pick(id: string) {
    menuOpen = false
    menuBtn?.focus()
    onselect(id)
  }
  function onwindowkey(e: KeyboardEvent) {
    if (menuOpen && e.key === 'Escape') {
      menuOpen = false
      menuBtn?.focus()
    }
  }
  function onwindowpointer(e: Event) {
    if (menuOpen && !wrap?.contains(e.target as Node)) menuOpen = false
  }
</script>

<svelte:window onkeydown={onwindowkey} onpointerdown={onwindowpointer} />

<div class="history">
  <span class="small muted">{t('uitests.historyLabel')}</span>
  <div class="squares" role="group" aria-label={t('uitests.historyGroup')}>
    {#each squares as r (r.id)}
      {@const tone = testBadge(r).tone}
      <button class="sq-btn" aria-pressed={r.id === selectedId} aria-label={text(r)} title={text(r)}
              onclick={() => { if (r.id !== live?.id) onselect(r.id) }}>
        <span class="sq {tone}" class:selected={r.id === selectedId} aria-hidden="true">{glyph(r)}</span>
      </button>
    {/each}
  </div>
  {#if all.length > LIMIT}
    <span class="menu-wrap" bind:this={wrap}>
      <button bind:this={menuBtn} class="btn sm all" aria-haspopup="menu" aria-expanded={menuOpen} onclick={toggle}>
        {t('uitests.historyAll')} <Icon name="chevron-down" size={16} />
      </button>
      {#if menuOpen}
        <div class="menu" role="menu" aria-label={t('uitests.historyMenu')}>
          {#each all as r (r.id)}
            <button role="menuitemradio" aria-checked={r.id === selectedId} class="item" onclick={() => (r.id === live?.id ? (menuOpen = false) : pick(r.id))}>
              <span class="sq {testBadge(r).tone}" aria-hidden="true">{glyph(r)}</span>
              <span>{text(r)}</span>
            </button>
          {/each}
        </div>
      {/if}
    </span>
  {/if}
</div>

<style>
  .history { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 8px; min-width: 0; }
  .squares { display: flex; flex-wrap: wrap; min-width: 0; }
  /* The button is a 24 px target around the 18 px square. */
  .sq-btn { width: 24px; height: 24px; padding: 0; display: grid; place-items: center; border: 0; background: transparent; cursor: pointer; }
  .sq {
    width: 18px; height: 18px; display: inline-grid; place-items: center; flex: none;
    border: 1px solid currentColor; border-radius: 4px; font-size: 11px; font-weight: 700; line-height: 1;
    transition: background 140ms;
  }
  .sq.ok { background: var(--ok-bg); color: var(--ok-fg); }
  .sq.err { background: var(--err-bg); color: var(--err-fg); }
  .sq.warn { background: var(--warn-bg); color: var(--warn-fg); }
  .sq.neutral { background: var(--surface-raised); color: var(--text-2); }
  .sq.selected { outline: 2px solid var(--text-1); outline-offset: 1px; }
  .menu-wrap { position: relative; }
  .all { height: 32px; display: inline-flex; align-items: center; gap: 4px; }
  .menu {
    position: absolute; top: calc(100% + 4px); left: 0; z-index: 6; width: 260px; max-width: 80vw; max-height: 280px; overflow-y: auto; padding: 4px;
    border: 1px solid var(--border-strong); border-radius: var(--radius-lg); background: var(--surface); box-shadow: var(--shadow-pop);
    animation: menu-in 180ms cubic-bezier(0.2, 0, 0, 1);
  }
  @keyframes menu-in { from { opacity: 0; transform: translateY(-4px); } to { opacity: 1; transform: none; } }
  .item { display: flex; align-items: center; gap: 8px; width: 100%; height: 36px; padding: 0 8px; border: 0; border-radius: var(--radius-md); background: transparent; font-size: 13px; text-align: left; cursor: pointer; }
  .item:hover { background: var(--surface-raised); }
  .item[aria-checked='true'] { background: var(--accent-soft); font-weight: 600; }
</style>
