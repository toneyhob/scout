<script lang="ts">
  import { onDestroy, onMount } from 'svelte'
  import { api } from '../lib/api'
  import { shortDate } from '../lib/format'
  import { t } from '../lib/i18n'
  import { videoText } from '../lib/player'
  import { session as s } from '../lib/session.svelte'
  import { importActions } from '../lib/transfer'
  import type { ImportMode, ImportPreview, UITestCase } from '../lib/types'
  import Modal from './Modal.svelte'

  /** Uploads a `.scout` file, shows what is in it, and installs it the way the user chooses. */
  let { file, onimported, onclose }: {
    file: File
    onimported: (test: UITestCase) => void
    onclose: () => void
  } = $props()

  let dlg = $state<HTMLDialogElement>()
  let preview = $state<ImportPreview | null>(null)
  let error = $state('')
  let busy = $state(false)
  let closed = false

  const message = (e: unknown) => (e instanceof Error ? e.message : String(e))
  /** The Host holds the upload until it is installed or cancelled. */
  const cancel = (token: string) => api.tests.cancelImport(token).catch(() => {})
  const appName = $derived(s.apps.find((a) => a.bundleId === preview?.bundleId)?.name)

  onMount(async () => {
    try {
      const p = await api.tests.importFile(file)
      if (closed) cancel(p.token)
      else preview = p
    } catch (e) {
      error = message(e)
    }
  })
  onDestroy(() => {
    closed = true
    if (preview && !busy) cancel(preview.token)
  })

  async function install(mode: ImportMode) {
    if (!preview) return
    const { token } = preview
    busy = true
    error = ''
    try {
      const test = await api.tests.confirmImport(token, mode)
      // Installed: the token is gone, so there is nothing to cancel.
      preview = null
      onimported(test)
      dlg?.close()
    } catch (e) {
      error = message(e)
      // The dialog was closed anyway while this ran.
      if (!dlg?.open) cancel(token)
    } finally {
      busy = false
    }
  }

  const LABEL = { new: 'uitests.import', copy: 'uitests.importKeepBoth', replace: 'uitests.importReplace' } as const
</script>

<Modal title={t('uitests.import')} locked={busy} bind:dlg {onclose}>
  {#if preview}
    <dl>
      <dt>{t('uitests.importName')}</dt><dd>{preview.name}</dd>
      <dt>{t('uitests.importApp')}</dt><dd>{appName ? `${appName} · ` : ''}<span class="mono">{preview.bundleId}</span></dd>
      <dt>{t('uitests.importPlatform')}</dt><dd>{preview.platform}</dd>
      <dt>{t('uitests.importDevice')}</dt><dd>{preview.device} · {preview.osVersion}</dd>
      <dt>{t('uitests.importSteps')}</dt><dd>{preview.stepCount}</dd>
      <dt>{t('uitests.importResponses')}</dt><dd>{preview.responseCount}</dd>
      {#if preview.player}
        <dt>{t('uitests.video')}</dt>
        <dd>
          {videoText(preview.player, t)}
          {#if preview.player.video === 'url'}<div class="mono">{preview.player.url}</div>{/if}
        </dd>
      {/if}
      <dt>{t('uitests.importExportedAt')}</dt><dd>{shortDate(preview.exportedAt)}</dd>
      <dt>{t('uitests.importChangedAt')}</dt><dd>{shortDate(preview.changedAt)}</dd>
      {#if preview.existing}
        <dt>{t('uitests.importYours')}</dt>
        <dd>{preview.existing.changedAt ? t('uitests.importYoursChanged', { name: preview.existing.name, date: shortDate(preview.existing.changedAt) }) : preview.existing.name}</dd>
      {/if}
    </dl>
    {#if preview.newerVersion}<div class="note warn">{t('uitests.importNewer', { version: preview.newerVersion })}</div>{/if}
    {#if preview.existing}<div class="note warn">{t('uitests.importExisting')}</div>{/if}
  {:else if !error}
    <p class="muted" role="status">{t('uitests.importReading')}</p>
  {/if}
  {#if error}<div class="note err" role="alert">{error}</div>{/if}
  <div class="btns">
    {#if busy}<span class="muted small" role="status">{t('uitests.importing')}</span>{/if}
    <button class="btn" disabled={busy} onclick={() => dlg?.close()}>{t('uitests.cancel')}</button>
    {#if preview}
      {#each importActions(preview) as mode (mode)}
        <button class="btn" class:primary={mode !== 'replace'} class:danger={mode === 'replace'} disabled={busy}
                onclick={() => install(mode)}>{t(LABEL[mode])}</button>
      {/each}
    {/if}
  </div>
</Modal>

<style>
  dl { display: grid; grid-template-columns: auto minmax(0, 1fr); gap: 4px 16px; margin: 0; font-size: 13px; }
  dt { color: var(--text-2); }
  dd { margin: 0; }
  p { margin: 0; }
  .btns { display: flex; flex-wrap: wrap; align-items: center; justify-content: flex-end; gap: 8px; }
  .danger { color: var(--err-fg); border-color: var(--err-fg); }
  .danger:hover:not(:disabled) { border-color: var(--err-fg); background: var(--err-bg); }
</style>
