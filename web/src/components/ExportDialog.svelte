<script lang="ts">
  import { api } from '../lib/api'
  import { t } from '../lib/i18n'
  import type { TestSummary } from '../lib/types'
  import Modal from './Modal.svelte'

  /** Says what a `.scout` file holds before downloading one test as such a file. */
  let { test, onclose }: { test: TestSummary; onclose: () => void } = $props()

  let dlg = $state<HTMLDialogElement>()
  let busy = $state(false)
  let error = $state('')
  async function download() {
    busy = true
    error = ''
    try {
      const { blob, name } = await api.tests.export(test.bundleId, test.id)
      // Closing while the Host still packs the file cancels the download. `open` changes at once; `onclose` can lag.
      if (!dlg?.open) return
      const a = document.createElement('a')
      a.href = URL.createObjectURL(blob)
      a.download = name
      a.click()
      URL.revokeObjectURL(a.href)
      dlg?.close()
    } catch (e) {
      error = e instanceof Error ? e.message : String(e)
    } finally {
      busy = false
    }
  }
</script>

<Modal title={t('uitests.export')} bind:dlg {onclose}>
  <strong>{test.name}</strong>
  <div class="note warn">{t('uitests.exportNotice')}</div>
  {#if error}<div class="note err" role="alert">{error}</div>{/if}
  <div class="btns">
    <button class="btn" onclick={() => dlg?.close()}>{t('uitests.cancel')}</button>
    <button class="btn primary" onclick={download} disabled={busy}>{t(busy ? 'uitests.exporting' : 'uitests.export')}</button>
  </div>
</Modal>

<style>
  .btns { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 8px; }
</style>
