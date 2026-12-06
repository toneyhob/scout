<script lang="ts">
  import { session as s } from '../lib/session.svelte'
  import { uitests as u } from '../lib/uitests.svelte'

  // Booted simulators are the ones QA works on, so they get buttons; the rest stay in a list.
  const booted = $derived(s.supportedSims.filter((x) => x.state === 'Booted').reverse())
  const others = $derived(s.supportedSims.filter((x) => x.state !== 'Booted'))
  const runtimes = $derived([...new Set(others.map((x) => x.runtime))].sort().reverse())
  const selectedIsOther = $derived(!!s.sim && s.sim.state !== 'Booted')
  const status = $derived(
    s.state === 'connected' ? 'เชื่อมต่อแล้ว'
      : u.relaunching ? 'กำลังเปิดแอป…'
      : s.state === 'running' ? 'เปิดอยู่ แต่ยังไม่เชื่อมต่อ'
      : s.state === 'idle' ? 'ยังไม่ได้เปิด'
      : 'ยังไม่ได้เลือกแอป',
  )
</script>

<aside id="sidebar" aria-label="Simulator และแอป">
  <section class="card">
    <h2>Simulator</h2>
    {#each booted as d (d.udid)}
      <button class="sim" aria-pressed={d.udid === s.udid} onclick={() => (s.udid = d.udid)} disabled={s.busy}>
        <span class="sim-name">{d.name}</span>
        <span class="small muted">{d.runtime} · เปิดอยู่</span>
      </button>
    {:else}
      <p class="small muted">{#if !s.simsLoaded}กำลังโหลดรายการ simulator…{:else}ยังไม่มี simulator ที่เปิดอยู่ — เลือกจากรายการด้านล่าง SCOUT จะเปิดให้ตอนกดเปิดแอป{/if}</p>
    {/each}
    <label class="small muted" for="other-sim">Simulator อื่น (ปิดอยู่)</label>
    <select id="other-sim" class="field" value={selectedIsOther ? s.udid : ''} disabled={s.busy}
            onchange={(e) => { const v = e.currentTarget.value; if (v) s.udid = v }}>
      <option value="">เลือก…</option>
      {#each runtimes as rt}
        <optgroup label={rt}>
          {#each others.filter((x) => x.runtime === rt) as d (d.udid)}
            <option value={d.udid}>{d.name} · {rt}</option>
          {/each}
        </optgroup>
      {/each}
    </select>
  </section>

  <section class="card">
    <h2>แอป</h2>
    <select class="field" bind:value={s.choice} disabled={s.busy} aria-label="แอปที่จะเปิด">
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
    <label class="check"><input type="checkbox" bind:checked={s.clearOnLaunch} /> ล้างรายการ Network และ Firebase เมื่อเปิดใหม่</label>
    <label class="check" title="เปิดแอปด้วย -FIRAnalyticsDebugEnabled: event ขึ้นใน Firebase DebugView จริง และ SCOUT เห็น event อัตโนมัติ (session_start, user_engagement) ด้วย · ไม่ติ๊ก = เปิดด้วย -FIRDebugDisabled เพื่อปิด debug mode ที่ SDK จำไว้จากรอบก่อน">
      <input type="checkbox" bind:checked={s.firebaseDebug} /> เปิด Firebase DebugView
    </label>
    <div class="launch">
      <div class="status" role="status" title={s.probe ? `pid ${s.probe.pid}` : undefined}>
        <span class="dot {u.relaunching ? 'idle' : s.state}" aria-hidden="true"></span>
        <span>{status}</span>
      </div>
      {#if s.probe}
        <div class="small muted">{s.probe.appVersion} ({s.probe.appBuild}) · {s.platform ?? ''} {s.probe.osVersion}</div>
      {/if}
      <button class="btn primary" onclick={() => s.launch()} disabled={s.busy || !s.udid || !s.choice}>{s.launchLabel}</button>
    </div>
  </section>

  <section class="card">
    <h2>ใช้งานแอปใน Simulator.app</h2>
    {#if s.platform === 'iOS'}
      <p class="small muted">ยังไม่มี live mirror — ใช้หน้าต่าง Simulator.app ตรงๆ คลิก = แตะ, ลาก = ปัด, ⌘⇧H = Home</p>
    {:else}
      <p class="small muted">ยังไม่มี live mirror — ใช้หน้าต่าง Simulator.app ตรงๆ ปุ่มลูกศรบนคีย์บอร์ด = รีโมท, Enter = เลือก, Esc = ย้อนกลับ</p>
    {/if}
  </section>
</aside>

<style>
  /* Fixed width so the cards keep their layout while the wrapper's width animates (no text reflow). */
  aside { width: 280px; display: flex; flex-direction: column; gap: 16px; }
  section { padding: 16px; display: flex; flex-direction: column; gap: 10px; }
  p { margin: 0; }
  .sim {
    text-align: left;
    padding: 10px 12px;
    border-radius: var(--radius-lg);
    border: 1px solid var(--ink-200);
    background: var(--surface);
    display: flex;
    flex-direction: column;
    gap: 2px;
    cursor: pointer;
  }
  .sim:hover:not([aria-pressed='true']) { border-color: var(--ink-300); background: var(--ink-050); }
  .sim[aria-pressed='true'] { border-color: var(--brand-blue); background: var(--accent-soft); }
  .sim-name { font-weight: 600; }
  .id { word-break: break-all; }
  .check { display: flex; align-items: center; gap: 8px; font-size: 13px; color: var(--fg-2); min-height: 28px; cursor: pointer; }
  .check input { width: 16px; height: 16px; accent-color: var(--brand-blue); margin: 0; }
  label[for] { margin-top: 2px; }
  .launch { display: flex; flex-direction: column; gap: 8px; margin-top: 4px; padding-top: 12px; border-top: 1px solid var(--ink-200); }
  .launch .btn { width: 100%; }
  .status { display: flex; align-items: center; gap: 8px; font-size: 13px; font-weight: 500; color: var(--fg-2); }
  /* The dot marks the probe connection state, always next to its text; no glow, no pulse. */
  .dot { width: 8px; height: 8px; border-radius: 50%; flex: none; background: var(--ink-300); }
  .dot.connected { background: var(--dot-connected); }
  .dot.running { background: var(--dot-running); }
  /* When the sidebar wraps above the inspector (Simulator.app beside a half-width browser),
     lay the cards side by side so Network stays near the top. */
  @media (max-width: 900px) {
    aside { width: auto; flex-direction: row; flex-wrap: wrap; align-items: flex-start; }
    section { flex: 1 1 240px; }
  }
</style>
