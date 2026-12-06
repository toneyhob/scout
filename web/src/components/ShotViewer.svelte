<script lang="ts">
  import { t } from '../lib/i18n'
  import Icon from './Icon.svelte'

  /** Image URLs of one step: as recorded, and from the selected run. A missing one shows a neutral box. */
  let { recorded, played, onclose }: { recorded?: string; played?: string; onclose: () => void } = $props()

  let dlg = $state<HTMLDialogElement>()

  // A modal dialog: the page behind is inert, focus starts on the close button and Esc closes it.
  $effect(() => { dlg?.showModal() })
</script>

{#snippet shot(caption: string, src?: string)}
  <figure>
    <figcaption class="small muted">{caption}</figcaption>
    {#if src}
      <img {src} alt={caption} />
    {:else}
      <div class="none small muted">{t('uitests.shotNone')}</div>
    {/if}
  </figure>
{/snippet}

<!-- A click on the scrim (the dialog itself, outside the panel) closes it, as Esc does. -->
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
<dialog bind:this={dlg} aria-label={t('uitests.shotLabel')} onclose={onclose} onclick={(e) => { if (e.target === dlg) dlg?.close() }}>
  <div class="panel">
    <div class="bar">
      <button class="icon-btn" aria-label={t('common.close')} title={t('common.close')} onclick={() => dlg?.close()}><Icon name="x" size={20} /></button>
    </div>
    <div class="shots">
      {@render shot(t('uitests.shotRecorded'), recorded)}
      {@render shot(t('uitests.shotPlayed'), played)}
    </div>
  </div>
</dialog>

<style>
  dialog {
    position: fixed; inset: 0; width: 100%; height: 100%; max-width: none; max-height: none;
    margin: 0; padding: 24px; border: 0; background: var(--scrim); color: var(--text-1);
  }
  dialog[open] { display: flex; align-items: center; justify-content: center; }
  dialog::backdrop { background: transparent; }
  .panel {
    width: min(1400px, 100%); max-height: 100%; overflow: auto; padding: 8px 12px 12px;
    border: 1px solid var(--border-strong); border-radius: var(--radius-lg); background: var(--surface); box-shadow: var(--shadow-pop);
    animation: viewer-in 200ms cubic-bezier(0.2, 0, 0, 1);
  }
  @keyframes viewer-in { from { opacity: 0; transform: scale(0.98); } to { opacity: 1; transform: none; } }
  .bar { display: flex; justify-content: flex-end; }
  .shots { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  figure { margin: 0; min-width: 0; display: flex; flex-direction: column; gap: 4px; }
  img, .none {
    display: block; width: 100%; aspect-ratio: 16 / 9; max-height: calc(100dvh - 140px); object-fit: contain;
    border: 1px solid var(--border); border-radius: var(--radius-md); background: var(--surface-raised);
  }
  .none { display: grid; place-items: center; }
</style>
