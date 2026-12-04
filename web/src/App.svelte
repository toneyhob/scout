<script lang="ts">
  import { net } from './lib/net.svelte'
  import LaunchBar from './components/LaunchBar.svelte'
  import NetworkView from './components/NetworkView.svelte'

  let udid = $state(localStorage.getItem('scout.udid') ?? '')
  let bundleId = $state(localStorage.getItem('scout.bundleId') ?? '')

  $effect(() => localStorage.setItem('scout.udid', udid))
  $effect(() => localStorage.setItem('scout.bundleId', bundleId))

  net.connect()
</script>

<div class="app">
  {#if !net.connected}
    <div class="banner" role="status">ติดต่อ SCOUT Host ไม่ได้ — กำลังเชื่อมต่อใหม่ (ตรวจว่า scout-host ยังรันอยู่)</div>
  {/if}
  <LaunchBar bind:udid bind:bundleId />
  <NetworkView {udid} {bundleId} />
</div>

<style>
  .app {
    display: flex;
    flex-direction: column;
    height: 100%;
  }
  .banner {
    background: var(--err);
    color: #fff;
    padding: 4px 12px;
  }
</style>
