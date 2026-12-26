import { api } from './api'
import { t } from './i18n'
import { lang } from './lang.svelte'
import { justPlayed, type ReportRun } from './report'
import { session } from './session.svelte'
import { afterImport, saveFile } from './transfer'
import { LAUNCH_ID, checksOf, mergedSettings, recordedScreens, restoredSettings, withChecks } from './ui'
import type { Check, RecordedPlayer, RecordingState, RunProgress, RunSummary, TestRun, TestSettings, TestSummary, UITestCase } from './types'

/** The Host's refusal of an edit made from an old copy of the test. */
const CHANGED = 'This test changed since it was opened'

type EndpointSettings = Pick<TestSettings, 'mockEndpoints'> | Pick<TestSettings, 'backgroundOverrides'>

const message = (e: unknown) => (e instanceof Error ? e.message : String(e))

/** UI tests of the selected app, the recording and the run queue in progress (fed by /ws/ui, see net.svelte.ts). */
class UITests {
  list = $state<TestSummary[]>([])
  current = $state<UITestCase | null>(null)
  recording = $state<RecordingState | null>(null)
  run = $state<RunProgress | null>(null)
  /** Runs of the open test, newest first. */
  runs = $state<RunSummary[]>([])
  /** The run shown in the open test's report. */
  report = $state<TestRun | null>(null)
  /** A recording or run is (re)launching the app, so its probe is briefly not connected. */
  relaunching = $derived(
    (!!this.recording && !this.recording.connected) || (!!this.run && this.run.phase !== 'playing'),
  )
  /** An imported test that isn't on the screen: its app must be selected, or installed, first. */
  importNote = $state<{ name: string; bundleId: string; kind: 'select' | 'install' } | null>(null)
  /** Host error text (Thai), shown as it came back. */
  error = $state('')
  busy = $state(false)
  /** An accept is in flight. */
  accepting = $state(false)
  /** Accepts done this session: part of the baseline and overlay image URLs, which an accept changes in place. */
  accepts = $state(0)
  /** A re-record's lead-in is playing: it holds `busy` but can still be stopped. */
  leading = $state(false)
  /** Shown in the recording banner when the steps replayed before a re-record did not pass; cleared when recording stops. */
  leadNote = $state('')
  /** Recorded responses of the open test. */
  dataCount = $state(0)
  /** Screens of the open test with a baseline on its recording device; null until loaded. */
  baselines = $state<string[] | null>(null)
  /** Bumped when a screen pass or an accept may have changed the open test's recorded images. */
  images = $state(0)
  /** What the player did in the open test's recording, by step id or `LAUNCH_ID`; filled by `readPlayers`. */
  players = $state.raw<Record<string, RecordedPlayer>>({})

  /** The tests of the queue that just ended, for one report; `comparing` has the runs whose screens are still being compared. */
  lastPlayed = $state.raw<{ bundleId: string; runs: ReportRun[]; comparing: Set<string> } | null>(null)
  /** A report is being made. */
  reporting = $state(false)

  /** Runs compared since the queue started: that news can come before the end of the queue. */
  private compared = new Set<string>()
  /** The screens `players` has or is waiting for, each with its read. */
  private playerReads = new Map<string, object>()
  /** The test whose runs are known: until then the open test may be about to show one. */
  private runsOf = $state<string | null>(null)
  /** The last edit or read under way of each test, by test id: the test as saved or read, or null when it failed. */
  private saves = new Map<string, Promise<UITestCase | null>>()
  /** The test to show: the one asked for last, as an earlier one may be read later. */
  private wanted = ''
  private bundleId = ''
  private udid = ''

  /** The queue's result wins over the stored one; the test being played reads as running. */
  lastResult(t: TestSummary): RunSummary | undefined {
    const done = this.run?.finished[t.id]
    if (done) return done
    const cur = this.run?.current
    if (cur?.testId === t.id) {
      const count = (s: string) => cur.steps.filter((x) => x.status === s).length
      return { id: cur.id, status: 'running', startedAt: cur.startedAt, finishedAt: cur.finishedAt, passed: count('passed'), failed: count('failed'), unsettled: cur.steps.filter((x) => x.status === 'passed' && !x.settled).length }
    }
    return t.lastRun
  }

