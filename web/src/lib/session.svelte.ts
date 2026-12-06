import { untrack } from 'svelte'
import { api } from './api'
import { t } from './i18n'
import { net } from './net.svelte'
import type { AppBuild, AppStatus, InstalledApp, Simulator } from './types'

/** Which simulator + app QA is working on, and launching it through SCOUT. */
class Session {
  sims = $state<Simulator[]>([])
  simsLoaded = $state(false)
  apps = $state<InstalledApp[]>([])
  builds = $state<AppBuild[]>([])
  udid = $state(localStorage.getItem('scout.udid') ?? '')
  /** "app:<bundleId>" for an installed app, "build:<path>" to install a build first. */
  /** Set from the app remembered for the simulator's platform once the simulator list is in. */
  choice = $state('')
  clearOnLaunch = $state(localStorage.getItem('scout.clearOnLaunch') !== '0')
  firebaseDebug = $state(localStorage.getItem('scout.firebaseDebug') === '1')
  sidebarOpen = $state(localStorage.getItem('scout.sidebarOpen') !== '0')
  status = $state<AppStatus | null>(null)
  busy = $state(false)
  error = $state('')

  /** Simulators SCOUT has a probe for (scripts/build-probe.sh builds tvOS and iOS). */
  supportedSims = $derived(this.sims.filter((s) => platformOf(s.runtime) != null))
  sim = $derived(this.sims.find((s) => s.udid === this.udid))
  platform = $derived(this.sim ? platformOf(this.sim.runtime) : null)
  /** Local builds that install on the selected simulator (an Apple TV build will not install on an iPhone). */
  simBuilds = $derived(this.builds.filter((b) => b.configuration.endsWith(this.platform === 'iOS' ? '-iphonesimulator' : '-appletvsimulator')))
  build = $derived(this.choice.startsWith('build:') ? this.simBuilds.find((b) => `build:${b.path}` === this.choice) : undefined)
  bundleId = $derived(this.choice.startsWith('app:') ? this.choice.slice(4) : (this.build?.bundleId ?? ''))
  app = $derived(this.apps.find((a) => a.bundleId === this.bundleId))
  probe = $derived(net.probes.find((p) => p.udid === this.udid && p.bundleId === this.bundleId))

  /** connected: probe is streaming · running: app is open but launched without SCOUT · idle: not open. */
  state = $derived<'none' | 'connected' | 'running' | 'idle'>(
    this.probe ? 'connected' : !this.udid || !this.bundleId ? 'none' : this.status?.running ? 'running' : 'idle',
  )

  launchLabel = $derived(
    t(this.busy ? 'common.opening'
      : this.build ? 'common.installAndOpen'
      : this.state === 'connected' || this.state === 'running' ? 'common.reopen'
      : 'common.open'),
  )

  constructor() {
    $effect.root(() => {
      $effect(() => localStorage.setItem('scout.udid', this.udid))
      // Each platform remembers its own app: a tvOS app is not installed on an iPhone simulator.
      $effect(() => {
        const p = this.platform
        if (!p) return
        // scout.bundleId: the single key used before iOS support.
        const saved = localStorage.getItem(`scout.bundleId.${p}`) ?? (p === 'tvOS' ? localStorage.getItem('scout.bundleId') : null)
        untrack(() => { this.choice = saved ? `app:${saved}` : '' })
      })
      $effect(() => { if (this.platform) localStorage.setItem(`scout.bundleId.${this.platform}`, this.bundleId) })
      $effect(() => localStorage.setItem('scout.clearOnLaunch', this.clearOnLaunch ? '1' : '0'))
      $effect(() => localStorage.setItem('scout.firebaseDebug', this.firebaseDebug ? '1' : '0'))
      $effect(() => localStorage.setItem('scout.sidebarOpen', this.sidebarOpen ? '1' : '0'))
      $effect(() => { this.loadApps(this.udid) })
      $effect(() => { this.udid; this.bundleId; this.refreshStatus() })
    })
    setInterval(() => this.refreshStatus(), 2000)
    // Simulators are booted and shut down outside SCOUT too (Simulator.app, Xcode), so keep the list current.
    setInterval(() => { if (!document.hidden) this.loadSims() }, 5000)
    window.addEventListener('focus', () => this.loadSims())
    this.loadSims()
    api.builds().then((b) => (this.builds = b)).catch(() => {})
  }

  async loadSims() {
    try {
      this.sims = await api.simulators()
      if (!this.sims.some((s) => s.udid === this.udid)) {
        // Prefer a booted simulator on the newest runtime.
        const list = this.supportedSims.slice().reverse()
        this.udid = (list.find((s) => s.state === 'Booted') ?? list[0])?.udid ?? ''
      }
    } catch (e) {
      this.error = e instanceof Error ? e.message : String(e)
    } finally {
      this.simsLoaded = true
    }
  }

  async loadApps(udid: string) {
    if (!udid) { this.apps = []; return }
    try {
      this.apps = await api.apps(udid)
    } catch {
      this.apps = []  // a shut-down simulator may refuse; the list is optional
    }
  }

  async refreshStatus() {
    if (!this.udid || !this.bundleId) { this.status = null; return }
    try {
      this.status = await api.status(this.udid, this.bundleId)
    } catch {
      this.status = null
    }
  }

  async launch() {
    if (!this.udid || !this.choice || this.busy) return
    this.busy = true
    this.error = ''
    try {
      const r = await api.launch({
        udid: this.udid,
        bundleId: this.choice.startsWith('app:') ? this.choice.slice(4) : undefined,
        appPath: this.build?.path,
        clear: this.clearOnLaunch,
        firebaseDebug: this.firebaseDebug,
      })
      this.choice = `app:${r.bundleId}`
      await Promise.all([this.loadApps(this.udid), this.loadSims(), this.refreshStatus()])
    } catch (e) {
      this.error = e instanceof Error ? e.message : String(e)
    } finally {
      this.busy = false
    }
  }
}

export const session = new Session()

/** "tvOS 27.0" → "tvOS"; null for runtimes SCOUT has no probe for (watchOS, visionOS). */
export function platformOf(runtime: string): 'tvOS' | 'iOS' | null {
  return runtime.startsWith('tvOS ') ? 'tvOS' : runtime.startsWith('iOS ') ? 'iOS' : null
}
