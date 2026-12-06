<script lang="ts">
  import { api } from '../lib/api'
  import { ANA_CAPACITY, ana } from '../lib/ana.svelte'
  import { highlightBody, time } from '../lib/format'
  import type { AnaEvent } from '../lib/types'

  let { udid, bundleId }: { udid: string; bundleId: string } = $props()

  /** Show only this event name; null = every event. Clicking the selected name again clears it. */
  let nameFilter = $state<string | null>(null)
  let search = $state('')
  let selectedId = $state<number | null>(null)
  let copied = $state(false)

  $effect(() => { udid; bundleId; nameFilter = null; selectedId = null })

  const base = $derived.by(() => {
    ana.version
    return ana.events.filter((e) => e.udid === udid && (!bundleId || e.bundleId === bundleId))
  })
  const user = $derived(ana.states.find((s) => s.udid === udid && s.bundleId === bundleId))
  const events = $derived(base.filter((e) => e.kind === 'event'))
  const names = $derived.by(() => {
    const m = new Map<string, number>()
    for (const e of events) m.set(e.name ?? '', (m.get(e.name ?? '') ?? 0) + 1)
    return [...m].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
  })

  function text(v: unknown): string {
    return typeof v === 'string' ? v : JSON.stringify(v)
  }

  /** Firebase adds ga_* and _* params itself; the app's own params are what QA checks. */
  const own = (k: string) => !k.startsWith('ga_') && !k.startsWith('_')

  function summary(e: AnaEvent): string {
    return Object.entries(e.params ?? {})
      .filter(([k]) => own(k))
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([k, v]) => `${k}=${text(v)}`)
      .join('  ')
  }

  function matches(e: AnaEvent): boolean {
    if (e.kind === 'reset') return nameFilter == null && !search
    if (nameFilter != null && e.name !== nameFilter) return false
    if (search) {
      const q = search.toLowerCase()
      if (!`${e.name} ${JSON.stringify(e.params ?? {})}`.toLowerCase().includes(q)) return false
    }
    return true
  }

  /** Newest on top, as in Firebase DebugView. Sorted by event time: debug-log events
      come a little later than hook events logged at the same moment. */
  const visible = $derived(base.filter(matches).sort((a, b) => b.ts - a.ts || b.id - a.id))
  const visibleCount = $derived(visible.filter((e) => e.kind === 'event').length)
  const selected = $derived(base.find((e) => e.id === selectedId))

  /** Events that arrived in the last few seconds get a short highlight when their row appears. */
  const isFresh = (e: AnaEvent) => Date.now() / 1000 - e.ts < 3 && e.id > ana.seenUpTo

  const emptyText = $derived(
    !udid || !bundleId ? 'เลือก simulator และแอปทางซ้าย แล้วกด "เปิดแอปผ่าน SCOUT"'
      : events.length === 0 ? 'ยังไม่มี event — เปิดแอปผ่าน SCOUT แล้วใช้งานแอปใน Simulator'
      : 'ไม่มี event ที่ตรงกับตัวกรอง',
  )

  async function clear() {
    selectedId = null
    await api.clearAnalytics(udid)
  }

  function exportJson() {
    const data = {
      app: bundleId,
      udid,
      exportedAt: new Date().toISOString(),
      user: user ? { userId: user.userId ?? null, userProperties: user.userProps, defaultParams: user.defaultParams ?? null } : null,
      events: visible.slice().reverse().map((e) => e.kind === 'reset'
        ? { time: new Date(e.ts * 1000).toISOString(), reset: true }
        : { time: new Date(e.ts * 1000).toISOString(), name: e.name, params: e.params ?? {}, source: e.source }),
    }
    const a = document.createElement('a')
    a.href = URL.createObjectURL(new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' }))
    a.download = `scout-firebase-${bundleId || 'app'}-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '')}.json`
    a.click()
    URL.revokeObjectURL(a.href)
  }

  async function copyParams() {
    if (!selected) return
    await navigator.clipboard.writeText(JSON.stringify({ name: selected.name, params: selected.params ?? {} }, null, 2))
    copied = true
    setTimeout(() => (copied = false), 1500)
  }
</script>

<div class="toolbar">
  <label for="fq" class="small muted">ค้นหา</label>
  <input id="fq" class="field grow" type="search" placeholder="ชื่อ event หรือค่า param เช่น content_id" bind:value={search} />
  <button class="btn" onclick={clear} disabled={!base.length}>ล้าง</button>
  <button class="btn" onclick={exportJson} disabled={!visibleCount} title="Export event ตามตัวกรองปัจจุบัน พร้อม User ID และ user properties">
    Export JSON ({visibleCount})
  </button>
</div>

<div class="split">
  <aside class="side">
    <div class="names" role="group" aria-label="กรองตามชื่อ event">
      <span class="small muted cap">Events · กดเพื่อดูเฉพาะ event นั้น</span>
      {#if names.length}
        <button class="name" aria-pressed={nameFilter == null} onclick={() => (nameFilter = null)}>
          <span class="label">ทุก event</span><span class="muted">{events.length}</span>
        </button>
      {/if}
      {#each names as [name, n] (name)}
        <button class="name mono" aria-pressed={nameFilter === name} onclick={() => (nameFilter = nameFilter === name ? null : name)} title={name}>
          <span class="label">{name}</span><span class="muted">{n}</span>
        </button>
      {:else}
        <span class="small muted cap">ยังไม่มี event</span>
      {/each}
    </div>

    <section class="user" aria-label="ข้อมูลผู้ใช้ที่แอปตั้งให้ Firebase">
      <h3>User ID</h3>
      <p class="mono val">{user?.userId ?? '—'}</p>
      <h3>User properties</h3>
      {#if user && Object.keys(user.userProps).length}
        <div class="kv mono">
          {#each Object.entries(user.userProps).sort(([a], [b]) => a.localeCompare(b)) as [k, v]}<span class="k">{k}</span><span>{v}</span>{/each}
        </div>
      {:else}
        <p class="small muted val">ยังไม่มี</p>
      {/if}
      {#if user?.defaultParams && Object.keys(user.defaultParams).length}
        <h3>Default params</h3>
        <div class="kv mono">
          {#each Object.entries(user.defaultParams).sort(([a], [b]) => a.localeCompare(b)) as [k, v]}<span class="k">{k}</span><span>{text(v)}</span>{/each}
        </div>
      {/if}
      <p class="small muted val">ค่าล่าสุดที่แอปตั้งไว้ตั้งแต่ SCOUT เริ่มทำงาน</p>
    </section>
  </aside>

  <div class="main">
    <div class="list">
      <div class="row head" role="row">
        <span role="columnheader">Time</span><span role="columnheader">Event</span><span role="columnheader">Params</span>
      </div>
      <div class="rows" class:compact={selected != null} role="grid" aria-rowcount={visible.length} aria-label="Firebase events ล่าสุดอยู่บน">
        {#each visible as e (e.id)}
          {#if e.kind === 'reset'}
            <div class="sep" role="row"><span class="rule short"></span>resetAnalyticsData — แอปล้างข้อมูล analytics (เช่น ออกจากระบบ)<span class="rule"></span></div>
          {:else}
            <!-- svelte-ignore a11y_click_events_have_key_events -->
            <div class="row item" class:selected={e.id === selectedId} class:fresh={isFresh(e)} role="row" tabindex="-1"
                 aria-selected={e.id === selectedId} onclick={() => (selectedId = selectedId === e.id ? null : e.id)}>
              <span class="mono ts">{time(e.ts)}</span>
              <span class="mono ev">{e.name}{#if e.source === 'debug-log'}<span class="auto" title="event อัตโนมัติของ Firebase SDK อ่านจาก debug log">อัตโนมัติ</span>{/if}</span>
              <span class="mono params">{summary(e)}</span>
            </div>
          {/if}
        {:else}
          <p class="empty muted">{emptyText}</p>
        {/each}
      </div>
    </div>

    <span class="small muted">
      แสดง {visibleCount.toLocaleString()} จาก {events.length.toLocaleString()} event (เก็บล่าสุด {ANA_CAPACITY.toLocaleString()})
      {#if nameFilter}· เฉพาะ <span class="mono">{nameFilter}</span>{/if}
    </span>

    {#if selected}
      <section class="detail" aria-label="รายละเอียด event">
        <div class="top">
          <span class="mono title">{selected.name} <span class="muted">· {time(selected.ts)} · {selected.source === 'hook' ? 'แอปเรียก logEvent' : 'อัตโนมัติจาก debug log'}</span></span>
          <button class="btn sm primary" onclick={copyParams}>{copied ? 'คัดลอกแล้ว' : 'Copy JSON'}</button>
          <button class="btn sm" onclick={() => (selectedId = null)} aria-label="ปิดรายละเอียด">ปิด</button>
        </div>
        {#if Object.keys(selected.params ?? {}).length}
          <div class="kv mono pad">
            {#each Object.entries(selected.params ?? {}).sort(([a], [b]) => Number(!own(a)) - Number(!own(b)) || a.localeCompare(b)) as [k, v]}
              <span class="k" class:sdk={!own(k)}>{k}</span>
              {#if typeof v === 'object' && v !== null}<pre class="code">{@html highlightBody(JSON.stringify(v))}</pre>{:else}<span>{text(v)}</span>{/if}
            {/each}
          </div>
        {:else}
          <p class="pad small muted">event นี้ไม่มี params</p>
        {/if}
      </section>
    {/if}
  </div>
</div>

<p class="small muted foot">
  SCOUT เห็นสิ่งที่แอปส่งให้ Firebase SDK ยังไม่ได้ยืนยันว่าส่งถึง server — ดูการส่งจริงใน Firebase DebugView หรือแท็บ Network หมวด Analytics ·
  event อัตโนมัติ (session_start, user_engagement) จะขึ้นเมื่อติ๊ก "เปิด Firebase DebugView" ก่อนเปิดแอป
</p>

<style>
  .toolbar { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
  .grow { flex: 1 1 240px; }
  .split { display: flex; flex-wrap: wrap; gap: 12px; align-items: flex-start; }

  .side { flex: 1 1 210px; max-width: 300px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
  .names, .user { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); padding: 8px; }
  .names { max-height: 420px; overflow-y: auto; display: flex; flex-direction: column; gap: 2px; }
  .cap { padding: 4px 6px; }
  .name {
    display: flex; gap: 8px; align-items: center; min-height: 36px; padding: 0 8px;
    border: 0; border-radius: var(--radius-md); background: transparent; text-align: left; cursor: pointer;
  }
  .name:hover:not([aria-pressed='true']) { background: var(--ink-050); }
  .name[aria-pressed='true'] { background: var(--accent-soft); color: var(--brand-blue); font-weight: 600; }
  .label { flex-grow: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .user h3 { margin: 4px 6px 2px; font-size: 13.5px; font-weight: 700; color: var(--fg-2); }
  .val { margin: 0 6px 8px; word-break: break-all; }
  /* The column is narrow: key above value, so values keep the full width. */
  .user .kv { margin: 0 6px 8px; grid-template-columns: minmax(0, 1fr); }
  .user .kv > .k { border-bottom: 0; padding-bottom: 0; }
  .user .kv > span:not(.k) { padding-top: 2px; }

  .main { flex: 999 1 440px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
  .list { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); overflow: hidden; }
  .row {
    display: grid; grid-template-columns: 104px minmax(120px, 220px) minmax(0, 1fr);
    gap: 8px; align-items: center; padding: 0 12px; height: 32px; white-space: nowrap;
  }
  .row > span { overflow: hidden; text-overflow: ellipsis; }
  .head { background: var(--ink-050); font-size: 12px; font-weight: 600; color: var(--fg-3); border-bottom: 1px solid var(--ink-200); }
  .rows { overflow-y: auto; height: clamp(320px, calc(100vh - 400px), 720px); }
  .rows.compact { height: 320px; }
  .item { border-bottom: 1px solid var(--ink-100); color: var(--fg-1); cursor: pointer; }
  .item:hover { background: var(--ink-050); }
  .item.selected { background: var(--accent-soft); }
  /* New events flash once so QA sees what the last action logged; nothing moves. */
  .item.fresh { animation: fresh 2.4s ease-out; }
  @keyframes fresh { from { background: var(--flash); } to { background: transparent; } }
  @media (prefers-reduced-motion: reduce) { .item.fresh { animation: none; } }
  .ts { color: var(--fg-3); font-variant-numeric: tabular-nums; }
  .ev { color: var(--brand-blue); font-weight: 600; }
  .params { color: var(--fg-2); }
  .auto {
    margin-left: 6px; padding: 1px 6px; border-radius: var(--radius-sm);
    background: var(--ink-100); color: var(--fg-3); font-family: var(--font); font-weight: 500;
  }
  .sep {
    height: 32px; display: flex; align-items: center; gap: 8px; padding: 0 12px;
    background: var(--warn-bg); border-bottom: 1px solid var(--ink-200);
    font-size: 12px; font-weight: 600; color: var(--warn-fg);
  }
  .rule { flex: 1; border-top: 1px solid var(--rule-warn); }
  .rule.short { flex: 0 0 12px; }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }

  .detail { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); }
  .top { padding: 10px 12px; display: flex; gap: 8px; align-items: center; flex-wrap: wrap; border-bottom: 1px solid var(--ink-200); }
  .title { flex: 1 1 260px; word-break: break-all; font-weight: 600; }
  .title .muted { font-weight: 400; }
  .pad { padding: 12px; margin: 0; }
  .kv { display: grid; grid-template-columns: minmax(140px, max-content) minmax(0, 1fr); column-gap: 20px; }
  .kv > span, .kv > pre { word-break: break-all; min-width: 0; padding: 5px 0; border-bottom: 1px solid var(--ink-100); color: var(--fg-1); margin: 0; }
  .kv > .k { color: var(--brand-blue); font-weight: 500; }
  /* Params Firebase adds itself sort last and step back. */
  .kv > .k.sdk { color: var(--fg-3); font-weight: 400; }
  .code { font: 12px/1.5 var(--mono); white-space: pre-wrap; }
  .code :global(.j-key) { color: var(--brand-blue); font-weight: 500; }
  .code :global(.j-str) { color: var(--ok-fg); }
  .code :global(.j-lit) { color: var(--warn-fg); }
  .foot { margin: 0; }
  @media (max-width: 760px) { .side { max-width: none; } .names { max-height: 200px; } }
</style>
