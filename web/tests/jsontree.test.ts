import { test } from 'node:test'
import assert from 'node:assert/strict'
import { allFoldable, initialCollapsed, lineCount, summary } from '../src/lib/jsontree.ts'

test('summary counts keys and items', () => {
  assert.deepEqual(summary({ a: 1, b: 2 }), { kind: 'object', count: 2 })
  assert.deepEqual(summary([1, 2, 3]), { kind: 'array', count: 3 })
  assert.deepEqual(summary({}), { kind: 'object', count: 0 })
  assert.deepEqual(summary([]), { kind: 'array', count: 0 })
})

test('lineCount is the pretty-printed line count', () => {
  assert.equal(lineCount(5), 1)
  assert.equal(lineCount({}), 1)
  assert.equal(lineCount({ a: 1 }), 3)
  assert.equal(lineCount({ a: [1, 2] }), 6)
})

test('initialCollapsed: small value is fully open', () => {
  assert.equal(initialCollapsed({ a: { b: { c: 1 } } }).size, 0)
})

test('initialCollapsed: large value folds depth 2 and below, keeps root and depth 1 open', () => {
  const big = { items: Array.from({ length: 20 }, (_, i) => ({ id: i, tags: ['x'] })), meta: { k: { deep: 1 } } }
  const set = initialCollapsed(big)
  assert.equal(set.has(''), false)
  assert.equal(set.has('items'), false)
  assert.equal(set.has('meta'), false)
  assert.equal(set.has('items.0'), true)
  assert.equal(set.has('items.19'), true)
  assert.equal(set.has('items.0.tags'), true)
  assert.equal(set.has('meta.k'), true)
  assert.equal(set.has('items.0.id'), false)
})

test('paths of keys containing "." are distinct', () => {
  const big = { 'a.b': Array.from({ length: 50 }, () => ({ x: 1 })), a: { b: { c: 1 } } }
  const set = initialCollapsed(big)
  assert.equal(set.has('a.b.c'), false)
  const all = allFoldable({ 'a.b': { x: 1 }, a: { b: { x: 1 } } })
  assert.deepEqual([...all].sort(), ['a', 'a.b', 'a\\.b'].sort())
})

test('allFoldable skips the root and empty containers', () => {
  assert.deepEqual([...allFoldable({ a: {}, b: [1], c: 2 })], ['b'])
})
