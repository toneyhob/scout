import { api } from './api'
import { session } from './session.svelte'
import type { RecordingState, TestSummary, UITestCase } from './types'

const message = (e: unknown) => (e instanceof Error ? e.message : String(e))

/** UI tests of the selected app and the recording in progress (fed by /ws/ui, see net.svelte.ts). */
class UITests {
  list = $state<TestSummary[]>([])
  current = $state<UITestCase | null>(null)
  recording = $state<RecordingState | null>(null)
  /** Host error text (Thai), shown as it came back. */
  error = $state('')
  busy = $state(false)

  private bundleId = ''
  private udid = ''

  /** Reload the test list for an app; drops the open test when it belongs to another app. */
  async load(bundleId: string, udid: string) {
    this.bundleId = bundleId
    this.udid = udid
    if (this.current && this.current.bundleId !== bundleId) this.current = null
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
    try {
      const t = await api.tests.get(bundleId, id)
      if (this.bundleId !== bundleId) return
      this.current = t
    } catch (e) {
      this.error = message(e)
    }
  }

  async create(name: string) {
    if (!this.bundleId || !this.udid) return
    this.error = ''
    try {
      const t = await api.tests.create({ name, bundleId: this.bundleId, udid: this.udid })
      this.current = t
      await this.load(this.bundleId, this.udid)
    } catch (e) {
      this.error = message(e)
    }
  }

  async startRecording() {
    if (!this.current || !this.udid || this.busy) return
    this.busy = true
    this.error = ''
    try {
      await api.record.start({ udid: this.udid, bundleId: this.current.bundleId, testId: this.current.id, firebaseDebug: session.firebaseDebug })
    } catch (e) {
      this.error = message(e)
    } finally {
      this.busy = false
    }
  }

  async stopRecording() {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      const t = await api.record.stop()
      // The WS `recording: null` may not have arrived yet; drop the live steps before the saved ones grow.
      this.recording = null
      if (this.current?.id === t.id) this.current = t
      await this.load(this.bundleId, this.udid)
    } catch (e) {
      this.error = message(e)
    } finally {
      this.busy = false
    }
  }

  async deleteStep(stepId: string) {
    const t = this.current
    if (!t || this.recording) return
    this.error = ''
    try {
      const next = { ...t, steps: t.steps.filter((s) => s.id !== stepId) }
      await api.tests.save(next)
      this.current = next
      await this.load(this.bundleId, this.udid)
    } catch (e) {
      this.error = message(e)
    }
  }

  /** Called for every `recording` message and snapshot. When a recording ends, re-fetch the test it filled. */
  setRecording(r: RecordingState | null) {
    const ended = this.recording
    this.recording = r
    if (ended && !r && this.current?.id === ended.testId) {
      const bundleId = ended.bundleId
      api.tests.get(bundleId, ended.testId).then((t) => {
        if (this.current?.id === t.id) this.current = t
        return this.load(this.bundleId, this.udid)
      }).catch((e) => (this.error = message(e)))
    }
  }
}

export const uitests = new UITests()
