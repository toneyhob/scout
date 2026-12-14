import type { PrefEntry } from './types'

/** Key prefixes that belong to SDKs and the system rather than the app. */
export const SDK_PREFIXES: readonly string[] = [
  'AppsFlyer',
  'com.firebase',
  'com.google',
  'com.crashlytics',
  '/google/',
  'GUL',
  'FIR',
  'APM',
  '__gads__',
  'com.apple.',
  'NSLanguages',
  'AppleLanguages',
  'AppleLocale',
  'com.bitmovin',
]

export const isSdkKey = (key: string): boolean => SDK_PREFIXES.some((p) => key.startsWith(p))

export const isSecretKey = (key: string): boolean => /token|password|secret|session|auth/i.test(key)

const MIN_MS = Date.UTC(2010, 0, 1)
const MAX_MS = Date.UTC(2101, 0, 1)
const SINCE_2001_MS = Date.UTC(2001, 0, 1)

const inRange = (ms: number): string | undefined => (ms >= MIN_MS && ms < MAX_MS ? new Date(ms).toISOString() : undefined)

/** Readable dates a stored value could stand for: Unix seconds or milliseconds, seconds since 2001, or ISO 8601. */
export function timeHints(text: string): { unix?: string; since2001?: string; iso?: string } {
  const s = text.trim()
  const out: { unix?: string; since2001?: string; iso?: string } = {}
  if (/^-?\d+(\.\d+)?$/.test(s)) {
    const n = Number(s)
    const digits = s.replace(/^-/, '').split('.')[0].length
    const unix = inRange(digits > 11 ? n : n * 1000)
    if (unix) out.unix = unix
    const since2001 = inRange(SINCE_2001_MS + n * 1000)
    if (since2001) out.since2001 = since2001
  } else if (/^\d{4}-\d{2}-\d{2}/.test(s)) {
    const ms = Date.parse(s)
    if (!Number.isNaN(ms)) out.iso = new Date(ms).toISOString()
  }
  return out
}

/** A message key when `text` cannot be saved as the entry's type, else null. */
export function checkEdit(e: PrefEntry, text: string): string | null {
  switch (e.type) {
    case 'integer':
      return /^-?\d+$/.test(text) ? null : 'storage.badInteger'
    case 'real':
      return text.trim() === '' || !Number.isFinite(Number(text)) ? 'storage.badReal' : null
    case 'bool':
      return text === 'true' || text === 'false' ? null : 'storage.badBool'
    case 'data':
    case 'array':
    case 'dict':
      try {
        JSON.parse(text)
        return null
      } catch {
        return 'storage.badJson'
      }
    case 'date':
      return Number.isNaN(Date.parse(text)) ? 'storage.badDate' : null
    default:
      return null
  }
}
