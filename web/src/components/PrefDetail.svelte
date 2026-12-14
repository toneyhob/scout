<script lang="ts">
  import { untrack } from 'svelte'
  import { t } from '../lib/i18n'
  import type { MessageKey } from '../lib/messages/index.ts'
  import { checkEdit, isSecretKey, timeHints } from '../lib/prefs'
  import type { PrefEntry } from '../lib/types'
  import type { JsonEditor } from '../lib/jsoneditor'
  import Icon from './Icon.svelte'

  let { entry, staged, deleted, revealed, onedit, onvalid, ondelete, onundelete, ontoggle, onclose }: {
    entry: PrefEntry
    /** The staged new text of this key, if any. */
    staged: string | undefined
    deleted: boolean
    revealed: boolean
    onedit: (text: string) => void
    /** Whether the editor holds text that can be saved; Save waits until it does. */
    onvalid: (key: string, ok: boolean) => void
    ondelete: () => void
    onundelete: () => void
    ontoggle: () => void
    onclose: () => void
  } = $props()

  // The parent rebuilds this pane (`{#key}`) when the key or the loaded values change, so these are read once.
  const original = untrack(() => entry.json ?? entry.value ?? '')
  const key = untrack(() => entry.key)
  const json = untrack(() => entry.type === 'data' || entry.type === 'array' || entry.type === 'dict')
  let draft = $state(untrack(() => staged ?? original))
  let error = $state<MessageKey | null>(null)

  let editor = $state<JsonEditor | null>(null)
  let loadFailed = $state(false)
  // Loaded on first use so the other tabs don't carry the editor.
  function mountEditor(node: HTMLElement, readOnly: boolean) {
    let gone = false
    let made: JsonEditor | undefined
    import('../lib/jsoneditor').then(({ createJsonEditor }) => {
      if (gone) return
      made = createJsonEditor(node, { doc: draft, readOnly, label: key, onchange: input })
      editor = made
    }).catch(() => { loadFailed = true })
    return { destroy() { gone = true; made?.destroy(); editor = null } }
  }

  const hidden = $derived(isSecretKey(entry.key) && !revealed)
  const hints = $derived(json ? {} : timeHints(draft))
  const local = (iso: string) => new Date(iso).toLocaleString()

  function input(text: string) {
    draft = text
    error = checkEdit(entry, text) as MessageKey | null
    onvalid(key, !error)
    if (!error) onedit(text)
  }
  // Leaving the pane drops the unsaved draft, so it no longer blocks Save.
  $effect(() => () => onvalid(key, true))
</script>

{#snippet jsonEditor(readOnly: boolean)}
  {#if loadFailed}
    <pre class="code">{draft}</pre>
  {:else}
  <div class="jsonbar">
    <button class="btn sm" disabled={!editor} onclick={() => editor?.expandAll()}>{t('storage.expandAll')}</button>
    <button class="btn sm" disabled={!editor} onclick={() => editor?.collapseAll()}>{t('storage.collapseAll')}</button>
  </div>
  <div class="editor" class:invalid={error != null} use:mountEditor={readOnly}></div>
  {/if}
{/snippet}

<section class="detail" aria-label={entry.key}>
  <div class="top">
    <span class="mono title" title={entry.key}>{entry.key}</span>
    <button class="icon-btn close-btn" onclick={onclose} aria-label={t('storage.closeDetail')} title={t('storage.closeDetail')}><Icon name="x" size={20} /></button>
  </div>
  <div class="acts">
    <span class="small muted meta">{t('storage.type')}: <span class="mono">{entry.type}</span></span>
    {#if isSecretKey(entry.key)}
      <button class="btn sm" onclick={ontoggle}>{t(revealed ? 'storage.hide' : 'storage.show')}</button>
    {/if}
    {#if deleted}
      <button class="btn sm" onclick={onundelete}>{t('storage.undoDelete')}</button>
    {:else}
      <button class="btn sm danger" onclick={ondelete}>{t('storage.delete')}</button>
    {/if}
  </div>
  <div class="scroll">
    {#if deleted}
      <p class="note warn">{t('storage.markedDelete')}</p>
    {:else if hidden}
      <p class="small muted">{t('storage.hidden')}</p>
    {:else if !entry.editable}
      <p class="small muted">{t('storage.readOnly')}</p>
      {#if entry.type === 'data' && entry.json == null}
        <p class="small mono">{t('storage.binary', { n: entry.size ?? 0 })}</p>
      {:else if json}
        {@render jsonEditor(true)}
      {:else}
        <pre class="code">{original}</pre>
      {/if}
    {:else}
      {#if json}
        {@render jsonEditor(false)}
        <p class="small muted">{t('storage.jsonNumbersHint')}</p>
      {:else if entry.type === 'bool'}
        <select class="field" aria-label={t('storage.value')} value={draft} onchange={(e) => input(e.currentTarget.value)}>
          <option value="true">true</option>
          <option value="false">false</option>
        </select>
      {:else}
        <input class="field mono" aria-label={t('storage.value')} aria-invalid={error != null} spellcheck="false" value={draft}
               oninput={(e) => input(e.currentTarget.value)} />
      {/if}
      {#if error}<p class="small bad" role="alert">{t(error)}</p>{/if}
      {#if hints.unix || hints.since2001 || hints.iso}
        <div class="hints small muted">
          {#if hints.unix}<span>{t('storage.hintUnix', { time: local(hints.unix) })}</span>{/if}
          {#if hints.since2001}<span>{t('storage.hintSince2001', { time: local(hints.since2001) })}</span>{/if}
          {#if hints.iso}<span>{t('storage.hintIso', { time: local(hints.iso) })}</span>{/if}
        </div>
      {/if}
    {/if}
  </div>
</section>

<style>
  .detail { flex: 1 1 0; min-height: 0; min-width: 0; display: flex; flex-direction: column; }
  .top { flex: none; padding: 8px 8px 4px 12px; display: flex; gap: 8px; align-items: flex-start; }
  .title { flex: 1 1 0; min-width: 0; padding-top: 6px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .acts { flex: none; padding: 4px 12px 8px; display: flex; gap: 8px; align-items: center; border-bottom: 1px solid var(--border); }
  .meta { flex: 1 1 0; min-width: 0; }
  .scroll { flex: 1 1 0; min-height: 0; overflow: auto; padding: 12px; display: flex; flex-direction: column; gap: 8px; }
  /* Sticks to the top of the scroll box so the buttons stay in view while the pane scrolls. */
  .jsonbar { display: flex; gap: 8px; position: sticky; top: -12px; z-index: 1; margin: 0 -12px; padding: 12px 12px 4px; background: var(--surface); }
  .jsonbar:first-child { margin-top: -12px; }
  .editor { border: 1px solid var(--ink-300); border-radius: var(--radius-lg); }
  .editor:focus-within { outline: 2px solid var(--focus); outline-offset: 2px; }
  .editor :global(.cm-editor) { border-radius: calc(var(--radius-lg) - 1px); overflow: hidden; }
  .editor.invalid { border-color: var(--err-fg); }
  .scroll p { margin: 0; }
  .scroll .field { width: 100%; }
  .bad { color: var(--err-fg); }
  .hints { display: flex; flex-direction: column; gap: 2px; font-variant-numeric: tabular-nums; }
  .danger { color: var(--err-fg); }
  .danger:hover:not(:disabled) { border-color: var(--err-fg); background: var(--err-bg); }
  .code { margin: 0; font: 12px/1.5 var(--mono); white-space: pre-wrap; word-break: break-all; color: var(--text-1); }
  [aria-invalid='true'] { border-color: var(--err-fg); }
</style>
