<script lang="ts">
  import { t } from '../lib/i18n'
  import { spotText } from '../lib/screen'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { ScreenSpot } from '../lib/types'
  import Icon from './Icon.svelte'

  /** Image URLs of one step: as recorded (the baseline, when the run compared screens), and from the selected run.
   *  A missing one shows a neutral box. `spots` are drawn on both images; `overlay` is the changed-pixels image;
   *  `onAccept` makes the played image the baseline and answers whether it worked. `playedOnly` shows the played image
   *  alone, for a screen with no baseline yet. */
  let { recorded, played, playedOnly = false, spots = [], overlay, onAccept, onclose }: {
    recorded?: string
    played?: string
    playedOnly?: boolean
    spots?: ScreenSpot[]
    overlay?: string
    onAccept?: () => Promise<boolean>
    onclose: () => void
  } = $props()

  let dlg = $state<HTMLDialogElement>()
  let showChanged = $state(false)
  /** The Host has no overlay for this step. */
  let noOverlay = $state(false)
  let accepting = $state(false)
  let failed = $state(false)

  async function accept() {
    if (!onAccept) return
    accepting = true
    failed = false
    const ok = await onAccept()
    accepting = false
    if (ok) dlg?.close()
    else failed = true
  }

  // A modal dialog: the page behind is inert, focus starts on the close button and Esc closes it.
  $effect(() => { dlg?.showModal() })
</script>

{#snippet shot(caption: string, src?: string, over?: string)}
  <figure>
    <figcaption class="small muted">{caption}</figcaption>
    {#if src}
      <div class="frame">
        <img {src} alt={caption} />
        {#if over}<img class="overlay" src={over} alt="" onerror={() => (noOverlay = true)} />{/if}
        {#each spots as s, i}
          <span class="spot" style="left: {s.x * 100}%; top: {s.y * 100}%; width: {s.w * 100}%; height: {s.h * 100}%"><span class="num">{i + 1}</span></span>
        {/each}
      </div>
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
    <div class="shots" class:single={playedOnly}>
      {#if !playedOnly}{@render shot(t('uitests.shotRecorded'), recorded)}{/if}
      {@render shot(t('uitests.shotPlayed'), played, showChanged && !noOverlay ? overlay : undefined)}
    </div>
    {#if overlay && !noOverlay}
      <label class="small toggle"><input type="checkbox" bind:checked={showChanged} /> {t('uitests.showChanged')}</label>
    {/if}
    {#if spots.length}
      <ol class="spots">
        {#each spots as s, i}
          {@const x = spotText(s)}
          <li>{t(x.key, x.vars)}</li>
        {/each}
      </ol>
    {/if}
    {#if onAccept}
      <div class="accept">
        <button class="btn sm primary" onclick={accept} disabled={accepting}>{t('uitests.acceptBaseline')}</button>
        {#if failed && u.error}<span class="note err" role="alert">{u.error}</span>{/if}
      </div>
    {/if}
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
  .shots.single { grid-template-columns: minmax(0, 1fr); max-width: 700px; margin: 0 auto; }
  figure { margin: 0; min-width: 0; display: flex; flex-direction: column; gap: 4px; }
  .frame { position: relative; }
  img, .none {
    display: block; width: 100%;
    border: 1px solid var(--border); border-radius: var(--radius-md); background: var(--surface-raised);
  }
  .none { aspect-ratio: 16 / 9; display: grid; place-items: center; }
  .overlay { position: absolute; inset: 0; height: 100%; border-color: transparent; background: transparent; pointer-events: none; }
  .spot { position: absolute; box-sizing: border-box; border: 2px solid var(--warn-fg); pointer-events: none; }
  .num {
    position: absolute; top: -2px; left: -2px; min-width: 18px; padding: 0 4px; font-size: 11px; font-weight: 700; line-height: 18px; text-align: center;
    background: var(--warn-bg); color: var(--warn-fg);
  }
  .toggle { display: flex; align-items: center; gap: 6px; margin-top: 8px; }
  .spots { margin: 8px 0 0; padding-left: 20px; font-size: 13px; }
  .accept { display: flex; align-items: center; gap: 12px; margin-top: 8px; }
</style>
