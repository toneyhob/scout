import { after, before, beforeEach, test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer, type ViteDevServer } from 'vite'
import { DEFAULT_SETTINGS } from '../src/lib/ui.ts'
import type { ReportRun } from '../src/lib/report.ts'
import type { Check, PlayerSettings, RecordedPlayer, RecordingState, RunProgress, Step, StepScreen, TestRun, TestSettings, UITestCase } from '../src/lib/types.ts'

/** The real store, compiled by Vite, against a made-up Host. */
interface Store {
  current: UITestCase | null
  error: string
  busy: boolean
  load(bundleId: string, udid: string): Promise<void>
  open(id: string): Promise<void>
  saveSettings(changes: Partial<TestSettings> | null): Promise<boolean>
  saveChecks(stepId: string, change: (checks: Check[]) => Check[] | null): Promise<boolean>
  saveEndpointSettings(test: UITestCase, change: (s: TestSettings) => Partial<TestSettings>): Promise<UITestCase>
  deleteStep(stepId: string): Promise<void>
  rerecord(stepId: string): Promise<void>
  startRecording(player?: { player: PlayerSettings | undefined }): Promise<void>
  stopRecording(): Promise<void>
  addCheckTo(testId: string, stepId: string, check: Check): Promise<boolean>
  imported(t: UITestCase): Promise<void>
  setRecording(r: RecordingState | null): void
  setRun(p: RunProgress | null, snapshot?: boolean): void
  images: number
  players: Record<string, RecordedPlayer>
  readPlayers(): void
  lastPlayed: { bundleId: string; runs: ReportRun[]; comparing: Set<string> } | null
  reporting: boolean
  report: TestRun | null
  exportReport(runs: ReportRun[]): Promise<void>
  runScreens(bundleId: string, testId: string, runId: string): Promise<void>
  reconnected(): void
  remove(id: string): Promise<void>
}

let vite: ViteDevServer
let u: Store
let calls: { what: string; body?: { settings?: TestSettings; testId?: string; fromStepId?: string } }[] = []
let refuseSave = false
/** Tests as the Host has them, once saved or changed elsewhere. It refuses a save that isn't made from this state. */
let disk: Record<string, UITestCase> = {}
const onDisk = (id = 't-1') => host?.tests[id] ?? disk[id] ?? recorded(id)
function write(x: UITestCase) {
  const now = { ...x, updatedAt: onDisk(x.id).updatedAt + 0.1 }
  if (host) host.tests[x.id] = now
  else disk[x.id] = now
  return now.updatedAt
}
/** Runs when a save arrives, before the Host looks at it. */
let onSave = () => {}
let holdStop = false
/** The save is written, but its answer gets lost. */
let loseAnswer = false
let holdGet = false
/** Lets every held answer to a save, or to the list, go. */
let held: (() => void)[] = []
const release = () => held.splice(0).forEach((go) => go())
let holdSave = false
let holdList = false
/** The Host's answers in the tests of the recorded screens; null leaves the plain ones. */
let host: { tests: Record<string, UITestCase>; runs: Record<string, string[]>; screen: (id: string) => Response | Promise<Response> } | null = null
let holdRuns = false
/** Answers the making of a report. */
let makeReport: () => Response | Promise<Response>
/** Names of the files the page saved. */
let saved: string[] = []
/** Which recorded screens were read, in order. */
let reads: string[] = []

const stored: TestSettings = { ...DEFAULT_SETTINGS, stepTimeout: 7 }
const recorded = (id = 't-1'): UITestCase => ({
  schema: 1, id, name: 'n', bundleId: 'com.example.app', platform: 'tvOS', device: 'd', osVersion: '26', createdAt: 1, updatedAt: 2,
  steps: [{ id: `${id}-s`, action: { press: 'select' }, screenshot: false, screen: false, ts: 1, checks: [] }] as unknown as UITestCase['steps'], settings: stored, launchChecks: [], launchScreenshot: false,
})

