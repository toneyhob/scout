<script lang="ts">
  import { untrack, type Snippet } from 'svelte'
  import { t } from '../lib/i18n'
  import { allFoldable, childPath, initialCollapsed, summary, type Json } from '../lib/jsontree'
  import Icon from './Icon.svelte'

  let { value, children }: { value: Json; children?: Snippet } = $props()

  // The parent mounts a fresh tree whenever the value changes, so these are read once.
  const root = untrack(() => value)
  let collapsed = $state(initialCollapsed(root))

  function toggle(path: string) {
    const next = new Set(collapsed)
    if (!next.delete(path)) next.add(path)
    collapsed = next
  }
  const label = (v: Json) => {
    const s = summary(v)
    return s.kind === 'array' ? t(s.count === 1 ? 'storage.oneItem' : 'storage.nItems', { n: s.count }) : t(s.count === 1 ? 'storage.oneKey' : 'storage.nKeys', { n: s.count })
  }
</script>

{#snippet leaf(v: Json)}
  {#if typeof v === 'string'}<span class="j-str">{JSON.stringify(v)}</span>{:else}<span class="j-lit">{JSON.stringify(v)}</span>{/if}
{/snippet}

{#snippet node(v: Json, path: string, name: string | null, comma: boolean)}
  {@const container = typeof v === 'object' && v !== null}
  {@const entries = Array.isArray(v) ? v.map((x, i) => [i, x] as [string | number, Json]) : container ? Object.entries(v) : []}
  {@const open = container && entries.length > 0 && !collapsed.has(path)}
  {@const [o, c] = Array.isArray(v) ? ['[', ']'] : ['{', '}']}
  <div class="row">
    {#if container && entries.length > 0}
      <button class="tg" aria-expanded={open} aria-label={t(open ? 'storage.collapse' : 'storage.expand')} onclick={() => toggle(path)}>
        <span class="chev" class:shut={!open}><Icon name="chevron-down" /></span>
      </button>
    {:else}<span class="tg"></span>{/if}
    {#if name !== null}<span class="j-key">{JSON.stringify(name)}</span><span class="j-p">: </span>{/if}
    {#if !container}
      {@render leaf(v)}{#if comma}<span class="j-p">,</span>{/if}
    {:else if entries.length === 0}
      <span class="j-p">{o}{c}{comma ? ',' : ''}</span>
    {:else if open}
      <span class="j-p">{o}</span>
    {:else}
      <span class="j-p">{o}…{c}{comma ? ',' : ''}</span> <span class="muted small">{label(v)}</span>
    {/if}
  </div>
  {#if open}
    <div class="kids">
      {#each entries as [k, child], i (k)}
        {@render node(child, childPath(path, k), Array.isArray(v) ? null : String(k), i < entries.length - 1)}
      {/each}
    </div>
    <div class="row"><span class="tg"></span><span class="j-p">{c}{comma ? ',' : ''}</span></div>
  {/if}
{/snippet}

<div class="bar">
  <button class="btn sm" onclick={() => (collapsed = new Set())}>{t('storage.expandAll')}</button>
  <button class="btn sm" onclick={() => (collapsed = allFoldable(root))}>{t('storage.collapseAll')}</button>
  <span class="gap"></span>
  {@render children?.()}
</div>
<div class="tree mono">{@render node(root, '', null, false)}</div>

<style>
  .bar { display: flex; gap: 8px; }
  .gap { flex: 1 1 0; }
  .tree { font-size: 12px; line-height: 1.6; min-width: 0; }
  .row { display: flex; align-items: baseline; gap: 2px; min-width: 0; white-space: pre-wrap; overflow-wrap: anywhere; }
  .kids { margin-left: 16px; }
  .tg { flex: none; width: 18px; height: 18px; align-self: center; padding: 0; border: 0; background: none; color: var(--text-2); display: inline-flex; align-items: center; justify-content: center; border-radius: 3px; }
  button.tg { cursor: pointer; }
  button.tg:hover { color: var(--text-1); background: var(--hover, transparent); }
  .chev { display: inline-flex; transition: transform 0.1s; }
  .chev.shut { transform: rotate(-90deg); }
</style>
