import { ana } from './ana.svelte'
import { live } from './live.svelte'
import { uitests } from './uitests.svelte'
import type { AnaEvent, AnaState, ProbeInfo, RecordingState, LiveState, Row, RunProgress } from './types'

export const CAPACITY = 1000
/** Same ceilings as NetStore.categoryCaps on the Host: bulk traffic (video segments,
    posters, SDK batches) may not push API rows out. Both sides must evict the same rows. */
export const CATEGORY_CAPS: Record<string, number> = { media: 200, image: 200, analytics: 200, ads: 100 }

/**
 * Live connection to the Host. Rows live in a plain array (not reactive) so
 * hundreds of updates do not trigger per-row reactivity; incoming batches are
 * applied once per animation frame and announced by bumping `version` (F-NET-16).
 */
class NetState {
  rows: Row[] = []
  version = $state(0)
  probes = $state<ProbeInfo[]>([])
  connected = $state(false)
  paused = $state(false)
  /** Rows received while paused; shown as a count, applied on resume (F-NET-14). */
  held = $state(0)

  private incoming: Row[] = []
  private catCounts = new Map<string, number>()
  private heldRows: Row[] = []
  private frame = 0
  private ws?: WebSocket

  connect() {
    const ws = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/ws/ui`)
    this.ws = ws
    ws.onopen = () => (this.connected = true)
    ws.onclose = () => {
      this.connected = false
      setTimeout(() => this.connect(), 1000)
    }
    ws.onmessage = (e) => this.handle(JSON.parse(e.data))
  }

  setPaused(p: boolean) {
    this.paused = p
    if (!p && this.heldRows.length) {
      this.enqueue(this.heldRows)
      this.heldRows = []
      this.held = 0
    }
  }

  private handle(msg: { t: string; rows?: Row[]; probes?: ProbeInfo[]; udid?: string; events?: AnaEvent[]; states?: AnaState[]; recording?: RecordingState | null; run?: RunProgress | null; live?: LiveState | null; screens?: { testId: string; bundleId: string; runId: string } }) {
    switch (msg.t) {
      case 'snapshot':
        this.rows = msg.rows ?? []
        this.recount()
        this.probes = msg.probes ?? []
        this.version++
        ana.snapshot(msg.events ?? [], msg.states ?? [])
        uitests.setRecording(msg.recording ?? null)
        uitests.setRun(msg.run ?? null, true)
        uitests.reconnected()
        live.set(msg.live ?? null)
        break
      case 'rows':
        if (this.paused) {
          this.heldRows.push(...(msg.rows ?? []))
          this.held = this.heldRows.length
        } else {
          this.enqueue(msg.rows ?? [])
        }
        break
      case 'events':
        ana.add(msg.events ?? [])
        break
      case 'anaState':
        ana.setStates(msg.states ?? [])
        break
      case 'anaCleared':
        ana.cleared(msg.udid)
        break
      case 'recording':
        uitests.setRecording(msg.recording ?? null)
        break
      case 'run':
        uitests.setRun(msg.run ?? null)
        break
      case 'live':
        live.set(msg.live ?? null)
        break
      case 'runScreens':
        if (msg.screens) uitests.runScreens(msg.screens.bundleId, msg.screens.testId, msg.screens.runId)
        break
      case 'probes':
        this.probes = msg.probes ?? []
        break
      case 'cleared':
        this.rows = msg.udid ? this.rows.filter((r) => r.udid !== msg.udid) : []
        this.recount()
        this.heldRows = []
        this.held = 0
        this.version++
        break
    }
  }

  /** Mirrors NetStore.append on the Host. */
  private add(r: Row) {
    this.rows.push(r)
    if (r.cat) {
      const n = (this.catCounts.get(r.cat) ?? 0) + 1
      this.catCounts.set(r.cat, n)
      const cap = CATEGORY_CAPS[r.cat]
      if (cap != null && n > cap) {
        const i = this.rows.findIndex((x) => x.cat === r.cat)
        this.removeAt(i)
      }
    }
    while (this.rows.length > CAPACITY) this.removeAt(0)
  }

  private removeAt(i: number) {
    const [r] = this.rows.splice(i, 1)
    if (r?.cat) this.catCounts.set(r.cat, (this.catCounts.get(r.cat) ?? 1) - 1)
  }

  private recount() {
    this.catCounts.clear()
    for (const r of this.rows) if (r.cat) this.catCounts.set(r.cat, (this.catCounts.get(r.cat) ?? 0) + 1)
  }

  private enqueue(rows: Row[]) {
    this.incoming.push(...rows)
    if (this.frame) return
    this.frame = requestAnimationFrame(() => {
      this.frame = 0
      for (const r of this.incoming) this.add(r)
      this.incoming = []
      this.version++
    })
  }
}

export const net = new NetState()
