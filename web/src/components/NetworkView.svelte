<script lang="ts">
  import { api } from '../lib/api'
  import { isError } from '../lib/format'
  import { CAPACITY, CATEGORY_CAPS, net } from '../lib/net.svelte'
  import type { Category, Row } from '../lib/types'
  import DetailPane from './DetailPane.svelte'
  import NetList from './NetList.svelte'

  let { udid, bundleId }: { udid: string; bundleId: string } = $props()

  const TABS: { id: Category | 'all'; label: string }[] = [
    { id: 'all', label: 'ทั้งหมด' },
    { id: 'api', label: 'API' },
    { id: 'image', label: 'รูปภาพ' },
    { id: 'analytics', label: 'Analytics' },
    { id: 'ads', label: 'โฆษณา' },
    { id: 'media', label: 'วิดีโอ' },
    { id: 'other', label: 'อื่นๆ' },
  ]
  const METHODS = ['ทุก method', 'GET', 'POST', 'PUT', 'PATCH', 'DELETE']
  const STATUSES = [
    { id: 'all', label: 'ทุก status' },
    { id: '2', label: '2xx' },
    { id: '3', label: '3xx' },
    { id: '4', label: '4xx' },
    { id: '5', label: '5xx' },
  ]

  let tab = $state<Category | 'all'>('api')   // F-NET-11: API only by default
  let search = $state('')
  let method = $state(METHODS[0])
  let statusFilter = $state('all')
  let errorsOnly = $state(false)
  let selectedId = $state<number | null>(null)
  let mask = $state(true)
  /** Show only this host; null = every host. Clicking the selected host again clears it. */
  let hostFilter = $state<string | null>(null)
  let newestFirst = $state(localStorage.getItem('scout.netNewestFirst') === '1')
  let exportError = $state('')

  $effect(() => localStorage.setItem('scout.netNewestFirst', newestFirst ? '1' : '0'))
  // A host belongs to one app; switching app or simulator starts unfiltered.
  $effect(() => { udid; bundleId; hostFilter = null })

  /** Rows of the selected simulator + app. Recomputed when a batch lands. */
  const base = $derived.by(() => {
    net.version
    return net.rows.filter((r) => r.udid === udid && (!bundleId || r.bundleId === bundleId))
  })
  const probe = $derived(net.probes.find((p) => p.udid === udid && p.bundleId === bundleId))
  const netRows = $derived(base.filter((r) => r.kind === 'net'))
  const shown = $derived(hostFilter == null ? netRows : netRows.filter((r) => r.host === hostFilter))

  const counts = $derived.by(() => {
    const c: Record<string, number> = { all: shown.length }
    for (const r of shown) c[r.cat ?? 'other'] = (c[r.cat ?? 'other'] ?? 0) + 1
    return c
  })
  const errorCount = $derived(shown.filter(isError).length)
  const hosts = $derived.by(() => {
    const m = new Map<string, number>()
    for (const r of netRows) m.set(r.host ?? '', (m.get(r.host ?? '') ?? 0) + 1)
    return [...m].sort((a, b) => b[1] - a[1])
  })

  function matches(r: Row): boolean {
    if (hostFilter != null && r.host !== hostFilter) return false
    if (errorsOnly) {
      if (!isError(r)) return false
    } else if (tab !== 'all' && r.cat !== tab) return false
    if (method !== METHODS[0] && r.method !== method) return false
    if (statusFilter !== 'all' && String(r.status ?? '')[0] !== statusFilter) return false
    if (search) {
      const q = search.toLowerCase()
      const hay = `${r.url} ${r.op ?? ''} ${r.status ?? ''} ${r.method}`.toLowerCase()
      if (!hay.includes(q)) return false
    }
    return true
  }

  /** Filtered rows with screen separators (F-NET-13).
      A group starts when a screen starts to appear (viewWillAppear, "nav" rows), because the
      app's screen_view comes later, after the screen has already fired its first requests, or
      never when the name has not changed. The group takes its name from the screen_view that
      follows it; a screen coming back (same view controller) keeps the name it had. A screen_view
      with no new screen (a panel inside the same screen) still starts a group of its own.
      Groups whose requests are all filtered out are dropped, except the current screen.
      Newest-first reverses the groups and the rows inside them, so the separator still sits on
      top of its own requests. */
  const visible = $derived.by(() => {
    type Group = { anchor: Row | null; name?: string; route?: string; rows: Row[] }
    const groups: Group[] = [{ anchor: null, rows: [] }]
    const names = new Map<string, string>()
    // Rows arrive when the response finishes; order them by when the request was fired,
    // so a slow call sits where the app made it, under the screen it was made on.
    const byStart = base.slice().sort((a, b) => a.ts - b.ts)
    for (const r of byStart) {
      const last = groups[groups.length - 1]
      if (r.kind === 'nav') {
        const group = { anchor: r, route: r.screen, name: r.vc ? names.get(r.vc) : undefined }
        // A container and its content appear a few ms apart (navigation stack, then the tab
        // inside it); they are one screen change, and the content is the screen.
        if (last.anchor?.kind === 'nav' && r.ts - last.anchor.ts < 0.05) Object.assign(last, group)
        else groups.push({ ...group, rows: [] })
      } else if (r.kind === 'screen') {
        if (last.anchor?.kind === 'nav' && last.name == null) {
          last.name = r.screen
          if (last.anchor.vc && r.screen) names.set(last.anchor.vc, r.screen)
        } else {
          groups.push({ anchor: r, name: r.screen, rows: [] })
        }
      } else if (matches(r)) {
        last.rows.push(r)
      }
    }
    const current = groups[groups.length - 1]
    const kept: Group[] = []
    for (const g of groups) {
      if (!(g.rows.length || (g === current && g.anchor))) continue
      // Returning to a screen fires viewWillAppear on the container and the content a few ms
      // apart; two neighbouring groups with the same name are one screen.
      const prev = kept[kept.length - 1]
      if (prev?.anchor && g.name != null && prev.name === g.name) prev.rows.push(...g.rows)
      else kept.push(g)
    }
    if (newestFirst) kept.reverse()
    const out: Row[] = []
    for (const g of kept) {
      if (g.anchor) {
        out.push({
          ...g.anchor,
          kind: 'screen',
          screen: g.name ?? 'ใหม่',
          hint: g.name ? undefined : `${g.route ?? ''} · แอปยังไม่ส่ง screen_view`,
        })
      }
      out.push(...(newestFirst ? g.rows.slice().reverse() : g.rows))
    }
    return out
  })
  const visibleCount = $derived(visible.filter((r) => r.kind === 'net').length)

  const emptyText = $derived(
    !udid || !bundleId ? 'เลือก simulator และแอปทางซ้าย แล้วกด "เปิดแอปผ่าน SCOUT"'
      : netRows.length === 0 ? 'ยังไม่มี request — เปิดแอปผ่าน SCOUT แล้วใช้งานแอปใน Simulator'
      : errorsOnly ? 'ไม่มี request ที่ error'
      : 'ไม่มี request ที่ตรงกับตัวกรอง — ลองแท็บ "ทั้งหมด" หรือล้างคำค้นหา',
  )

  async function clear() {
    selectedId = null
    await api.clear(udid)
  }

  async function exportHar() {
    exportError = ''
    try {
      const ids = visible.filter((r) => r.kind === 'net').map((r) => r.id)
      const blob = await api.har(ids, mask)
      const a = document.createElement('a')
      a.href = URL.createObjectURL(blob)
      a.download = `scout-${bundleId || 'app'}-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '')}.har`
      a.click()
      URL.revokeObjectURL(a.href)
    } catch (e) {
      exportError = `Export HAR ไม่สำเร็จ: ${e instanceof Error ? e.message : e}`
    }
  }
