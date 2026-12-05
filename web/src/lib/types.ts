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
  ts: number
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
}

export interface TestSummary {
  id: string
  name: string
  bundleId: string
  stepCount: number
  updatedAt: number
}

/** The recording in progress; `steps` are the live session steps, not yet saved into the test's list. */
export interface RecordingState {
  udid: string
  bundleId: string
  testId: string
  connected: boolean
  steps: Step[]
}
