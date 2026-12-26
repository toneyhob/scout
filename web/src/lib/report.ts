import type { RunProgress, RunStatus } from './types'

/** One test of a report; the Host takes its newest finished run without `runId`. */
export type ReportRun = { testId: string; runId?: string }

/** The tests of the queue that just ended, with the run each one made; [] when none finished. */
export function justPlayed(p: RunProgress | null): ReportRun[] {
  return p ? p.queue.filter((id) => p.finished[id]).map((id) => ({ testId: id, runId: p.finished[id].id })) : []
}

/** Why the button is off, or null. */
export function reportBlocked(run: { status: RunStatus; screensPending?: boolean } | null, playing: boolean): 'playing' | 'comparing' | null {
  if (playing || run?.status === 'running') return 'playing'
  return run?.screensPending ? 'comparing' : null
}
