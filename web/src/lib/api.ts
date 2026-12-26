import type { Lang } from './i18n'
import type { ReportRun } from './report'
import { attachmentName } from './transfer'
import type { AppBuild, AppStatus, DataEntrySummary, Detail, ImportMode, ImportPreview, InstalledApp, PrefChange, PrefEntry, PrefFile, RecordedEntry, ReportFile, RunSummary, Simulator, StepScreen, TestRun, TestSummary, UITestCase } from './types'

/** The Host's message of an error answer, with its status. */
async function failure(res: Response) {
  const text = await res.text()
  let message = text
  try {
    message = JSON.parse(text).error?.message ?? text
  } catch {}
  return Object.assign(new Error(message || `${res.status} ${res.statusText}`), { status: res.status })
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(path, init)
  if (!res.ok) throw await failure(res)
  if (res.status === 204) return undefined as T
  return res.json() as Promise<T>
}

const post = (body: unknown): RequestInit => ({
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body),
})

const enc = encodeURIComponent
const testPath = (bundleId: string, id: string) => `/api/tests/${enc(bundleId)}/${enc(id)}`

export const api = {
  simulators: () => request<{ items: Simulator[] }>('/api/simulators').then((r) => r.items),
  apps: (udid: string) => request<{ items: InstalledApp[] }>(`/api/simulators/${udid}/apps`).then((r) => r.items),
  builds: () => request<{ items: AppBuild[] }>('/api/builds').then((r) => r.items),
  status: (udid: string, bundleId: string) =>
    request<AppStatus>(`/api/simulators/${udid}/status?bundleId=${encodeURIComponent(bundleId)}`),
  launch: (body: { udid: string; bundleId?: string; appPath?: string; clear: boolean; firebaseDebug: boolean }) =>
    request<{ bundleId: string; pid?: number }>('/api/launch', post(body)),
  detail: (id: number) => request<Detail>(`/api/net/${id}`),
  clear: (udid?: string) => request<void>('/api/net/clear', post({ udid })),
  clearAnalytics: (udid?: string) => request<void>('/api/analytics/clear', post({ udid })),
  har: async (ids: number[], mask: boolean) => {
    const res = await fetch('/api/har', post({ ids, mask }))
    if (!res.ok) throw new Error(await res.text())
    return res.blob()
  },
  prefs: {
    files: (udid: string, bundleId: string) =>
      request<{ items: PrefFile[] }>(`/api/prefs/files?udid=${enc(udid)}&bundleId=${enc(bundleId)}`).then((r) => r.items),
    read: (udid: string, bundleId: string, fileId: string) =>
      request<{ items: PrefEntry[] }>(`/api/prefs?udid=${enc(udid)}&bundleId=${enc(bundleId)}&file=${enc(fileId)}`).then((r) => r.items),
    save: (udid: string, bundleId: string, fileId: string, change: PrefChange) =>
      request<{ items: PrefEntry[] }>(`/api/prefs?udid=${enc(udid)}&bundleId=${enc(bundleId)}&file=${enc(fileId)}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(change),
      }).then((r) => r.items),
  },
  tests: {
    list: (bundleId: string) => request<{ items: TestSummary[] }>(`/api/tests?bundleId=${enc(bundleId)}`).then((r) => r.items),
    create: (body: { name: string; bundleId: string; udid: string }) => request<UITestCase>('/api/tests', post(body)),
    get: (bundleId: string, id: string) => request<UITestCase>(testPath(bundleId, id)),
    /** Refused when `t.updatedAt` isn't the stored one; the answer has the new one. */
    save: (t: UITestCase) =>
      request<{ updatedAt: number }>(testPath(t.bundleId, t.id), { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(t) }),
    remove: (bundleId: string, id: string) => request<void>(testPath(bundleId, id), { method: 'DELETE' }),
    /** A screen pass can replace an unsettled recording image with a settled played one: `version` keeps the browser
     *  from showing a cached one. */
    stepImage: (bundleId: string, id: string, stepId: string, version = 0) => `${testPath(bundleId, id)}/steps/${enc(stepId)}?v=${version}`,
    /** The opening screen and steps that have a baseline on the device and OS the test was recorded on. */
    baselines: (bundleId: string, id: string) => request<{ ids: string[] }>(`${testPath(bundleId, id)}/baselines`).then((r) => r.ids),
    stepScreen: (bundleId: string, id: string, stepId: string) => request<StepScreen>(`${testPath(bundleId, id)}/steps/${enc(stepId)}/screen`),
    /** Newest first. */
    runs: (bundleId: string, id: string) => request<{ items: RunSummary[] }>(`${testPath(bundleId, id)}/runs`).then((r) => r.items),
    run: (bundleId: string, id: string, runId: string) => request<TestRun>(`${testPath(bundleId, id)}/runs/${enc(runId)}`),
    runImage: (bundleId: string, id: string, runId: string, stepId: string) =>
      `${testPath(bundleId, id)}/runs/${enc(runId)}/steps/${enc(stepId)}`,
    /** The image of one run step with its changed pixels painted over; 404 when none. Both this and the baseline
     *  change in place on an accept: `version` (see `screenVersion`) keeps the browser from showing a cached one. */
    overlayImage: (bundleId: string, id: string, runId: string, stepId: string, version: string) =>
      `${testPath(bundleId, id)}/runs/${enc(runId)}/steps/${enc(stepId)}/overlay?v=${enc(version)}`,
    baselineImage: (bundleId: string, id: string, key: string, stepId: string, version: string) =>
      `${testPath(bundleId, id)}/baselines/${enc(key)}/${enc(stepId)}?v=${enc(version)}`,
    /** Makes one step's played image its baseline, or every differing one without `stepId`. */
    accept: (bundleId: string, id: string, runId: string, stepId?: string) =>
      request<TestRun>(`${testPath(bundleId, id)}/runs/${enc(runId)}/accept`, post(stepId ? { stepId } : {})),
    /** Recorded responses in request order. */
    data: (bundleId: string, id: string) =>
      request<{ items: DataEntrySummary[] }>(`${testPath(bundleId, id)}/data`).then((r) => r.items),
    dataEntry: (bundleId: string, id: string, entryId: string) =>
      request<RecordedEntry>(`${testPath(bundleId, id)}/data/${enc(entryId)}`),
    /** Endpoint keys the Host treats as background on its own, before the test's overrides. */
    background: (bundleId: string, id: string) =>
      request<{ auto: string[] }>(`${testPath(bundleId, id)}/background`).then((r) => r.auto),
    saveEntry: (bundleId: string, id: string, entryId: string, edit: { status: number; body: string }) =>
      request<void>(`${testPath(bundleId, id)}/data/${enc(entryId)}`, { ...post(edit), method: 'PUT' }),
    /** Puts the recorded answer back. */
    restoreEntry: (bundleId: string, id: string, entryId: string) =>
      request<void>(`${testPath(bundleId, id)}/data/${enc(entryId)}/restore`, { method: 'POST' }),
    /** The request goes to the real API from then on. */
    removeEntry: (bundleId: string, id: string, entryId: string) =>
      request<void>(`${testPath(bundleId, id)}/data/${enc(entryId)}`, { method: 'DELETE' }),
    export: async (bundleId: string, id: string) => {
      const res = await fetch(`${testPath(bundleId, id)}/export`)
      if (!res.ok) throw await failure(res)
      return { blob: await res.blob(), name: attachmentName(res.headers.get('Content-Disposition')) }
    },
    importFile: (file: Blob) => request<ImportPreview>('/api/tests/import', { method: 'POST', body: file }),
    confirmImport: (token: string, mode: ImportMode) => request<UITestCase>(`/api/tests/import/${enc(token)}`, post({ mode })),
    cancelImport: (token: string) => request<void>(`/api/tests/import/${enc(token)}`, { method: 'DELETE' }),
    duplicate: (bundleId: string, id: string) => request<UITestCase>(`${testPath(bundleId, id)}/duplicate`, { method: 'POST' }),
  },
  record: {
    /** Answers `{ leadFailed, from }` when recording started although replaying the steps in front failed;
     *  `from` is the first saved step (1-based) the recording replaces. */
    start: (body: { udid: string; bundleId: string; testId: string; fromStepId?: string; firebaseDebug: boolean }) =>
      request<{ leadFailed?: string; from?: number } | undefined>('/api/record/start', post(body)),
    stop: () => request<UITestCase>('/api/record/stop', { method: 'POST' }),
  },
  run: {
    start: (body: { udid: string; bundleId: string; testIds?: string[]; firebaseDebug: boolean }) => request<void>('/api/run/start', post(body)),
    stop: () => request<void>('/api/run/stop', { method: 'POST' }),
  },
  live: {
    stop: () => request<void>('/api/live/stop', { method: 'POST' }),
  },
  reports: {
    /** Takes seconds, more with many runs. */
    make: (bundleId: string, runs: ReportRun[], lang: Lang) => request<ReportFile>('/api/reports', post({ bundleId, runs, lang })),
    download: async (id: string) => {
      const res = await fetch(`/api/reports/${enc(id)}`)
      if (!res.ok) throw await failure(res)
      return { blob: await res.blob(), name: attachmentName(res.headers.get('Content-Disposition'), 'report.html') }
    },
  },
}
