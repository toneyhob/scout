<script lang="ts">
  import { session as s } from '../lib/session.svelte'
</script>

<header>
  <div class="brand">
    <button class="toggle" onclick={() => (s.sidebarOpen = !s.sidebarOpen)} aria-expanded={s.sidebarOpen}
            aria-controls="sidebar" title={s.sidebarOpen ? 'ซ่อนแผง Simulator / แอป' : 'แสดงแผง Simulator / แอป'}>
      <svg width="18" height="18" viewBox="0 0 18 18" aria-hidden="true">
        <rect x="1.5" y="2.5" width="15" height="13" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.5" />
        <path d="M6.5 3v12" stroke="currentColor" stroke-width="1.5" />
        {#if s.sidebarOpen}<rect x="2.5" y="3.5" width="3.5" height="11" rx="1" fill="currentColor" opacity="0.55" />{/if}
      </svg>
    </button>
    <img src="/logo.svg" width="28" height="28" alt="" />
    <span class="name">SCOUT</span>
    <span class="tagline">Scenario Capture, Observation &amp; UI Testing</span>
  </div>
</header>

<style>
  header {
    background: var(--topbar-bg);
    color: var(--topbar-fg);
    padding: 12px 20px;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px 20px;
  }
  .brand { display: flex; align-items: center; gap: 10px; flex-grow: 1; flex-wrap: wrap; min-width: 0; }
  .name { font-size: 18px; font-weight: 600; letter-spacing: -0.01em; }
  .tagline { font-size: 12px; opacity: 0.75; }
  .toggle {
    width: 36px;
    height: 36px;
    display: grid;
    place-items: center;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    color: var(--topbar-fg);
    cursor: pointer;
  }
  .toggle:hover { background: var(--topbar-hover); }
</style>
