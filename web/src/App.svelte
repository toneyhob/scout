<script lang="ts">
  import { t } from './lib/i18n'
  import { nav } from './lib/nav.svelte'
  import { net } from './lib/net.svelte'
  import { session as s } from './lib/session.svelte'
  import { uitests as u } from './lib/uitests.svelte'
  import Header from './components/Header.svelte'
  import LiveBanner from './components/LiveBanner.svelte'
  import FirebaseView from './components/FirebaseView.svelte'
  import StorageView from './components/StorageView.svelte'
  import NetworkView from './components/NetworkView.svelte'
  import UITestsView from './components/UITestsView.svelte'
  import Sidebar from './components/Sidebar.svelte'
  import { cubicOut } from 'svelte/easing'
  import { slide } from 'svelte/transition'

  const NARROW = '(max-width: 899.98px)'
  const narrowQuery = matchMedia(NARROW)
  let narrow = $state(narrowQuery.matches)
  $effect(() => {
    const on = () => (narrow = narrowQuery.matches)
    narrowQuery.addEventListener('change', on)
    return () => narrowQuery.removeEventListener('change', on)
  })

  /** Narrow: the panel sits above the content and folds up. Wide: it is always there, and its width animates between panel and rail (CSS).
      No motion with Reduce Motion on. */
  const foldMotion = () => ({
    axis: 'y' as const,
    duration: matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 220,
    easing: cubicOut,
  })

  net.connect()
</script>

<div class="page">
  <Header />

  <div class="layout">
    {#if !narrow || s.sidebarOpen}
      <div class="side" class:rail={!narrow && !s.sidebarOpen} transition:slide={foldMotion()}>
        <Sidebar rail={!narrow && !s.sidebarOpen} />
      </div>
    {/if}

    <main class="content">
      {#if !net.connected}
        <div class="note err banner" role="alert"><span>{t('common.hostDownBefore')} <span class="mono">scout run</span> {t('common.hostDownAfter')}</span></div>
      {/if}
      {#if s.error}
        <div class="note err banner" role="alert">
          <span>{t('common.launchFailed', { error: s.error })}</span>
          <button class="btn sm" onclick={() => (s.error = '')}>{t('common.close')}</button>
        </div>
      {/if}
      {#if s.state === 'running' && !u.relaunching}
        <div class="note warn lost">
          <span><strong>{t('common.notConnectedTitle')}</strong> {t('common.notConnectedBody')}</span>
          <button class="btn relaunch" onclick={() => s.launch()} disabled={s.busy}>{t(s.busy ? 'common.opening' : 'common.reopen')}</button>
        </div>
      {/if}
      <LiveBanner />

      <div class="body" id="tabpanel" role="tabpanel" aria-labelledby="tab-{nav.tab}">
        {#if nav.tab === 'network'}
          <NetworkView udid={s.udid} bundleId={s.bundleId} />
        {:else if nav.tab === 'firebase'}
          <FirebaseView udid={s.udid} bundleId={s.bundleId} />
        {:else if nav.tab === 'storage'}
          <StorageView udid={s.udid} bundleId={s.bundleId} />
        {:else}
          <UITestsView />
        {/if}
      </div>
    </main>
  </div>
</div>

<style>
  .page { height: 100dvh; display: grid; grid-template-columns: minmax(0, 1fr); grid-template-rows: auto minmax(0, 1fr); }
  .layout { display: flex; min-height: 0; }
  .side {
    flex: none;
    width: 240px;
    overflow: hidden auto;
    background: var(--surface);
    border-right: 1px solid var(--border);
    transition: width 220ms cubic-bezier(0.2, 0, 0, 1);
  }
  .side.rail { width: 48px; }
  /* Fills the height left by the top bar. Banners stay on top; the views below scroll inside `.body`. */
  .content { flex: 1 1 0; min-width: 0; min-height: 0; display: flex; flex-direction: column; gap: 12px; padding: 12px; }
  /* Same side edges as the views, which sit inside .body's 4 px padding. */
  .banner, .lost { margin: 0 4px; }
  .banner { flex: none; display: flex; gap: 12px; align-items: center; justify-content: space-between; }
  /* 4 px of the 16 px edge lives here, inside the scroll box, so focus rings (2 px + 2 px offset) aren't clipped. */
  .body { flex: 1 1 0; min-height: 0; overflow-y: auto; display: flex; flex-direction: column; gap: 12px; min-width: 0; padding: 4px; }
  .lost { flex: none; display: flex; gap: 12px; align-items: center; flex-wrap: wrap; }
  .lost span { flex: 1 1 260px; }
  .relaunch { border: 0; background: var(--warn-solid); color: var(--on-warn-solid); }
  .relaunch:hover:not(:disabled) { background: var(--warn-solid-hover); border: 0; }
  /* Narrow: panel above the content, and the page scrolls. */
  @media (max-width: 899.98px) {
    .layout { flex-direction: column; overflow-y: auto; }
    .side { width: auto; border-right: 0; border-bottom: 1px solid var(--border); overflow: visible; transition: none; }
    .content { flex: 1 0 480px; }
    .body { flex: 1 0 auto; overflow: visible; }
  }
</style>
