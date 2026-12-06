import type { DataEntrySummary, DataMode, RunStep, RunSummary, Step, TestRun } from './types'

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

const TEST_BADGES: Record<RunSummary['status'], Badge> = {
  passed: { label: 'ผ่าน', tone: 'ok' },
  failed: { label: 'ไม่ผ่าน', tone: 'err' },
  error: { label: 'ผิดพลาด', tone: 'err' },
  stopped: { label: 'หยุด', tone: 'neutral' },
  running: { label: 'กำลังเล่น', tone: 'neutral' },
}

export function testBadge(r?: RunSummary): Badge {
  return r ? { ...TEST_BADGES[r.status] } : { label: 'ยังไม่เล่น', tone: 'neutral' }
}

export function tabBadge(
  results: (RunSummary | undefined)[],
  recording: boolean,
  playing: boolean,
): Badge | null {
  if (recording) return { label: 'กำลังบันทึก', tone: 'err' }
  if (playing) return { label: 'กำลังเล่น', tone: 'neutral' }
  const failed = results.filter((r) => r?.status === 'failed' || r?.status === 'error').length
  if (failed > 0) return { label: `${failed} ไม่ผ่าน`, tone: 'err' }
  const passed = results.filter((r) => r?.status === 'passed').length
  if (passed > 0) return { label: `${passed} ผ่าน`, tone: 'ok' }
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

/** The recording banner: the app relaunches first, then QA uses it in Simulator. */
export function recordingText(connected: boolean): string {
  return connected ? 'กำลังบันทึก — ใช้แอปในหน้าต่าง Simulator ได้เลย' : 'กำลังเปิดแอป…'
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
  return state === 'connected' ? 'เชื่อมต่อแล้ว'
    : relaunching ? 'กำลังเปิดแอป…'
    : state === 'running' ? 'เปิดอยู่ แต่ยังไม่เชื่อมต่อ'
    : state === 'idle' ? 'ยังไม่ได้เปิด'
    : 'ยังไม่ได้เลือกแอป'
}

/** Width of the Network and Firebase view below which the detail covers the list instead of docking beside it.
 *  app.css and NetList.svelte use the same value in their `@container cols` queries. */
export const COLS_DOCK_MIN = 1000

const TRAIT_BUTTON = 0x1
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

export type NodeGroup = 'ปุ่ม' | 'ลิงก์' | 'หัวข้อ' | 'ข้อความ' | 'อื่น ๆ'
/** Display order of the groups in AddCheck's element list. */
export const NODE_GROUPS: NodeGroup[] = ['ปุ่ม', 'ลิงก์', 'หัวข้อ', 'ข้อความ', 'อื่น ๆ']

/** The component type of an accessibility node, by its UIAccessibility traits; the first match wins. */
export function nodeGroup(traits: number): NodeGroup {
  if (traits & TRAIT_BUTTON) return 'ปุ่ม'
  if (traits & TRAIT_LINK) return 'ลิงก์'
  if (traits & TRAIT_HEADER) return 'หัวข้อ'
  if (traits & TRAIT_STATIC_TEXT) return 'ข้อความ'
  return 'อื่น ๆ'
}

export function dataModeText(mode?: DataMode): string {
  return mode === 'recorded' ? 'ที่บันทึกไว้' : 'จริง'
}

/** Recorded entries grouped as the panel lists them: the launch first, then each step in order. Entries of steps
 *  the test no longer has are dropped; empty groups are left out. */
export function groupEntries(entries: DataEntrySummary[], steps: { id: string }[]): { title: string; items: DataEntrySummary[] }[] {
  const groups = [{ title: 'การเปิดแอป', items: entries.filter((e) => e.step == null) }]
  steps.forEach((s, i) => groups.push({ title: `Step ${i + 1}`, items: entries.filter((e) => e.step === s.id) }))
  return groups.filter((g) => g.items.length)
}

export function entryTitle(e: DataEntrySummary): string {
  return e.op || e.host + e.path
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

/** Shown over the recorded data while the test plays on the real API, where edits here have no effect. */
export function dataPanelNote(mode?: DataMode): string | null {
  return mode === 'recorded' ? null : 'test นี้ใช้ข้อมูล API จริงอยู่ — ที่แก้ตรงนี้จะใช้ก็ต่อเมื่อตั้ง "ข้อมูล API" ในตั้งค่าของ test เป็น "ที่บันทึกไว้"'
}
