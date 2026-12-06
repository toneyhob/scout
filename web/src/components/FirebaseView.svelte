<script lang="ts">
  import { tick } from 'svelte'
  import { api } from '../lib/api'
  import { ANA_CAPACITY, ana } from '../lib/ana.svelte'
  import { highlightBody, time } from '../lib/format'
  import type { AnaEvent } from '../lib/types'
  import { COLS_DOCK_MIN } from '../lib/ui'
  import Icon from './Icon.svelte'

  let { udid, bundleId }: { udid: string; bundleId: string } = $props()

  /** Show only this event name; null = every event. Clicking the selected name again clears it. */
  let nameFilter = $state<string | null>(null)
  let search = $state('')
  let selectedId = $state<number | null>(null)
  let copied = $state(false)
  let infoOpen = $state(false)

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

  /** The view's width, as the `cols` container query in app.css reads it. Below COLS_DOCK_MIN the detail covers
      the list; move focus into it so keyboard users are not left behind it. */
  let view = $state<DOMRectReadOnly>()
  const narrow = $derived((view?.width ?? 0) < COLS_DOCK_MIN)
  $effect(() => {
    if (selected != null && narrow) {
      tick().then(() => document.querySelector<HTMLElement>('.col-detail .close-btn')?.focus())
    }
  })

  function onwindowkey(e: KeyboardEvent) {
    if (e.key !== 'Escape' || !infoOpen) return
    infoOpen = false
    // The button exists twice (names column, count line); one is hidden at the current width.
    const buttons = [...document.querySelectorAll<HTMLElement>('.info-wrap > button')]
    buttons.find((b) => b.offsetParent)?.focus()
  }
  function onwindowpointer(e: Event) {
    if (infoOpen && !(e.target as Element).closest('.info-wrap')) infoOpen = false
  }

  /** Arrow keys move the selection through the events, as in the Network list. */
  function onlistkey(e: KeyboardEvent) {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return
    // Under the narrow detail overlay the list is inert; it must not change the selection.
    if ((e.currentTarget as HTMLElement).closest('[inert]')) return
    e.preventDefault()
    const evs = visible.filter((r) => r.kind === 'event')
    const i = evs.findIndex((r) => r.id === selectedId)
    const next = evs[Math.min(evs.length - 1, Math.max(0, i + (e.key === 'ArrowDown' ? 1 : -1)))]
    if (!next) return
    selectedId = next.id
    tick().then(() => document.querySelector<HTMLElement>('.rows .item.selected')?.scrollIntoView({ block: 'nearest' }))
  }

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

<svelte:window onkeydown={onwindowkey} onpointerdown={onwindowpointer} />

