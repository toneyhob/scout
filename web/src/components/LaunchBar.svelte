<script lang="ts">
  import { onDestroy } from 'svelte'
  import { api } from '../lib/api'
  import { net } from '../lib/net.svelte'
  import type { AppBuild, AppStatus, InstalledApp, Simulator } from '../lib/types'

  let { udid = $bindable(), bundleId = $bindable() }: { udid: string; bundleId: string } = $props()

  let sims = $state<Simulator[]>([])
  let apps = $state<InstalledApp[]>([])
  let builds = $state<AppBuild[]>([])
  /** "app:<bundleId>" for an installed app, "build:<path>" to install a build first. */
  let choice = $state(bundleId ? `app:${bundleId}` : '')
  let clearOnLaunch = $state(localStorage.getItem('scout.clearOnLaunch') !== '0')
  let firebaseDebug = $state(localStorage.getItem('scout.firebaseDebug') === '1')
  let busy = $state(false)
  let error = $state('')
  let status = $state<AppStatus | null>(null)

  $effect(() => localStorage.setItem('scout.clearOnLaunch', clearOnLaunch ? '1' : '0'))
  $effect(() => localStorage.setItem('scout.firebaseDebug', firebaseDebug ? '1' : '0'))

  const tvSims = $derived(sims.filter((s) => s.runtime.startsWith('tvOS')))
  const runtimes = $derived([...new Set(tvSims.map((s) => s.runtime))].sort().reverse())
  const sim = $derived(sims.find((s) => s.udid === udid))
  const selectedBuild = $derived(choice.startsWith('build:') ? builds.find((b) => `build:${b.path}` === choice) : undefined)
  const probe = $derived(net.probes.find((p) => p.udid === udid && p.bundleId === bundleId))

  $effect(() => {
    bundleId = choice.startsWith('app:') ? choice.slice(4) : (selectedBuild?.bundleId ?? '')
  })

  async function loadSims() {
    try {
      sims = await api.simulators()
      if (!sims.some((s) => s.udid === udid)) {
        // Prefer a booted simulator on the newest runtime.
        const tv = sims.filter((s) => s.runtime.startsWith('tvOS')).reverse()
        udid = (tv.find((s) => s.state === 'Booted') ?? tv[0])?.udid ?? ''
      }
    } catch (e) {
      error = String(e)
    }
  }

  async function loadApps(id: string) {
    apps = []
    if (!id) return
    try {
      apps = await api.apps(id)
    } catch {
      apps = []  // a shut-down simulator still lists its apps; ignore transient failures
    }
  }

  $effect(() => { loadApps(udid) })

  async function refreshStatus() {
    if (!udid || !bundleId) { status = null; return }
    try {
      status = await api.status(udid, bundleId)
    } catch {
      status = null
    }
  }

  $effect(() => { udid; bundleId; refreshStatus() })
  const timer = setInterval(refreshStatus, 2000)
  onDestroy(() => clearInterval(timer))

  async function launch() {
    if (!udid || !choice) return
    busy = true
    error = ''
    try {
      const r = await api.launch({
        udid,
        bundleId: choice.startsWith('app:') ? choice.slice(4) : undefined,
        appPath: selectedBuild?.path,
        clear: clearOnLaunch,
        firebaseDebug,
      })
      choice = `app:${r.bundleId}`
      await Promise.all([loadApps(udid), loadSims(), refreshStatus()])
    } catch (e) {
      error = e instanceof Error ? e.message : String(e)
    } finally {
      busy = false
    }
  }

  loadSims()
  api.builds().then((b) => (builds = b)).catch(() => {})
</script>

<header class="bar">
  <strong class="brand">SCOUT</strong>

  <label>
    <span class="muted">Simulator</span>
    <select bind:value={udid} disabled={busy}>
      {#each runtimes as rt}
        <optgroup label={rt}>
          {#each tvSims.filter((s) => s.runtime === rt) as s}
            <option value={s.udid}>{s.name} · {rt}{s.state === 'Booted' ? ' — เปิดอยู่' : ''}</option>
          {/each}
        </optgroup>
      {/each}
    </select>
  </label>

  <label>
    <span class="muted">แอป</span>
    <select bind:value={choice} disabled={busy}>
      <option value="" disabled>เลือกแอป</option>
      {#if apps.length}
        <optgroup label="ติดตั้งอยู่ใน simulator นี้">
          {#each apps as a}
            <option value={`app:${a.bundleId}`}>{a.name} {a.version} ({a.bundleId})</option>
          {/each}
        </optgroup>
      {/if}
      {#if builds.length}
        <optgroup label="ติดตั้งจาก build ในเครื่อง">
          {#each builds as b}
            <option value={`build:${b.path}`}>{b.configuration.replace('-appletvsimulator', '')} {b.version} ({b.build}) — {b.bundleId}</option>
          {/each}
        </optgroup>
      {/if}
    </select>
  </label>

  <button class="primary" onclick={launch} disabled={busy || !udid || !choice}>
    {busy ? 'กำลังเปิด…' : selectedBuild ? 'ติดตั้งและเปิดผ่าน SCOUT' : probe || status?.running ? 'เปิดแอปใหม่ผ่าน SCOUT' : 'เปิดแอปผ่าน SCOUT'}
  </button>

  <label class="check"><input type="checkbox" bind:checked={clearOnLaunch} /> ล้างรายการเมื่อเปิดใหม่</label>
  <label class="check" title="เปิด -FIRAnalyticsDebugEnabled ให้ event ขึ้นใน Firebase DebugView ด้วย">
    <input type="checkbox" bind:checked={firebaseDebug} /> Firebase debug
  </label>

  <span class="status" role="status">
    {#if !bundleId || !sim}
      <span class="muted">เลือก simulator และแอป</span>
    {:else if probe}
      <span class="ok">● แอปเชื่อมต่อแล้ว</span>
      <span class="muted">{probe.appVersion} ({probe.appBuild}) · tvOS {probe.osVersion} · pid {probe.pid}</span>
    {:else if status?.running}
      <span class="warn">● แอปยังไม่เชื่อมต่อ</span>
      <span class="muted">แอปเปิดอยู่แต่ไม่ได้เปิดผ่าน SCOUT — กดเปิดแอปใหม่ผ่าน SCOUT</span>
    {:else}
      <span class="muted">● แอปยังไม่ได้เปิด{sim.state !== 'Booted' ? ' (simulator ปิดอยู่ จะเปิดให้อัตโนมัติ)' : ''}</span>
    {/if}
  </span>
</header>

{#if error}
  <div class="error" role="alert">{error} <button onclick={() => (error = '')}>ปิด</button></div>
{/if}

<style>
  .bar {
    display: flex;
    align-items: center;
    gap: 12px;
    flex-wrap: wrap;
    padding: 8px 12px;
    border-bottom: 1px solid var(--line);
    background: var(--panel);
  }
  .brand { letter-spacing: 0.02em; margin-right: 4px; }
  label { display: flex; align-items: center; gap: 6px; }
  select { max-width: 340px; }
  .check { gap: 4px; }
  .status { display: flex; gap: 8px; margin-left: auto; }
  .error {
    padding: 6px 12px;
    color: var(--err);
    border-bottom: 1px solid var(--line);
    display: flex;
    gap: 8px;
    align-items: center;
  }
</style>
