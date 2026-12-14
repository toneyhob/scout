<script lang="ts">
  import { untrack } from 'svelte'
  import { t } from '../lib/i18n'
  import type { MessageKey } from '../lib/messages/index.ts'
  import { checkEdit, isSecretKey, timeHints } from '../lib/prefs'
  import type { PrefEntry } from '../lib/types'
  import { type Json } from '../lib/jsontree'
  import Icon from './Icon.svelte'
  import JsonTree from './JsonTree.svelte'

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

  let editing = $state(false)
  // What the tree shows: the staged text when it parses, else the original. Null falls back to plain text.
  const tree = $derived.by((): { value: Json } | null => {
    try { return { value: JSON.parse(draft) as Json } } catch { return null }
  })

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
      {:else if json && tree}
        <JsonTree value={tree.value} />
      {:else}
        <pre class="code">{original}</pre>
      {/if}
    {:else}
      {#if json && !editing && tree}
        <JsonTree value={tree.value}>
          <button class="btn sm" onclick={() => (editing = true)}>{t('storage.edit')}</button>
        </JsonTree>
      {:else if json}
        {#if tree}<div class="viewbar"><button class="btn sm" onclick={() => (editing = false)}>{t('storage.done')}</button></div>{/if}
        <textarea class="field mono area" aria-label={t('storage.value')} aria-invalid={error != null} spellcheck="false" value={draft}
                  oninput={(e) => input(e.currentTarget.value)}></textarea>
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
  .viewbar { display: flex; justify-content: flex-end; }
  .scroll p { margin: 0; }
  .area { width: 100%; min-height: 220px; padding: 8px 10px; resize: vertical; font-size: 12px; line-height: 1.5; height: auto; }
  .scroll .field { width: 100%; }
  .bad { color: var(--err-fg); }
  .hints { display: flex; flex-direction: column; gap: 2px; font-variant-numeric: tabular-nums; }
  .danger { color: var(--err-fg); }
  .danger:hover:not(:disabled) { border-color: var(--err-fg); background: var(--err-bg); }
  .code { margin: 0; font: 12px/1.5 var(--mono); white-space: pre-wrap; word-break: break-all; color: var(--text-1); }
  [aria-invalid='true'] { border-color: var(--err-fg); }
</style>
