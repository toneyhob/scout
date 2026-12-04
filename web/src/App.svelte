<script lang="ts">
  import { net } from './lib/net.svelte'
  import { session as s } from './lib/session.svelte'
  import Header from './components/Header.svelte'
  import NetworkView from './components/NetworkView.svelte'
  import Sidebar from './components/Sidebar.svelte'

  net.connect()
</script>

<div class="page">
  <Header />

  {#if !net.connected}
    <div class="note err banner" role="alert">ติดต่อ SCOUT Host ไม่ได้ — กำลังเชื่อมต่อใหม่ ตรวจว่า <span class="mono">scout-host serve</span> ยังรันอยู่</div>
  {/if}
  {#if s.error}
    <div class="note err banner" role="alert">
      <span>เปิดแอปไม่สำเร็จ: {s.error}</span>
      <button class="btn sm" onclick={() => (s.error = '')}>ปิด</button>
    </div>
  {/if}

  <div class="layout">
    {#if s.sidebarOpen}<Sidebar />{/if}

    <section class="card inspector">
      <nav class="seg tabs" aria-label="Inspector">
        <button aria-pressed="true">Network</button>
        <button disabled title="อยู่ในแผน Phase 1 — ยังไม่ได้ทำ">Firebase Events · เร็วๆ นี้</button>
        <button disabled title="อยู่ในแผน Phase 1 — ยังไม่ได้ทำ">Snapshots · เร็วๆ นี้</button>
      </nav>

      <div class="body">
        {#if s.state === 'running'}
          <div class="note warn lost">
            <span><strong>แอปยังไม่เชื่อมต่อ</strong> — แอปถูกเปิดโดยไม่ผ่าน SCOUT ข้อมูล Network จะไม่ขึ้น</span>
            <button class="btn relaunch" onclick={() => s.launch()} disabled={s.busy}>{s.busy ? 'กำลังเปิด…' : 'เปิดแอปใหม่ผ่าน SCOUT'}</button>
          </div>
        {/if}
        <NetworkView udid={s.udid} bundleId={s.bundleId} />
      </div>
    </section>
  </div>
</div>

<style>
  .page { min-height: 100vh; display: flex; flex-direction: column; }
  .banner { margin: 16px 16px 0; display: flex; gap: 12px; align-items: center; justify-content: space-between; }
  .layout { display: flex; flex-wrap: wrap; gap: 16px; padding: 16px; align-items: flex-start; }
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
  .relaunch { border: 0; background: var(--warn-fg); color: #fff; }
  .relaunch:hover:not(:disabled) { background: #5e3900; border: 0; }
</style>
