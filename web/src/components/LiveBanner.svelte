<script lang="ts">
  import { t } from '../lib/i18n'
  import { live, liveBanner } from '../lib/live.svelte'

  const kind = $derived(liveBanner(live.state))
</script>

{#if kind}
  <div class="note info banner" role="status">
    <span class="text">
      {t(kind === 'opening' ? 'common.liveOpening' : 'common.liveControlling')}
      {#if live.error}<span class="error">{live.error}</span>{/if}
    </span>
    <button class="btn sm" onclick={() => live.stop()} disabled={live.stopping}>{t('common.liveStop')}</button>
  </div>
{/if}

<style>
  /* Sits like the other banners in App.svelte; in a narrow window the button wraps under the text. */
  .banner { flex: none; display: flex; flex-wrap: wrap; gap: 12px; align-items: center; justify-content: space-between; margin: 0 4px; }
  .text { flex: 1 1 200px; min-width: 0; overflow-wrap: anywhere; }
  .error { display: block; color: var(--err-fg); }
</style>
