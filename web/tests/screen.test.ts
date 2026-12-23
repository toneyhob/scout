import { test } from 'node:test'
import assert from 'node:assert/strict'
import { t } from '../src/lib/i18n.ts'
import { acceptable, anyAcceptable, baselineKey, readiness, screenLine, screenVersion, spotText, viewerMode } from '../src/lib/screen.ts'
import type { RunStep, ScreenResult, ScreenSpot, Step, TestRun, UITestCase } from '../src/lib/types.ts'

const res = (over: Partial<ScreenResult>): ScreenResult => ({ status: 'match', spots: [], sizeMismatch: false, realApi: false, ...over })
const spot = (over: Partial<ScreenSpot>): ScreenSpot => ({ x: 0, y: 0, w: 0.1, h: 0.1, changedPercent: 1, kind: 'changed', ...over })

test('screenLine: pending wins, nothing otherwise', () => {
  assert.deepEqual(screenLine(undefined, true), { tone: 'muted', key: 'uitests.screenComparing' })
  assert.equal(screenLine(undefined, false), null)
})

test('screenLine: match, differs, size mismatch', () => {
  assert.deepEqual(screenLine(res({ status: 'match' }), false), { tone: 'ok', key: 'uitests.screenMatch' })
  const spots = [spot({}), spot({})]
  assert.deepEqual(screenLine(res({ status: 'differs', spots }), false), { tone: 'warn', key: 'uitests.screenDiffers', n: 2 })
  assert.deepEqual(screenLine(res({ status: 'differs', spots, sizeMismatch: true }), false), { tone: 'warn', key: 'uitests.screenDiffersSize' })
})

test('screenLine: skipped, no baseline, new baseline', () => {
  assert.deepEqual(screenLine(res({ status: 'skipped', skip: 'editedData' }), false), { tone: 'muted', key: 'uitests.screenSkip.editedData' })
  assert.deepEqual(screenLine(res({ status: 'skipped', skip: 'renamed' }), false), { tone: 'muted', key: 'uitests.screenSkip.renamed' })
  assert.deepEqual(screenLine(res({ status: 'skipped', skip: 'notPlayed' }), false), { tone: 'muted', key: 'uitests.screenSkip.notPlayed' })
  assert.deepEqual(screenLine(res({ status: 'skipped', skip: 'video' }), false), { tone: 'muted', key: 'uitests.screenSkip.video' })
  assert.deepEqual(screenLine(res({ status: 'noBaseline' }), false), { tone: 'muted', key: 'uitests.screenNoBaseline' })
  assert.deepEqual(screenLine(res({ status: 'newBaseline' }), false), { tone: 'muted', key: 'uitests.screenNewBaseline' })
})

test('a video that fills the screen reads as skipped, not as a failure', () => {
  const video = res({ status: 'skipped', skip: 'video' })
  const line = screenLine(video, false)
  assert.ok(line)
  assert.equal(line.tone, 'muted')
  assert.equal(t(line.key), 'Video fills the screen')
  assert.equal(viewerMode(video), null)
  assert.equal(acceptable(video), false)
})

test('screenLine: a result is shown even while pending', () => {
  assert.equal(screenLine(res({ status: 'match' }), true)?.key, 'uitests.screenComparing')
})

test('spotText: each kind', () => {
  assert.deepEqual(spotText(spot({ kind: 'focusMoved', a: 'Play', b: 'Info' })), { key: 'uitests.spot.focusMoved', vars: { a: 'Play', b: 'Info' } })
  assert.deepEqual(spotText(spot({ kind: 'missing', a: 'Logo' })), { key: 'uitests.spot.missing', vars: { a: 'Logo' } })
  assert.deepEqual(spotText(spot({ kind: 'appeared', a: 'Banner' })), { key: 'uitests.spot.appeared', vars: { a: 'Banner' } })
  assert.deepEqual(spotText(spot({ kind: 'relabeled', a: 'Hi', b: 'Hello' })), { key: 'uitests.spot.relabeled', vars: { a: 'Hi', b: 'Hello' } })
  assert.deepEqual(spotText(spot({ kind: 'changed' })), { key: 'uitests.spot.changed', vars: {} })
})

