export type Category = 'api' | 'image' | 'analytics' | 'ads' | 'media' | 'other'

export interface Row {
  id: number
  /** screen: Firebase screen_view · nav: a view controller started to appear (viewWillAppear) */
  kind: 'net' | 'screen' | 'nav'
  udid: string
  bundleId?: string
  ts: number
  method?: string
  url?: string
  host?: string
  path?: string
  status?: number
  mime?: string
  durationMs?: number
  bytesIn?: number
  bytesOut?: number
  error?: string
  op?: string
  cat?: Category
  truncated?: boolean
  /** Answered by the probe from the test's recorded data. */
  served?: boolean
  screen?: string
  /** View controller instance of a nav row; the same value means the same screen came back. */
  vc?: string
  /** UI only: second line of a separator. */
  hint?: string
}

export interface Detail {
  row: Row
  reqHeaders: Record<string, string>
  respHeaders: Record<string, string>
  reqBody?: string
  respBody?: string
}

export interface ProbeInfo {
  conn: number
  udid: string
  bundleId: string
  appVersion: string
  appBuild: string
  osVersion: string
  pid: number
  connectedAt: number
  hooks: Record<string, string>
  /** Rows the probe threw away because it could not send fast enough (F-NET-08). */
  dropped: number
}

export interface Simulator {
  udid: string
  name: string
  runtime: string
  state: string
}

export interface InstalledApp {
  bundleId: string
  name: string
  version: string
}

export interface AppBuild {
  path: string
  bundleId: string
  name: string
  version: string
  build: string
  configuration: string
  modified: number
}

export interface AppStatus {
  booted: boolean
  running: boolean
  pid?: number
  probeConnected: boolean
}

/** One row of the Firebase timeline (Goal 2). */
export interface AnaEvent {
  id: number
  udid: string
  bundleId?: string
  ts: number
  kind: 'event' | 'reset'
  name?: string
  params?: Record<string, unknown>
  /** hook: the app called logEvent · debug-log: an automatic event from the SDK's debug log. */
  source: 'hook' | 'debug-log'
}

/** What the app last set on the SDK for one simulator + app. */
export interface AnaState {
  udid: string
  bundleId: string
  userId?: string
  userProps: Record<string, string>
  defaultParams?: Record<string, unknown>
  updatedAt: number
}

export type RemoteKey = 'up' | 'down' | 'left' | 'right' | 'select' | 'menu' | 'playPause'

export interface Rect {
  x: number
  y: number
  w: number
  h: number
}

export interface StepTarget {
  identifier?: string
  label?: string
  frame: Rect
}

export interface Step {
  id: string
  action: { press: RemoteKey }
  /** The element focused before the press. */
  target?: StepTarget
  /** Whether the step's image exists on the Host. */
  screenshot: boolean
  /** Whether the Host kept the step's screen data, which adding a check needs. False for older steps. */
  screen: boolean
  ts: number
  checks?: Check[]
}

export type PlayerCheckKind =
  | 'playerStatus' | 'playerPosition' | 'playerSkipped' | 'playerAudio' | 'playerSubtitles' | 'playerSubtitleText'
  | 'playerPicture' | 'playerLoads' | 'playerError' | 'playerNoErrors'
export type CheckKind =
  | 'textIs' | 'textContains' | 'visible' | 'focusIs' | 'apiCalled' | 'noApiErrors' | 'eventSent' | 'apiMatchesRecording' | PlayerCheckKind

/** `playerPosition`: at, atLeast. `playerPicture`: atLeast, atMost. `playerLoads`: exactly, atLeast, atMost. */
export type CheckCompare = 'at' | 'atLeast' | 'atMost' | 'exactly'

