import { api } from './api'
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
  choice = $state(localStorage.getItem('scout.bundleId') ? `app:${localStorage.getItem('scout.bundleId')}` : '')
  clearOnLaunch = $state(localStorage.getItem('scout.clearOnLaunch') !== '0')
  firebaseDebug = $state(localStorage.getItem('scout.firebaseDebug') === '1')
  sidebarOpen = $state(localStorage.getItem('scout.sidebarOpen') !== '0')
  status = $state<AppStatus | null>(null)
  busy = $state(false)
  error = $state('')

  tvSims = $derived(this.sims.filter((s) => s.runtime.startsWith('tvOS')))
  sim = $derived(this.sims.find((s) => s.udid === this.udid))
  build = $derived(this.choice.startsWith('build:') ? this.builds.find((b) => `build:${b.path}` === this.choice) : undefined)
  bundleId = $derived(this.choice.startsWith('app:') ? this.choice.slice(4) : (this.build?.bundleId ?? ''))
  app = $derived(this.apps.find((a) => a.bundleId === this.bundleId))
  probe = $derived(net.probes.find((p) => p.udid === this.udid && p.bundleId === this.bundleId))

  /** connected: probe is streaming · running: app is open but launched without SCOUT · idle: not open. */
  state = $derived<'none' | 'connected' | 'running' | 'idle'>(
    this.probe ? 'connected' : !this.udid || !this.bundleId ? 'none' : this.status?.running ? 'running' : 'idle',
  )

  launchLabel = $derived(
    this.busy ? 'กำลังเปิด…'
      : this.build ? 'ติดตั้งและเปิดผ่าน SCOUT'
      : this.state === 'connected' || this.state === 'running' ? 'เปิดแอปใหม่ผ่าน SCOUT'
      : 'เปิดแอปผ่าน SCOUT',
  )

  constructor() {
    $effect.root(() => {
      $effect(() => localStorage.setItem('scout.udid', this.udid))
      $effect(() => localStorage.setItem('scout.bundleId', this.bundleId))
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
        const tv = this.tvSims.slice().reverse()
        this.udid = (tv.find((s) => s.state === 'Booted') ?? tv[0])?.udid ?? ''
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
