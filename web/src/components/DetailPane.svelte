<script lang="ts">
  import { api } from '../lib/api'
  import { curl, maskHeaders, prettyBody, size, time } from '../lib/format'
  import type { Detail } from '../lib/types'

  let { id, mask = $bindable(), onclose }: { id: number; mask: boolean; onclose: () => void } = $props()

  let detail = $state<Detail | null>(null)
  let error = $state('')
  let tab = $state<'request' | 'response'>('response')
  let copied = $state(false)

  // Bodies are fetched only when a row is opened (F-NET-10).
  $effect(() => {
    const current = id
    detail = null
    error = ''
    api.detail(current)
      .then((d) => { if (current === id) detail = d })
      .catch((e) => { if (current === id) error = e instanceof Error ? e.message : String(e) })
  })

  const query = $derived.by(() => {
    if (!detail?.row.url) return []
    try {
      return [...new URL(detail.row.url).searchParams.entries()]
    } catch {
      return []
    }
  })

  async function copyCurl() {
    if (!detail) return
    await navigator.clipboard.writeText(curl(detail, mask))
    copied = true
    setTimeout(() => (copied = false), 1500)
  }
</script>

<section class="detail" aria-label="รายละเอียด request">
  <div class="top">
    <div class="tabs" role="tablist">
      <button role="tab" class:active={tab === 'request'} aria-selected={tab === 'request'} onclick={() => (tab = 'request')}>Request</button>
      <button role="tab" class:active={tab === 'response'} aria-selected={tab === 'response'} onclick={() => (tab = 'response')}>Response</button>
    </div>
    <label class="mask" title="Authorization / Cookie ถูกซ่อนเป็นค่าเริ่มต้น ทั้งบนจอ, cURL และ HAR">
      <input type="checkbox" checked={!mask} onchange={() => (mask = !mask)} /> แสดง token / cookie
    </label>
    <button onclick={copyCurl} disabled={!detail}>{copied ? 'คัดลอกแล้ว' : 'Copy as cURL'}</button>
    <button onclick={onclose} aria-label="ปิดรายละเอียด">ปิด</button>
  </div>

  {#if error}
    <p class="pad err">{error}</p>
  {:else if !detail}
    <p class="pad muted">กำลังโหลด…</p>
  {:else}
    {@const r = detail.row}
    <div class="scroll">
      <div class="summary pad">
        <div class="mono url">{r.method} {r.url}</div>
        <div class="muted">
          {r.status ?? r.error ?? ''} · {r.durationMs} ms · รับ {size(r.bytesIn)} · ส่ง {size(r.bytesOut)} · {time(r.ts)}
          {#if r.op}· GraphQL <strong>{r.op}</strong>{/if}
        </div>
        {#if r.error}<div class="err">{r.error}</div>{/if}
      </div>

      {#if tab === 'request'}
        {#if query.length}
          <h3>Query</h3>
          <table><tbody>{#each query as [k, v]}<tr><th>{k}</th><td class="mono">{v}</td></tr>{/each}</tbody></table>
        {/if}
        <h3>Headers</h3>
        <table><tbody>
          {#each maskHeaders(detail.reqHeaders, mask) as [k, v]}<tr><th>{k}</th><td class="mono">{v}</td></tr>{/each}
        </tbody></table>
        <h3>Body</h3>
        {#if detail.reqBody}
          <pre>{prettyBody(detail.reqBody)}</pre>
        {:else}
          <p class="pad muted">{r.bytesOut ? `ไม่ได้เก็บ body (${size(r.bytesOut)}) — เก็บเฉพาะ JSON` : 'ไม่มี body'}</p>
        {/if}
      {:else}
        <h3>Headers</h3>
        <table><tbody>
          {#each maskHeaders(detail.respHeaders, mask) as [k, v]}<tr><th>{k}</th><td class="mono">{v}</td></tr>{/each}
        </tbody></table>
        <h3>Body {#if r.truncated}<span class="warn">— ตัดไว้ที่ 1 MB จาก {size(r.bytesIn)}</span>{/if}</h3>
        {#if detail.respBody}
          <pre>{prettyBody(detail.respBody)}</pre>
        {:else}
          <p class="pad muted">
            {r.bytesIn ? `ไม่ได้เก็บ body (${r.mime ?? 'ไม่ทราบชนิด'}, ${size(r.bytesIn)}) — เก็บเฉพาะ JSON และไม่เก็บรูป/วิดีโอ` : 'ไม่มี body'}
          </p>
        {/if}
      {/if}
    </div>
  {/if}
</section>

<style>
  .detail {
    border-left: 1px solid var(--line);
    display: flex;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
  }
  .top {
    display: flex;
    gap: 8px;
    align-items: center;
    padding: 6px 10px;
    border-bottom: 1px solid var(--line);
    background: var(--panel);
  }
  .tabs { display: flex; gap: 2px; margin-right: auto; }
  .tabs button { border-color: transparent; background: transparent; }
  .tabs button.active { background: var(--selected); }
  .mask { display: flex; gap: 4px; align-items: center; }
  .scroll { overflow: auto; flex: 1; }
  .pad { padding: 8px 12px; margin: 0; }
  .summary { border-bottom: 1px solid var(--line); }
  .url { word-break: break-all; margin-bottom: 2px; }
  h3 { font-size: 12px; margin: 12px 12px 4px; color: var(--muted); font-weight: 600; }
  table { border-collapse: collapse; margin: 0 12px; width: calc(100% - 24px); }
  th { text-align: left; font-weight: 500; vertical-align: top; padding: 2px 12px 2px 0; white-space: nowrap; width: 1%; }
  td { word-break: break-all; padding: 2px 0; }
  pre {
    font: 12px/1.45 var(--mono);
    margin: 0 12px 12px;
    padding: 8px;
    background: var(--panel);
    border-radius: var(--radius);
    white-space: pre-wrap;
    word-break: break-all;
  }
</style>
