import { t } from './i18n.ts'
import type { MessageKey } from './messages/index.ts'
import type { Check, DataEntrySummary, RecordingState, RunStep, RunSummary, Step, TestRun, TestSettings, UITestCase } from './types'

export type Tone = 'ok' | 'warn' | 'err' | 'neutral'
export type MethodTone = 'get' | 'write' | 'neutral'
export interface Badge {
  label: string
  tone: Tone
}

const WRITE_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE'])

export function methodTone(method?: string): MethodTone {
  const m = method?.toUpperCase()
  if (m === 'GET') return 'get'
  if (m && WRITE_METHODS.has(m)) return 'write'
  return 'neutral'
}

export function statusTone(status?: number, error?: string): Tone {
  if (status === undefined) return error && error !== 'cancelled' ? 'err' : 'neutral'
  if (status >= 500) return 'err'
  if (status >= 400) return 'warn'
  if (status >= 200 && status < 300) return 'ok'
  return 'neutral'
}

/** Bar width in percent; durations past 3000 ms all fill the bar. */
export function durationWidth(ms: number | undefined, slowest: number): number {
  if (ms === undefined) return 0
  const scale = Math.min(Math.max(slowest, 1), 3000)
  return Math.round((Math.min(ms, scale) / scale) * 1000) / 10
}

const TEST_BADGES: Record<RunSummary['status'], { key: MessageKey; tone: Badge['tone'] }> = {
  passed: { key: 'common.passed', tone: 'ok' },
  failed: { key: 'common.failed', tone: 'err' },
  error: { key: 'common.error', tone: 'err' },
  stopped: { key: 'common.stopped', tone: 'neutral' },
  running: { key: 'common.playing', tone: 'neutral' },
}

export function testBadge(r?: RunSummary): Badge {
  if (!r) return { label: t('common.notPlayed'), tone: 'neutral' }
  const b = TEST_BADGES[r.status]
  return { label: t(b.key), tone: b.tone }
}

export function tabBadge(
  results: (RunSummary | undefined)[],
  recording: boolean,
  playing: boolean,
): Badge | null {
  if (recording) return { label: t('common.recording'), tone: 'err' }
  if (playing) return { label: t('common.playing'), tone: 'neutral' }
  const failed = results.filter((r) => r?.status === 'failed' || r?.status === 'error').length
  if (failed > 0) return { label: t('common.nFailed', { n: failed }), tone: 'err' }
  const passed = results.filter((r) => r?.status === 'passed').length
  if (passed > 0) return { label: t('common.nPassed', { n: passed }), tone: 'ok' }
  return null
}

/** Pairs each step with its result; `stale` when the run no longer matches the steps. */
export function joinRun(
  steps: Step[],
  run?: TestRun | null,
): { rows: { step: Step; result?: RunStep }[]; stale: boolean } {
  if (!run) return { rows: steps.map((step) => ({ step })), stale: false }
  const byId = new Map(run.steps.map((s) => [s.stepId, s]))
  const rows = steps.map((step) => ({ step, result: byId.get(step.id) }))
  const stale = rows.some((r) => !r.result) || run.steps.some((s) => !steps.some((t) => t.id === s.stepId))
  return { rows, stale }
}

export type StepNode = 'number' | 'missing' | 'pending' | 'playing' | 'passed' | 'unsettled' | 'failed' | 'skipped'

/** A step's timeline node: its number with no run, `missing` when the run has no result for it (the test changed
 *  after the run), else its result in the run. `current` marks the step being played. */
export function stepNode(result: RunStep | undefined, hasRun: boolean, current = false): StepNode {
  if (!hasRun) return 'number'
  if (!result) return 'missing'
  switch (result.status) {
    case 'pending': return current ? 'playing' : 'pending'
    case 'passed': return result.settled ? 'passed' : 'unsettled'
    case 'failed': return 'failed'
    case 'skipped': return 'skipped'
  }
}

/** The opening screen's node: its checks and settling in the run, or a plain node with no run. */
export function launchNode(run: TestRun | null): StepNode {
  if (!run) return 'number'
  const l = run.launch
  if (!l) return run.status === 'running' ? 'playing' : 'missing'
  if (l.checks.some((x) => !x.passed)) return 'failed'
  if (l.unjudged) return 'skipped'
  return l.settled ? 'passed' : 'unsettled'
}

/** The pill text on a step that passed but did not settle: names the reason, or the plain label for runs without one. */
export function settleLabel(result: Pick<RunStep, 'settleReason'>): string {
  switch (result.settleReason) {
    case 'appBusy': return t('uitests.unsettledBusy')
    case 'screenMoving': return t('uitests.unsettledMoving')
    default: return t('uitests.nodeUnsettled')
  }
}

