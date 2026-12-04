<script lang="ts">
  import { session as s } from '../lib/session.svelte'

  const label = $derived(
    s.state === 'connected' ? 'แอปเชื่อมต่อแล้ว'
      : s.state === 'running' ? 'แอปยังไม่เชื่อมต่อ'
      : s.state === 'idle' ? 'แอปยังไม่ได้เปิด'
      : 'ยังไม่ได้เลือกแอป',
  )
</script>

<header>
  <div class="brand">
    <button class="toggle" onclick={() => (s.sidebarOpen = !s.sidebarOpen)} aria-expanded={s.sidebarOpen}
            aria-controls="sidebar" title={s.sidebarOpen ? 'ซ่อนแผง Simulator / แอป' : 'แสดงแผง Simulator / แอป'}>
      <svg width="18" height="18" viewBox="0 0 18 18" aria-hidden="true">
        <rect x="1.5" y="2.5" width="15" height="13" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.5" />
        <path d="M6.5 3v12" stroke="currentColor" stroke-width="1.5" />
        {#if s.sidebarOpen}<rect x="2.5" y="3.5" width="3.5" height="11" rx="1" fill="currentColor" opacity="0.55" />{/if}
      </svg>
    </button>
    <svg width="28" height="28" viewBox="0 0 28 28" aria-hidden="true">
      <rect width="28" height="28" rx="8" fill="#1737C8" />
      <circle cx="13" cy="13" r="6" stroke="#FFFFFF" stroke-width="2" fill="none" />
      <path d="M17.5 17.5 L22 22" stroke="#FFFFFF" stroke-width="2.4" stroke-linecap="round" />
    </svg>
    <span class="name">SCOUT</span>
    <span class="tagline">Scenario Capture, Observation &amp; UI Testing</span>
    <span class="conn" role="status" title={s.probe ? `pid ${s.probe.pid}` : undefined}>
      <span class="dot {s.state}" aria-hidden="true"></span>
      {label}
      {#if s.probe}<span class="meta">· {s.probe.appVersion} ({s.probe.appBuild}) · {s.platform ?? ''} {s.probe.osVersion}</span>{/if}
    </span>
    {#if !s.sidebarOpen && s.sim}
      <!-- the sidebar is hidden, so say which simulator and app the launch button acts on -->
      <span class="target">{s.sim.name} · {s.sim.runtime}{s.bundleId ? ` · ${s.app?.name ?? s.bundleId}` : ''}</span>
    {/if}
  </div>
  <button class="btn primary" onclick={() => s.launch()} disabled={s.busy || !s.udid || !s.choice}>{s.launchLabel}</button>
</header>

<style>
  header {
    background: var(--night-blue);
    color: #fff;
    padding: 12px 20px;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px 20px;
  }
  .brand { display: flex; align-items: center; gap: 10px; flex-grow: 1; flex-wrap: wrap; min-width: 0; }
  .name { font-size: 18px; font-weight: 600; letter-spacing: -0.01em; }
  .tagline { font-size: 12px; opacity: 0.75; }
  .conn {
    font-size: 12px;
    padding: 4px 10px;
    border-radius: 999px;
    background: rgba(255, 255, 255, 0.12);
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .meta, .target { opacity: 0.75; }
  .target { font-size: 12px; }
  .toggle {
    width: 36px;
    height: 36px;
    display: grid;
    place-items: center;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    color: #fff;
    cursor: pointer;
  }
  .toggle:hover { background: rgba(255, 255, 255, 0.12); }
  /* The dot marks the probe connection state; no glow, no pulse. */
  .dot { width: 6px; height: 6px; border-radius: 50%; background: var(--ink-400); }
  .dot.connected { background: var(--air); }
  .dot.running { background: #ffb020; }
  header .btn.primary { font-size: 14px; padding: 0 16px; }
</style>