</script>

<div class="toolbar">
  <div class="seg" role="group" aria-label="ประเภท request">
    {#each TABS as t}
      <button aria-pressed={!errorsOnly && tab === t.id} onclick={() => { tab = t.id; errorsOnly = false }}>
        {t.label} <span class="n">{counts[t.id] ?? 0}</span>
      </button>
    {/each}
  </div>
  <button class="btn errors" class:has={errorCount > 0} aria-pressed={errorsOnly} onclick={() => (errorsOnly = !errorsOnly)}
          title="แสดงเฉพาะ request ที่ error (4xx, 5xx, เชื่อมต่อไม่ได้)">
    Errors {errorCount}
  </button>
  <span class="spacer"></span>
  <button class="btn" onclick={() => net.setPaused(!net.paused)}>
    {net.paused ? `ดำเนินต่อ (${net.held})` : 'หยุดชั่วคราว'}
  </button>
  <button class="btn" onclick={clear} disabled={!netRows.length}>ล้าง</button>
  <button class="btn" onclick={exportHar} disabled={!visibleCount} title="Export รายการตามตัวกรองปัจจุบัน">Export HAR ({visibleCount})</button>
</div>

{#if net.paused}
  <div class="note warn">หยุดชั่วคราว — รายการไม่เลื่อน มี request ใหม่รออยู่ {net.held} รายการ กด "ดำเนินต่อ" เพื่อแสดง</div>
{/if}
{#if exportError}
  <div class="note err">{exportError}</div>
{/if}

<div class="split">
  <div class="hosts" role="group" aria-label="กรองตาม host">
    <span class="small muted hosts-head">Hosts · กดเพื่อดูเฉพาะ host นั้น</span>
    {#if hosts.length}
      <button class="host" aria-pressed={hostFilter == null} onclick={() => (hostFilter = null)}>
        <span class="host-name">ทุก host</span>
        <span class="muted">{netRows.length}</span>
      </button>
    {/if}
    {#each hosts as [host, n] (host)}
      <button class="host mono" aria-pressed={hostFilter === host} onclick={() => (hostFilter = hostFilter === host ? null : host)} title={host}>
        <span class="host-name">{host}</span>
        <span class="muted">{n}</span>
      </button>
    {:else}
      <span class="small muted hosts-head">ยังไม่มี request</span>
    {/each}
  </div>

  <div class="main">
    <div class="filters">
      <label for="q" class="small muted">ค้นหา</label>
      <input id="q" class="field grow" type="search" placeholder="path, host, operation, status" bind:value={search} />
      <select class="field" bind:value={method} aria-label="Method">
        {#each METHODS as m}<option>{m}</option>{/each}
      </select>
      <select class="field" bind:value={statusFilter} aria-label="Status">
        {#each STATUSES as st}<option value={st.id}>{st.label}</option>{/each}
      </select>
    </div>

    <NetList rows={visible} bind:selectedId bind:newestFirst compact={selectedId != null} empty={emptyText} />

    <span class="small muted">
      แสดง {visibleCount.toLocaleString()} จาก {netRows.length.toLocaleString()} รายการ
      <span title={`เก็บล่าสุด ${CAPACITY.toLocaleString()} รายการ โดยวิดีโอ รูป และ Analytics เก็บได้อย่างละ ${CATEGORY_CAPS.media} โฆษณา ${CATEGORY_CAPS.ads} เพื่อไม่ให้ดัน API หลุด`}>
        (เก็บล่าสุด {CAPACITY.toLocaleString()})
      </span>
      {#if hostFilter}· เฉพาะ <span class="mono">{hostFilter}</span>{/if}
      {#if probe?.dropped}
        · <span class="dropped" title="Probe ส่งข้อมูลไม่ทันจนต้องทิ้งรายการเก่า (เช่น ตอนแอปยิง request ถี่มาก หรือ SCOUT Host ไม่ได้รัน)">
          แอปส่งไม่ทัน ข้ามไป {probe.dropped.toLocaleString()} รายการ
        </span>
      {/if}
    </span>

    {#if selectedId != null}
      <DetailPane id={selectedId} bind:mask onclose={() => (selectedId = null)} />
    {/if}
  </div>
</div>

<p class="small muted foot">
  ค่าเริ่มต้นแสดงเฉพาะ API · เก็บ body เฉพาะ JSON ไม่เกิน 1 MB ต่อ request · เส้นคั่นเริ่มตอนหน้าเริ่มแสดง (viewWillAppear) และใช้ชื่อจาก screen_view ของ Firebase ·
  ดักผ่าน URLProtocol จึงไม่เห็น WebSocket และ segment ของวิดีโอที่ AVPlayer โหลดเอง
</p>

<style>
  .toolbar { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
  .spacer { flex-grow: 1; }
  .errors { font-weight: 600; }
  .errors.has { border-color: var(--err-line); background: var(--err-bg); color: var(--err-fg); }
  .errors[aria-pressed='true'] { border-color: var(--err-fg); background: var(--err-fg); color: var(--err-bg); }

  .split { display: flex; flex-wrap: wrap; gap: 12px; align-items: flex-start; }
  .hosts {
    flex: 1 1 190px;
    max-width: 280px;
    min-width: 0;
    max-height: 640px;
    overflow-y: auto;
    border: 1px solid var(--ink-200);
    border-radius: var(--radius-lg);
    padding: 8px;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .hosts-head { padding: 4px 6px; }
  .host {
    display: flex;
    gap: 8px;
    align-items: center;
    min-height: 36px;
    padding: 0 8px;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    text-align: left;
    cursor: pointer;
  }
  .host:hover:not([aria-pressed='true']) { background: var(--ink-050); }
  .host[aria-pressed='true'] { background: var(--accent-soft); color: var(--brand-blue); font-weight: 600; }
  .host-name { flex-grow: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

  .main { flex: 999 1 440px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
  .filters { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
  .grow { flex: 1 1 200px; }
  .foot { margin: 0; }
  .dropped { color: var(--warn-fg); font-weight: 600; }
  @media (max-width: 760px) { .hosts { max-width: none; max-height: 200px; } }
</style>
