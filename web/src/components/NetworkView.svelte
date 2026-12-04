<script lang="ts">
  import { api } from '../lib/api'
  import { isError } from '../lib/format'
  import { net } from '../lib/net.svelte'
  import type { Category, Row } from '../lib/types'
  import DetailPane from './DetailPane.svelte'
  import NetList from './NetList.svelte'

  let { udid, bundleId }: { udid: string; bundleId: string } = $props()

  const TABS: { id: Category | 'all'; label: string }[] = [
    { id: 'api', label: 'API' },
    { id: 'image', label: 'รูปภาพ' },
    { id: 'analytics', label: 'Analytics / SDK' },
    { id: 'ads', label: 'โฆษณา' },
    { id: 'media', label: 'วิดีโอ' },
    { id: 'other', label: 'อื่นๆ' },
    { id: 'all', label: 'ทั้งหมด' },
  ]
  const METHODS = ['ทั้งหมด', 'GET', 'POST', 'PUT', 'PATCH', 'DELETE']
  const STATUSES = [
    { id: 'all', label: 'ทุก status' },
    { id: '2', label: '2xx' },
    { id: '3', label: '3xx' },
    { id: '4', label: '4xx' },
    { id: '5', label: '5xx' },
  ]

  let tab = $state<Category | 'all'>('api')   // F-NET-11: API only by default
  let search = $state('')
  let method = $state('ทั้งหมด')
  let statusFilter = $state('all')
  let errorsOnly = $state(false)
  let selectedId = $state<number | null>(null)
  let mask = $state(true)
  let hidden = $state<Set<string>>(new Set())

  // Hidden hosts are remembered per bundle ID (F-NET-12).
  const hiddenKey = $derived(`scout.hiddenHosts.${bundleId}`)
  $effect(() => {
    hidden = new Set(JSON.parse(localStorage.getItem(hiddenKey) ?? '[]'))
  })
  function toggleHost(host: string) {
    const next = new Set(hidden)
    next.has(host) ? next.delete(host) : next.add(host)
    hidden = next
    localStorage.setItem(hiddenKey, JSON.stringify([...next]))
  }

  /** Rows of the selected simulator + app. Recomputed when a batch lands. */
  const base = $derived.by(() => {
    net.version
    return net.rows.filter((r) => r.udid === udid && (!bundleId || r.bundleId === bundleId))
  })
  const netRows = $derived(base.filter((r) => r.kind === 'net'))
  const shown = $derived(netRows.filter((r) => !hidden.has(r.host ?? '')))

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
    if (hidden.has(r.host ?? '')) return false
    if (errorsOnly) {
      if (!isError(r)) return false
    } else if (tab !== 'all' && r.cat !== tab) return false
    if (method !== 'ทั้งหมด' && r.method !== method) return false
    if (statusFilter !== 'all' && String(r.status ?? '')[0] !== statusFilter) return false
    if (search) {
      const q = search.toLowerCase()
      const hay = `${r.url} ${r.op ?? ''} ${r.status ?? ''} ${r.method}`.toLowerCase()
      if (!hay.includes(q)) return false
    }
    return true
  }

  /** Filtered rows with screen separators (F-NET-13); a separator is kept only
      when a visible request follows it, or when it is the current screen. */
  const visible = $derived.by(() => {
    const out: Row[] = []
    let pendingScreen: Row | null = null
    for (const r of base) {
      if (r.kind === 'screen') {
        pendingScreen = r
      } else if (matches(r)) {
        if (pendingScreen) { out.push(pendingScreen); pendingScreen = null }
        out.push(r)
      }
    }
    if (pendingScreen) out.push(pendingScreen)
    return out
  })

  async function clear() {
    selectedId = null
    await api.clear(udid)
  }

  async function exportHar() {
    const ids = visible.filter((r) => r.kind === 'net').map((r) => r.id)
    const blob = await api.har(ids, mask)
    const a = document.createElement('a')
    a.href = URL.createObjectURL(blob)
    a.download = `scout-${bundleId || 'app'}-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '')}.har`
    a.click()
    URL.revokeObjectURL(a.href)
  }
</script>

