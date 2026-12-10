import type { DataEntrySummary } from './types'

/** The name of an API endpoint a test can mock; the same rule as the Host's key. A path is cut at `?`, then loses
 *  one trailing `/` (except `/` itself). */
export function endpointKey(method: string, host: string, path: string, op: string | null | undefined): string {
  if (op) return 'gql:' + op
  const p = path.split('?')[0]
  return method.toUpperCase() + ' ' + host.toLowerCase() + (p.length > 1 && p.endsWith('/') ? p.slice(0, -1) : p)
}

/** The Host's excluded host prefixes when a test leaves the list empty. */
export const EXCLUDE_DEFAULTS = ['iam.', 'identity']

/** Hosts that always use the real API: login and token services. */
export function isExcludedHost(host: string, list: string[]): boolean {
  const h = host.toLowerCase()
  return (list.length ? list : EXCLUDE_DEFAULTS).some((p) => h.startsWith(p.toLowerCase()))
}

/** The distinct endpoints of the recorded entries, in first-seen order, with how many entries each has. */
export function endpointsOf(entries: DataEntrySummary[]): { key: string; uses: number }[] {
  const uses = new Map<string, number>()
  for (const e of entries) {
    const k = endpointKey(e.method, e.host, e.path, e.op)
    uses.set(k, (uses.get(k) ?? 0) + 1)
  }
  return [...uses].map(([key, n]) => ({ key, uses: n }))
}

/** `mocked` with `keys` added or removed, keeping its order and without duplicates. */
export function setMocked(mocked: string[], keys: string[], on: boolean): string[] {
  if (!on) return mocked.filter((k) => !keys.includes(k))
  return [...mocked, ...keys.filter((k, i) => !mocked.includes(k) && keys.indexOf(k) === i)]
}
