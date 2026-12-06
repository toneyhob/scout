import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  methodTone,
  statusTone,
  durationWidth,
  testBadge,
  tabBadge,
  joinRun,
  stepNode,
  recordingText,
  historyOrder,
  initialTheme,
  connectionText,
  looksLikeImage,
  nodeGroup,
  NODE_GROUPS,
  dataModeText,
  groupEntries,
  entryTitle,
  prettyJson,
  dataPanelNote,
} from '../src/lib/ui.ts'
import type { DataEntrySummary, RunSummary, RunStatus, Step, TestRun, RunStep } from '../src/lib/types.ts'

const summary = (status: RunStatus, id = 'r'): RunSummary => ({
  id,
  status,
  startedAt: 0,
  passed: 0,
  failed: 0,
  unsettled: 0,
})
const step = (id: string): Step => ({
  id,
  action: { press: 'select' } as Step['action'],
  screenshot: false,
  screen: false,
  ts: 0,
})
const runStep = (stepId: string): RunStep => ({
  stepId,
  status: 'passed',
  settled: true,
  screenshot: false,
  requests: [],
  events: [],
})
const run = (ids: string[]): TestRun => ({
  schema: 1,
  id: 'r-00000000',
  testId: 't',
  bundleId: 'b',
  udid: 'u',
  device: 'd',
  osVersion: '1',
  startedAt: 0,
  status: 'passed',
  steps: ids.map(runStep),
})

test('methodTone', () => {
  assert.equal(methodTone('GET'), 'get')
  assert.equal(methodTone('get'), 'get')
  for (const m of ['POST', 'PUT', 'PATCH', 'DELETE']) assert.equal(methodTone(m), 'write')
  for (const m of ['HEAD', 'OPTIONS', undefined]) assert.equal(methodTone(m), 'neutral')
})

test('statusTone', () => {
  assert.equal(statusTone(200), 'ok')
  assert.equal(statusTone(204), 'ok')
  assert.equal(statusTone(301), 'neutral')
  assert.equal(statusTone(404), 'warn')
  assert.equal(statusTone(500), 'err')
  assert.equal(statusTone(503), 'err')
  assert.equal(statusTone(undefined, 'timed out'), 'err')
  assert.equal(statusTone(undefined, 'The Internet connection appears to be offline.'), 'err')
  assert.equal(statusTone(undefined, 'cancelled'), 'neutral')
  assert.equal(statusTone(undefined, undefined), 'neutral')
})

test('durationWidth', () => {
  assert.equal(durationWidth(150, 300), 50)
  assert.equal(durationWidth(300, 300), 100)
  assert.equal(durationWidth(5000, 8000), 100)
  assert.equal(durationWidth(1500, 8000), 50)
  assert.equal(durationWidth(undefined, 300), 0)
  assert.equal(durationWidth(10, 0), 100)
})

test('testBadge', () => {
  assert.deepEqual(testBadge(undefined), { label: 'ยังไม่เล่น', tone: 'neutral' })
  assert.deepEqual(testBadge(summary('passed')), { label: 'ผ่าน', tone: 'ok' })
  assert.deepEqual(testBadge(summary('failed')), { label: 'ไม่ผ่าน', tone: 'err' })
  assert.deepEqual(testBadge(summary('error')), { label: 'ผิดพลาด', tone: 'err' })
  assert.deepEqual(testBadge(summary('stopped')), { label: 'หยุด', tone: 'neutral' })
  assert.deepEqual(testBadge(summary('running')), { label: 'กำลังเล่น', tone: 'neutral' })
})

test('tabBadge', () => {
  const p = summary('passed')
  const f = summary('failed')
  const e = summary('error')
  assert.deepEqual(tabBadge([p], true, true), { label: 'กำลังบันทึก', tone: 'err' })
  assert.deepEqual(tabBadge([f], true, false), { label: 'กำลังบันทึก', tone: 'err' })
  assert.deepEqual(tabBadge([f], false, true), { label: 'กำลังเล่น', tone: 'neutral' })
  assert.deepEqual(tabBadge([f, e, p], false, false), { label: '2 ไม่ผ่าน', tone: 'err' })
  assert.deepEqual(tabBadge([p, p, undefined], false, false), { label: '2 ผ่าน', tone: 'ok' })
  assert.equal(tabBadge([summary('stopped'), undefined], false, false), null)
  assert.equal(tabBadge([], false, false), null)
})