  /** Reload the test list for an app; drops the open test when it belongs to another app. */
  async load(bundleId: string, udid: string) {
    if (bundleId !== this.bundleId) this.lastPlayed = null
    this.bundleId = bundleId
    this.udid = udid
    if (this.current && this.current.bundleId !== bundleId) this.select(null)
    if (!bundleId) { this.list = []; return }
    try {
      const list = await api.tests.list(bundleId)
      if (this.bundleId !== bundleId) return
      this.list = list
      this.error = ''
    } catch (e) {
      this.error = message(e)
    }
  }

  async open(id: string) {
    const bundleId = this.bundleId
    if (!bundleId) return
    this.error = ''
    this.wanted = id
    const isWanted = () => this.bundleId === bundleId && this.wanted === id
    try {
      await this.reread(bundleId, id, (t) => { if (isWanted()) this.select(t) })
      if (isWanted()) await this.loadRuns()
    } catch (e) {
      this.error = message(e)
    }
  }

  private select(t: UITestCase | null) {
    // The same test keeps what was read, but tries what failed again.
    const same = !!t && t.id === this.current?.id
    this.forgetPlayers(Object.keys(this.players).filter((id) => !same || this.players[id].failed))
    if (!same) this.playerReads.clear()
    this.runsOf = null
    this.wanted = t?.id ?? ''
    this.current = t
    this.runs = []
    this.report = null
    this.dataCount = 0
    this.baselines = null
    this.loadDataCount()
  }

  /** Reloads which screens of the open test have a baseline. */
  async loadBaselines() {
    const t = this.current
    if (!t) return
    try {
      const ids = await api.tests.baselines(t.bundleId, t.id)
      if (this.current?.id === t.id) this.baselines = ids
    } catch (e) {
      this.error = message(e)
    }
  }

  /** Recounts the open test's recorded responses. */
  async loadDataCount() {
    const t = this.current
    if (!t) return
    try {
      const items = await api.tests.data(t.bundleId, t.id)
      if (this.current?.id === t.id) this.dataCount = items.length
    } catch (e) {
      this.error = message(e)
    }
  }

  /** Reload the open test's runs and show the newest one. */
  private async loadRuns() {
    const t = this.current
    if (!t) return
    try {
      const runs = await api.tests.runs(t.bundleId, t.id)
      if (this.current?.id !== t.id) return
      this.runs = runs
      await this.loadBaselines()
      if (runs[0]) await this.openRun(runs[0].id)
      else this.report = null
      if (this.current?.id === t.id) this.runsOf = t.id
    } catch (e) {
      this.error = message(e)
    }
  }

  private forgetPlayers(ids: string[]) {
    for (const id of ids) this.playerReads.delete(id)
    this.players = Object.fromEntries(Object.entries(this.players).filter(([id]) => !ids.includes(id)))
  }

  /** Reads the players of the recorded screens on show, each once: call it whenever what is on show may have changed.
   *  Step ids are new in every recording, so only the opening screen and an import need `forgetPlayers`. */
  readPlayers() {
    const t = this.current
    if (!t || this.runsOf !== t.id) return
    const live = this.recording?.testId === t.id ? this.recording : null
    // A run has its own.
    if (!live && (this.report || this.run?.current?.testId === t.id)) return
    for (const id of recordedScreens(t, live)) {
      if (!this.playerReads.has(id)) this.readPlayer(t, id)
    }
  }

  private async readPlayer(t: UITestCase, id: string) {
    const read = {}
    this.playerReads.set(id, read)
    let found: RecordedPlayer
    try {
      const { player, playerEvents, launchedAt } = await api.tests.stepScreen(t.bundleId, t.id, id)
      found = { player, playerEvents, launchedAt }
    } catch (e) {
      found = (e as { status?: number }).status === 404 ? {} : { failed: true }
    }
    if (this.playerReads.get(id) === read) this.players = { ...this.players, [id]: found }
  }

