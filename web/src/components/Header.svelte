<script lang="ts">
  import { ana } from '../lib/ana.svelte'
  import { nav } from '../lib/nav.svelte'
  import { net } from '../lib/net.svelte'
  import { session as s } from '../lib/session.svelte'
  import { theme } from '../lib/theme.svelte'
  import { t } from '../lib/i18n'
  import { lang } from '../lib/lang.svelte'
  import { tabBadge } from '../lib/ui'
  import { uitests as u } from '../lib/uitests.svelte'
  import Icon from './Icon.svelte'

  const netCount = $derived.by(() => { net.version; return net.rows.filter((r) => r.kind === 'net').length })
  const eventCount = $derived.by(() => { ana.version; return ana.events.filter((e) => e.kind === 'event').length })
  const badge = $derived(tabBadge(u.list.map((t) => u.lastResult(t)), !!u.recording, !!u.run))

  const tabs = $derived([
    { id: 'network', label: 'Network', icon: 'network', count: netCount },
    { id: 'firebase', label: 'Firebase', icon: 'flame', count: eventCount },
    { id: 'storage', label: 'Storage', icon: 'database', count: null },
    { id: 'uitests', label: 'UI Tests', icon: 'checklist', count: null },
  ] as const)

  function onKeydown(e: KeyboardEvent) {
    const step = e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : 0
    const home = e.key === 'Home', end = e.key === 'End'
    if (!step && !home && !end) return
    e.preventDefault()
    const i = tabs.findIndex((t) => t.id === nav.tab)
    const next = home ? 0 : end ? tabs.length - 1 : (i + step + tabs.length) % tabs.length
    nav.tab = tabs[next].id
    document.getElementById(`tab-${tabs[next].id}`)?.focus()
  }

  const toggleLabel = $derived(t(s.sidebarOpen ? 'common.sidebarHide' : 'common.sidebarShow'))
  const themeLabel = $derived(t(theme.value === 'dark' ? 'common.themeToLight' : 'common.themeToDark'))
  const langLabel = $derived(t(lang.value === 'en' ? 'common.langToThai' : 'common.langToEnglish'))
</script>

<header>
  <button class="icon" onclick={() => (s.sidebarOpen = !s.sidebarOpen)} aria-expanded={s.sidebarOpen}
          aria-controls="sidebar" aria-label={toggleLabel} title={toggleLabel}>
    <Icon name={s.sidebarOpen ? 'sidebar-collapse' : 'sidebar-expand'} size={20} />
  </button>
  <img src="/logo.svg" width="28" height="28" alt="" />
  <span class="name">SCOUT</span>

  <div class="tabs" role="tablist" aria-label="Inspector" tabindex="-1" onkeydown={onKeydown}>
    {#each tabs as t (t.id)}
      <button id="tab-{t.id}" class="tab" role="tab" aria-selected={nav.tab === t.id} aria-controls="tabpanel"
              tabindex={nav.tab === t.id ? 0 : -1} onclick={() => (nav.tab = t.id)}>
        <Icon name={t.icon} />
        <span>{t.label}</span>
        {#if t.count !== null}
          <span class="count">{t.count}</span>
        {:else if t.id === 'uitests' && badge}
          <span class="pill {badge.tone}">
            {#if u.recording}<span class="rec" aria-hidden="true"></span>{/if}{badge.label}
          </span>
        {/if}
      </button>
    {/each}
  </div>

  <button class="lang end" onclick={() => lang.toggle()} aria-label={langLabel} title={langLabel}>
    <Icon name="globe" size={16} /><span>{lang.value === 'en' ? 'EN' : 'TH'}</span>
  </button>
  <button class="icon" onclick={() => theme.toggle()} aria-label={themeLabel} title={themeLabel}>
    <Icon name={theme.value === 'dark' ? 'sun' : 'moon'} size={20} />
  </button>
</header>

<style>
  header {
    background: var(--topbar-bg);
    color: var(--topbar-fg);
    border-bottom: 1px solid var(--topbar-line);
    height: 56px;
    padding: 0 12px;
    display: flex;
    align-items: center;
    gap: 10px;
    min-width: 0;
  }
  .name { font-size: 18px; font-weight: 600; letter-spacing: -0.01em; margin-right: 12px; }
  .icon {
    width: 36px;
    height: 36px;
    flex: none;
    display: grid;
    place-items: center;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    color: var(--topbar-fg);
    cursor: pointer;
    transition: background 120ms;
  }
  .icon:hover { background: var(--topbar-hover); }
  .lang {
    height: 36px; flex: none; display: flex; align-items: center; gap: 6px; padding: 0 10px;
    border: 0; border-radius: var(--radius-md); background: transparent; color: var(--topbar-fg);
    font-size: 13px; font-weight: 600; letter-spacing: 0.02em; cursor: pointer; transition: background 120ms;
  }
  .lang:hover { background: var(--topbar-hover); }
  .end { margin-left: auto; }
  .tabs { display: flex; gap: 4px; align-self: stretch; align-items: stretch; min-width: 0; }
  .tab {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 0 12px;
    border: 0;
    border-bottom: 2px solid transparent;
    background: transparent;
    color: var(--topbar-fg);
    font-size: 14px;
    font-weight: 500;
    white-space: nowrap;
    cursor: pointer;
    transition: background 120ms;
  }
  .tab:hover { background: var(--topbar-hover); }
  .tab[aria-selected='true'] { border-bottom-color: var(--topbar-fg); font-weight: 600; background: var(--topbar-hover); }
  .tab :global(svg) { flex: none; }
  .count { font-size: 12px; opacity: 0.85; font-variant-numeric: tabular-nums; }
  .tab .pill { font-size: 11px; font-weight: 600; display: inline-flex; align-items: center; gap: 5px; }
  .rec { width: 7px; height: 7px; border-radius: 50%; background: currentColor; }
  @media (max-width: 760px) {
    .name { display: none; }
    .tab { padding: 0 8px; }
    .tab :global(svg) { display: none; }
  }
</style>