test('joinRun', () => {
  const steps = [step('a'), step('b'), step('c')]
  const full = joinRun(steps, run(['a', 'b', 'c']))
  assert.equal(full.stale, false)
  assert.deepEqual(full.rows.map((r) => r.result?.stepId), ['a', 'b', 'c'])

  const none = joinRun(steps, null)
  assert.equal(none.stale, false)
  assert.deepEqual(none.rows.map((r) => r.result), [undefined, undefined, undefined])
  assert.equal(joinRun(steps).stale, false)

  const missing = joinRun(steps, run(['a', 'c']))
  assert.equal(missing.stale, true)
  assert.deepEqual(missing.rows.map((r) => r.result?.stepId), ['a', undefined, 'c'])

  const extra = joinRun(steps, run(['a', 'b', 'c', 'x']))
  assert.equal(extra.stale, true)
  assert.deepEqual(extra.rows.map((r) => r.step.id), ['a', 'b', 'c'])
})

test('stepNode', () => {
  const rs = (status: RunStep['status'], settled = true): RunStep => ({ ...runStep('a'), status, settled })
  assert.equal(stepNode(undefined, false), 'number')
  assert.equal(stepNode(rs('passed'), false), 'number')
  assert.equal(stepNode(undefined, true), 'missing')
  assert.equal(stepNode(rs('pending'), true), 'pending')
  assert.equal(stepNode(rs('pending'), true, true), 'playing')
  assert.equal(stepNode(rs('passed'), true), 'passed')
  assert.equal(stepNode(rs('passed', false), true), 'unsettled')
  assert.equal(stepNode(rs('failed'), true, true), 'failed')
  assert.equal(stepNode(rs('skipped'), true), 'skipped')
})

test('recordingText', () => {
  assert.equal(recordingText(true), 'กำลังบันทึก — ใช้แอปในหน้าต่าง Simulator ได้เลย')
  assert.equal(recordingText(false), 'กำลังเปิดแอป…')
})

test('historyOrder', () => {
  const mk = (n: number) => Array.from({ length: n }, (_, i) => summary('passed', `r${n - i}`))
  assert.deepEqual(historyOrder(mk(5), 3).map((r) => r.id), ['r3', 'r4', 'r5'])
  const all = historyOrder(mk(25))
  assert.equal(all.length, 20)
  assert.equal(all[0].id, 'r6')
  assert.equal(all[19].id, 'r25')
})

test('initialTheme', () => {
  assert.equal(initialTheme('dark', false), 'dark')
  assert.equal(initialTheme('light', true), 'light')
  assert.equal(initialTheme(null, true), 'dark')
  assert.equal(initialTheme(null, false), 'light')
  assert.equal(initialTheme('junk', true), 'dark')
})

test('connectionText', () => {
  assert.equal(connectionText('connected', true), 'เชื่อมต่อแล้ว')
  assert.equal(connectionText('running', true), 'กำลังเปิดแอป…')
  assert.equal(connectionText('running', false), 'เปิดอยู่ แต่ยังไม่เชื่อมต่อ')
  assert.equal(connectionText('idle', false), 'ยังไม่ได้เปิด')
  assert.equal(connectionText('none', false), 'ยังไม่ได้เลือกแอป')
})

