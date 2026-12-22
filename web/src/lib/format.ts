import { t } from './i18n.ts'
import { playerCheckText } from './player.ts'
import type { Check, Detail, Row, RunStatus, Step, StepTarget } from './types'

export const SENSITIVE = new Set([
  'authorization', 'proxy-authorization', 'cookie', 'set-cookie', 'x-api-key', 'x-auth-token', 'x-access-token',
])

export function maskHeaders(h: Record<string, string>, mask: boolean): [string, string][] {
  return Object.entries(h)
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([k, v]) => [k, mask && SENSITIVE.has(k.toLowerCase()) ? t('common.hidden') : v])
}

export function time(ts: number): string {
  const d = new Date(ts * 1000)
  const p = (n: number, w = 2) => String(n).padStart(w, '0')
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}.${p(d.getMilliseconds(), 3)}`
}

export function size(bytes?: number): string {
  if (bytes == null) return ''
  if (bytes < 1024) return `${bytes} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / 1024 / 1024).toFixed(2)} MB`
}

/** 90 ms · 1.54 s — seconds (2 decimals) from 1000 ms up, so long calls stand out. */
export function duration(ms?: number): string {
  if (ms == null) return ''
  return Math.round(ms) >= 1000 ? `${(ms / 1000).toFixed(2)} s` : `${Math.round(ms)} ms`
}

/** "cancelled" is the app abandoning a request, not a failure QA needs to chase. */
export function isError(r: Row): boolean {
  if (r.kind !== 'net') return false
  if (r.error) return r.error !== 'cancelled'
  return (r.status ?? 0) >= 400
}

export function statusText(r: Row): string {
  if (r.status != null) return String(r.status)
  if (r.error === 'cancelled') return t('common.cancelled')
  return r.error ? 'ERR' : '…'
}

export function prettyBody(body?: string): string {
  if (!body) return ''
  try {
    return JSON.stringify(JSON.parse(body), null, 2)
  } catch {
    return body
  }
}

const shellQuote = (s: string) => `'${s.replace(/'/g, `'\\''`)}'`

export function curl(d: Detail, mask: boolean): string {
  const r = d.row
  const parts = [`curl -X ${r.method ?? 'GET'} ${shellQuote(r.url ?? '')}`]
  for (const [k, v] of maskHeaders(d.reqHeaders, mask)) parts.push(`-H ${shellQuote(`${k}: ${v}`)}`)
  if (d.reqBody) parts.push(`--data-raw ${shellQuote(d.reqBody)}`)
  return parts.join(' \\\n  ')
}

const escapeHtml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

/** Above this size the body is shown as plain text: thousands of spans would make the pane slow. */
export const HIGHLIGHT_LIMIT = 300 * 1024

/**
 * Wraps JSON tokens in spans so they can be coloured: punctuation (j-p), keys (j-key), strings (j-str), numbers and
 * true/false/null (j-lit). The text itself is unchanged apart from HTML escaping. Works on unfinished JSON too, so an
 * editor keeps its colours while typing. Above HIGHLIGHT_LIMIT the text comes back escaped but plain.
 */
export function highlightJson(text: string): string {
  if (text.length > HIGHLIGHT_LIMIT) return escapeHtml(text)
  return escapeHtml(text).replace(
    /("(?:\\.|[^"\\])*")(\s*)(:)?|\b(true|false|null)\b|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?|[{}[\],:]/g,
    (m, str: string | undefined, space: string, colon: string | undefined, lit: string | undefined) => {
      if (str) return colon ? `<span class="j-key">${str}</span>${space}<span class="j-p">:</span>` : `<span class="j-str">${str}</span>${space}`
      if (lit || /^-?\d/.test(m)) return `<span class="j-lit">${m}</span>`
      return `<span class="j-p">${m}</span>`
    },
  )
}

/** Pretty-prints a body and colours it when it is JSON (see highlightJson). Returns escaped HTML. */
export function highlightBody(body?: string): string {
  const text = prettyBody(body)
  if (!text) return ''
  let isJson = false
  try { JSON.parse(text); isJson = true } catch {}
  return isJson ? highlightJson(text) : escapeHtml(text)
}

/** Same text as AXMatch.describe on the Host: `"label" → key`, `#id → key`, `(x, y) → key`, `key`. */
export function describeStep(step: Step): string {
  const key = step.action.press
  const t = step.target
  if (!t) return key
  if (t.label) return `"${t.label}" → ${key}`
  if (t.identifier) return `#${t.identifier} → ${key}`
  return `(${Math.round(t.frame.x)}, ${Math.round(t.frame.y)}) → ${key}`
}

/** `text` is a getter, so it follows the language switch. */
export const RUN_STATUS: Record<RunStatus, { readonly text: string; pill: string }> = {
  running: { get text() { return t('common.playing') }, pill: 'neutral' },
  passed: { get text() { return t('common.passed') }, pill: 'ok' },
  failed: { get text() { return t('common.failed') }, pill: 'err' },
  error: { get text() { return t('common.cantPlay') }, pill: 'err' },
  stopped: { get text() { return t('common.stopped') }, pill: 'neutral' },
}

export const shortDate = (ts: number) => new Date(ts * 1000).toLocaleString('en-GB', { dateStyle: 'short', timeStyle: 'short' })

/** Same text as StepTarget.describe on the Host. */
export function describeTarget(t?: StepTarget): string {
  if (!t) return ''
  if (t.label) return `"${t.label}"`
  if (t.identifier) return `#${t.identifier}`
  return `(${Math.round(t.frame.x)}, ${Math.round(t.frame.y)})`
}

/** `name`, plus ` (k=v, …)` with params sorted by key; same as CheckEval.eventText on the Host. */
export function eventText(name: string, params: Record<string, string> = {}): string {
  const keys = Object.keys(params).sort()
  return keys.length ? `${name} (${keys.map((k) => `${k}=${params[k]}`).join(', ')})` : name
}

/** Same Thai text as Check.describe on the Host. */
export function describeCheck(c: Check): string {
  switch (c.kind) {
    case 'textIs': return t('common.checkTextIs', { text: c.text ?? '' })
    case 'textContains': return t('common.checkTextContains', { text: c.text ?? '' })
    case 'visible': return t('common.checkVisible', { target: describeTarget(c.element) })
    case 'focusIs': return t('common.checkFocusIs', { target: describeTarget(c.element) })
    case 'apiCalled': return t('common.checkApiCalled', { api: c.api ?? '' })
    case 'noApiErrors': return t('common.checkNoApiErrors')
    case 'eventSent': return t('common.checkEventSent', { event: eventText(c.event ?? '', c.params) })
    case 'apiMatchesRecording': return t('common.checkApiMatches')
    default: return playerCheckText(c, t)
  }
}

/** Confirmation text before re-recording from step `n` (1-based). */
export const rerecordPrompt = (n: number) =>
  n === 1 ? t('common.rerecordAll') : t('common.rerecordFrom', { n, prev: n - 1 })
