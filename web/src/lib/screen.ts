import type { MessageKey } from './messages/index.ts'
import type { ScreenResult, ScreenSpot } from './types'

export interface ScreenLine {
  tone: 'ok' | 'warn' | 'muted'
  key: MessageKey
  /** Number of spots, for a differing screen. */
  n?: number
}

/** The one line a step (or the opening screen) shows for its screen result; null when there is nothing to say. */
export function screenLine(r: ScreenResult | undefined, pending: boolean): ScreenLine | null {
  if (pending) return { tone: 'muted', key: 'uitests.screenComparing' }
  if (!r) return null
  switch (r.status) {
    case 'match': return { tone: 'ok', key: 'uitests.screenMatch' }
    case 'differs': return r.sizeMismatch ? { tone: 'warn', key: 'uitests.screenDiffersSize' } : { tone: 'warn', key: 'uitests.screenDiffers', n: r.spots.length }
    case 'skipped': return { tone: 'muted', key: `uitests.screenSkip.${r.skip ?? 'notPlayed'}` }
    case 'noBaseline': return { tone: 'muted', key: 'uitests.screenNoBaseline' }
    case 'newBaseline': return { tone: 'muted', key: 'uitests.screenNewBaseline' }
  }
}

/** The sentence key and values that explain one spot. */
export function spotText(s: ScreenSpot): { key: MessageKey; vars: Record<string, string | number> } {
  const a = s.a ?? ''
  const b = s.b ?? ''
  switch (s.kind) {
    case 'focusMoved': return { key: 'uitests.spot.focusMoved', vars: { a, b } }
    case 'missing': return { key: 'uitests.spot.missing', vars: { a } }
    case 'appeared': return { key: 'uitests.spot.appeared', vars: { a } }
    case 'relabeled': return { key: 'uitests.spot.relabeled', vars: { a, b } }
    case 'changed': return { key: 'uitests.spot.changed', vars: {} }
    case 'moved': {
      const dx = s.dx ?? 0
      const dy = s.dy ?? 0
      const horizontal = Math.abs(dx) > Math.abs(dy)
      const key = horizontal ? (dx < 0 ? 'uitests.spot.movedLeft' : 'uitests.spot.movedRight') : (dy < 0 ? 'uitests.spot.movedUp' : 'uitests.spot.movedDown')
      return { key, vars: { a, n: Math.round(Math.abs(horizontal ? dx : dy)) } }
    }
  }
}

/** The Host's folder name for one device's baselines: `<device>-<os>` with anything outside `[A-Za-z0-9._-]` as `_`. */
export const baselineKey = (device: string, osVersion: string) => `${device}-${osVersion}`.replace(/[^A-Za-z0-9._-]/gu, '_')