/** The reserved step id of the screen the app opens on (the Host's `LaunchScreen.id`). */
export const LAUNCH_ID = 'launch'

/** The timeline's "Opening the app" row: hidden for a test with nothing recorded, without Add check for a test
 *  recorded before the opening screen was kept. */
export function openingRow(test: UITestCase): 'none' | 'recordAgain' | 'ready' {
  if (test.launchScreenshot) return 'ready'
  return test.launchChecks.length || test.steps.length ? 'recordAgain' : 'none'
}

/** The recorded screens the timeline shows, in order: those of the saved steps, or during a recording of the steps it
 *  keeps and of its own once written. A recording from step 1 is about to replace the opening screen. */
export function recordedScreens(test: UITestCase, live: Pick<RecordingState, 'steps' | 'keep'> | null): string[] {
  const steps = live ? [...test.steps.slice(0, live.keep), ...live.steps] : test.steps
  const opening = openingRow(test) === 'ready' && live?.keep !== 0
  return [...(opening ? [LAUNCH_ID] : []), ...steps.filter((s) => s.screen).map((s) => s.id)]
}

/** The saved checks of a step, or of the opening screen for `LAUNCH_ID`; undefined for an unknown step. */
export function checksOf(test: UITestCase, stepId: string): Check[] | undefined {
  if (stepId === LAUNCH_ID) return test.launchChecks
  const step = test.steps.find((s) => s.id === stepId)
  return step && (step.checks ?? [])
}

/** The test with the checks of one step, or of the opening screen for `LAUNCH_ID`, replaced. */
export function withChecks(test: UITestCase, stepId: string, checks: Check[]): UITestCase {
  if (stepId === LAUNCH_ID) return { ...test, launchChecks: checks }
  return { ...test, steps: test.steps.map((s) => (s.id === stepId ? { ...s, checks } : s)) }
}

/** The line under a failed run's badge; `steps` is the test's step count. */
export const failedRunText = (r: RunSummary, steps: number): string =>
  r.launchFailed ? t('uitests.launchFailed') : t('uitests.cardPassedOf', { passed: r.passed, n: steps })

/** The note the "Last played" line adds after a run that failed on the opening screen. */
export const launchFailedNote = (r: TestRun): string =>
  r.launch?.checks.some((x) => !x.passed) ? ' · ' + t('uitests.launchFailed') : ''

/** The recording banner: the app relaunches first, then QA uses it in Simulator. */
export function recordingText(connected: boolean): string {
  return connected ? t('common.recordingHint') : t('common.openingApp')
}

/** Takes the newest `limit` runs from a newest-first list and returns them oldest first. */
export function historyOrder(runs: RunSummary[], limit = 20): RunSummary[] {
  return runs.slice(0, limit).reverse()
}

export function initialTheme(saved: string | null, prefersDark: boolean): 'light' | 'dark' {
  if (saved === 'light' || saved === 'dark') return saved
  return prefersDark ? 'dark' : 'light'
}

/** Status card and rail share this text, so the two never disagree. */
export function connectionText(state: 'none' | 'connected' | 'running' | 'idle', relaunching: boolean): string {
  return t(state === 'connected' ? 'common.connected'
    : relaunching ? 'common.openingApp'
    : state === 'running' ? 'common.openNotConnected'
    : state === 'idle' ? 'common.notOpen'
    : 'common.noApp')
}

/** Width of the Network and Firebase view below which the detail covers the list instead of docking beside it.
 *  app.css and NetList.svelte use the same value in their `@container cols` queries. */
export const COLS_DOCK_MIN = 1000

export const TRAIT_BUTTON = 0x1
const TRAIT_LINK = 0x2
const TRAIT_IMAGE = 0x4
const TRAIT_STATIC_TEXT = 0x40
const TRAIT_HEADER = 0x10000
/** Asset names such as `ic_edit` or `img_avatar_placeholder`: lowercase snake_case with at least one underscore. */
const ASSET_NAME = /^[a-z0-9]+(_[a-z0-9]+)+$/

/** An image or icon on screen, which a text check has no use for. Traits alone miss icon buttons, so the
 *  asset-like name counts too. */
export function looksLikeImage(text: string, traits: number): boolean {
  return (traits & TRAIT_IMAGE) !== 0 || ASSET_NAME.test(text)
}

export type NodeGroup = 'button' | 'link' | 'heading' | 'text' | 'other'
/** Display order of the groups in AddCheck's element list. */
export const NODE_GROUPS: NodeGroup[] = ['button', 'link', 'heading', 'text', 'other']
const GROUP_KEYS: Record<NodeGroup, MessageKey> = {
  button: 'common.groupButton', link: 'common.groupLink', heading: 'common.groupHeading', text: 'common.groupText', other: 'common.groupOther',
}
export const nodeGroupText = (g: NodeGroup) => t(GROUP_KEYS[g])