export interface Check {
  /** `c-` + 8 hex; empty when sent for the Host to assign. */
  id: string
  kind: CheckKind
  element?: StepTarget
  onFocus?: boolean
  /** textIs, textContains, playerSubtitleText. */
  text?: string
  /** apiCalled: GraphQL op, or a path substring. */
  api?: string
  event?: string
  /** eventSent: each must match as text. */
  params?: Record<string, string>
  /** playerStatus: playing, paused or ended. */
  status?: PlayerStatus
  /** playerPosition: the position. playerSkipped: how far, negative for back. */
  seconds?: number
  /** playerPosition at, playerSkipped; the Host takes 2 s without one. */
  tolerance?: number
  /** playerPicture: lines. playerLoads: times. */
  number?: number
  compare?: CheckCompare
  /** playerAudio, playerSubtitles. Subtitles off: missing in a saved check, null in the form (missing there means not chosen). */
  option?: PlayerOption | null
  /** playerError: error code or HTTP status; missing means any error. */
  code?: number
  /** Seconds from the press that a player check may take. */
  within?: number
}

export type PlayerStatus = 'none' | 'loading' | 'playing' | 'paused' | 'buffering' | 'ended' | 'failed'

export interface PlayerOption {
  name: string
  language?: string
}

/** What the app's main player was doing at one moment. */
export interface PlayerState {
  status: PlayerStatus
  position: number
  /** Missing when live. */
  duration?: number
  rate: number
  muted: boolean
  audio?: PlayerOption
  audioOptions: PlayerOption[]
  /** Missing when off. */
  subtitle?: PlayerOption
  subtitleOptions: PlayerOption[]
  subtitleText?: string
  videoHeight?: number
  maxHeight?: number
  stalls: number
  droppedFrames: number
  bitrate?: number
  /** In screen points. */
  videoRect?: { x: number; y: number; width: number; height: number }
  /** How many players the app had. */
  players: number
  /** False until the audio and subtitle lists are loaded. */
  tracksKnown?: boolean
}

export interface PlayerEvent {
  ts: number
  player: number
  /** The player was the main one when this happened. */
  main: boolean
  /** `answer` is the video server's, not a player's. */
  kind: 'load' | 'state' | 'jump' | 'audio' | 'subtitle' | 'stall' | 'ended' | 'error' | 'answer'
  /** jump */
  from?: number
  to?: number
  /** state */
  status?: PlayerStatus
  /** audio, subtitle (missing = off); load, answer: host and last path component. */
  name?: string
  /** error; answer has `http` only. */
  domain?: string
  code?: number
  http?: number
  message?: string
}

export interface CheckResult {
  checkId: string
  passed: boolean
  expected: string
  actual: string
}

export interface RunEvent {
  name: string
  params: Record<string, string>
}

export interface AXNode {
  label?: string
  value?: string
  identifier?: string
  traits: number
  frame: Rect
}

export interface AXSnapshot {
  nodes: AXNode[]
  focus?: Rect
}

/** What the app showed and did during one recorded step. */
export interface StepScreen {
  snapshot: AXSnapshot | null
  /** The node the Host treats as focused. */
  focused: StepTarget | null
  requests: RunRequest[]
  events: RunEvent[]
  /** When the screen settled, same clock as `RunRequest.ts`. */
  settledAt?: number | null
  /** Missing without a player, and in recordings made before players were read. */
  player?: PlayerState
  playerEvents?: PlayerEvent[]
  /** The opening screen only: when the app was launched, same clock as the events. Missing in older recordings. */
  launchedAt?: number
}

/** What the player did on one recorded screen; empty when the Host has no such screen. */
export interface RecordedPlayer extends Pick<StepScreen, 'player' | 'playerEvents' | 'launchedAt'> {
  /** It could not be read. */
  failed?: boolean
}

/** Which video plays in a launch made for the test. */
export interface PlayerSettings {
  /** The app's own stream, SCOUT's test clip, or the stream at `url`. */
  video: 'app' | 'scout' | 'url'
  url?: string
  /** The stream answers `status` for the first `loads` loads, or every time without `loads`. */
  fail?: { status: number; loads?: number }
}

