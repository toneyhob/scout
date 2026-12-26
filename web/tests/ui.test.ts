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
  launchNode,
  recordingText,
  historyOrder,
  initialTheme,
  connectionText,
  looksLikeImage,
  nodeGroup,
  NODE_GROUPS,
  groupEntries,
  entryTitle,
  canRestore,
  prettyJson,
  restoredSettings,
  mergedSettings,
  bgChoice,
  setBgChoice,
  isBackground,
  DEFAULT_SETTINGS,
  settleLabel,
  LAUNCH_ID,
  openingRow,
  withChecks,
  failedRunText,
  launchFailedNote,
} from '../src/lib/ui.ts'
import { t } from '../src/lib/i18n.ts'
import type { Check, UITestCase, DataEntrySummary, RunSummary, RunLaunch, RunStatus, Step, TestRun, RunStep } from '../src/lib/types.ts'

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
  assert.deepEqual(testBadge(undefined), { label: 'Not played', tone: 'neutral' })
  assert.deepEqual(testBadge(summary('passed')), { label: 'Passed', tone: 'ok' })
  assert.deepEqual(testBadge(summary('failed')), { label: 'Failed', tone: 'err' })
  assert.deepEqual(testBadge(summary('error')), { label: 'Error', tone: 'err' })
  assert.deepEqual(testBadge(summary('stopped')), { label: 'Stopped', tone: 'neutral' })
  assert.deepEqual(testBadge(summary('running')), { label: 'Playing', tone: 'neutral' })
})

