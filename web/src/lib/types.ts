export type Category = 'api' | 'image' | 'analytics' | 'ads' | 'media' | 'other'

export interface Row {
  id: number
  kind: 'net' | 'screen'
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
