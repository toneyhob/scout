<script lang="ts">
  import { api } from '../lib/api'
  import { curl, duration, highlightBody, maskHeaders, size, statusText, time } from '../lib/format'
  import type { Detail } from '../lib/types'

  let { id, mask = $bindable(), onclose }: { id: number; mask: boolean; onclose: () => void } = $props()

  let detail = $state<Detail | null>(null)
  let error = $state('')
  let tab = $state<'headers' | 'request' | 'response'>('headers')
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

  /** Splits a URL into scheme+host and the rest, so the title can colour them like the list. */
  function splitUrl(url: string): { origin: string; rest: string } {
    const m = /^([a-z]+:\/\/[^/?#]+)(.*)$/i.exec(url)
    return m ? { origin: m[1], rest: m[2] } : { origin: '', rest: url }
  }

  async function copyCurl() {
    if (!detail) return
    await navigator.clipboard.writeText(curl(detail, mask))
    copied = true
    setTimeout(() => (copied = false), 1500)
  }
</script>

<section class="detail" aria-label="รายละเอียด request">
  <div class="top">
    <span class="mono title">
      {#if detail}
        {@const u = splitUrl(detail.row.url ?? '')}
        {detail.row.method} <span class="origin">{u.origin}</span><span class="path">{u.rest}</span>{#if detail.row.op}<span class="op"> · {detail.row.op}</span>{/if} → {statusText(detail.row)}
      {:else}
        &nbsp;
      {/if}
    </span>
    <button class="btn sm" onclick={() => (mask = !mask)} title="Authorization / Cookie ถูกซ่อนเป็นค่าเริ่มต้น ทั้งบนจอ, cURL และ HAR">
      {mask ? 'แสดง token' : 'ซ่อน token'}
    </button>
    <button class="btn sm primary" onclick={copyCurl} disabled={!detail}>{copied ? 'คัดลอกแล้ว' : 'Copy as cURL'}</button>
    <button class="btn sm" onclick={onclose} aria-label="ปิดรายละเอียด">ปิด</button>
  </div>

  <div class="tabs">
    <div class="seg" role="group" aria-label="ส่วนของ request">
      <button aria-pressed={tab === 'headers'} onclick={() => (tab = 'headers')}>Headers</button>
      <button aria-pressed={tab === 'request'} onclick={() => (tab = 'request')}>Request</button>
      <button aria-pressed={tab === 'response'} onclick={() => (tab = 'response')}>Response</button>
    </div>
  </div>

  {#if error}
    <p class="pad note err">โหลดรายละเอียดไม่ได้: {error}</p>
  {:else if !detail}
    <p class="pad muted small">กำลังโหลดรายละเอียด…</p>
  {:else}
    {@const r = detail.row}
    {#if tab === 'headers'}
      <div class="kv mono pad">
        <span class="k">Status</span><span>{r.status ?? r.error ?? '—'} · {duration(r.durationMs)} · รับ {size(r.bytesIn)} · ส่ง {size(r.bytesOut)}</span>
        <span class="k">เวลา</span><span>{time(r.ts)}</span>
        {#if r.op}<span class="k">GraphQL</span><span>{r.op}</span>{/if}
        {#if r.error}<span class="k">Error</span><span class="errtext">{r.error}</span>{/if}
      </div>
      <h3>Request headers</h3>
      <div class="kv mono pad">
        {#each maskHeaders(detail.reqHeaders, mask) as [k, v]}<span class="k">{k}</span><span>{v}</span>{:else}<span class="muted">ไม่มี</span>{/each}
      </div>
      <h3>Response headers</h3>
      <div class="kv mono pad">
        {#each maskHeaders(detail.respHeaders, mask) as [k, v]}<span class="k">{k}</span><span>{v}</span>{:else}<span class="muted">ไม่มี</span>{/each}
      </div>
    {:else if tab === 'request'}
      {#if query.length}
        <h3>Query</h3>
        <div class="kv mono pad">
          {#each query as [k, v]}<span class="k">{k}</span><span>{v}</span>{/each}
        </div>
      {/if}
      <h3>Body</h3>
      {#if detail.reqBody}
        <pre class="code">{@html highlightBody(detail.reqBody)}</pre>
      {:else}
        <p class="pad muted small">{r.bytesOut ? `ไม่ได้เก็บ body (${size(r.bytesOut)}) — SCOUT เก็บเฉพาะ JSON` : 'request นี้ไม่มี body'}</p>
      {/if}
    {:else}
      {#if r.truncated}
        <p class="pad"><span class="note warn block">body ใหญ่ {size(r.bytesIn)} — แสดงเฉพาะ 1 MB แรก</span></p>
      {/if}
      {#if detail.respBody}
        <pre class="code">{@html highlightBody(detail.respBody)}</pre>
      {:else}
        <p class="pad muted small">
          {r.bytesIn ? `ไม่ได้เก็บ body (${r.mime ?? 'ไม่ทราบชนิด'}, ${size(r.bytesIn)}) — SCOUT เก็บเฉพาะ JSON ไม่เก็บรูปและวิดีโอ` : 'response นี้ไม่มี body'}
        </p>
      {/if}
    {/if}
  {/if}
</section>

<style>
  .detail { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); display: flex; flex-direction: column; min-width: 0; }
  .top { padding: 10px 12px; display: flex; gap: 8px; align-items: center; flex-wrap: wrap; border-bottom: 1px solid var(--ink-200); }
  .title { flex: 1 1 260px; word-break: break-all; }
  .origin { color: var(--brand-blue); }
  .path { font-weight: 500; }
  .op { color: var(--fg-2); font-weight: 600; }
  .tabs { display: flex; padding: 8px 12px 0; }
  .pad { padding: 12px; margin: 0; }
  h3 { margin: 4px 12px 0; font-size: 12px; font-weight: 600; color: var(--fg-3); }
  /* Keys are blue and medium weight, values dark; a hairline under each pair keeps long values readable. */
  .kv { display: grid; grid-template-columns: minmax(120px, max-content) minmax(0, 1fr); column-gap: 20px; }
  .kv > span { word-break: break-all; min-width: 0; padding: 5px 0; border-bottom: 1px solid var(--ink-100); color: var(--fg-1); }
  .kv > .k { color: var(--brand-blue); font-weight: 500; }
  .errtext { color: var(--err-fg); }
  .block { display: block; }
  pre {
    margin: 12px;
    padding: 12px;
    border-radius: var(--radius-md);
    background: var(--ink-050);
    font: 12px/1.5 var(--mono);
    color: var(--fg-1);
    white-space: pre-wrap;
    word-break: break-all;
    max-height: 560px;
    overflow: auto;
  }
  /* JSON colours from highlightBody: keys blue like header keys, strings green, numbers and literals brown. */
  .code :global(.j-key) { color: var(--brand-blue); font-weight: 500; }
  .code :global(.j-str) { color: var(--ok-fg); }
  .code :global(.j-lit) { color: var(--warn-fg); }
  .code { color: var(--fg-2); }
</style>
