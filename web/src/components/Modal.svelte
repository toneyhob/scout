<script lang="ts">
  import type { Snippet } from 'svelte'
  import { t } from '../lib/i18n'
  import Icon from './Icon.svelte'

  /** A small modal dialog: Esc, the scrim and the close button all end in `onclose`. */
  let { title, locked = false, onclose, children, dlg = $bindable() }: {
    title: string
    /** Work is under way that closing would not stop. */
    locked?: boolean
    onclose: () => void
    children: Snippet
    dlg?: HTMLDialogElement
  } = $props()

  $effect(() => { dlg?.showModal() })
</script>

<!-- A click on the scrim (the dialog itself, outside the panel) closes it, as Esc does. -->
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
<dialog bind:this={dlg} aria-label={title} {onclose} oncancel={(e) => { if (locked) e.preventDefault() }}
        onclick={(e) => { if (e.target === dlg && !locked) dlg?.close() }}>
  <div class="panel">
    <div class="bar">
      <strong>{title}</strong>
      <button class="icon-btn" aria-label={t('common.close')} title={t('common.close')} disabled={locked} onclick={() => dlg?.close()}><Icon name="x" size={20} /></button>
    </div>
    {@render children()}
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
    display: flex; flex-direction: column; gap: 12px;
    width: min(480px, 100%); max-height: 100%; overflow-y: auto; padding: 8px 16px 16px;
    border: 1px solid var(--border-strong); border-radius: var(--radius-lg); background: var(--surface); box-shadow: var(--shadow-pop);
    animation: panel-in 200ms cubic-bezier(0.2, 0, 0, 1);
    overflow-wrap: anywhere;
  }
  @keyframes panel-in { from { opacity: 0; transform: scale(0.98); } to { opacity: 1; transform: none; } }
  .bar { display: flex; align-items: center; justify-content: space-between; gap: 8px; font-size: 14px; }
</style>
