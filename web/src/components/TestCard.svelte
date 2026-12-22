<script lang="ts">
  import { tick } from 'svelte'
  import { shortDate } from '../lib/format'
  import { t } from '../lib/i18n'
  import { failedRunText, testBadge } from '../lib/ui'
  import type { RunSummary, TestSummary } from '../lib/types'
  import Icon from './Icon.svelte'

  let { test, result, selected, locked, playingStep, onopen, ondelete, onduplicate, onexport, ondata }: {
    test: TestSummary
    result?: RunSummary
    selected: boolean
    locked: boolean
    /** The step being played, while this test plays. */
    playingStep?: number
    onopen: () => void
    ondelete: () => void
    onduplicate: () => void
    onexport: () => void
    /** Opens the test's recorded API data. */
    ondata: () => void
  } = $props()

  const badge = $derived(testBadge(result))
  const ts = $derived(result ? (result.finishedAt ?? result.startedAt) : undefined)

  let menuOpen = $state(false)
  let menuBtn = $state<HTMLButtonElement>()
  let menu = $state<HTMLElement>()
  let wrap = $state<HTMLElement>()

  async function toggleMenu() {
    menuOpen = !menuOpen
    if (!menuOpen) return
    await tick()
    menu?.scrollIntoView({ block: 'nearest' })
    menu?.querySelector<HTMLElement>('[role=menuitem]')?.focus()
  }

  function closeMenu(refocus: boolean) {
    menuOpen = false
    if (refocus) menuBtn?.focus()
  }

  function onwindowkey(e: KeyboardEvent) {
    if (menuOpen && e.key === 'Escape') closeMenu(true)
  }
  function onwindowpointer(e: Event) {
    if (menuOpen && !wrap?.contains(e.target as Node)) closeMenu(false)
  }
</script>

<svelte:window onkeydown={onwindowkey} onpointerdown={onwindowpointer} />

<div class="card-row" class:selected>
  <button class="open" aria-current={selected ? 'true' : undefined} onclick={onopen}>
    <span class="name" title={test.name}>{test.name}</span>
    <span class="meta small muted">{t('uitests.cardMeta', { n: test.stepCount, date: shortDate(test.updatedAt) })}</span>
    <span class="status">
      <span class="pill {badge.tone}">{badge.label}{playingStep ? t('uitests.cardPlayingStep', { n: playingStep }) : ''}</span>
      {#if result?.status === 'failed'}<span class="small muted">{failedRunText(result, test.stepCount)}</span>{/if}
      {#if ts}<span class="small muted">{shortDate(ts)}</span>{/if}
      {#if test.mockCount}<span class="pill neutral">{t('uitests.cardMock', { n: test.mockCount })}</span>{/if}
    </span>
  </button>
  <span class="menu-wrap" bind:this={wrap}>
    <button bind:this={menuBtn} class="icon-btn" aria-label={t('uitests.cardMenuLabel', { name: test.name })} title={t('uitests.cardMenu')} aria-haspopup="menu"
            aria-expanded={menuOpen} onclick={toggleMenu} disabled={locked}>
      <Icon name="more" size={20} />
    </button>
    {#if menuOpen}
      <div class="menu" role="menu" bind:this={menu} aria-label={t('uitests.cardMenuLabel', { name: test.name })}>
        <button role="menuitem" class="item" onclick={() => { closeMenu(false); ondata() }}>
          <Icon name="database" size={16} />{t('uitests.cardApiData')}
        </button>
        <button role="menuitem" class="item" onclick={() => { closeMenu(false); onduplicate() }}>
          <Icon name="copy" size={16} />{t('uitests.cardDuplicate')}
        </button>
        <!-- Focus goes back to the menu button first, so the dialog returns it there on close. -->
        <button role="menuitem" class="item" onclick={() => { closeMenu(true); onexport() }}>
          <Icon name="download" size={16} />{t('uitests.export')}
        </button>
        <button role="menuitem" class="item danger" onclick={() => { closeMenu(false); ondelete() }}>
          <Icon name="trash" size={16} />{t('uitests.cardDelete')}
        </button>
      </div>
    {/if}
  </span>
</div>

<style>
  .card-row {
    position: relative;
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    transition: background 140ms, border-color 140ms;
  }
  .card-row:hover:not(.selected) { background: var(--surface-raised); }
  .card-row.selected { background: var(--accent-soft); border-color: var(--accent); }
  .open {
    display: flex; flex-direction: column; align-items: flex-start; gap: 2px;
    width: 100%; min-width: 0; padding: 8px 44px 8px 12px;
    border: 0; border-radius: inherit; background: transparent; text-align: left; cursor: pointer;
  }
  .name { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-weight: 600; color: var(--text-1); }
  .meta { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .status { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 8px; margin-top: 2px; }
  .pill { font-size: 12px; }
  .menu-wrap { position: absolute; top: 4px; right: 4px; }
  .menu {
    position: absolute; top: calc(100% + 4px); right: 0; z-index: 6; min-width: 140px; padding: 4px;
    border: 1px solid var(--border-strong); border-radius: var(--radius-lg); background: var(--surface); box-shadow: var(--shadow-pop);
    animation: menu-in 180ms cubic-bezier(0.2, 0, 0, 1);
  }
  @keyframes menu-in { from { opacity: 0; transform: translateY(-4px); } to { opacity: 1; transform: none; } }
  .item {
    display: flex; align-items: center; gap: 8px; width: 100%; height: 36px; padding: 0 10px;
    border: 0; border-radius: var(--radius-md); background: transparent; color: var(--text-1); font-size: 13px; cursor: pointer;
  }
  .item:hover { background: var(--surface-raised); }
  .item.danger { color: var(--err-fg); }
  .item.danger:hover { background: var(--err-bg); }
</style>