/** Replay tuning, in seconds. Missing in tests written before replay existed. */
export interface TestSettings {
  stepTimeout: number
  quiet: number
  /** Seconds the screen must stay unchanged to count as settled. */
  stableFor: number
  /** Seconds ahead the app's pending timers are counted as busy. */
  idleHorizon: number
  selectGap: number
  launchTimeout: number
  focusRecheck: number
  /** URL substrings that are not counted as in flight. */
  waitIgnore: string[]
  /** Endpoint keys answered from the recorded data; the rest call the real API. */
  mockEndpoints: string[]
  /** Endpoint key -> true is always background, false is never; the rest follow the Host's rule. */
  backgroundOverrides?: Record<string, boolean>
  /** Host prefixes never recorded or answered; empty means the Host's defaults. */
  dataExcludeHosts?: string[]
  /** Query parameters left out when matching; empty means the Host's defaults. */
  volatileParams?: string[]
  /** Most pixels (%) that may differ from the baseline before a screen counts as differing. */
  screenMaxDiffPercent?: number
  /** Smallest changed region (% of the screen) that counts as a spot. */
  screenMinSpotPercent?: number
  /** Missing plays the app's own video. */
  player?: PlayerSettings
}

/** One recorded response as the data list shows it; `step` null is the app's launch. */
export interface DataEntrySummary {
  id: string
  step: string | null
  method: string
  host: string
  path: string
  op: string | null
  status: number
  edited: boolean
  /** Body length in bytes. */
  size: number
  /** The recorded answer behind the edit was kept. */
  canRestore: boolean
}

export interface RecordedEntry {
  id: string
  step?: string | null
  method: string
  url: string
  op?: string | null
  vars?: string | null
  status: number
  headers: Record<string, string>
  body: string
  edited: boolean
}

export interface UITestCase {
  schema: number
  id: string
  name: string
  bundleId: string
  platform: string
  device: string
  osVersion: string
  createdAt: number
  updatedAt: number
  steps: Step[]
  settings?: TestSettings | null
  /** Checks on the screen the app opens on, before step 1. */
  launchChecks: Check[]
  /** Whether that screen's screenshot is kept. False in tests recorded before it was. */
  launchScreenshot: boolean
}

export type ImportMode = 'new' | 'copy' | 'replace'

/** What an uploaded `.scout` file holds, and the local test it would meet. Times are in seconds. */
export interface ImportPreview {
  token: string
  name: string
  bundleId: string
  testId: string
  platform: string
  device: string
  osVersion: string
  stepCount: number
  responseCount: number
  exportedAt: number
  changedAt: number
  /** The file's SCOUT version, when it is newer than this one. */
  newerVersion?: string
  /** `changedAt` is 0 when the local test can't be read. */
  existing?: { name: string; changedAt: number }
  /** The video the test plays; missing when it plays the app's own. */
  player?: PlayerSettings
}

export interface TestSummary {
  id: string
  name: string
  bundleId: string
  stepCount: number
  updatedAt: number
  lastRun?: RunSummary
  /** Endpoints the test mocks. */
  mockCount?: number
}

/** The recording in progress; `steps` are the live session steps, not yet saved into the test's list. */
export interface RecordingState {
  udid: string
  bundleId: string
  testId: string
  connected: boolean
  steps: Step[]
  /** Saved steps kept in front of the recorded ones. */
  keep: number
}

export type RunStatus = 'running' | 'passed' | 'failed' | 'error' | 'stopped'
export type StepStatus = 'pending' | 'passed' | 'failed' | 'skipped'

export interface RunRequest {
  method?: string
  host?: string
  path?: string
  status?: number
  op?: string
  error?: string
  durationMs?: number
  /** Answered from the test's recorded data. */
  served?: boolean
  /** Start time, same clock as `StepScreen.settledAt`. */
  ts?: number
}

/** A step's APIs against the recording; each entry is an endpoint key. */
export interface ApiDiff {
  extra: string[]
  missing: string[]
  background: string[]
  /** False when the recording has no settle time, so the whole window was compared. */
  cut: boolean
}

/** What happened while the app opened, before step 1. */
export interface RunLaunch {
  requests: RunRequest[]
  events: string[]
  dataMisses: RunRequest[]
  settledAt?: number
  api?: ApiDiff
  checks: CheckResult[]
  /** Whether the run kept the opening screen's image. */
  screenshot: boolean
  settled: boolean
  settleReason?: 'appBusy' | 'screenMoving'
  screen?: ScreenResult
  /** Missing without a player, and when it could not be read. */
  player?: PlayerState
  playerEvents?: PlayerEvent[]
  /** When the launch began, same clock as the events. Missing in older runs. */
  launchedAt?: number
  /** A stop left some of its checks without a result. */
  unjudged?: boolean
}

