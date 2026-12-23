import type { MessageKey } from './messages/index.ts'
import type { ScreenResult, ScreenSpot, TestRun, UITestCase } from './types'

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

/** How the image viewer shows a screen: next to its baseline, the played frame alone (no baseline yet), or as a plain step. */
export function viewerMode(r: ScreenResult | undefined): 'compare' | 'played' | null {
  if (r?.status === 'differs' || r?.status === 'newBaseline') return 'compare'
  if (r?.status === 'noBaseline') return 'played'
  return null
}

/** Whether a screen's played frame can be made its baseline: it differs, or there is none yet. */
export const acceptable = (r: ScreenResult | undefined) => r?.status === 'differs' || r?.status === 'noBaseline'

/** Whether the run has any screen Accept all would take: on the opening screen or a step. */
export const anyAcceptable = (run: TestRun) => acceptable(run.launch?.screen) || run.steps.some((s) => acceptable(s.screen))

/** Cache key for a screen's baseline and overlay images: changes when its baseline does and after every accept. */
export const screenVersion = (r: ScreenResult | undefined, accepts: number) => `${r?.baseline ?? ''}.${accepts}`

export interface Readiness {
  ready: number
  total: number
  /** Screens still waiting for a baseline, in timeline order. */
  missing: Set<string>
}

/** How many of a test's screens (the opening screen, then each step with a screenshot) can be compared, from the ids
 *  that have a baseline on the recording's device. Screens the shown run did not compare on purpose (edited data, a
 *  check that renames, a video that fills the screen) never get one, so they are left out. Null while the list is unknown. */
export function readiness(test: UITestCase, withBaseline: string[] | null, run: TestRun | null | undefined): Readiness | null {
  if (!withBaseline) return null
  const never = new Set([run?.launch && { stepId: 'launch', screen: run.launch.screen }, ...(run?.steps ?? [])]
    .filter((x) => x?.screen?.status === 'skipped' && (x.screen.skip === 'editedData' || x.screen.skip === 'renamed' || x.screen.skip === 'video'))
    .map((x) => x!.stepId))
  const ids = [...(test.launchScreenshot ? ['launch'] : []), ...test.steps.filter((x) => x.screenshot).map((x) => x.id)]
    .filter((id) => !never.has(id))
  const have = new Set(withBaseline)
  const missing = new Set(ids.filter((id) => !have.has(id)))
  return { ready: ids.length - missing.size, total: ids.length, missing }
}
