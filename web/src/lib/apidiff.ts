import { endpointKey } from './endpoint.ts'
import type { ApiDiff, RunRequest } from './types'

export type ApiMark = 'background' | 'after' | 'extra' | null

export interface ApiBucket {
  requests: RunRequest[]
  settledAt?: number | null
  api?: ApiDiff | null
}

export const requestKey = (r: RunRequest): string => endpointKey(r.method ?? 'GET', r.host ?? '', r.path ?? '', r.op)

/** The bucket's requests in order, each marked by the first rule that applies: background, after the settle time, extra. */
export function apiRows(b: ApiBucket): { r: RunRequest; key: string; mark: ApiMark }[] {
  return b.requests.map((r) => {
    const key = requestKey(r)
    let mark: ApiMark = null
    if (b.api?.background.includes(key)) mark = 'background'
    else if (r.ts != null && b.settledAt != null && r.ts > b.settledAt) mark = 'after'
    else if (b.api?.extra.includes(key)) mark = 'extra'
    return { r, key, mark }
  })
}
