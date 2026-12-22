<script lang="ts">
  import { t } from '../lib/i18n'
  import { eventRows, playerLine } from '../lib/player'
  import type { PlayerEvent, PlayerState } from '../lib/types'

  /** What the player did in one step or on the opening screen: a line that opens the list of events, whose times count
   *  from the press or the launch at `from`. Shows nothing without a player. */
  let { player, events = [], from, since, failed = false }: {
    player?: PlayerState
    events?: PlayerEvent[]
    /** Missing in older runs: the times then count from the first event. */
    from?: number
    since: 'press' | 'launch'
    /** The recording's data could not be read. */
    failed?: boolean
  } = $props()

  const rows = $derived(eventRows(events, from, t))
  const line = $derived(player ? playerLine(player, t) : t('uitests.playerEvents'))
  const zero = $derived(t(from == null ? 'uitests.playerFromFirst' : since === 'press' ? 'uitests.playerFromPress' : 'uitests.playerFromLaunch'))

  let open = $state(false)
</script>

{#if rows.length}
  <details bind:open>
    <summary class="small muted">{line}</summary>
    {#if open}
      <p class="small muted">{zero}</p>
      <!-- Focusable, so that a long list scrolls with the keyboard. -->
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <div class="list" role="region" aria-label={t('uitests.playerEvents')} tabindex="0">
        <ol>
          {#each rows as r}<li><span class="mono at">{r.at}</span><span>{r.text}</span></li>{/each}
        </ol>
      </div>
    {/if}
  </details>
{:else if player}
  <p class="small muted">{line}</p>
{:else if failed}
  <p class="small muted">{t('uitests.playerReadFailed')}</p>
{/if}

<style>
  summary { width: fit-content; max-width: 100%; cursor: pointer; overflow-wrap: anywhere; }
  p { margin: 0; overflow-wrap: anywhere; }
  .list { max-height: 240px; margin-top: 4px; overflow-y: auto; border: 1px solid var(--border); border-radius: var(--radius-md); background: var(--surface); }
  ol { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 2px 10px; margin: 0; padding: 6px 8px; list-style: none; font-size: 12px; color: var(--text-1b); }
  li { display: grid; grid-template-columns: subgrid; grid-column: 1 / -1; overflow-wrap: anywhere; }
  .at { text-align: right; white-space: nowrap; color: var(--text-2); }
</style>
