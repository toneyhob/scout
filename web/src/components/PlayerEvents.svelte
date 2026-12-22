<script lang="ts">
  import { api } from '../lib/api'
  import { t } from '../lib/i18n'
  import { eventRows, playerLine } from '../lib/player'
  import type { PlayerEvent, PlayerState, StepScreen } from '../lib/types'

  /** What the player did in one step or on the opening screen: a line that opens the list of events. Takes the data of
   *  a run, or reads `recorded` from the Host. Shows nothing without a player. */
  let { player, events, recorded }: {
    player?: PlayerState
    events?: PlayerEvent[]
    recorded?: { bundleId: string; testId: string; stepId: string }
  } = $props()

  let screen = $state.raw<StepScreen | null>(null)
  $effect(() => {
    if (!recorded) return
    let stale = false
    api.tests.stepScreen(recorded.bundleId, recorded.testId, recorded.stepId)
      .then((s) => { if (!stale) screen = s })
      .catch(() => { if (!stale) screen = null })
    return () => { stale = true }
  })

  const last = $derived(recorded ? screen?.player : player)
  const all = $derived((recorded ? screen?.playerEvents : events) ?? [])
  /** A run does not keep when its step was pressed, so the first event is the zero, in a recording too. */
  const rows = $derived(eventRows(all, Math.min(...all.map((e) => e.ts)), t))
  const line = $derived(last ? playerLine(last, t) : t('uitests.playerEvents'))

  let open = $state(false)
</script>

{#if rows.length}
  <details bind:open>
    <summary class="small muted">{line}</summary>
    {#if open}
      <p class="small muted">{t('uitests.playerEventsFrom')}</p>
      <!-- Focusable, so that a long list scrolls with the keyboard. -->
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <div class="list" role="region" aria-label={t('uitests.playerEvents')} tabindex="0">
        <ol>
          {#each rows as r}<li><span class="mono at">{r.at}</span><span>{r.text}</span></li>{/each}
        </ol>
      </div>
    {/if}
  </details>
{:else if last}
  <p class="small muted">{line}</p>
{/if}

<style>
  summary { width: fit-content; max-width: 100%; cursor: pointer; overflow-wrap: anywhere; }
  p { margin: 0; overflow-wrap: anywhere; }
  .list { max-height: 240px; margin-top: 4px; overflow-y: auto; border: 1px solid var(--border); border-radius: var(--radius-md); background: var(--surface); }
  ol { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 2px 10px; margin: 0; padding: 6px 8px; list-style: none; font-size: 12px; color: var(--text-1b); }
  li { display: grid; grid-template-columns: subgrid; grid-column: 1 / -1; overflow-wrap: anywhere; }
  .at { text-align: right; white-space: nowrap; color: var(--text-2); }
</style>