/** The component type of an accessibility node, by its UIAccessibility traits; the first match wins. */
export function nodeGroup(traits: number): NodeGroup {
  if (traits & TRAIT_BUTTON) return 'button'
  if (traits & TRAIT_LINK) return 'link'
  if (traits & TRAIT_HEADER) return 'heading'
  if (traits & TRAIT_STATIC_TEXT) return 'text'
  return 'other'
}

/** Recorded entries grouped as the panel lists them: the launch first, then each step in order. Entries of steps
 *  the test no longer has are dropped; empty groups are left out. */
export function groupEntries(entries: DataEntrySummary[], steps: { id: string }[]): { title: string; items: DataEntrySummary[] }[] {
  const groups = [{ title: t('common.dataLaunch'), items: entries.filter((e) => e.step == null) }]
  steps.forEach((s, i) => groups.push({ title: `Step ${i + 1}`, items: entries.filter((e) => e.step === s.id) }))
  return groups.filter((g) => g.items.length)
}

export function entryTitle(e: DataEntrySummary): string {
  return e.op || e.host + e.path
}

/** Whether the entry `id` was edited and its recorded answer kept. */
export function canRestore(entries: DataEntrySummary[], id: string | undefined): boolean {
  return entries.some((e) => e.id === id && e.canRestore)
}

/** Two-space JSON when the text parses, otherwise the text as it is; `ok` says whether it is valid JSON. Only whitespace
 *  outside strings changes: values are never parsed and re-written, so 64-bit ids, `1.0` and escapes stay as recorded. */
export function prettyJson(text: string): { text: string; ok: boolean } {
  try {
    JSON.parse(text)
  } catch {
    return { text, ok: false }
  }
  let out = ''
  let depth = 0
  let inString = false
  const newline = () => '\n' + '  '.repeat(depth)
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (inString) {
      out += c
      if (c === '\\') out += text[++i]
      else if (c === '"') inString = false
      continue
    }
    if (c === ' ' || c === '\n' || c === '\r' || c === '\t') continue
    if (c === '"') {
      inString = true
      out += c
    } else if (c === '{' || c === '[') {
      let j = i + 1
      while (/\s/.test(text[j] ?? '')) j++
      if (text[j] === (c === '{' ? '}' : ']')) {
        out += c + text[j]
        i = j
      } else {
        depth++
        out += c + newline()
      }
    } else if (c === '}' || c === ']') {
      depth--
      out += newline() + c
    } else if (c === ',') {
      out += ',' + newline()
    } else if (c === ':') {
      out += ': '
    } else {
      out += c
    }
  }
  return { text: out, ok: true }
}

/** Settings back to the defaults; which endpoints are mocked or background is chosen in the API data panel, so it stays.
 *  The video stays too: the test was recorded with it. */
export function restoredSettings(current?: TestSettings | null): TestSettings {
  const kept = {
    ...(current?.backgroundOverrides && { backgroundOverrides: current.backgroundOverrides }),
    ...(current?.player && { player: current.player }),
  }
  return { ...DEFAULT_SETTINGS, mockEndpoints: current?.mockEndpoints ?? [], ...kept }
}

/** The stored settings with `changes` on top: a form or panel that edits some fields keeps the rest (mocked and
 *  background endpoints, and any field added later). */
export function mergedSettings(stored: TestSettings | null | undefined, changes: Partial<TestSettings>): TestSettings {
  return { ...DEFAULT_SETTINGS, ...stored, ...changes }
}

export type BgChoice = 'auto' | 'on' | 'off'

export function bgChoice(overrides: Record<string, boolean> | undefined, key: string): BgChoice {
  const v = overrides?.[key]
  return v === undefined ? 'auto' : v ? 'on' : 'off'
}

/** A new overrides object with `key` set to `choice`; `auto` drops the key. */
export function setBgChoice(overrides: Record<string, boolean> | undefined, key: string, choice: BgChoice): Record<string, boolean> {
  const next = { ...overrides }
  if (choice === 'auto') delete next[key]
  else next[key] = choice === 'on'
  return next
}

/** Whether the endpoint counts as background: an override wins, else the Host's automatic list. */
export function isBackground(overrides: Record<string, boolean> | undefined, auto: string[], key: string): boolean {
  return overrides?.[key] ?? auto.includes(key)
}

/** What the Host applies to a test without settings. */
export const DEFAULT_SETTINGS: TestSettings = {
  stepTimeout: 10, quiet: 0.3, stableFor: 0.4, idleHorizon: 1.5, selectGap: 0.3, launchTimeout: 30, focusRecheck: 15, waitIgnore: [], mockEndpoints: [],
  screenMaxDiffPercent: 0.1, screenMinSpotPercent: 0.002,
}