<div class="toolbar">
  <div class="tabs" role="tablist">
    {#each TABS as t}
      <button role="tab" aria-selected={!errorsOnly && tab === t.id} class:active={!errorsOnly && tab === t.id}
              onclick={() => { tab = t.id; errorsOnly = false }}>
        {t.label} <span class="count">{counts[t.id] ?? 0}</span>
      </button>
    {/each}
  </div>
  <button class="errors" class:active={errorsOnly} class:has={errorCount > 0} onclick={() => (errorsOnly = !errorsOnly)}
          title="แสดงเฉพาะ request ที่ error (4xx, 5xx, เชื่อมต่อไม่ได้)">
    Error {errorCount}
  </button>
  <input type="search" placeholder="ค้นหา URL, operationName, status" bind:value={search} />
  <select bind:value={method} aria-label="Method">
    {#each METHODS as m}<option>{m}</option>{/each}
  </select>
  <select bind:value={statusFilter} aria-label="Status">
    {#each STATUSES as s}<option value={s.id}>{s.label}</option>{/each}
  </select>
  <span class="spacer"></span>
  <button onclick={() => net.setPaused(!net.paused)}>
    {net.paused ? `เล่นต่อ${net.held ? ` (+${net.held})` : ''}` : 'หยุดชั่วคราว'}
  </button>
  <button onclick={clear}>ล้าง</button>
  <button onclick={exportHar} disabled={!visible.length} title="Export รายการตามตัวกรองปัจจุบัน">Export HAR</button>
</div>

<div class="main" class:with-detail={selectedId != null}>
  <aside class="hosts" aria-label="Hosts">
    <div class="hosts-head muted">Host · กดเพื่อซ่อน</div>
    {#each hosts as [host, n]}
      <label class="host" class:hidden={hidden.has(host)} title={host}>
        <input type="checkbox" checked={!hidden.has(host)} onchange={() => toggleHost(host)} />
        <span class="name">{host}</span>
        <span class="count">{n}</span>
      </label>
    {:else}
      <p class="muted empty-hosts">ยังไม่มี request</p>
    {/each}
  </aside>

  <NetList rows={visible} bind:selectedId
           empty={netRows.length === 0
             ? (udid && bundleId ? 'ยังไม่มี request — เปิดแอปผ่าน SCOUT แล้วใช้งานแอปใน Simulator' : 'เลือก simulator และแอปด้านบน')
             : 'ไม่มีรายการที่ตรงกับตัวกรอง — ลองแท็บ "ทั้งหมด" หรือล้างคำค้นหา'} />

  {#if selectedId != null}
    <DetailPane id={selectedId} bind:mask onclose={() => (selectedId = null)} />
  {/if}
</div>

<style>
  .toolbar {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 6px 12px;
    border-bottom: 1px solid var(--line);
    flex-wrap: wrap;
  }
  .tabs { display: flex; gap: 2px; }
  .tabs button { border-color: transparent; background: transparent; }
  .tabs button.active { background: var(--selected); }
  .count { color: var(--muted); font-variant-numeric: tabular-nums; margin-left: 2px; }
  .errors.has { color: var(--err); border-color: var(--err); }
  .errors.active { background: var(--err); color: #fff; }
  input[type='search'] { width: 260px; }
  .spacer { flex: 1; }

  .main {
    flex: 1;
    min-height: 0;
    display: grid;
    grid-template-columns: 220px minmax(0, 1fr);
  }
  .main.with-detail { grid-template-columns: 220px minmax(0, 1fr) minmax(360px, 42%); }

  .hosts {
    border-right: 1px solid var(--line);
    overflow: auto;
    padding: 4px 0;
    background: var(--panel);
  }
  .hosts-head { padding: 4px 10px; font-size: 12px; }
  .host {
    display: flex;
    gap: 6px;
    align-items: center;
    padding: 2px 10px;
    cursor: pointer;
  }
  .host:hover { background: var(--hover); }
  .host .name { flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-family: var(--mono); font-size: 12px; }
  .host.hidden .name { color: var(--muted); text-decoration: line-through; }
  .empty-hosts { padding: 0 10px; }
</style>