before(async () => {
  const none = { getItem: () => null, setItem: () => {} }
  const document = { documentElement: {}, createElement: () => ({ download: '', click() { saved.push(this.download) } }) }
  Object.assign(globalThis, { document, localStorage: none, window: { addEventListener() {} }, setInterval: () => 0 })
  globalThis.fetch = async (path, init) => {
    const what = `${init?.method ?? 'GET'} ${path}`
    if (init?.method === 'PUT') {
      calls.push({ what, body: JSON.parse(String(init.body)) })
      if (holdSave) await new Promise<void>((done) => held.push(done))
      if (refuseSave) return new Response('{"error":{"message":"Refused"}}', { status: 400 })
      onSave()
      const x: UITestCase = JSON.parse(String(init.body))
      if (x.updatedAt !== onDisk(x.id).updatedAt) return Response.json({ error: { message: 'This test changed since it was opened' } }, { status: 409 })
      const named = (checks: Check[] = []) => checks.map((c, i) => ({ ...c, id: c.id || `c-${x.updatedAt}-${i}` }))
      const updatedAt = write({ ...x, launchChecks: named(x.launchChecks), steps: x.steps.map((s) => ({ ...s, checks: named(s.checks) })) })
      return loseAnswer ? new Response('Lost', { status: 502 }) : Response.json({ updatedAt })
    }
    if (String(path) === '/api/record/start') { calls.push({ what, body: JSON.parse(String(init?.body)) }); return new Response(null, { status: 204 }) }
    if (what === 'POST /api/reports') { calls.push({ what, body: JSON.parse(String(init?.body)) }); return makeReport() }
    if (path === '/api/reports/rp-1') return new Response('<html>', { headers: { 'Content-Disposition': "attachment; filename*=UTF-8''Home.html" } })
    if (init?.method === 'DELETE') return new Response(null, { status: 204 })
    const id = /^\/api\/tests\/com\.example\.app\/([^/]+)$/.exec(String(path))?.[1]
    if (path === '/api/record/stop') {
      const x = onDisk()
      if (holdStop) await new Promise<void>((done) => held.push(done))
      return Response.json(x)
    }
    if (id) {
      const x = onDisk(id)
      if (holdGet) await new Promise<void>((done) => held.push(done))
      return Response.json(x)
    }
    if (host) {
      const [, , , , test, kind, name, file] = String(path).split('/')
      if (kind === 'steps' && file === 'screen') { reads.push(`${test}/${name}`); return host.screen(name) }
      if (kind === 'runs' && name) return Response.json({ id: name, testId: test, steps: [] })
      if (kind === 'runs') {
        if (holdRuns) await new Promise<void>((done) => held.push(done))
        return Response.json({ items: (host.runs[test] ?? []).map((x) => ({ id: x })) })
      }
    }
    if (holdList && String(path).startsWith('/api/tests?')) await new Promise<void>((done) => held.push(done))
    return Response.json({ items: [] })
  }
  vite = await createServer({ server: { middlewareMode: true, hmr: false, ws: false }, appType: 'custom', logLevel: 'error', optimizeDeps: { noDiscovery: true } })
  u = (await vite.ssrLoadModule('/src/lib/uitests.svelte.ts')).uitests
})
after(() => vite.close())