test('looksLikeImage', () => {
  assert.equal(looksLikeImage('logo_tvs_now_white', 0x4), true)
  assert.equal(looksLikeImage('img_avatar_placeholder', 0x1), true)
  assert.equal(looksLikeImage('ic_edit', 0x1), true)
  assert.equal(looksLikeImage('img_only_now', 0x101), true)
  assert.equal(looksLikeImage('Logo', 0x4), true)
  for (const t of ['Profile1', 'Kids', 'ton3', '224', 'เลือกผู้ชม', 'เหลืออีก 2 น., รักนี้บังคับแต่ง [ E1 ]', 'The Voice 2026 LIVE']) {
    assert.equal(looksLikeImage(t, 0x1), false, t)
    assert.equal(looksLikeImage(t, 0x40), false, t)
  }
})

test('nodeGroup', () => {
  assert.equal(nodeGroup(0x1), 'ปุ่ม')
  assert.equal(nodeGroup(0x101), 'ปุ่ม')
  assert.equal(nodeGroup(0x10000001), 'ปุ่ม')
  assert.equal(nodeGroup(0x40), 'ข้อความ')
  assert.equal(nodeGroup(0x140), 'ข้อความ')
  assert.equal(nodeGroup(0x10040), 'หัวข้อ')
  assert.equal(nodeGroup(0x2), 'ลิงก์')
  assert.equal(nodeGroup(0x0), 'อื่น ๆ')
  assert.deepEqual(NODE_GROUPS, ['ปุ่ม', 'ลิงก์', 'หัวข้อ', 'ข้อความ', 'อื่น ๆ'])
})

test('dataModeText', () => {
  assert.equal(dataModeText(undefined), 'จริง')
  assert.equal(dataModeText('real'), 'จริง')
  assert.equal(dataModeText('recorded'), 'ที่บันทึกไว้')
})

const entry = (id: string, step: string | null, op: string | null = null): DataEntrySummary => ({
  id, step, method: 'GET', host: 'a.com', path: '/x', op, status: 200, edited: false, size: 0,
})

test('groupEntries', () => {
  const groups = groupEntries([entry('1', null), entry('2', 'b'), entry('3', 'a'), entry('4', 'x')], [{ id: 'a' }, { id: 'b' }])
  assert.deepEqual(groups.map((g) => g.title), ['การเปิดแอป', 'Step 1', 'Step 2'])
  assert.deepEqual(groups.map((g) => g.items.map((e) => e.id)), [['1'], ['3'], ['2']])
  assert.deepEqual(groupEntries([entry('2', 'b')], [{ id: 'a' }, { id: 'b' }]).map((g) => g.title), ['Step 2'])
})

test('entryTitle', () => {
  assert.equal(entryTitle(entry('1', null, 'Home')), 'Home')
  assert.equal(entryTitle(entry('1', null)), 'a.com/x')
  assert.equal(entryTitle(entry('1', null, '')), 'a.com/x')
})

test('prettyJson', () => {
  assert.deepEqual(prettyJson('{"a":1}'), { text: '{\n  "a": 1\n}', ok: true })
  assert.deepEqual(prettyJson('{'), { text: '{', ok: false })
})

test('prettyJson only changes whitespace outside strings', () => {
  assert.deepEqual(prettyJson('{"id":1234567890123456789,"r":1.0}\n'), { text: '{\n  "id": 1234567890123456789,\n  "r": 1.0\n}', ok: true })
  assert.deepEqual(prettyJson('{ "a" : [ ] , "b":{}, "s":"x, {y}: \\"z\\" \\u0e2a\\/"}'),
    { text: '{\n  "a": [],\n  "b": {},\n  "s": "x, {y}: \\"z\\" \\u0e2a\\/"\n}', ok: true })
  assert.deepEqual(prettyJson('[1,[2]]'), { text: '[\n  1,\n  [\n    2\n  ]\n]', ok: true })
})

test('dataPanelNote', () => {
  const note = 'test นี้ใช้ข้อมูล API จริงอยู่ — ที่แก้ตรงนี้จะใช้ก็ต่อเมื่อตั้ง "ข้อมูล API" ในตั้งค่าของ test เป็น "ที่บันทึกไว้"'
  assert.equal(dataPanelNote(undefined), note)
  assert.equal(dataPanelNote('real'), note)
  assert.equal(dataPanelNote('recorded'), null)
})
