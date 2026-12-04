import type { AppBuild, AppStatus, Detail, InstalledApp, Simulator } from './types'

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(path, init)
  if (!res.ok) {
    const text = await res.text()
    let message = text
    try {
      message = JSON.parse(text).error?.message ?? text
    } catch {}
    throw new Error(message || `${res.status} ${res.statusText}`)
  }
  if (res.status === 204) return undefined as T
  return res.json() as Promise<T>
}

const post = (body: unknown): RequestInit => ({
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body),
})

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
}
