import { test } from 'node:test'
import assert from 'node:assert/strict'
import { baselineKey, screenLine, spotText } from '../src/lib/screen.ts'
import type { ScreenResult, ScreenSpot } from '../src/lib/types.ts'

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
  assert.deepEqual(screenLine(res({ status: 'noBaseline' }), false), { tone: 'muted', key: 'uitests.screenNoBaseline' })
  assert.deepEqual(screenLine(res({ status: 'newBaseline' }), false), { tone: 'muted', key: 'uitests.screenNewBaseline' })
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