beforeEach(async () => {
  refuseSave = holdSave = holdList = holdRuns = holdStop = holdGet = loseAnswer = false
  // What a failed test left waiting.
  if (held.length) { release(); await wait() }
  onSave = () => {}
  disk = {}
  host = null
  reads = []
  saved = []
  makeReport = () => Response.json({ id: 'rp-1', name: 'Home.html', path: '/x/Home.html', size: 6 })
  u.setRecording(null)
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
    disk = {}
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
  for (const save of [() => u.saveChecks('t-1-s', () => []), () => u.deleteStep('t-1-s')]) {
    disk = {}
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

test('a check is added only to the test its panel was opened for', async () => {
  const check: Check = { id: '', kind: 'playerNoErrors' }
  assert.equal(await u.addCheckTo('t-1', 'launch', check), true)
  assert.deepEqual(calls.map((c) => c.what), [SAVE])
  // The opening screen has the same id in every test.
  await u.open('t-2')
  assert.equal(await u.addCheckTo('t-1', 'launch', check), false)
  assert.deepEqual(calls.map((c) => c.what), [SAVE])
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

// The Host refuses an edit made from an old copy: a person editing alone never sees that, one who edits what was changed
// elsewhere is told.

const CHANGED = 'This test was changed elsewhere, for example by an AI. The latest version is shown; make your change again.'
const chk = (id: string): Check => ({ id, kind: 'playerNoErrors' })
const without = (id: string) => (checks: Check[]) => checks.filter((c) => c.id !== id)
/** The open test, as the Host has it: two steps with two checks each. */
const editable = () => {
  const made = recorded()
  made.steps = [1, 2].map((n) => ({ ...made.steps[0], id: `s${n}`, checks: [chk(`c${n}a`), chk(`c${n}b`)] }))
  disk = { 't-1': made }
  u.current = structuredClone(made)
  u.error = ''
  calls = []
}
const edits: Record<string, () => Promise<unknown>> = {
  settings: () => u.saveSettings({ stepTimeout: 9 }),
  check: () => u.saveChecks('s1', without('c1a')),
  otherCheck: () => u.saveChecks('s1', without('c1b')),
  add: () => u.addCheckTo('t-1', 's1', chk('')),
  mock: () => u.saveEndpointSettings(recorded(), (s) => ({ mockEndpoints: [...s.mockEndpoints, 'GET a'] })),
  mockMore: () => u.saveEndpointSettings(recorded(), (s) => ({ mockEndpoints: [...s.mockEndpoints, 'GET b'] })),
  step: () => u.deleteStep('s2'),
  reset: () => u.saveSettings({ quiet: 1 }),
}
function assertAllSaved() {
  assert.equal(u.error, '')
  assert.equal(calls.length, Object.keys(edits).length)
  const x = onDisk()
  assert.deepEqual(x.steps.map((s) => s.id), ['s1'])
  assert.equal(x.steps[0].checks?.length, 1)
  assert.match(x.steps[0].checks![0].id, /^c-/)
  assert.deepEqual(x.settings, { ...stored, stepTimeout: 9, quiet: 1, mockEndpoints: ['GET a', 'GET b'] })
  assert.deepEqual(u.current, x)
}

test('one edit after another is saved, of every kind', async () => {
  editable()
  for (const edit of Object.values(edits)) await edit()
  assertAllSaved()
})

test('edits made faster than they are saved all arrive', async () => {
  editable()
  holdSave = true
  const all = Object.values(edits).map((edit) => edit())
  await wait()
  assert.equal(calls.length, 1)
  holdSave = false
  release()
  await Promise.all(all)
  assertAllSaved()
})

test('an edit of a test changed elsewhere is dropped, and the latest version is shown', async () => {
  for (const kind of ['settings', 'check', 'add', 'step']) {
    editable()
    write({ ...onDisk(), name: 'By an AI' })
    const theirs = onDisk()
    const all = [edits[kind](), edits.otherCheck()]
    await Promise.all(all)
    assert.equal(calls.length, 1, kind)
    assert.equal(u.error, CHANGED, kind)
    assert.deepEqual(onDisk(), theirs, kind)
    assert.deepEqual(u.current, theirs, kind)
    await edits[kind]()
    assert.equal(u.error, '', kind)
    assert.notDeepEqual(onDisk(), theirs, kind)
    assert.equal(onDisk().name, 'By an AI', kind)
  }
})

test('the endpoint panel starts from the latest version, and says when that changes before it is saved', async () => {
  editable()
  write({ ...onDisk(), settings: { ...stored, mockEndpoints: ['GET ai'] } })
  await edits.mock()
  assert.deepEqual(onDisk().settings?.mockEndpoints, ['GET ai', 'GET a'])
  onSave = () => { write({ ...onDisk(), name: 'By an AI' }) }
  await assert.rejects(edits.mockMore, new Error(CHANGED))
  assert.deepEqual(onDisk().settings?.mockEndpoints, ['GET ai', 'GET a'])
  assert.deepEqual(u.current, onDisk())
})

test('Record does not start on a test changed elsewhere when its new choice was not saved', async () => {
  editable()
  write(onDisk())
  await u.startRecording({ player: { video: 'scout' } })
  assert.deepEqual(calls.map((c) => c.what), [SAVE])
  assert.equal(u.error, CHANGED)
})

test('an edit after a recording is saved, whoever hears of the end first and however late', async () => {
  for (const order of ['stop', 'message', 'late stop']) {
    editable()
    u.setRecording(rec([step('n1')]))
    write({ ...onDisk(), steps: [step('n1')] })
    if (order === 'stop') { await u.stopRecording(); u.setRecording(null) }
    if (order === 'message') u.setRecording(null)
    let stopping: Promise<void> | undefined
    if (order === 'late stop') { holdStop = true; stopping = u.stopRecording(); await wait(); u.setRecording(null) }
    await u.saveSettings({ stepTimeout: 9 })
    holdStop = false
    release()
    await stopping
    await wait()
    await u.saveSettings({ quiet: 1 })
    assert.equal(u.error, '', order)
    assert.deepEqual(onDisk().steps.map((s) => s.id), ['n1'], order)
    assert.deepEqual(u.current, onDisk(), order)
  }
})

test('an edit while the test is read again waits for it', async () => {
  editable()
  holdSave = true
  const first = edits.settings()
  const opening = u.open('t-1')
  await wait()
  holdSave = false
  holdGet = true
  release()
  await wait()
  const second = edits.check()
  await wait()
  holdGet = false
  release()
  await Promise.all([first, opening, second])
  assert.equal(u.error, '')
  assert.deepEqual(onDisk().steps[0].checks?.map((c) => c.id), ['c1b'])
  assert.equal(onDisk().settings?.stepTimeout, 9)
  assert.deepEqual(u.current, onDisk())
})

test('an edit after a failed one is saved', async () => {
  editable()
  refuseSave = true
  await edits.check()
  assert.equal(u.error, 'Refused')
  refuseSave = false
  await edits.check()
  assert.equal(u.error, '')
  assert.deepEqual(u.current, onDisk())
})

test('a refused save leaves the open test as it is, and with it what is typed in the settings form', async () => {
  editable()
  refuseSave = true
  for (const edit of [edits.settings, () => edits.mock().catch(() => {})]) {
    const before = u.current
    await edit()
    assert.ok(u.current === before)
  }
})

test('an edit of a step or check that is gone is not taken for saved', async () => {
  for (const edit of [() => u.saveChecks('gone', (c) => c), () => u.saveChecks('s1', () => null), () => u.addCheckTo('t-1', 'gone', chk(''))]) {
    editable()
    const before = onDisk()
    assert.equal(await edit(), false)
    assert.equal(u.error, CHANGED)
    assert.equal(calls.length, 0)
    assert.deepEqual(onDisk(), before)
  }
})

test('an edit after a save whose answer was lost is saved', async () => {
  editable()
  loseAnswer = true
  assert.equal(await edits.settings(), false)
  assert.equal(u.error, 'Lost')
  assert.deepEqual(u.current, onDisk())
  loseAnswer = false
  await edits.check()
  assert.equal(u.error, '')
  assert.equal(onDisk().settings?.stepTimeout, 9)
})

test('the test opened last stays open, also when an earlier one had to wait for its save', async () => {
  editable()
  holdSave = true
  const saving = edits.settings()
  const first = u.open('t-1')
  await u.open('t-2')
  release()
  await Promise.all([saving, first])
  assert.equal(u.current?.id, 't-2')
})

// The recorded screens' players. The timeline asks for them whenever anything it shows changes; `look` is that.

const look = async () => { u.readPlayers(); await wait() }
const step = (id: string, screen = true) => ({ id, action: { press: 'select' }, screenshot: screen, screen, ts: 1, checks: [] }) as unknown as Step
const steps = (n: number, prefix = 's') => Array.from({ length: n }, (_, i) => step(`${prefix}${i + 1}`))
const withSteps = (n: number, over: Partial<UITestCase> = {}): UITestCase => ({ ...recorded(), steps: steps(n), ...over })
const loaded = (name: string): StepScreen => ({ snapshot: null, focused: null, requests: [], events: [], playerEvents: [{ ts: 1, player: 1, main: true, kind: 'load', name }] })
const serve = (tests: UITestCase[], runs: Record<string, string[]> = {}) => {
  host = { tests: Object.fromEntries(tests.map((x) => [x.id, x])), runs, screen: (id) => Response.json(loaded(id)) }
}
const rec = (live: Step[], keep = 0): RecordingState => ({ udid: 'SIM', bundleId: 'com.example.app', testId: 't-1', connected: true, steps: live, keep })
/** Opens it afresh: a test kept open keeps what was read. */
const reopen = async () => { await u.open('t-0'); reads = []; await u.open('t-1'); await look() }

test('opening a test without runs reads each recorded screen once, and saving a check reads none', async () => {
  serve([withSteps(20), recorded('t-0')])
  await reopen()
  assert.deepEqual(reads, steps(20).map((s) => `t-1/${s.id}`))
  assert.equal(u.players.s3.playerEvents?.[0].name, 's3')
  await u.saveChecks('s1', () => [])
  await look()
  await u.addCheckTo('t-1', 's2', { id: '', kind: 'playerNoErrors' })
  await look()
  assert.equal(reads.length, 20)
})

test('only steps with a screen are read, and the opening screen only when it was recorded', async () => {
  serve([withSteps(0, { steps: [step('a'), step('b', false)] }), recorded('t-0')])
  await reopen()
  assert.deepEqual(reads, ['t-1/a'])
  serve([withSteps(1, { launchScreenshot: true }), recorded('t-0')])
  await reopen()
  assert.deepEqual(reads, ['t-1/launch', 't-1/s1'])
})

test('nothing is read before the runs are known, nor while a run is shown', async () => {
  for (const runs of [[], ['r-1']]) {
    serve([withSteps(20), recorded('t-0')], { 't-1': runs })
    await u.open('t-0')
    reads = []
    holdRuns = true
    const opening = u.open('t-1')
    await wait()
    await look()
    assert.equal(u.current?.id, 't-1')
    assert.deepEqual(reads, [])
    holdRuns = false
    release()
    await opening
    await look()
    assert.equal(reads.length, runs.length ? 0 : 20)
  }
})

test('the first run of a test reads nothing between its end and its report', async () => {
  serve([withSteps(2), recorded('t-0')])
  await u.open('t-0')
  await u.open('t-1')
  reads = []
  const playing = { queue: ['t-1'], index: 0, phase: 'playing', finished: {}, current: { id: 'r-1', testId: 't-1', steps: [] } } as unknown as RunProgress
  u.setRun(playing)
  await look()
  host!.runs['t-1'] = ['r-1']
  holdRuns = true
  u.setRun(null)
  await look()
  release()
  await wait()
  await look()
  assert.deepEqual(reads, [])
})

test('a recording reads each step once, when its screen is written', async () => {
  serve([withSteps(1), recorded('t-0')])
  await reopen()
  reads = []
  const live: Step[] = []
  for (let i = 1; i <= 10; i++) {
    live.push(step(`n${i}`, false))
    u.setRecording(rec([...live], 1))
    await look()
    assert.equal(reads.length, i - 1)
    live[i - 1] = step(`n${i}`)
    u.setRecording(rec([...live], 1))
    await look()
  }
  assert.deepEqual(reads, live.map((s) => `t-1/${s.id}`))
  host!.tests['t-1'] = withSteps(1, { steps: [step('s1'), ...live] })
  await u.stopRecording()
  await look()
  u.setRecording(null)
  await look()
  assert.equal(reads.length, 10)
})

test('after a re-record from step 1 the opening screen is read again, once, whoever hears of the end first', async () => {
  for (const messageFirst of [false, true]) {
    serve([withSteps(2, { launchScreenshot: true }), recorded('t-0')])
    await reopen()
    reads = []
    const images = u.images
    u.setRecording(rec([step('n1')]))
    await look()
    assert.deepEqual(reads, ['t-1/n1'])
    host!.tests['t-1'] = withSteps(0, { launchScreenshot: true, steps: [step('n1')] })
    host!.screen = (id) => Response.json(loaded(`new ${id}`))
    if (messageFirst) { u.setRecording(null); await look() }
    await u.stopRecording()
    u.setRecording(null)
    await look()
    assert.deepEqual(reads, ['t-1/n1', 't-1/launch'])
    assert.equal(u.players.launch.playerEvents?.[0].name, 'new launch')
    assert.equal(u.images, images + 1)
  }
})

test('a recording from a later step, or without steps, leaves the opening screen as read', async () => {
  for (const end of [rec([step('n1')], 1), rec([])]) {
    serve([withSteps(2, { launchScreenshot: true }), recorded('t-0')])
    await reopen()
    u.setRecording(end)
    u.setRecording(null)
    await wait()
    await look()
    assert.equal(reads.filter((x) => x === 't-1/launch').length, 1)
  }
})

test('an import over the open test reads its screens again', async () => {
  serve([withSteps(2), recorded('t-0')])
  await reopen()
  host!.screen = (id) => Response.json(loaded(`new ${id}`))
  await u.imported(withSteps(2))
  await u.open('t-1')
  await look()
  assert.equal(reads.length, 4)
  assert.equal(u.players.s1.playerEvents?.[0].name, 'new s1')
})

test('a screen that is not there says nothing, a failed read says so and is tried again on opening', async () => {
  serve([withSteps(2), recorded('t-0')])
  host!.screen = (id) => new Response('{"error":{"message":"No"}}', { status: id === 's1' ? 404 : 500 })
  await reopen()
  assert.deepEqual(u.players, { s1: {}, s2: { failed: true } })
  await look()
  assert.equal(reads.length, 2)
  host!.screen = (id) => Response.json(loaded(id))
  await u.open('t-1')
  await look()
  assert.deepEqual(reads, ['t-1/s1', 't-1/s2', 't-1/s2'])
  assert.equal(u.players.s2.playerEvents?.[0].name, 's2')
})

test('a read that ends after another test was opened is dropped', async () => {
  serve([withSteps(1), recorded('t-0')])
  await u.open('t-0')
  await u.open('t-1')
  host!.screen = async (id) => { await new Promise<void>((done) => held.push(done)); return Response.json(loaded(id)) }
  u.readPlayers()
  await u.open('t-0')
  release()
  await wait()
  assert.deepEqual(reads, ['t-1/s1'])
  assert.deepEqual(u.players, {})
})

// Reports.

const queue = (finished: string[], ids = ['t-1', 't-2', 't-3'], bundleId = 'com.example.app') => ({
  udid: 'SIM', bundleId, queue: ids, index: 0, phase: 'playing',
  finished: Object.fromEntries(finished.map((id) => [id, { id: id.replace('t', 'r') }])),
}) as unknown as RunProgress
const playedRuns = [{ testId: 't-1', runId: 'r-1' }, { testId: 't-2', runId: 'r-2' }]
const endQueue = async (p = queue(['t-1', 't-2'])) => { u.setRun(p); u.setRun(null); await wait() }

test('a queue that ended leaves its finished tests to report, until the next queue or another app', async () => {
  await endQueue()
  assert.deepEqual(u.lastPlayed, { bundleId: 'com.example.app', runs: playedRuns, comparing: new Set(['r-1', 'r-2']) })
  await u.load('com.example.app', 'SIM')
  assert.deepEqual(u.lastPlayed?.runs, playedRuns)
  u.setRun(queue([]))
  assert.equal(u.lastPlayed, null)
  // A lead-in finishes no test.
  u.setRun(null)
  assert.equal(u.lastPlayed, null)
  await endQueue()
  await u.load('com.example.other', 'SIM')
  assert.equal(u.lastPlayed, null)
  await endQueue()
  assert.equal(u.lastPlayed, null)
})

test('the runs of the queue are waited for until their screens are compared, whichever test is open', async () => {
  await endQueue()
  await u.runScreens('com.example.app', 't-2', 'r-2')
  assert.deepEqual([...u.lastPlayed!.comparing], ['r-1'])
  u.reconnected()
  assert.equal(u.lastPlayed!.comparing.size, 0)
  // The Host sends the end of the queue and the compared screens on separate paths.
  u.setRun(queue(['t-1', 't-2']))
  await u.runScreens('com.example.app', 't-2', 'r-2')
  u.setRun(null)
  assert.deepEqual([...u.lastPlayed!.comparing], ['r-1'])
})

test('a deleted test leaves the report', async () => {
  await endQueue()
  await u.remove('t-1')
  assert.deepEqual(u.lastPlayed?.runs, [playedRuns[1]])
  await u.remove('t-2')
  assert.equal(u.lastPlayed, null)
})

test('a report is made once at a time and saved, also when another test and app are chosen meanwhile', async () => {
  let go!: () => void
  const answer = makeReport()
  makeReport = () => new Promise((done) => { go = () => done(answer) })
  const making = u.exportReport(playedRuns)
  await u.exportReport(playedRuns)
  assert.equal(u.reporting, true)
  await u.open('t-2')
  await u.load('com.example.other', 'SIM')
  go()
  await making
  assert.deepEqual(calls, [{ what: 'POST /api/reports', body: { bundleId: 'com.example.app', runs: playedRuns, lang: 'en' } }])
  assert.deepEqual(saved, ['Home.html'])
  assert.equal(u.reporting, false)
})

test('a refused report says why', async () => {
  makeReport = () => new Response('{"error":{"message":"Still comparing"}}', { status: 409 })
  await u.exportReport(playedRuns)
  assert.equal(u.error, 'Still comparing')
  assert.deepEqual(saved, [])
  assert.equal(u.reporting, false)
})

test('a new connection reads a run again whose compared screens it may have missed', async () => {
  serve([recorded()], { 't-1': ['r-1'] })
  await u.open('t-1')
  u.report = { ...u.report!, screensPending: true }
  u.reconnected()
  await wait()
  assert.equal(u.report?.screensPending, undefined)
})

/** What a new connection's snapshot does to the store. */
const reconnect = async (p: RunProgress | null) => { u.setRun(p, true); u.reconnected(); await wait() }

test('a queue that ended while disconnected offers no report: tests may have finished unseen', async () => {
  u.setRun(queue(['t-1']))
  await reconnect(null)
  assert.equal(u.lastPlayed, null)
})

test('a queue that ended while connected keeps its report across reconnects', async () => {
  await endQueue()
  await reconnect(null)
  await reconnect(null)
  assert.deepEqual(u.lastPlayed, { bundleId: 'com.example.app', runs: playedRuns, comparing: new Set() })
})

test('a queue still running at a reconnect offers all its tests when it ends', async () => {
  u.setRun(queue(['t-1']))
  await reconnect(queue(['t-1', 't-2']))
  assert.equal(u.lastPlayed, null)
  await endQueue(queue(['t-1', 't-2', 't-3']))
  assert.deepEqual(u.lastPlayed?.runs, [...playedRuns, { testId: 't-3', runId: 'r-3' }])
})

test('a run finished before a snapshot mid-queue is not waited for, one finished after it is', async () => {
  for (const seenBefore of [false, true]) {
    if (seenBefore) u.setRun(queue([]))
    await reconnect(queue(['t-1']))
    await endQueue()
    assert.deepEqual(u.lastPlayed?.runs, playedRuns)
    assert.deepEqual([...u.lastPlayed!.comparing], ['r-2'])
    await u.runScreens('com.example.app', 't-2', 'r-2')
    assert.equal(u.lastPlayed!.comparing.size, 0)
  }
})

test('a queue found running after another one ended unseen offers only its own tests', async () => {
  u.setRun(queue(['t-1'], ['t-1', 't-2']))
  await reconnect(queue([], ['t-3']))
  await endQueue(queue(['t-3'], ['t-3']))
  assert.deepEqual(u.lastPlayed, { bundleId: 'com.example.app', runs: [{ testId: 't-3', runId: 'r-3' }], comparing: new Set(['r-3']) })
})
