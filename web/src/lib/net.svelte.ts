import type { ProbeInfo, Row } from './types'

const CAPACITY = 1000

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

  private handle(msg: { t: string; rows?: Row[]; probes?: ProbeInfo[]; udid?: string }) {
    switch (msg.t) {
      case 'snapshot':
        this.rows = msg.rows ?? []
        this.probes = msg.probes ?? []
        this.version++
        break
      case 'rows':
        if (this.paused) {
          this.heldRows.push(...(msg.rows ?? []))
          this.held = this.heldRows.length
        } else {
          this.enqueue(msg.rows ?? [])
        }
        break
      case 'probes':
        this.probes = msg.probes ?? []
        break
      case 'cleared':
        this.rows = msg.udid ? this.rows.filter((r) => r.udid !== msg.udid) : []
        this.heldRows = []
        this.held = 0
        this.version++
        break
    }
  }

  private enqueue(rows: Row[]) {
    this.incoming.push(...rows)
    if (this.frame) return
    this.frame = requestAnimationFrame(() => {
      this.frame = 0
      this.rows.push(...this.incoming)
      this.incoming = []
      if (this.rows.length > CAPACITY) this.rows.splice(0, this.rows.length - CAPACITY)
      this.version++
    })
  }
}

export const net = new NetState()
