<script lang="ts">
  import { t } from '../lib/i18n'
  import { failLoadsOk, videoError } from '../lib/player'
  import type { PlayerSettings } from '../lib/types'

  /** Which video a launch made for the test plays, and whether its stream fails. Edits `value`; the parent saves it. */
  let { value = $bindable(), locked }: { value: PlayerSettings; locked: boolean } = $props()

  const STATUSES = [403, 404, 500, 503]
  const id = $props.id()

  /** Set once the user has left the field, so an address half typed is not called wrong. */
  let urlLeft = $state(false)
  const urlError = $derived(urlLeft ? videoError(value) : null)
  const loadsBad = $derived(!failLoadsOk(value))

  function chooseVideo(video: PlayerSettings['video']) {
    urlLeft = false
    value = { ...value, video }
  }
  const setFail = (fail: PlayerSettings['fail']) => (value = { ...value, fail })
</script>

<fieldset disabled={locked}>
  <legend class="head">{t('uitests.video')}</legend>
  <p class="small muted hint">{t('uitests.videoWhen')}</p>
  <label class="lbl">
    <span>{t('uitests.videoWhich')}</span>
    <select class="field" value={value.video} onchange={(e) => chooseVideo(e.currentTarget.value as PlayerSettings['video'])}>
      <option value="app">{t('uitests.videoApp')}</option>
      <option value="scout">{t('uitests.videoScout')}</option>
      <option value="url">{t('uitests.videoUrl')}</option>
    </select>
  </label>

  {#if value.video === 'url'}
    <div class="lbl">
      <label for="{id}-url">{t('uitests.videoUrlField')}</label>
      <input id="{id}-url" class="field mono" type="url" spellcheck="false" autocomplete="off" placeholder="https://example.com/video/master.m3u8"
             value={value.url ?? ''} oninput={(e) => (value = { ...value, url: e.currentTarget.value })} onblur={() => (urlLeft = true)}
             aria-invalid={urlError != null} aria-describedby={urlError ? `${id}-url-error ${id}-url-hint` : `${id}-url-hint`} />
      {#if urlError}
        <span id="{id}-url-error" class="small bad" role="alert">{t(urlError === 'needUrl' ? 'uitests.videoNeedUrl' : 'uitests.videoBadUrl')}</span>
      {/if}
      <span id="{id}-url-hint" class="small muted">{t('uitests.videoUrlHint')}</span>
    </div>
  {/if}

  <label class="check">
    <input type="checkbox" checked={!!value.fail} onchange={(e) => setFail(e.currentTarget.checked ? { status: 404 } : undefined)} />
    {t('uitests.videoFail')}
  </label>

  {#if value.fail}
    {@const fail = value.fail}
    <div class="grid">
      <label class="lbl">
        <span>{t('uitests.videoFailStatus')}</span>
        <select class="field" value={fail.status} onchange={(e) => setFail({ ...fail, status: Number(e.currentTarget.value) })}>
          {#each STATUSES as s (s)}<option value={s}>{s}</option>{/each}
        </select>
      </label>
      <label class="lbl">
        <span>{t('uitests.videoFailWhen')}</span>
        <select class="field" value={fail.loads === undefined ? 'always' : 'first'}
                onchange={(e) => setFail(e.currentTarget.value === 'first' ? { status: fail.status, loads: 1 } : { status: fail.status })}>
          <option value="always">{t('uitests.videoFailAlways')}</option>
          <option value="first">{t('uitests.videoFailFirst')}</option>
        </select>
      </label>
      {#if fail.loads !== undefined}
        <div class="lbl">
          <label for="{id}-loads">{t('uitests.videoFailLoads')}</label>
          <input id="{id}-loads" class="field mono" type="number" min="1" step="1" value={fail.loads}
                 oninput={(e) => setFail({ ...fail, loads: e.currentTarget.valueAsNumber })}
                 aria-invalid={loadsBad} aria-describedby={loadsBad ? `${id}-loads-error` : undefined} />
          {#if loadsBad}<span id="{id}-loads-error" class="small bad" role="alert">{t('uitests.numberMin1')}</span>{/if}
        </div>
      {/if}
    </div>
  {/if}
</fieldset>

<style>
  fieldset { display: flex; flex-direction: column; gap: 8px; min-width: 0; margin: 0; padding: 0; border: 0; }
  .head { font-size: 13px; }
  .hint { margin: 4px 0 0; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 8px 16px; align-items: start; }
  .lbl { display: flex; flex-direction: column; gap: 4px; min-width: 0; font-size: 12px; color: var(--fg-2); }
  .field { width: 100%; }
  .check { display: flex; align-items: center; gap: 8px; width: fit-content; font-size: 13px; cursor: pointer; }
  .check input { margin: 0; }
  .bad { color: var(--err-fg); }
  [aria-invalid='true'] { border-color: var(--err-fg); }
</style>
