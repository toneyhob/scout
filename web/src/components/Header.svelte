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
      {#if s.probe}<span class="meta">· {s.probe.appVersion} ({s.probe.appBuild}) · tvOS {s.probe.osVersion}</span>{/if}
    </span>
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
  .meta { opacity: 0.75; }
  /* The dot marks the probe connection state; no glow, no pulse. */
  .dot { width: 6px; height: 6px; border-radius: 50%; background: var(--ink-400); }
  .dot.connected { background: var(--air); }
  .dot.running { background: #ffb020; }
  header .btn.primary { font-size: 14px; padding: 0 16px; }
</style>
