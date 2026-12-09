import { test } from 'node:test'
import assert from 'node:assert/strict'
import { endpointKey, endpointsOf, isExcludedHost, setMocked } from '../src/lib/endpoint.ts'
import type { DataEntrySummary } from '../src/lib/types.ts'

const entry = (id: string, path: string, op: string | null = null): DataEntrySummary => ({
  id, step: null, method: op ? 'POST' : 'GET', host: 'api.example.com', path, op, status: 200, edited: false, size: 0,
})

test('endpointKey', () => {
  assert.equal(endpointKey('get', 'API.Example.com', '/v2/shelf?page=2', null), 'GET api.example.com/v2/shelf')
  assert.equal(endpointKey('POST', 'gql.example.com', '/graphql', 'getContent'), 'gql:getContent')
})

test('isExcludedHost uses defaults when the list is empty', () => {
  assert.equal(isExcludedHost('iam.example.com', []), true)
  assert.equal(isExcludedHost('api.example.com', []), false)
  assert.equal(isExcludedHost('auth.example.com', ['auth.']), true)
  assert.equal(isExcludedHost('IAM.example.com', []), true)
})

test('endpointsOf counts uses in first-seen order', () => {
  const list = endpointsOf([entry('1', '/a'), entry('2', '/graphql', 'getContent'), entry('3', '/a')])
  assert.deepEqual(list, [{ key: 'GET api.example.com/a', uses: 2 }, { key: 'gql:getContent', uses: 1 }])
})

test('setMocked adds and removes without duplicates', () => {
  assert.deepEqual(setMocked(['x'], ['x', 'y'], true), ['x', 'y'])
  assert.deepEqual(setMocked(['x', 'y'], ['x'], false), ['y'])
})
