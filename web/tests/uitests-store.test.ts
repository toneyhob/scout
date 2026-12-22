import { after, before, beforeEach, test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer, type ViteDevServer } from 'vite'
import { DEFAULT_SETTINGS } from '../src/lib/ui.ts'
import type { PlayerSettings, TestSettings, UITestCase } from '../src/lib/types.ts'

/** The real store, compiled by Vite, against a made-up Host. */
interface Store {
  current: UITestCase | null
  error: string
  busy: boolean
  load(bundleId: string, udid: string): Promise<void>
  saveSettings(settings: TestSettings | null): Promise<boolean>
  startRecording(player?: { player: PlayerSettings | undefined }): Promise<void>
}

let vite: ViteDevServer
let u: Store
let calls: { what: string; body?: { settings?: TestSettings } }[] = []
let refuseSave = false
/** Holds the answer to a save until it is called. */
let release: (() => void) | null = null
let holdSave = false

const stored: TestSettings = { ...DEFAULT_SETTINGS, stepTimeout: 7 }
const recorded = (): UITestCase => ({
  schema: 1, id: 't-1', name: 'n', bundleId: 'com.example.app', platform: 'tvOS', device: 'd', osVersion: '26', createdAt: 1, updatedAt: 2,
  steps: [], settings: stored, launchChecks: [], launchScreenshot: false,
})

before(async () => {
  const none = { getItem: () => null, setItem: () => {} }
  Object.assign(globalThis, { localStorage: none, window: { addEventListener() {} }, setInterval: () => 0 })
  globalThis.fetch = async (path, init) => {
    const what = `${init?.method ?? 'GET'} ${path}`
    if (init?.method === 'PUT') {
      calls.push({ what, body: JSON.parse(String(init.body)) })
      if (holdSave) await new Promise<void>((done) => (release = done))
      return refuseSave ? new Response('{"error":{"message":"Refused"}}', { status: 400 }) : new Response(null, { status: 204 })
    }
    if (String(path) === '/api/record/start') { calls.push({ what }); return new Response(null, { status: 204 }) }
    return Response.json({ items: [] })
  }
  vite = await createServer({ server: { middlewareMode: true, hmr: false, ws: false }, appType: 'custom', logLevel: 'error', optimizeDeps: { noDiscovery: true } })
  u = (await vite.ssrLoadModule('/src/lib/uitests.svelte.ts')).uitests
})
after(() => vite.close())

beforeEach(async () => {
  refuseSave = holdSave = false
  release = null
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
    release?.()
    assert.equal(await save, !fails)
    await record
    assert.deepEqual(calls.map((c) => c.what), fails ? [SAVE] : [SAVE, START])
    assert.equal(u.error, fails ? 'Refused' : '')
  }
})
