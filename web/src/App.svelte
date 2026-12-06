<script lang="ts">
  import { net } from './lib/net.svelte'
  import { session as s } from './lib/session.svelte'
  import { uitests as u } from './lib/uitests.svelte'
  import Header from './components/Header.svelte'
  import FirebaseView from './components/FirebaseView.svelte'
  import NetworkView from './components/NetworkView.svelte'
  import UITestsView from './components/UITestsView.svelte'
  import Sidebar from './components/Sidebar.svelte'
  import { cubicOut } from 'svelte/easing'
  import { slide } from 'svelte/transition'

  const NARROW = '(max-width: 900px)'
  /** Wide: the sidebar slides sideways and the inspector widens with it.
      Narrow: it sits above the inspector, so it folds up instead. No motion with Reduce Motion on. */
  const sidebarMotion = () => ({
    axis: matchMedia(NARROW).matches ? ('y' as const) : ('x' as const),
    duration: matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 220,
    easing: cubicOut,
  })

  const savedTab = localStorage.getItem('scout.tab')
  let tab = $state(savedTab === 'firebase' || savedTab === 'uitests' ? savedTab : 'network')
  $effect(() => localStorage.setItem('scout.tab', tab))

  net.connect()
</script>

<div class="page">
  <Header />

  {#if !net.connected}
    <div class="note err banner" role="alert"><span>ติดต่อ SCOUT Host ไม่ได้ — กำลังเชื่อมต่อใหม่ ตรวจว่า <span class="mono">scout run</span> ยังรันอยู่</span></div>
  {/if}
  {#if s.error}
    <div class="note err banner" role="alert">
      <span>เปิดแอปไม่สำเร็จ: {s.error}</span>
      <button class="btn sm" onclick={() => (s.error = '')}>ปิด</button>
    </div>
  {/if}

  <div class="layout">
    {#if s.sidebarOpen}
      <div class="side" transition:slide={sidebarMotion()}><Sidebar /></div>
    {/if}

    <section class="card inspector">
      <nav class="seg tabs" aria-label="Inspector">
        <button aria-pressed={tab === 'network'} onclick={() => (tab = 'network')}>Network</button>
        <button aria-pressed={tab === 'firebase'} onclick={() => (tab = 'firebase')}>Firebase Events</button>
        <button aria-pressed={tab === 'uitests'} onclick={() => (tab = 'uitests')}>UI Tests</button>
      </nav>

      <div class="body">
        {#if s.state === 'running' && !u.relaunching}
          <div class="note warn lost">
            <span><strong>แอปยังไม่เชื่อมต่อ</strong> — แอปถูกเปิดโดยไม่ผ่าน SCOUT ข้อมูล Network และ Firebase จะไม่ขึ้น</span>
            <button class="btn relaunch" onclick={() => s.launch()} disabled={s.busy}>{s.busy ? 'กำลังเปิด…' : 'เปิดแอปใหม่ผ่าน SCOUT'}</button>
          </div>
        {/if}
        {#if tab === 'network'}
          <NetworkView udid={s.udid} bundleId={s.bundleId} />
        {:else if tab === 'firebase'}
          <FirebaseView udid={s.udid} bundleId={s.bundleId} />
        {:else}
          <UITestsView />
        {/if}
      </div>
    </section>
  </div>
</div>

<style>
  .page { min-height: 100vh; display: flex; flex-direction: column; }
  .banner { margin: 16px 16px 0; display: flex; gap: 12px; align-items: center; justify-content: space-between; }
  .layout { display: flex; flex-wrap: wrap; gap: 16px 0; padding: 16px; align-items: flex-start; }
  /* The gap to the inspector is the wrapper's margin, so it shrinks with the slide
     instead of snapping away when the sidebar is removed. */
  .side { flex: 0 0 auto; margin-right: 16px; }
  @media (max-width: 900px) { .side { flex: 1 1 100%; margin-right: 0; } }
  .inspector { flex: 999 1 640px; min-width: 0; display: flex; flex-direction: column; }
  .tabs {
    border-radius: var(--radius-card) var(--radius-card) 0 0;
    border-bottom: 1px solid var(--ink-200);
    padding: 8px;
  }
  .tabs > button { height: 40px; padding: 0 16px; font-size: 14px; }
  .body { padding: 16px; display: flex; flex-direction: column; gap: 12px; min-width: 0; }
  .lost { display: flex; gap: 12px; align-items: center; flex-wrap: wrap; }
  .lost span { flex: 1 1 260px; }
  .relaunch { border: 0; background: var(--warn-solid); color: var(--on-warn-solid); }
  .relaunch:hover:not(:disabled) { background: var(--warn-solid-hover); border: 0; }
</style>