{#snippet info()}
  <span class="info-wrap">
    <button class="icon-btn" aria-label="ข้อมูลการดักจับ" title="ข้อมูลการดักจับ" aria-expanded={infoOpen} onclick={() => (infoOpen = !infoOpen)}>
      <Icon name="info" size={20} />
    </button>
    {#if infoOpen}
      <div class="popover" role="note">
        SCOUT เห็นสิ่งที่แอปส่งให้ Firebase SDK ยังไม่ได้ยืนยันว่าส่งถึง server — ดูการส่งจริงใน Firebase DebugView หรือแท็บ Network หมวด Analytics ·
        event อัตโนมัติ (session_start, user_engagement) จะขึ้นเมื่อติ๊ก "เปิด Firebase DebugView" ก่อนเปิดแอป
      </div>
    {/if}
  </span>
{/snippet}

{#snippet userInfo()}
  <details class="user">
    <summary>ข้อมูลผู้ใช้ที่แอปตั้งให้ Firebase</summary>
    <div class="user-body">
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
    </div>
  </details>
{/snippet}

<div class="fb cols-area" bind:contentRect={view}>
  <div class="tbar">
    <select class="field only-narrow side-select" aria-label="กรองตามชื่อ event" value={nameFilter == null ? '' : `n:${nameFilter}`}
            onchange={(e) => { const v = e.currentTarget.value; nameFilter = v ? v.slice(2) : null }}>
      <option value="">ทุก event ({events.length})</option>
      {#each names as [name, n] (name)}<option value="n:{name}">{name || '(ไม่มีชื่อ)'} ({n})</option>{/each}
    </select>
    <label class="search">
      <Icon name="search" size={16} />
      <input class="field" type="search" placeholder="ชื่อ event หรือค่า param เช่น content_id" aria-label="ค้นหา" bind:value={search} />
    </label>
    <span class="tool-gap">
      <button class="tool" onclick={clear} disabled={!base.length} aria-label="ล้าง" title="ล้าง"><Icon name="trash" size={20} /></button>
      <button class="tool" onclick={exportJson} disabled={!visibleCount}
              aria-label={`Export JSON (${visibleCount})`} title={`Export JSON (${visibleCount}) — event ตามตัวกรองปัจจุบัน พร้อม User ID และ user properties`}>
        <Icon name="download" size={20} />
      </button>
    </span>
  </div>

  <div class="cols">
    <div class="col-side">
      <div class="side-scroll" role="group" aria-label="กรองตามชื่อ event">
        <span class="small muted names-head">Events · กดเพื่อดูเฉพาะ event นั้น</span>
        {#if names.length}
          <button class="name" aria-pressed={nameFilter == null} onclick={() => (nameFilter = null)}>
            <span class="label">ทุก event</span><span class="n">{events.length}</span>
          </button>
        {/if}
        {#each names as [name, n] (name)}
          <button class="name mono" aria-pressed={nameFilter === name} onclick={() => (nameFilter = nameFilter === name ? null : name)} title={name}>
            <span class="label">{name}</span><span class="n">{n}</span>
          </button>
        {:else}
          <span class="small muted names-head">ยังไม่มี event</span>
        {/each}
      </div>
      <div class="user-wrap">{@render userInfo()}</div>
      <div class="side-foot">{@render info()}</div>
    </div>

    <div class="col-main" inert={narrow && selected != null}>
      <div class="list" class:compact={selected != null}>
        <div class="row head" role="row">
          <span role="columnheader">Time</span><span role="columnheader">Event</span><span role="columnheader" class="params">Params</span>
        </div>
        <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
        <div class="rows" role="grid" tabindex="0" onkeydown={onlistkey} aria-rowcount={visible.length}
             aria-label="Firebase events ล่าสุดอยู่บน — ใช้ลูกศรขึ้นลงเพื่อเลือก">
          {#each visible as e (e.id)}
            {#if e.kind === 'reset'}
              <div class="sep" role="row" title="resetAnalyticsData — แอปล้างข้อมูล analytics (เช่น ออกจากระบบ)"><span class="rule short"></span>resetAnalyticsData — แอปล้างข้อมูล analytics (เช่น ออกจากระบบ)<span class="rule"></span></div>
            {:else}
              {@const params = summary(e)}
              <!-- svelte-ignore a11y_click_events_have_key_events -->
              <div class="row item" class:selected={e.id === selectedId} class:fresh={isFresh(e)} role="row" tabindex="-1"
                   aria-selected={e.id === selectedId} onclick={() => (selectedId = selectedId === e.id ? null : e.id)}>
                <span class="mono ts">{time(e.ts)}</span>
                <span class="mono ev" title={e.name}>{e.name}{#if e.source === 'debug-log'}<span class="auto" title="event อัตโนมัติของ Firebase SDK อ่านจาก debug log">อัตโนมัติ</span>{/if}</span>
                <span class="mono params" title={params}>{params}</span>
              </div>
            {/if}
          {:else}
            <p class="empty muted">{emptyText}</p>
          {/each}
        </div>
      </div>

      <div class="user-narrow only-narrow">{@render userInfo()}</div>
      <div class="count small muted">
        <span class="only-narrow">{@render info()}</span>
        <span>
          แสดง {visibleCount.toLocaleString()} จาก {events.length.toLocaleString()} event (เก็บล่าสุด {ANA_CAPACITY.toLocaleString()})
          {#if nameFilter}· เฉพาะ <span class="mono">{nameFilter}</span>{/if}
        </span>
      </div>
    </div>

    {#if selected}
      <div class="col-detail">
        <section class="detail" aria-label="รายละเอียด event">
          <div class="top">
            <span class="mono title" title={selected.name}>{selected.name}</span>
            <button class="icon-btn close-btn" onclick={() => (selectedId = null)} aria-label="ปิดรายละเอียด" title="ปิดรายละเอียด"><Icon name="x" size={20} /></button>
          </div>
          <div class="acts">
            <span class="small muted meta">{time(selected.ts)} · {selected.source === 'hook' ? 'แอปเรียก logEvent' : 'อัตโนมัติจาก debug log'}</span>
            <button class="btn sm primary" onclick={copyParams}>{copied ? 'คัดลอกแล้ว' : 'Copy JSON'}</button>
          </div>
          <div class="scroll">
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
          </div>
        </section>
      </div>
    {/if}
  </div>
</div>

<style>
  .fb { flex: 1 1 0; min-height: 480px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }

  .side-scroll { flex: 1 1 0; min-height: 0; overflow-y: auto; padding: 8px; display: flex; flex-direction: column; gap: 2px; }
  .side-foot { flex: none; padding: 4px 8px; border-top: 1px solid var(--border); }
  .user-wrap { flex: 0 1 auto; max-height: 55%; overflow-y: auto; border-top: 1px solid var(--border); }
  .user-narrow { flex: 0 1 auto; max-height: 45%; overflow-y: auto; border-top: 1px solid var(--border); }
  .names-head { padding: 4px 6px; }
  .name {
    flex: none;
    display: flex;
    gap: 8px;
    align-items: center;
    min-height: 32px;
    padding: 0 8px;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    text-align: left;
    cursor: pointer;
    transition: background 120ms;
  }
  .name:hover:not([aria-pressed='true']) { background: var(--surface-raised); }
  .name[aria-pressed='true'] { background: var(--accent-soft); color: var(--accent-fg); font-weight: 600; }
  .label { flex-grow: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .n { flex: none; color: var(--text-2); font-size: 12px; font-variant-numeric: tabular-nums; }
  .name[aria-pressed='true'] .n { color: inherit; }

  .user summary { padding: 8px 12px; font-size: 13px; font-weight: 600; color: var(--text-1b); cursor: pointer; }
  .user h3 { margin: 4px 12px 2px; font-size: 12px; font-weight: 600; color: var(--text-2); }
  .val { margin: 0 12px 8px; word-break: break-all; }
  /* The column is narrow: key above value, so values keep the full width. */
  .user .kv { margin: 0 12px 8px; grid-template-columns: minmax(0, 1fr); }
  .user .kv > .k { border-bottom: 0; padding-bottom: 0; }
  .user .kv > span:not(.k) { padding-top: 2px; }

  .list { flex: 1 1 0; min-height: 0; min-width: 0; display: flex; flex-direction: column; }
  .row {
    display: grid;
    grid-template-columns: 96px minmax(120px, 220px) minmax(0, 1fr);
    gap: 8px;
    align-items: center;
    padding: 0 12px;
    height: 32px;
    white-space: nowrap;
  }
  .row > span { overflow: hidden; text-overflow: ellipsis; }
  .head { flex: none; background: var(--surface-raised); font-size: 12px; font-weight: 600; color: var(--text-2); border-bottom: 1px solid var(--border); }
  .rows { flex: 1 1 0; min-height: 0; overflow-y: auto; }
  .rows:focus-visible { outline-offset: -2px; }
  .item { border-bottom: 1px solid var(--border); color: var(--text-1); cursor: pointer; transition: background 120ms; }
  .item:hover { background: var(--surface-raised); }
  .item.selected { background: var(--accent-soft); box-shadow: inset 3px 0 0 var(--accent); }
  /* New events flash once so QA sees what the last action logged; nothing moves. */
  .item.fresh { animation: fresh 2.4s ease-out; }
  @keyframes fresh { from { background: var(--flash); } to { background: transparent; } }
  @media (prefers-reduced-motion: reduce) { .item.fresh { animation: none; } }
  .ts { color: var(--text-2); font-variant-numeric: tabular-nums; }
  .ev { color: var(--accent-fg); font-weight: 600; }
  .params { color: var(--text-1b); }
  .head .params { color: inherit; }
  /* A docked detail shows the params in full; the list drops its Params column so Time and Event keep their room. */
  @container cols (width >= 1000px) {
    .compact .row { grid-template-columns: 96px minmax(0, 1fr); }
    .compact .params { display: none; }
  }
  .auto {
    margin-left: 6px;
    padding: 1px 6px;
    border-radius: var(--radius-sm);
    background: var(--surface-raised);
    color: var(--text-2);
    font-family: var(--font);
    font-weight: 500;
  }
  .sep {
    height: 32px;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 0 12px;
    background: var(--warn-bg);
    border-bottom: 1px solid var(--border);
    font-size: 12px;
    font-weight: 600;
    color: var(--warn-fg);
    white-space: nowrap;
    overflow: hidden;
  }
  .rule { flex: 1; border-top: 1px solid var(--rule-warn); }
  .rule.short { flex: 0 0 12px; }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }
  .count { flex: none; display: flex; align-items: center; gap: 8px; padding: 6px 12px; border-top: 1px solid var(--border); }

  .detail { flex: 1 1 0; min-height: 0; min-width: 0; display: flex; flex-direction: column; }
  .top { flex: none; padding: 8px 8px 4px 12px; display: flex; gap: 8px; align-items: flex-start; }
  .title { flex: 1 1 0; min-width: 0; padding-top: 6px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .acts { flex: none; padding: 4px 12px 8px; display: flex; gap: 8px; align-items: center; border-bottom: 1px solid var(--border); }
  .meta { flex: 1 1 0; min-width: 0; }
  .scroll { flex: 1 1 0; min-height: 0; overflow: auto; }
  .pad { padding: 12px; margin: 0; }
  .kv { display: grid; grid-template-columns: minmax(120px, max-content) minmax(0, 1fr); column-gap: 20px; }
  .kv > span, .kv > pre { word-break: break-all; min-width: 0; padding: 5px 0; border-bottom: 1px solid var(--border); color: var(--text-1); margin: 0; }
  .kv > .k { color: var(--accent-fg); font-weight: 500; }
  /* Params Firebase adds itself sort last and step back. */
  .kv > .k.sdk { color: var(--text-2); font-weight: 400; }
  .code { font: 12px/1.5 var(--mono); white-space: pre-wrap; }
  .code :global(.j-key) { color: var(--accent-fg); font-weight: 500; }
  .code :global(.j-str) { color: var(--ok-fg); }
  .code :global(.j-lit) { color: var(--warn-fg); }
</style>