test('spotText: moved picks direction by the larger offset', () => {
  assert.deepEqual(spotText(spot({ kind: 'moved', a: 'Row', dx: 0, dy: -12 })), { key: 'uitests.spot.movedUp', vars: { a: 'Row', n: 12 } })
  assert.deepEqual(spotText(spot({ kind: 'moved', a: 'Row', dx: 30, dy: 2 })), { key: 'uitests.spot.movedRight', vars: { a: 'Row', n: 30 } })
  assert.deepEqual(spotText(spot({ kind: 'moved', a: 'Row', dx: 0, dy: 11.6 })), { key: 'uitests.spot.movedDown', vars: { a: 'Row', n: 12 } })
  assert.deepEqual(spotText(spot({ kind: 'moved', a: 'Row', dx: -8, dy: 1 })), { key: 'uitests.spot.movedLeft', vars: { a: 'Row', n: 8 } })
})

test('baselineKey mirrors the Host', () => {
  assert.equal(baselineKey('Apple TV 4K (3rd generation)', '27.0'), 'Apple_TV_4K__3rd_generation_-27.0')
})

test('viewerMode: baseline beside played, played alone, or a plain step', () => {
  assert.equal(viewerMode(res({ status: 'differs' })), 'compare')
  assert.equal(viewerMode(res({ status: 'newBaseline' })), 'compare')
  assert.equal(viewerMode(res({ status: 'noBaseline' })), 'played')
  assert.equal(viewerMode(res({ status: 'match' })), null)
  assert.equal(viewerMode(res({ status: 'skipped', skip: 'renamed' })), null)
  assert.equal(viewerMode(undefined), null)
})

test('acceptable: differing and baseline-less screens only', () => {
  assert.equal(acceptable(res({ status: 'differs' })), true)
  assert.equal(acceptable(res({ status: 'noBaseline' })), true)
  for (const status of ['match', 'skipped', 'newBaseline'] as const) assert.equal(acceptable(res({ status })), false)
  assert.equal(acceptable(undefined), false)
})

test('anyAcceptable: looks at the opening screen and every step', () => {
  const step = (screen?: ScreenResult) => ({ stepId: 's', screen }) as RunStep
  const run = (launch: ScreenResult | undefined, ...steps: (ScreenResult | undefined)[]) =>
    ({ launch: launch ? { screen: launch } : undefined, steps: steps.map(step) }) as unknown as TestRun
  assert.equal(anyAcceptable(run(undefined, res({ status: 'match' }), undefined)), false)
  assert.equal(anyAcceptable(run(undefined, res({ status: 'noBaseline' }))), true)
  assert.equal(anyAcceptable(run(res({ status: 'differs' }), res({ status: 'match' }))), true)
})

test('screenVersion: changes with the baseline and with each accept', () => {
  const a = screenVersion(res({ status: 'differs', baseline: 'recording' }), 0)
  assert.notEqual(a, screenVersion(res({ status: 'match', baseline: 'r-00000001' }), 0))
  assert.notEqual(a, screenVersion(res({ status: 'differs', baseline: 'recording' }), 1))
  assert.equal(a, screenVersion(res({ status: 'differs', baseline: 'recording' }), 0))
})

const rtest = (ids: string[], launch = true): UITestCase =>
  ({ launchScreenshot: launch, steps: ids.map((id) => ({ id, screenshot: true }) as Step) }) as UITestCase
const rrun = (skips: Record<string, ScreenResult['skip']>): TestRun =>
  ({ steps: Object.entries(skips).map(([stepId, skip]) => ({ stepId, screen: res({ status: 'skipped', skip }) }) as RunStep) }) as TestRun

test('readiness: counts the opening screen and steps that have a baseline', () => {
  const r = readiness(rtest(['s1', 's2', 's3']), ['launch', 's2'], null)
  assert.equal(r.ready, 2)
  assert.equal(r.total, 4)
  assert.deepEqual([...r.missing], ['s1', 's3'])
})

test('readiness: an old test has no opening screen to count', () => {
  const r = readiness(rtest(['s1'], false), ['s1'], null)
  assert.deepEqual({ ready: r.ready, total: r.total }, { ready: 1, total: 1 })
})

test('readiness: screens never compared (edited data, a renaming check, a full-screen video) are left out', () => {
  const r = readiness(rtest(['s1', 's2', 's3', 's4']), ['launch'], rrun({ s1: 'editedData', s2: 'renamed', s3: 'notPlayed', s4: 'video' }))
  assert.equal(r.total, 2)
  assert.equal(r.ready, 1)
  assert.deepEqual([...r.missing], ['s3'])
})

test('readiness: nothing to count without a list', () => {
  assert.equal(readiness(rtest(['s1']), null, null), null)
})