  async openRun(runId: string) {
    const t = this.current
    if (!t) return
    try {
      const r = await api.tests.run(t.bundleId, t.id, runId)
      if (this.current?.id === t.id) this.report = r
    } catch (e) {
      this.error = message(e)
    }
  }

  /** The screen pass of a run finished: refetch it when it is the one shown, and refresh the run list's counts. */
  async runScreens(bundleId: string, testId: string, runId: string) {
    this.compared.add(runId)
    const last = this.lastPlayed
    if (last) this.lastPlayed = { ...last, comparing: new Set([...last.comparing].filter((id) => id !== runId)) }
    const t = this.current
    if (!t || t.bundleId !== bundleId || t.id !== testId) return
    try {
      if (this.report?.id === runId) await this.openRun(runId)
      const runs = await api.tests.runs(bundleId, testId)
      if (this.current?.id === testId) this.runs = runs
      this.images++
      await this.loadBaselines()
    } catch (e) {
      this.error = message(e)
    }
  }

  /** Called after a new connection's snapshot. The end of a comparison may have been missed: nothing waits for it. */
  reconnected() {
    if (this.lastPlayed) this.lastPlayed = { ...this.lastPlayed, comparing: new Set() }
    if (this.report?.screensPending) this.openRun(this.report.id)
  }

  /** Makes one report of these runs of the selected app and saves it; one at a time. */
  async exportReport(runs: ReportRun[]) {
    if (!this.bundleId || this.reporting) return
    this.reporting = true
    this.error = ''
    try {
      const { id } = await api.reports.make(this.bundleId, runs, lang.value)
      saveFile(await api.reports.download(id))
    } catch (e) {
      this.error = message(e)
    } finally {
      this.reporting = false
    }
  }

  /** Makes one step's played image the baseline, or every differing one without `stepId`. The Host's message
   *  (unknown step, run still queued) is shown as it came back; true when accepted. One accept at a time. */
  async accept(stepId?: string): Promise<boolean> {
    const t = this.current
    const r = this.report
    if (!t || !r || this.accepting) return false
    this.accepting = true
    this.error = ''
    try {
      const next = await api.tests.accept(t.bundleId, t.id, r.id, stepId)
      this.accepts++
      this.loadBaselines()
      if (this.report?.id === next.id) this.report = next
      const runs = await api.tests.runs(t.bundleId, t.id)
      if (this.current?.id === t.id) this.runs = runs
      return true
    } catch (e) {
      this.error = message(e)
      return false
    } finally {
      this.accepting = false
    }
  }

  async create(name: string) {
    if (!this.bundleId || !this.udid) return
    this.error = ''
    try {
      const t = await api.tests.create({ name, bundleId: this.bundleId, udid: this.udid })
      this.select(t)
      this.runsOf = t.id
      await this.load(this.bundleId, this.udid)
    } catch (e) {
      this.error = message(e)
    }
  }

  /** Whether a recording may start on the test it was asked for: waits for that test's edits (the Host reads
   *  the video to play from the saved test), and says no when one failed or another test was opened meanwhile. */
  private async canRecord(test: UITestCase): Promise<boolean> {
    for (let save; (save = this.saves.get(test.id)); ) if (!(await save)) return false
    return this.current?.id === test.id && !this.recording && !this.run
  }

  /** Saves `changes` first, if any, and starts with the settings as saved; does not start when that fails. */
  async startRecording(changes?: Partial<TestSettings>) {
    const t = this.current
    const udid = this.udid
    if (!t || !udid || this.busy) return
    this.busy = true
    try {
      if (changes && !(await this.saveSettings(changes))) return
      if (!(await this.canRecord(t))) return
      this.error = ''
      await api.record.start({ udid, bundleId: t.bundleId, testId: t.id, firebaseDebug: session.firebaseDebug })
    } catch (e) {
      this.error = message(e)
    } finally {
      this.busy = false
    }
  }

