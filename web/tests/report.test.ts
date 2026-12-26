import { test } from 'node:test'
import assert from 'node:assert/strict'
import { justPlayed, reportBlocked } from '../src/lib/report.ts'
import type { RunProgress, RunSummary } from '../src/lib/types.ts'

const summary = (id: string): RunSummary => ({ id, status: 'passed', startedAt: 1, finishedAt: 2, passed: 1, failed: 0, unsettled: 0 })

test('justPlayed names the finished tests in queue order, each with its run', () => {
  const p: RunProgress = {
    udid: 'SIM', bundleId: 'com.example.app', queue: ['t-1', 't-2', 't-3'], index: 2, phase: 'playing',
    finished: { 't-3': summary('r-3'), 't-1': summary('r-1') },
  }
  assert.deepEqual(justPlayed(p), [{ testId: 't-1', runId: 'r-1' }, { testId: 't-3', runId: 'r-3' }])
  assert.deepEqual(justPlayed({ ...p, finished: {} }), [])
  assert.deepEqual(justPlayed(null), [])
})

test('reportBlocked says why a run cannot be reported yet', () => {
  assert.equal(reportBlocked({ status: 'passed' }, true), 'playing')
  assert.equal(reportBlocked({ status: 'running', screensPending: true }, false), 'playing')
  assert.equal(reportBlocked({ status: 'passed', screensPending: true }, false), 'comparing')
  assert.equal(reportBlocked(null, false), null)
  for (const status of ['passed', 'failed', 'error', 'stopped'] as const) assert.equal(reportBlocked({ status }, false), null)
})
