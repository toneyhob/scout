import { after, before, beforeEach, test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer, type ViteDevServer } from 'vite'
import type { LiveState } from '../src/lib/types.ts'

/** The real stores, compiled by Vite, against a made-up Host. */
interface Live {
  state: LiveState | null
  stopping: boolean
  error: string
  stop(): Promise<void>
}

let vite: ViteDevServer
let live: Live
let liveBanner: (s: LiveState | null) => 'opening' | 'controlling' | null
let socket: { onmessage(e: { data: string }): void }
let calls: string[] = []
let answer: () => Response | Promise<Response>

const state = (status: LiveState['status']): LiveState => ({ status, udid: 'SIM', bundleId: 'com.example.app', needsOpen: false })
const receive = (msg: object) => socket.onmessage({ data: JSON.stringify(msg) })

before(async () => {
  const none = { getItem: () => null, setItem: () => {} }
  class Socket {
    onmessage(_: { data: string }) {}
    constructor() { socket = this }
  }
  Object.assign(globalThis, { document: { documentElement: {} }, localStorage: none, window: { addEventListener() {} }, setInterval: () => 0, location: { protocol: 'http:', host: 'host.test' }, WebSocket: Socket })
  globalThis.fetch = async (path, init) => {
    if (String(path) === '/api/live/stop') { calls.push(`${init?.method} ${path}`); return answer() }
    return Response.json({ items: [] })
  }
  vite = await createServer({ server: { middlewareMode: true, hmr: false, ws: false }, appType: 'custom', logLevel: 'error', optimizeDeps: { noDiscovery: true } })
  const module = await vite.ssrLoadModule('/src/lib/live.svelte.ts')
  live = module.live
  liveBanner = module.liveBanner
  ;(await vite.ssrLoadModule('/src/lib/net.svelte.ts')).net.connect()
})
after(() => vite.close())

beforeEach(() => {
  calls = []
  answer = () => new Response(null, { status: 204 })
  receive({ t: 'live', live: state('idle') })
})

test('the banner shows only while an app is being opened or controlled', () => {
  assert.equal(liveBanner(state('starting')), 'opening')
  assert.equal(liveBanner(state('ready')), 'controlling')
  assert.equal(liveBanner(state('idle')), null)
  assert.equal(liveBanner(state('failed')), null)
  assert.equal(liveBanner(null), null)
})

test('the live push and the snapshot set the state; a snapshot without it means no session', () => {
  receive({ t: 'live', live: state('starting') })
  assert.equal(live.state?.status, 'starting')
  receive({ t: 'snapshot', live: state('ready') })
  assert.equal(live.state?.status, 'ready')
  receive({ t: 'snapshot' })
  assert.equal(live.state, null)
})

test('stop asks the Host, once while it waits', async () => {
  receive({ t: 'live', live: state('ready') })
  let go!: () => void
  answer = () => new Promise<Response>((done) => (go = () => done(new Response(null, { status: 204 }))))
  const first = live.stop()
  assert.equal(live.stopping, true)
  await live.stop()
  go()
  await first
  assert.deepEqual(calls, ['POST /api/live/stop'])
  assert.equal(live.stopping, false)
  assert.equal(live.error, '')
})

test('a failed stop is kept until the next try or the next state', async () => {
  const refuse = () => new Response('{"error":{"message":"Refused"}}', { status: 500 })
  receive({ t: 'live', live: state('ready') })
  answer = refuse
  await live.stop()
  assert.equal(live.error, 'Refused')
  assert.equal(live.stopping, false)
  receive({ t: 'snapshot', live: state('ready') })
  assert.equal(live.error, 'Refused')
  receive({ t: 'live', live: state('idle') })
  assert.equal(live.error, '')

  receive({ t: 'live', live: state('ready') })
  await live.stop()
  answer = () => new Response(null, { status: 204 })
  await live.stop()
  assert.equal(live.error, '')
})