  /** Replays the steps in front of this one, then records from it; the later saved steps are replaced when recording stops. */
  async rerecord(stepId: string) {
    const test = this.current
    const udid = this.udid
    if (!test || !udid || this.busy || this.recording || this.run) return
    this.busy = true
    this.leadNote = ''
    try {
      if (!(await this.canRecord(test))) return
      this.leading = true
      this.error = ''
      const r = await api.record.start({ udid, bundleId: test.bundleId, testId: test.id, fromStepId: stepId, firebaseDebug: session.firebaseDebug })
      if (r?.leadFailed) this.leadNote = t('common.leadFailed', { step: r.leadFailed, from: r.from ?? '' })
    } catch (e) {
      this.error = message(e)
    } finally {
      this.busy = false
      this.leading = false
    }
  }

  /** Runs `work` on a test once what is under way for it has ended, telling it how: the test as saved or read, null when
   *  that failed. So no edit starts from a copy that another one is about to replace. */
  private inOrder<T extends UITestCase | null>(id: string, work: (before?: UITestCase | null) => Promise<T>): Promise<T> {
    const before = this.saves.get(id)
    const run = async () => {
      try {
        return await work(before && (await before))
      } finally {
        if (this.saves.get(id) === ended) this.saves.delete(id)
      }
    }
    const job = run()
    const ended: Promise<UITestCase | null> = job.catch(() => null)
    this.saves.set(id, ended)
    return job
  }

  /** Reads a test again after its edits under way; `use` gets it before the next edit starts. */
  private reread(bundleId: string, id: string, use: (t: UITestCase) => void): Promise<UITestCase> {
    return this.inOrder(id, async () => {
      const t = await api.tests.get(bundleId, id)
      use(t)
      return t
    })
  }

  /** Shows the latest version of a test that is open. One that didn't change stays the same object: a new one would undo
   *  what is typed in the settings form. */
  private async showLatest(old: UITestCase) {
    const latest = await api.tests.get(old.bundleId, old.id)
    if (this.current?.id === latest.id && this.current.updatedAt !== latest.updatedAt) this.current = latest
    await this.load(this.bundleId, this.udid)
  }

  /** Saves `next`, made from the test as last read. When the test was changed elsewhere since, nothing is saved: the page
   *  shows the latest version, and the error says so. */
  private async put(next: UITestCase): Promise<UITestCase> {
    try {
      const saved = { ...next, ...(await api.tests.save(next)) }
      if (this.current?.id === saved.id) this.current = saved
      return saved
    } catch (e) {
      const changed = message(e) === CHANGED
      // Any other failure may have come after the test was written.
      await this.showLatest(next).catch((again) => { if (changed) throw again })
      throw changed ? new Error(t('uitests.changedElsewhere')) : e
    }
  }

  /** Saves `change` of the open test, then runs `after`; null when that failed. A `change` that finds nothing to change
   *  answers null: what it was made for has gone elsewhere. After an edit under way it builds on what
   *  that one saved, and stops when it failed, so its error stays on the page. The user may have opened another test
   *  meanwhile; that one is left alone. */
  private async edit(change: (t: UITestCase) => UITestCase | null, after?: (saved: UITestCase) => Promise<unknown>): Promise<UITestCase | null> {
    const opened = this.current
    if (!opened || this.recording || this.run) return null
    return this.inOrder(opened.id, async (before) => {
      if (before === null) return null
      this.error = ''
      try {
        const test = this.current?.id === opened.id ? this.current : (before ?? opened)
        const next = change(test)
        if (!next) {
          await this.showLatest(test)
          throw new Error(t('uitests.changedElsewhere'))
        }
        const saved = await this.put(next)
        await after?.(saved)
        return saved
      } catch (e) {
        this.error = message(e)
        return null
      }
    })
  }

