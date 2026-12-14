type Tab = 'network' | 'firebase' | 'storage' | 'uitests'

const saved = localStorage.getItem('scout.tab')

/** The selected inspector tab, shared by the top bar and App.svelte; remembered across reloads. */
export const nav = $state<{ tab: Tab }>({ tab: saved === 'firebase' || saved === 'storage' || saved === 'uitests' ? saved : 'network' })

$effect.root(() => {
  $effect(() => localStorage.setItem('scout.tab', nav.tab))
})
