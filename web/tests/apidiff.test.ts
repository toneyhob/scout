import { test } from 'node:test'
import assert from 'node:assert/strict'
import { apiRows, requestKey } from '../src/lib/apidiff.ts'
import type { RunRequest } from '../src/lib/types.ts'

const r = (path: string, ts?: number): RunRequest => ({ method: 'GET', host: 'api.example.com', path, ts })
test('apiRows marks background, after settle and extra in that order', () => {
  const rows = apiRows({
    requests: [r('/home', 1), r('/ping', 2), r('/new', 3), r('/late', 9), r('/ping', 9)],
    settledAt: 5,
    api: { extra: ['GET api.example.com/new', 'GET api.example.com/late'], missing: [], background: ['GET api.example.com/ping'], cut: true },
  })
  assert.deepEqual(rows.map((x) => x.mark), [null, 'background', 'extra', 'after', 'background'])
})
test('apiRows without a diff or settle time marks nothing', () => {
  assert.deepEqual(apiRows({ requests: [r('/a', 1)] }).map((x) => x.mark), [null])
})
test('requestKey uses the GraphQL op first', () => {
  assert.equal(requestKey({ method: 'POST', host: 'api.example.com', path: '/graphql', op: 'Home' }), 'gql:Home')
})