  /** Saves these replay settings of the open test, keeping its others; null restores the defaults. True when saved. */
  async saveSettings(changes: Partial<TestSettings> | null): Promise<boolean> {
    // The list shows how many endpoints a test mocks.
    return !!(await this.edit((t) => ({ ...t, settings: changes ? mergedSettings(t.settings, changes) : restoredSettings(t.settings) }),
      () => this.load(this.bundleId, this.udid)))
  }

  /** Saves a change to the test's mocked or background endpoints, keeping its other settings. `change` gets the settings
   *  as they are now, so what was changed elsewhere while the panel was open is kept. Throws when the Host refuses:
   *  the caller shows it, since the API data panel covers the page's own error banner. */
  saveEndpointSettings(test: UITestCase, change: (settings: TestSettings) => EndpointSettings): Promise<UITestCase> {
    return this.inOrder(test.id, async () => {
      const fresh = await api.tests.get(test.bundleId, test.id)
      const saved = await this.put({ ...fresh, settings: mergedSettings(fresh.settings, change(mergedSettings(fresh.settings, {}))) })
      await this.load(this.bundleId, this.udid)
      return saved
    })
  }

  async stopRecording() {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      const t = await api.record.stop()
      // The WS `recording: null` may not have arrived yet; drop the live steps before the saved ones grow.
      const ended = this.recording
      this.recording = null
      this.leadNote = ''
      // `setRecording` sees no recording end when this comes first. When it saw one it has read the test again, which
      // may have been edited since: this answer is older.
      if (ended) {
        if (this.current?.id === t.id) this.current = t
        this.recorded(ended)
      }
      await this.load(this.bundleId, this.udid)
      await this.loadDataCount()
    } catch (e) {
      this.error = message(e)
    } finally {
      this.busy = false
    }
  }

  /** Copies a test with its steps, settings and data (not its runs), then opens the copy. */
  async duplicate(t: TestSummary) {
    if (!this.bundleId || this.recording || this.run) return
    this.error = ''
    try {
      const copy = await api.tests.duplicate(t.bundleId, t.id)
      await this.load(this.bundleId, this.udid)
      this.select(copy)
      this.runsOf = copy.id
    } catch (e) {
      this.error = message(e)
    }
  }

  /** Shows an imported test when its app is the selected one, else leaves a note saying how to see it. */
  async imported(t: UITestCase) {
    // A replace keeps the step ids, so the image URLs must change for the browser to fetch them again.
    this.images++
    if (this.current?.id === t.id) {
      this.runsOf = null
      this.forgetPlayers([...this.playerReads.keys()])
    }
    this.accepts++
    // Without a Simulator the tab shows no tests, even with an app remembered.
    const kind = afterImport(t.bundleId, session.udid ? session.bundleId : '', session.apps.map((a) => a.bundleId))
    this.importNote = kind === 'open' ? null : { name: t.name, bundleId: t.bundleId, kind }
    if (kind !== 'open') return
    await this.load(this.bundleId, this.udid)
    await this.open(t.id)
  }

  /** Changes the checks of one saved step, or of the opening screen for `LAUNCH_ID`; true when saved. `change` answers
   *  null when the check it is for is gone. */
  async saveChecks(stepId: string, change: (checks: Check[]) => Check[] | null, after?: (saved: UITestCase) => Promise<unknown>) {
    return !!(await this.edit((t) => {
      const old = checksOf(t, stepId)
      const checks = old && change(old)
      return checks ? withChecks(t, stepId, checks) : null
    }, after))
  }

  /** Appends a check to one saved step or the opening screen of the open test, unless another one than `testId` is
   *  open by now. The Host assigns its id, so the test is reloaded after saving; true when saved. */
  async addCheckTo(testId: string, stepId: string, check: Check) {
    const t = this.current
    if (t?.id !== testId) return false
    return this.saveChecks(stepId, (checks) => [...checks, { ...check, id: '' }], async () => {
      try {
        const fresh = await api.tests.get(t.bundleId, t.id)
        if (this.current?.id === fresh.id) this.current = fresh
      } catch (e) {
        this.error = message(e)
      }
    })
  }

  /** No ids plays every test of the selected app. */
  async play(testIds?: string[]) {
    if (!this.bundleId || !this.udid || this.busy) return
    this.busy = true
    this.error = ''
    try {
      await api.run.start({ udid: this.udid, bundleId: this.bundleId, testIds, firebaseDebug: session.firebaseDebug })
    } catch (e) {
      this.error = message(e)
    } finally {
      this.busy = false
    }
  }

  async stopRun() {
    if (this.busy && !this.leading) return
    // During a lead-in `busy` stays with the re-record; clearing `leading` disables the stop button until it ends.
    const own = !this.leading
    this.busy = true
    this.leading = false
    this.error = ''
    try {
      await api.run.stop()
    } catch (e) {
      this.error = message(e)
    } finally {
      if (own) this.busy = false
    }
  }

  /** Deletes the test with its steps, screenshots and runs. */
  async remove(id: string) {
    if (!this.bundleId || this.recording || this.run) return
    this.error = ''
    try {
      await api.tests.remove(this.bundleId, id)
      if (this.current?.id === id) this.select(null)
      if (this.lastPlayed) {
        const runs = this.lastPlayed.runs.filter((r) => r.testId !== id)
        this.lastPlayed = runs.length ? { ...this.lastPlayed, runs } : null
      }
      await this.load(this.bundleId, this.udid)
    } catch (e) {
      this.error = message(e)
    }
  }

  async deleteStep(stepId: string) {
    await this.edit((t) => ({ ...t, steps: t.steps.filter((s) => s.id !== stepId) }), () => this.load(this.bundleId, this.udid))
  }

  /** This recording has replaced files of its test. The opening screen has the same id in every one. */
  private recorded(r: RecordingState) {
    this.images++
    if (this.current?.id === r.testId && !r.keep && r.steps.length) this.forgetPlayers([LAUNCH_ID])
  }

  /** Called for every `recording` message and snapshot. When a recording ends, re-fetch the test it filled. */
  setRecording(r: RecordingState | null) {
    const ended = this.recording
    this.recording = r
    if (!r) this.leadNote = ''
    if (ended && !r && this.current?.id === ended.testId) {
      this.reread(ended.bundleId, ended.testId, (t) => { if (this.current?.id === t.id) this.current = t }).then(() => {
        this.recorded(ended)
        this.loadDataCount()
        this.loadBaselines()
        return this.load(this.bundleId, this.udid)
      }).catch((e) => (this.error = message(e)))
    }
  }

  /** Called for every `run` message and snapshot. When the queue ends, reload the last results and show the open test's newest run.
   *  When the open test finishes inside the queue, show its new run at once: the queue moves on and stops reporting it.
   *  A queue that ended before the `snapshot` of a new connection offers no report: tests may have finished unseen. */
  setRun(p: RunProgress | null, snapshot = false) {
    const before = this.run
    const ended = !!before && !p
    const id = this.current?.id
    const finished = !!id && !!p?.finished[id] && !this.run?.finished[id]
    this.run = p
    if (p) {
      this.lastPlayed = null
      if (!before) this.compared.clear()
      // The news of these may have come before this connection, and is not sent again.
      if (snapshot) for (const r of Object.values(p.finished)) this.compared.add(r.id)
    } else if (before) {
      const runs = justPlayed(before)
      const comparing = new Set(runs.map((r) => r.runId!).filter((r) => !this.compared.has(r)))
      this.lastPlayed = !snapshot && runs.length && before.bundleId === this.bundleId ? { bundleId: before.bundleId, runs, comparing } : null
    }
    if (ended || finished) this.runsOf = null
    if (ended) this.load(this.bundleId, this.udid).then(() => this.loadRuns())
    else if (finished) this.loadRuns()
  }
}

export const uitests = new UITests()