test('tabBadge', () => {
  const p = summary('passed')
  const f = summary('failed')
  const e = summary('error')
  assert.deepEqual(tabBadge([p], true, true), { label: 'Recording', tone: 'err' })
  assert.deepEqual(tabBadge([f], true, false), { label: 'Recording', tone: 'err' })
  assert.deepEqual(tabBadge([f], false, true), { label: 'Playing', tone: 'neutral' })
  assert.deepEqual(tabBadge([f, e, p], false, false), { label: '2 failed', tone: 'err' })
  assert.deepEqual(tabBadge([p, p, undefined], false, false), { label: '2 passed', tone: 'ok' })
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

test('launchNode', () => {
  const launch = (over: Partial<RunLaunch> = {}): RunLaunch => ({ requests: [], events: [], dataMisses: [], checks: [], screenshot: true, settled: true, ...over })
  const node = (l?: RunLaunch, status: RunStatus = 'stopped') => launchNode({ ...run([]), status, launch: l })
  assert.equal(launchNode(null), 'number')
  assert.equal(node(undefined, 'running'), 'playing')
  assert.equal(node(undefined), 'missing')
  // Also what a stopped run from before `unjudged` was kept shows.
  assert.equal(node(launch()), 'passed')
  assert.equal(node(launch({ settled: false })), 'unsettled')
  assert.equal(node(launch({ unjudged: true })), 'skipped')
  assert.equal(node(launch({ unjudged: true, settled: false })), 'skipped')
  assert.equal(node(launch({ unjudged: true, checks: [{ checkId: 'c-1', passed: false, expected: '', actual: '' }] })), 'failed')
})

test('recordingText', () => {
  assert.equal(recordingText(true), 'Recording — use the app in the Simulator window')
  assert.equal(recordingText(false), 'Opening the app…')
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
  assert.equal(connectionText('connected', true), 'Connected')
  assert.equal(connectionText('running', true), 'Opening the app…')
  assert.equal(connectionText('running', false), 'Open, not connected')
  assert.equal(connectionText('idle', false), 'Not open')
  assert.equal(connectionText('none', false), 'No app selected')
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
  assert.equal(nodeGroup(0x1), 'button')
  assert.equal(nodeGroup(0x101), 'button')
  assert.equal(nodeGroup(0x10000001), 'button')
  assert.equal(nodeGroup(0x40), 'text')
  assert.equal(nodeGroup(0x140), 'text')
  assert.equal(nodeGroup(0x10040), 'heading')
  assert.equal(nodeGroup(0x2), 'link')
  assert.equal(nodeGroup(0x0), 'other')
  assert.deepEqual(NODE_GROUPS, ['button', 'link', 'heading', 'text', 'other'])
})

const entry = (id: string, step: string | null, op: string | null = null): DataEntrySummary => ({
  id, step, method: 'GET', host: 'a.com', path: '/x', op, status: 200, edited: false, size: 0, canRestore: false,
})

test('groupEntries', () => {
  const groups = groupEntries([entry('1', null), entry('2', 'b'), entry('3', 'a'), entry('4', 'x')], [{ id: 'a' }, { id: 'b' }])
  assert.deepEqual(groups.map((g) => g.title), ['App launch', 'Step 1', 'Step 2'])
  assert.deepEqual(groups.map((g) => g.items.map((e) => e.id)), [['1'], ['3'], ['2']])
  assert.deepEqual(groupEntries([entry('2', 'b')], [{ id: 'a' }, { id: 'b' }]).map((g) => g.title), ['Step 2'])
})

test('entryTitle', () => {
  assert.equal(entryTitle(entry('1', null, 'Home')), 'Home')
  assert.equal(entryTitle(entry('1', null)), 'a.com/x')
  assert.equal(entryTitle(entry('1', null, '')), 'a.com/x')
})

test('canRestore: only a chosen entry whose recorded answer was kept', () => {
  const kept = { ...entry('2', null), edited: true, canRestore: true }
  const entries = [entry('1', null), kept, { ...entry('3', null), edited: true }]
  assert.deepEqual(['1', '2', '3', '4', undefined].map((id) => canRestore(entries, id)), [false, true, false, false, false])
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

test('restoredSettings resets to defaults but keeps the mocked endpoints', () => {
  const changed = { ...DEFAULT_SETTINGS, stepTimeout: 99, waitIgnore: ['x'], mockEndpoints: ['GET a.example.com/x'] }
  assert.deepEqual(restoredSettings(changed), { ...DEFAULT_SETTINGS, mockEndpoints: ['GET a.example.com/x'] })
  assert.deepEqual(restoredSettings(null), DEFAULT_SETTINGS)
})

test('mergedSettings keeps every stored field the change leaves out', () => {
  const stored = { ...DEFAULT_SETTINGS, stepTimeout: 5, mockEndpoints: ['GET a.example.com/x'], backgroundOverrides: { 'gql:Ping': true } }
  const merged = mergedSettings(stored, { stepTimeout: 9, waitIgnore: ['/poll'] })
  assert.deepEqual(merged, { ...stored, stepTimeout: 9, waitIgnore: ['/poll'] })
  assert.deepEqual(mergedSettings(null, { stepTimeout: 9 }), { ...DEFAULT_SETTINGS, stepTimeout: 9 })
})

test('saving or restoring other settings keeps the video choice', () => {
  const player = { video: 'url' as const, url: 'https://example.com/a.m3u8', fail: { status: 404, loads: 2 } }
  const stored = { ...DEFAULT_SETTINGS, player }
  assert.deepEqual(mergedSettings(stored, { stepTimeout: 9 }), { ...stored, stepTimeout: 9 })
  assert.deepEqual(restoredSettings({ ...stored, stepTimeout: 99 }), stored)
  // Choosing the app's own video takes it out of what is sent.
  assert.equal('player' in JSON.parse(JSON.stringify(mergedSettings(stored, { player: undefined }))), false)
})

test('bgChoice and setBgChoice', () => {
  assert.equal(bgChoice(undefined, 'gql:Ping'), 'auto')
  assert.equal(bgChoice({ 'gql:Ping': true }, 'gql:Ping'), 'on')
  assert.equal(bgChoice({ 'gql:Ping': false }, 'gql:Ping'), 'off')
  assert.deepEqual(setBgChoice({}, 'gql:Ping', 'off'), { 'gql:Ping': false })
  const before = { 'gql:Ping': true }
  assert.deepEqual(setBgChoice(before, 'gql:Ping', 'auto'), {})
  assert.deepEqual(before, { 'gql:Ping': true })
})

test('isBackground lets overrides win', () => {
  assert.equal(isBackground({ 'gql:Ping': false }, ['gql:Ping'], 'gql:Ping'), false)
  assert.equal(isBackground({}, ['gql:Ping'], 'gql:Ping'), true)
  assert.equal(isBackground({ 'gql:Home': true }, [], 'gql:Home'), true)
})

test('restoredSettings keeps the background overrides', () => {
  const changed = { ...DEFAULT_SETTINGS, stepTimeout: 99, backgroundOverrides: { 'gql:Ping': true } }
  assert.deepEqual(restoredSettings(changed), { ...DEFAULT_SETTINGS, backgroundOverrides: { 'gql:Ping': true } })
})

test('settleLabel names the reason and falls back for old runs', () => {
  const rs = (settleReason?: 'appBusy' | 'screenMoving'): RunStep =>
    ({ stepId: 's', status: 'passed', settled: false, screenshot: true, requests: [], events: [], settleReason })
  assert.equal(settleLabel(rs('appBusy')), 'Not settled: app still busy')
  assert.equal(settleLabel(rs('screenMoving')), 'Not settled: screen kept moving')
  assert.equal(settleLabel(rs()), 'Not settled')
})

const frame = { x: 0, y: 0, w: 1, h: 1 }
const caseWith = (over: Partial<UITestCase> = {}): UITestCase => ({
  schema: 1, id: 't-1', name: 'n', bundleId: 'com.example.app', platform: 'tvos', device: 'd', osVersion: '26',
  createdAt: 1, updatedAt: 2, launchChecks: [], launchScreenshot: false,
  steps: [
    { id: 's-1', action: { press: 'select' }, screenshot: true, screen: true, ts: 1, checks: [] },
    { id: 's-2', action: { press: 'down' }, screenshot: true, screen: true, ts: 2, checks: [] },
  ],
  ...over,
})

test('openingRow', () => {
  assert.equal(LAUNCH_ID, 'launch')
  assert.equal(openingRow(caseWith({ steps: [] })), 'none')
  assert.equal(openingRow(caseWith()), 'recordAgain')
  assert.equal(openingRow(caseWith({ steps: [], launchChecks: [{ id: 'c-1', kind: 'noApiErrors' }] })), 'recordAgain')
  assert.equal(openingRow(caseWith({ launchScreenshot: true })), 'ready')
})

test('withChecks replaces only the launch checks or only that step\'s checks', () => {
  const c: Check = { id: 'c-1', kind: 'visible', element: { label: 'Home', frame } }
  const base = caseWith()
  const launch = withChecks(base, LAUNCH_ID, [c])
  assert.deepEqual(launch, { ...base, launchChecks: [c] })
  const step = withChecks(base, 's-2', [c])
  assert.deepEqual(step.launchChecks, [])
  assert.deepEqual(step.steps[0], base.steps[0])
  assert.deepEqual(step.steps[1], { ...base.steps[1], checks: [c] })
})

test('failedRunText names a failure on the opening screen', () => {
  const r: RunSummary = { id: 'r-1', status: 'failed', startedAt: 1, passed: 0, failed: 0, unsettled: 0 }
  assert.equal(failedRunText(r, 4), 'Passed 0 of 4')
  assert.equal(failedRunText({ ...r, launchFailed: true }, 4), 'Failed on the opening screen')
})

test('launchFailedNote names a run that failed on the opening screen', () => {
  const run = (passed: boolean): TestRun => ({
    id: 'r-1', testId: 't-1', bundleId: 'com.example.app', udid: 'u', device: 'd', osVersion: '26', startedAt: 1,
    status: 'failed', steps: [],
    launch: { requests: [], events: [], dataMisses: [], checks: [{ checkId: 'c-1', passed, expected: '', actual: '' }],
              screenshot: true, settled: true },
  })
  assert.equal(launchFailedNote(run(false)), ' · Failed on the opening screen')
  assert.equal(launchFailedNote(run(true)), '')
  assert.equal(launchFailedNote({ ...run(true), launch: undefined }), '')
})

test('the opening screen copy names an action that captures it', () => {
  assert.equal(t('uitests.launchRecordAgain'), 'Press Re-record from this step on step 1 to check the opening screen')
  assert.equal(t('uitests.addCheckToLaunch'), 'Add check · Opening the app')
})
