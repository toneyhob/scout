import { after, before, beforeEach, test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer, type ViteDevServer } from 'vite'
import { DEFAULT_SETTINGS } from '../src/lib/ui.ts'
import type { Check, PlayerSettings, TestSettings, UITestCase } from '../src/lib/types.ts'

/** The real store, compiled by Vite, against a made-up Host. */
interface Store {
  current: UITestCase | null
  error: string
  busy: boolean
  load(bundleId: string, udid: string): Promise<void>
  open(id: string): Promise<void>
  saveSettings(changes: Partial<TestSettings> | null): Promise<boolean>
  saveChecks(stepId: string, checks: Check[]): Promise<boolean>
  deleteStep(stepId: string): Promise<void>
  rerecord(stepId: string): Promise<void>
  startRecording(player?: { player: PlayerSettings | undefined }): Promise<void>
}

let vite: ViteDevServer
let u: Store
let calls: { what: string; body?: { settings?: TestSettings; testId?: string; fromStepId?: string } }[] = []
let refuseSave = false
/** Lets every held answer to a save, or to the list, go. */
let held: (() => void)[] = []
const release = () => held.splice(0).forEach((go) => go())
let holdSave = false
let holdList = false

const stored: TestSettings = { ...DEFAULT_SETTINGS, stepTimeout: 7 }
const recorded = (id = 't-1'): UITestCase => ({
  schema: 1, id, name: 'n', bundleId: 'com.example.app', platform: 'tvOS', device: 'd', osVersion: '26', createdAt: 1, updatedAt: 2,
  steps: [{ id: `${id}-s`, action: { press: 'select' }, screenshot: false, screen: false, ts: 1, checks: [] }] as unknown as UITestCase['steps'], settings: stored, launchChecks: [], launchScreenshot: false,
})

before(async () => {
  const none = { getItem: () => null, setItem: () => {} }
  Object.assign(globalThis, { localStorage: none, window: { addEventListener() {} }, setInterval: () => 0 })
  globalThis.fetch = async (path, init) => {
    const what = `${init?.method ?? 'GET'} ${path}`
    if (init?.method === 'PUT') {
      calls.push({ what, body: JSON.parse(String(init.body)) })
      if (holdSave) await new Promise<void>((done) => held.push(done))
      return refuseSave ? new Response('{"error":{"message":"Refused"}}', { status: 400 }) : new Response(null, { status: 204 })
    }
    if (String(path) === '/api/record/start') { calls.push({ what, body: JSON.parse(String(init?.body)) }); return new Response(null, { status: 204 }) }
    const id = /^\/api\/tests\/com\.example\.app\/([^/]+)$/.exec(String(path))?.[1]
    if (id) return Response.json(recorded(id))
    if (holdList && String(path).startsWith('/api/tests?')) await new Promise<void>((done) => held.push(done))
    return Response.json({ items: [] })
  }
  vite = await createServer({ server: { middlewareMode: true, hmr: false, ws: false }, appType: 'custom', logLevel: 'error', optimizeDeps: { noDiscovery: true } })
  u = (await vite.ssrLoadModule('/src/lib/uitests.svelte.ts')).uitests
})
after(() => vite.close())

beforeEach(async () => {
  refuseSave = holdSave = holdList = false
  held = []
  await u.load('com.example.app', 'SIM')
  u.current = recorded()
  calls = []
})

const SAVE = 'PUT /api/tests/com.example.app/t-1'
const START = 'POST /api/record/start'

test('Record saves the video choice first, keeping the other settings', async () => {
  await u.startRecording({ player: { video: 'scout' } })
  assert.deepEqual(calls.map((c) => c.what), [SAVE, START])
  assert.deepEqual(calls[0].body?.settings, { ...stored, player: { video: 'scout' } })
  assert.equal(u.busy, false)
})

test('Record without a change saves nothing', async () => {
  await u.startRecording()
  assert.deepEqual(calls.map((c) => c.what), [START])
})

test('Record does not start when the save fails, and shows why', async () => {
  refuseSave = true
  await u.startRecording({ player: { video: 'scout' } })
  assert.deepEqual(calls.map((c) => c.what), [SAVE])
  assert.equal(u.error, 'Refused')
  assert.equal(u.busy, false)
  refuseSave = false
  await u.startRecording({ player: { video: 'scout' } })
  assert.deepEqual(calls.map((c) => c.what), [SAVE, SAVE, START])
  assert.equal(u.error, '')
})

