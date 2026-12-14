import { test } from 'node:test'
import assert from 'node:assert/strict'
import { checkEdit, isSdkKey, isSecretKey, timeHints } from '../src/lib/prefs.ts'
import type { PrefEntry, PrefType } from '../src/lib/types.ts'

test('isSdkKey / isSecretKey', () => {
  assert.equal(isSdkKey('AppsFlyerUserId'), true)
  assert.equal(isSdkKey('profileId'), false)
  assert.equal(isSecretKey('accessToken'), true)
  assert.equal(isSecretKey('AUTH_STATE'), true)
  assert.equal(isSecretKey('theme'), false)
})

test('timeHints: unix seconds, millis, since 2001, ISO', () => {
  assert.equal(timeHints('1797224317').unix, '2026-12-14T04:58:37.000Z')
  assert.equal(timeHints('1797224317000').unix, '2026-12-14T04:58:37.000Z')
  assert.equal(timeHints('819000000').since2001, '2026-12-15T04:00:00.000Z')
  assert.equal(timeHints('2026-12-14T10:00:00Z').iso, '2026-12-14T10:00:00.000Z')
  assert.deepEqual(timeHints('hello'), {})
  assert.deepEqual(timeHints('3'), {})
})

test('timeHints: range edges and non-numbers', () => {
  assert.equal(timeHints('1262304000').unix, '2010-01-01T00:00:00.000Z')
  assert.equal(timeHints('1262303999').unix, undefined)
  assert.equal(timeHints('4133980800').unix, undefined)
  assert.equal(timeHints('1797224317.5').unix, '2026-12-14T04:58:37.500Z')
  assert.deepEqual(timeHints('12abc'), {})
  assert.equal(timeHints('2026-12-14').iso, '2026-12-14T00:00:00.000Z')
  assert.equal(timeHints('2026-99-99').iso, undefined)
  assert.equal(timeHints('Dec 14 2026').iso, undefined)
})

test('checkEdit per type', () => {
  const e = (type: PrefType): PrefEntry => ({ key: 'k', type, editable: true })
  assert.equal(checkEdit(e('integer'), '12a'), 'storage.badInteger')
  assert.equal(checkEdit(e('integer'), '-3'), null)
  assert.equal(checkEdit(e('real'), 'x'), 'storage.badReal')
  assert.equal(checkEdit(e('real'), 'Infinity'), 'storage.badReal')
  assert.equal(checkEdit(e('real'), '1e999'), 'storage.badReal')
  assert.equal(checkEdit(e('real'), '-2.5'), null)
  assert.equal(checkEdit(e('bool'), 'yes'), 'storage.badBool')
  assert.equal(checkEdit(e('data'), '{'), 'storage.badJson')
  assert.equal(checkEdit(e('dict'), '{"a":1}'), null)
  assert.equal(checkEdit(e('array'), '[1'), 'storage.badJson')
  assert.equal(checkEdit(e('date'), 'soon'), 'storage.badDate')
  assert.equal(checkEdit(e('string'), ''), null)
})
