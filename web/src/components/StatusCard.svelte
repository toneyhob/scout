<script lang="ts">
  import { session as s } from '../lib/session.svelte'
  import { uitests as u } from '../lib/uitests.svelte'

  const text = $derived(
    s.state === 'connected' ? 'เชื่อมต่อแล้ว'
      : u.relaunching ? 'กำลังเปิดแอป…'
      : s.state === 'running' ? 'เปิดอยู่ แต่ยังไม่เชื่อมต่อ'
      : s.state === 'idle' ? 'ยังไม่ได้เปิด'
      : 'ยังไม่ได้เลือกแอป',
  )
  /** connected: green · running without SCOUT: amber · relaunching, idle, no app: neutral. */
  const tone = $derived(s.state === 'connected' ? 'ok' : s.state === 'running' && !u.relaunching ? 'warn' : 'neutral')
</script>

<div class="status {tone}" role="status" title={s.probe ? `pid ${s.probe.pid}` : undefined}>
  <div class="line">
    <span class="dot" aria-hidden="true"></span>
    <span class="text">{text}</span>
  </div>
  {#if s.probe}
    <div class="meta">{s.probe.appVersion} ({s.probe.appBuild})</div>
    <div class="meta">{s.platform ?? ''} {s.probe.osVersion}</div>
  {/if}
</div>

<style>
  .status { padding: 10px 12px; border-radius: var(--radius-lg); background: var(--surface-raised); color: var(--text-1); display: flex; flex-direction: column; gap: 2px; }
  .status.ok { background: var(--ok-bg); color: var(--ok-fg); }
  .status.warn { background: var(--warn-bg); color: var(--warn-fg); }
  .line { display: flex; align-items: center; gap: 8px; font-size: 13px; font-weight: 600; }
  /* The dot takes the card's text colour, so it keeps its contrast on every tone. */
  .dot { width: 8px; height: 8px; border-radius: 50%; flex: none; background: currentColor; }
  .meta { font-size: 12px; padding-left: 16px; font-variant-numeric: tabular-nums; }
</style>