test('Record waits for a save that is under way, and does not start when it fails', async () => {
  for (const fails of [false, true]) {
    calls = []
    refuseSave = fails
    holdSave = true
    const save = u.saveSettings({ ...stored, player: { video: 'scout' } })
    const record = u.startRecording()
    await new Promise((r) => setTimeout(r, 20))
    assert.deepEqual(calls.map((c) => c.what), [SAVE])
    release()
    assert.equal(await save, !fails)
    await record
    assert.deepEqual(calls.map((c) => c.what), fails ? [SAVE] : [SAVE, START])
    assert.equal(u.error, fails ? 'Refused' : '')
  }
})

const wait = () => new Promise((r) => setTimeout(r, 20))
const starts = () => calls.filter((c) => c.what === START).map((c) => c.body?.testId)

test('Record with a new choice does not start when another test is opened during the save', async () => {
  holdSave = true
  const record = u.startRecording({ player: { video: 'scout' } })
  await wait()
  await u.open('t-2')
  release()
  await record
  assert.equal(u.current?.id, 't-2')
  assert.deepEqual(u.current?.settings, stored)
  assert.deepEqual(calls.map((c) => c.what), [SAVE])
  assert.equal(u.busy, false)
})

test('Record on another test starts that test while the first one is still being saved', async () => {
  holdSave = true
  const save = u.saveSettings({ player: { video: 'scout' } })
  await wait()
  await u.open('t-2')
  const record = u.startRecording()
  await wait()
  release()
  await Promise.all([save, record])
  assert.equal(u.current?.id, 't-2')
  assert.deepEqual(starts(), ['t-2'])
})

test('Record with a new choice does not start when another test is opened during the list reload', async () => {
  holdList = true
  const record = u.startRecording({ player: { video: 'scout' } })
  await wait()
  await u.open('t-2')
  release()
  await record
  assert.equal(u.current?.id, 't-2')
  assert.deepEqual(starts(), [])
})

test('Re-record does not start when another test is opened during a save, and else takes the step of its own test', async () => {
  for (const leaves of [true, false]) {
    u.current = recorded()
    calls = []
    holdSave = true
    const save = u.saveSettings({ player: { video: 'scout' } })
    const record = u.rerecord('t-1-s')
    await wait()
    if (leaves) await u.open('t-2')
    release()
    await Promise.all([save, record])
    assert.deepEqual(calls.filter((c) => c.what === START).map((c) => [c.body?.testId, c.body?.fromStepId]), leaves ? [] : [['t-1', 't-1-s']])
    assert.equal(u.busy, false)
  }
})

test('a finished save of checks or steps leaves the test opened meanwhile', async () => {
  for (const save of [() => u.saveChecks('t-1-s', []), () => u.deleteStep('t-1-s')]) {
    u.current = recorded()
    holdSave = true
    const saving = save()
    await wait()
    await u.open('t-2')
    release()
    await saving
    assert.equal(u.current?.id, 't-2')
  }
})

test('a second settings save keeps what the one under way changed', async () => {
  holdSave = true
  const first = u.saveSettings({ stepTimeout: 9 })
  const second = u.saveSettings({ player: { video: 'scout' } })
  await wait()
  holdSave = false
  release()
  assert.deepEqual(await Promise.all([first, second]), [true, true])
  const want = { ...stored, stepTimeout: 9, player: { video: 'scout' } }
  assert.deepEqual(calls.at(-1)?.body?.settings, want)
  assert.deepEqual(u.current?.settings, want)
})

test('a second settings save still goes to its own test when another one is opened meanwhile', async () => {
  holdSave = true
  const first = u.saveSettings({ stepTimeout: 9 })
  const second = u.saveSettings({ player: { video: 'scout' } })
  await wait()
  await u.open('t-2')
  holdSave = false
  release()
  await Promise.all([first, second])
  assert.deepEqual(calls.map((c) => c.what), [SAVE, SAVE])
  assert.deepEqual(calls[1].body?.settings, { ...stored, stepTimeout: 9, player: { video: 'scout' } })
  assert.deepEqual(u.current?.settings, stored)
})

test('restoring the defaults keeps the video choice', async () => {
  u.current = { ...recorded(), settings: { ...stored, player: { video: 'scout' } } }
  await u.saveSettings(null)
  assert.deepEqual(calls[0].body?.settings, { ...DEFAULT_SETTINGS, player: { video: 'scout' } })
})
