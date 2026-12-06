<script lang="ts">
  import { session as s } from '../lib/session.svelte'
  import { connectionText } from '../lib/ui'
  import { uitests as u } from '../lib/uitests.svelte'
  import Icon from './Icon.svelte'
  import StatusCard from './StatusCard.svelte'

  /** Collapsed to the 48 px rail (wide screens only). */
  let { rail = false }: { rail?: boolean } = $props()

  // Booted simulators are the ones QA works on, so they come first.
  const booted = $derived(s.supportedSims.filter((x) => x.state === 'Booted').reverse())
  const others = $derived(s.supportedSims.filter((x) => x.state !== 'Booted'))
  const runtimes = $derived([...new Set(others.map((x) => x.runtime))].sort().reverse())
  const railStatus = $derived(connectionText(s.state, u.relaunching))

  let optionsOpen = $state(localStorage.getItem('scout.panel.options') === '1')
  let helpOpen = $state(localStorage.getItem('scout.panel.help') === '1')
  $effect(() => localStorage.setItem('scout.panel.options', optionsOpen ? '1' : '0'))
  $effect(() => localStorage.setItem('scout.panel.help', helpOpen ? '1' : '0'))
</script>

{#if rail}
  <aside id="sidebar" class="rail" aria-label="Simulator และแอป">
    <span class="dot {u.relaunching ? 'idle' : s.state}" role="img" aria-label={railStatus} title={railStatus}></span>
    <span class="rail-icon" aria-hidden="true"><Icon name="device-tv" size={20} /></span>
    <button class="icon-btn primary" onclick={() => s.launch()} disabled={s.busy || !s.udid || !s.choice}
            aria-label={s.launchLabel} title={s.launchLabel}>
      <Icon name="play" size={20} />
    </button>
    <button class="icon-btn" onclick={() => (s.sidebarOpen = true)} aria-label="แสดงแผง Simulator / แอป" title="แสดงแผง Simulator / แอป">
      <Icon name="sidebar-expand" size={20} />
    </button>
  </aside>
{:else}
  <aside id="sidebar" aria-label="Simulator และแอป">
    <StatusCard />

    <div class="group">
      <label for="sim">Simulator</label>
      <select id="sim" class="field" value={s.udid} disabled={s.busy}
              onchange={(e) => { const v = e.currentTarget.value; if (v) s.udid = v }}>
        {#if !s.sim}<option value="">เลือก…</option>{/if}
        {#if booted.length}
          <optgroup label="เปิดอยู่">
            {#each booted as d (d.udid)}
              <option value={d.udid}>{d.name} · {d.runtime}</option>
            {/each}
          </optgroup>
        {/if}
        {#each runtimes as rt}
          <optgroup label={rt}>
            {#each others.filter((x) => x.runtime === rt) as d (d.udid)}
              <option value={d.udid}>{d.name} · {rt}</option>
            {/each}
          </optgroup>
        {/each}
      </select>
      {#if !booted.length}
        <p class="small muted">{#if !s.simsLoaded}กำลังโหลดรายการ simulator…{:else}ยังไม่มี simulator ที่เปิดอยู่ — เลือกจากรายการ SCOUT จะเปิดให้ตอนกดเปิดแอป{/if}</p>
      {/if}
    </div>

    <div class="group">
      <label for="app">แอป</label>
      <select id="app" class="field" bind:value={s.choice} disabled={s.busy}>
        <option value="" disabled>เลือกแอป</option>
        {#if s.choice.startsWith('app:') && !s.app}
          <!-- keeps the remembered app visible while the installed list loads -->
          <option value={s.choice}>{s.bundleId}</option>
        {/if}
        {#if s.apps.length}
          <optgroup label="ติดตั้งอยู่ใน simulator นี้">
            {#each s.apps as a (a.bundleId)}
              <option value={`app:${a.bundleId}`}>{a.name} {a.version}</option>
            {/each}
          </optgroup>
        {/if}
        {#if s.simBuilds.length}
          <optgroup label="ติดตั้งจาก build ในเครื่อง">
            {#each s.simBuilds as b (b.path)}
              <option value={`build:${b.path}`}>{b.configuration.replace(/-(appletv|iphone)simulator$/, '')} {b.version} ({b.build})</option>
            {/each}
          </optgroup>
        {/if}
      </select>
      {#if s.bundleId}
        <div class="mono muted id">{s.bundleId}</div>
      {/if}
      {#if s.build}
        <div class="small muted id">จะติดตั้งจาก {s.build.path}</div>
      {/if}
    </div>

    <button class="btn primary launch" onclick={() => s.launch()} disabled={s.busy || !s.udid || !s.choice}>{s.launchLabel}</button>

    <details bind:open={optionsOpen}>
      <summary><span class="chev"><Icon name="chevron-down" /></span>ตัวเลือกการเปิด</summary>
      <label class="check"><input type="checkbox" bind:checked={s.clearOnLaunch} /> ล้างรายการ Network และ Firebase เมื่อเปิดใหม่</label>
      <label class="check" title="เปิดแอปด้วย -FIRAnalyticsDebugEnabled: event ขึ้นใน Firebase DebugView จริง และ SCOUT เห็น event อัตโนมัติ (session_start, user_engagement) ด้วย · ไม่ติ๊ก = เปิดด้วย -FIRDebugDisabled เพื่อปิด debug mode ที่ SDK จำไว้จากรอบก่อน">
        <input type="checkbox" bind:checked={s.firebaseDebug} /> เปิด Firebase DebugView
      </label>
    </details>

    <details bind:open={helpOpen}>
      <summary><span class="chev"><Icon name="chevron-down" /></span>วิธีใช้ Simulator.app</summary>
      {#if s.platform === 'iOS'}
        <p class="small muted">ยังไม่มี live mirror — ใช้หน้าต่าง Simulator.app ตรงๆ คลิก = แตะ, ลาก = ปัด, ⌘⇧H = Home</p>
      {:else}
        <p class="small muted">ยังไม่มี live mirror — ใช้หน้าต่าง Simulator.app ตรงๆ ปุ่มลูกศรบนคีย์บอร์ด = รีโมท, Enter = เลือก, Esc = ย้อนกลับ</p>
      {/if}
    </details>
  </aside>
{/if}

<style>
  aside { display: flex; flex-direction: column; gap: 14px; padding: 12px; }
  aside:not(.rail) { width: 240px; }
  p { margin: 0; }
  .group { display: flex; flex-direction: column; gap: 6px; }
  .group label { font-size: 13px; font-weight: 600; color: var(--text-2); }
  .id { word-break: break-all; }
  .launch { width: 100%; }
  details { border-top: 1px solid var(--border); padding-top: 10px; }
  summary { font-size: 13px; font-weight: 500; color: var(--text-2); cursor: pointer; min-height: 28px; display: flex; align-items: center; gap: 6px; list-style: none; }
  summary::-webkit-details-marker { display: none; }
  summary:hover { color: var(--text-1); }
  /* A flex summary loses the native triangle; the chevron points right when closed and down when open. */
  .chev { flex: none; display: grid; transform: rotate(-90deg); transition: transform 180ms cubic-bezier(0.2, 0, 0, 1); }
  details[open] > summary .chev { transform: none; }
  details > :global(*:not(summary)) { margin-top: 8px; }
  .check { display: flex; align-items: center; gap: 8px; font-size: 13px; color: var(--fg-2); min-height: 28px; cursor: pointer; }
  .check input { width: 16px; height: 16px; accent-color: var(--accent); margin: 0; }
  .rail { width: 48px; align-items: center; padding: 12px 0; gap: 12px; }
  .rail-icon { display: grid; color: var(--text-2); }
  /* The dot marks the probe connection state; its text is the tooltip and accessible name. */
  .dot { width: 10px; height: 10px; border-radius: 50%; flex: none; background: var(--text-3); margin: 13px 0; }
  .dot.connected { background: var(--dot-connected); }
  .dot.running { background: var(--dot-running); }
  /* When the panel stacks above the content, lay its parts out in columns so the content stays near the top. */
  @media (max-width: 899.98px) {
    aside:not(.rail) { width: auto; display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); align-items: start; }
    details { border-top: 0; padding-top: 0; }
  }
</style>
