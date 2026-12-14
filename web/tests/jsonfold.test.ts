import { test } from 'node:test'
import assert from 'node:assert/strict'
import { EditorState } from '@codemirror/state'
import { json } from '@codemirror/lang-json'
import { collapseAllRanges, initialFoldRanges } from '../src/lib/jsonfold.ts'

const state = (value: unknown) => EditorState.create({ doc: JSON.stringify(value, null, 2), extensions: [json()] })
const texts = (s: EditorState, ranges: { from: number; to: number }[]) =>
  ranges.map((r) => s.doc.sliceString(r.from, r.to).replace(/\s+/g, ''))

// 3 + 2 * 20 lines once pretty-printed, so past the 40-line limit.
const big = { a: { b: { c: [1, 2], d: { e: 1 } } }, rows: Array.from({ length: 30 }, (_, i) => i) }

test('a document of 40 lines or fewer starts fully open', () => {
  assert.deepEqual(initialFoldRanges(state({ a: { b: { c: { d: 1 } } } })), [])
  const forty = Array.from({ length: 38 }, (_, i) => i)
  assert.equal(state(forty).doc.lines, 40)
  assert.deepEqual(initialFoldRanges(state(forty)), [])
})

test('a longer document folds objects and arrays at depth 2 and below, not the root or depth 1', () => {
  const s = state(big)
  assert.ok(s.doc.lines > 40)
  // b (depth 2) is folded, which swallows c and d; a (depth 1) and the root stay open.
  assert.deepEqual(texts(s, initialFoldRanges(s)).filter((t) => t.includes('"c"')), ['"c":[1,2],"d":{"e":1}'])
  const folded = texts(s, initialFoldRanges(s))
  assert.ok(!folded.some((t) => t.startsWith('"a":')), 'depth 1 stays open')
  assert.ok(!folded.some((t) => t.startsWith('"rows"')), 'root stays open')
})

test('a key containing a dot and nested arrays count by depth, not by name', () => {
  const s = state({ 'a.b': { 'c.d': [[1, 2], [3]] }, pad: Array.from({ length: 40 }, (_, i) => i) })
  const folded = texts(s, initialFoldRanges(s))
  assert.deepEqual(folded.slice(0, 3), ['[1,2],[3]', '1,2', '3'])
  assert.ok(!folded.some((t) => t.startsWith('"c.d"')), 'the depth-1 object stays open')
})

test('collapse all folds every object and array below the root', () => {
  const s = state({ a: { b: 1 }, c: [1], d: {}, e: [] })
  assert.deepEqual(texts(s, collapseAllRanges(s)), ['"b":1', '1'])
})