export type SpotKind = 'focusMoved' | 'moved' | 'missing' | 'appeared' | 'relabeled' | 'changed'

/** One region of a screen that differs from its baseline. */
export interface ScreenSpot {
  /** Fractions 0..1 of the image, top-left origin. */
  x: number
  y: number
  w: number
  h: number
  changedPercent: number
  kind: SpotKind
  a?: string
  b?: string
  /** Points, after minus before. */
  dx?: number
  dy?: number
}

export interface ScreenResult {
  status: 'match' | 'differs' | 'skipped' | 'noBaseline' | 'newBaseline'
  skip?: 'editedData' | 'renamed' | 'notPlayed' | 'video'
  diffPercent?: number
  maskedPercent?: number
  spots: ScreenSpot[]
  sizeMismatch: boolean
  /** The step used the real API, so its data may have changed by itself. */
  realApi: boolean
  /** "recording", or the id of the run the baseline came from. */
  baseline?: string
}

export interface RunStep {
  stepId: string
  status: StepStatus
  startedAt?: number
  durationMs?: number
  settled: boolean
  screenshot: boolean
  /** Thai, ready to show. */
  error?: string
  expected?: string
  actual?: string
  requests: RunRequest[]
  events: string[]
  checks?: CheckResult[]
  /** Recorded mode: calls the recorded data did not answer that then failed on the real API. */
  dataMisses?: RunRequest[]
  settledAt?: number
  /** Why the step did not settle: the app stayed busy, or the screen kept moving. */
  settleReason?: 'appBusy' | 'screenMoving'
  api?: ApiDiff
  screen?: ScreenResult
  /** Missing without a player, and when it could not be read. */
  player?: PlayerState
  playerEvents?: PlayerEvent[]
  frameSettled?: boolean
  frameCopied?: boolean
  /** When the key was pressed, same clock as the events. Missing without a press, and in older runs. */
  pressedAt?: number
}

export interface RunSummary {
  id: string
  status: RunStatus
  startedAt: number
  finishedAt?: number
  passed: number
  failed: number
  unsettled: number
  /** A check on the opening screen failed; `failed` counts steps only. */
  launchFailed?: boolean
  screensMatch?: number
  screensDiffer?: number
}

export interface TestRun {
  schema: number
  /** `r-` + 8 hex. */
  id: string
  testId: string
  bundleId: string
  udid: string
  device: string
  osVersion: string
  startedAt: number
  finishedAt?: number
  status: RunStatus
  error?: string
  /** Something the results may depend on, in English from the Host. */
  warning?: string
  launch?: RunLaunch
  steps: RunStep[]
  /** Screens are still being compared with their baselines. */
  screensPending?: boolean
}

/** A report the Host made; `path` is where it stays on this Mac. */
export interface ReportFile {
  id: string
  name: string
  path: string
  size: number
}

export type RunPhase = 'preparing' | 'launching' | 'playing'

/** The running queue; null on the wire when idle. */
export interface RunProgress {
  udid: string
  bundleId: string
  /** Test ids. */
  queue: string[]
  index: number
  phase: RunPhase
  current?: TestRun
  /** Keyed by test id. */
  finished: Record<string, RunSummary>
}

/** The app an AI or a script controls through the Host. */
export interface LiveState {
  status: 'idle' | 'starting' | 'ready' | 'failed'
  udid?: string
  bundleId?: string
  testId?: string
  needsOpen: boolean
  reason?: string
}

export type PrefType = 'string' | 'integer' | 'real' | 'bool' | 'date' | 'data' | 'array' | 'dict'

/** One UserDefaults key. `value` is the text shown and edited, `json` the pretty-printed form of data, arrays and dicts. */
export interface PrefEntry {
  key: string
  type: PrefType
  value?: string
  json?: string
  size?: number
  editable: boolean
}

export interface PrefFile {
  id: string
  label: string
}

/** Staged edits: `set` holds the new text of each changed key. */
export interface PrefChange {
  set: Record<string, string>
  delete: string[]
}
