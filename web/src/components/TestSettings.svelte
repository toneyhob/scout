<script lang="ts">
  import { t } from '../lib/i18n'
  import type { MessageKey } from '../lib/messages/index'
  import { uitests as u } from '../lib/uitests.svelte'
  import { DEFAULT_SETTINGS } from '../lib/ui'
  import { EXCLUDE_DEFAULTS } from '../lib/endpoint'
  import { sameVideo, storedVideo, videoReady } from '../lib/player'
  import type { PlayerSettings, TestSettings, UITestCase } from '../lib/types'
  import VideoChoice from './VideoChoice.svelte'

  let { test, locked, dirty = $bindable(false) }: { test: UITestCase; locked: boolean; dirty?: boolean } = $props()

  /** The Host's list when a test leaves it empty. */
  const VOLATILE_DEFAULTS = ['_', 't', 'ts', 'timestamp', 'nonce', 'cb', 'cachebuster', 'rand', 'random']
  type NumberKey = 'stepTimeout' | 'quiet' | 'stableFor' | 'idleHorizon' | 'selectGap' | 'launchTimeout' | 'focusRecheck' | 'screenMaxDiffPercent' | 'screenMinSpotPercent'
  const NUMBERS: { key: NumberKey; text: MessageKey; hint?: MessageKey; percent?: boolean }[] = [
    { key: 'stepTimeout', text: 'uitests.setStepTimeout' },
    { key: 'quiet', text: 'uitests.setQuiet' },
    { key: 'stableFor', text: 'uitests.setStableFor', hint: 'uitests.setStableForHint' },
    { key: 'idleHorizon', text: 'uitests.setIdleHorizon' },
    { key: 'selectGap', text: 'uitests.setSelectGap' },
    { key: 'launchTimeout', text: 'uitests.setLaunchTimeout' },
    { key: 'focusRecheck', text: 'uitests.setFocusRecheck' },
    { key: 'screenMaxDiffPercent', text: 'uitests.settingMaxDiff', percent: true },
    { key: 'screenMinSpotPercent', text: 'uitests.settingMinSpot', percent: true },
  ]
  const stored = (st: TestSettings, key: NumberKey) => (st[key] ?? DEFAULT_SETTINGS[key]) as number

  let draft = $state<Record<string, number | null>>({})
  let ignore = $state('')
  let exclude = $state('')
  let volatile = $state('')
  let video = $state.raw<PlayerSettings>({ video: 'app' })

  const lines = (text: string) => text.split('\n').map((l) => l.trim()).filter(Boolean)

  /** Refill the form from the open test whenever it, or its stored settings, change. */
  $effect(() => {
    const st = test.settings ?? DEFAULT_SETTINGS
    draft = Object.fromEntries(NUMBERS.map((n) => [n.key, stored(st, n.key)]))
    ignore = st.waitIgnore.join('\n')
    exclude = (st.dataExcludeHosts ?? []).join('\n')
    volatile = (st.volatileParams ?? []).join('\n')
    video = st.player ?? { video: 'app' }
  })

  /** Unsaved edits: the popover asks before closing over them. */
  $effect(() => {
    const st = test.settings ?? DEFAULT_SETTINGS
    dirty = NUMBERS.some((n) => draft[n.key] !== stored(st, n.key)) || ignore !== st.waitIgnore.join('\n')
      || exclude !== (st.dataExcludeHosts ?? []).join('\n')
      || volatile !== (st.volatileParams ?? []).join('\n')
      || !sameVideo(video, st.player)
  })

  const valid = $derived(videoReady(video) && NUMBERS.every((n) => typeof draft[n.key] === 'number' && (!n.percent || (draft[n.key] as number) >= 0)))

  function save() {
    const st = Object.fromEntries(NUMBERS.map((n) => [n.key, draft[n.key]])) as Pick<TestSettings, NumberKey>
    u.saveSettings({
      ...st, waitIgnore: lines(ignore), dataExcludeHosts: lines(exclude), volatileParams: lines(volatile),
      // Only when changed here: one saved beside Record may still be under way.
      ...(!sameVideo(video, test.settings?.player) && { player: storedVideo(video) }),
    })
  }
</script>

<div class="settings">
  <strong class="head">{t('uitests.settingsTitle')}</strong>
  <div class="grid">
    {#each NUMBERS.filter((n) => !n.percent) as n (n.key)}
      <label class="lbl">
        <span>{t('uitests.setSeconds', { label: t(n.text) })}</span>
        <input class="field mono" type="number" step="any" bind:value={draft[n.key]} disabled={locked} />
        {#if n.hint}<span class="small muted">{t(n.hint)}</span>{/if}
      </label>
    {/each}
    <label class="lbl wide">
      <span>{t('uitests.setWaitIgnore')}</span>
      <textarea class="field mono" rows="3" bind:value={ignore} disabled={locked}></textarea>
    </label>
  </div>
  <div class="data"><VideoChoice bind:value={video} {locked} /></div>
  <fieldset class="data">
    <legend class="head">{t('uitests.setApiData')}</legend>
    <p class="small muted hint">{t('uitests.setMockHint')}</p>
    <details class="advanced">
      <summary class="small muted">{t('uitests.setAdvanced')}</summary>
      <div class="grid">
        {#each NUMBERS.filter((n) => n.percent) as n (n.key)}
          <label class="lbl">
            <span>{t(n.text)}</span>
            <input class="field mono" type="number" step="any" min="0" bind:value={draft[n.key]} disabled={locked} />
          </label>
        {/each}
        <label class="lbl">
          <span>{t('uitests.setExclude')}</span>
          <textarea class="field mono" rows="3" bind:value={exclude} placeholder={EXCLUDE_DEFAULTS.join('\n')} disabled={locked}></textarea>
        </label>
        <label class="lbl">
          <span>{t('uitests.setVolatile')}</span>
          <textarea class="field mono" rows="3" bind:value={volatile} placeholder={VOLATILE_DEFAULTS.join('\n')} disabled={locked}></textarea>
        </label>
      </div>
    </details>
  </fieldset>
  <div class="btns">
    <button class="btn sm primary" onclick={save} disabled={locked || !valid}>{t('uitests.save')}</button>
    <button class="btn sm" onclick={() => u.saveSettings(null)} disabled={locked}>{t('uitests.setReset')}</button>
  </div>
</div>

<style>
  .head { font-size: 13px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 8px 16px; margin-top: 8px; }
  .lbl { display: flex; flex-direction: column; gap: 4px; font-size: 12px; color: var(--fg-2); }
  .wide { grid-column: 1 / -1; }
  .btns { display: flex; gap: 8px; margin-top: 8px; }
  .data { margin: 12px 0 0; padding: 0; border: 0; }
  .hint { margin: 4px 0 0; }
  .advanced { margin-top: 6px; }
  .advanced summary { cursor: pointer; width: fit-content; }
</style>
