<script lang="ts">
  import { api } from '../lib/api'
  import { describeCheck, describeStep, duration, rerecordPrompt, RUN_STATUS, shortDate, stepStatus } from '../lib/format'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { Check, Step, TestRun, UITestCase } from '../lib/types'

  let { run, test }: { run: TestRun; test: UITestCase } = $props()

  const stepsById = $derived(new Map<string, Step>(test.steps.map((s) => [s.id, s])))
  const counts = $derived({
    passed: run.steps.filter((s) => s.status === 'passed').length,
    failed: run.steps.filter((s) => s.status === 'failed').length,
    unsettled: run.steps.filter((s) => s.status === 'passed' && !s.settled).length,
  })
  const mismatch = $derived(run.device !== test.device || run.osVersion !== test.osVersion)
  const status = $derived(RUN_STATUS[run.status])

  const checkById = $derived(new Map<string, Check>(test.steps.flatMap((s) => s.checks ?? []).map((c) => [c.id, c])))

  const locked = $derived(!!u.recording || !!u.run)
  /** The step error the Host gives when only the step's checks failed. */
  const CHECK_FAILED = 'check ไม่ผ่าน'

  function rerecord(stepId: string) {
    const n = test.steps.findIndex((s) => s.id === stepId) + 1
    if (n > 0 && window.confirm(rerecordPrompt(n))) u.rerecord(stepId)
  }

  function label(stepId: string): string {
    const step = stepsById.get(stepId)
    return step ? describeStep(step) : stepId
  }
</script>

<section class="report">
  <div class="head">
    <select class="field" aria-label="รอบที่เล่น" value={run.id} onchange={(e) => u.openRun(e.currentTarget.value)}>
      {#each u.runs.slice(0, 10) as r (r.id)}
        <option value={r.id}>{shortDate(r.startedAt)} · {RUN_STATUS[r.status].text}</option>
      {/each}
    </select>
    <span class="pill {status.pill}">{status.text}</span>
    <span class="small muted">ผ่าน {counts.passed} · ไม่ผ่าน {counts.failed} · ยังไม่นิ่ง {counts.unsettled}</span>
  </div>
  {#if mismatch}
    <div class="note warn">บันทึกบน {test.device} {test.osVersion} — เล่นบน {run.device} {run.osVersion}</div>
  {/if}
  {#if run.error}
    <div class="note err">{run.error}</div>
  {/if}

  <div class="rows">
    {#each run.steps as rs, i (rs.stepId)}
      {@const st = stepStatus(rs)}
      <div class="row">
        <div class="line">
          <span class="mono n">#{i + 1}</span>
          {#if rs.screenshot}
            {@const src = api.tests.runImage(run.bundleId, run.testId, run.id, rs.stepId)}
            <a href={src} target="_blank" rel="noopener"><img class="thumb" {src} alt="หน้าจอหลัง step {i + 1}" loading="lazy" /></a>
          {:else}
            <span class="thumb ph" aria-hidden="true"></span>
          {/if}
          <span class="mono desc">{label(rs.stepId)}</span>
          <span class="pill {st.pill}">{st.text}</span>
          <span class="mono small muted dur">{duration(rs.durationMs)}</span>
        </div>
        {#if rs.error}
          <div class="note err fail">
            <!-- A check failure is spelled out by the ✗ lines below. -->
            {#if rs.error !== CHECK_FAILED}<div>{rs.error}</div>{/if}
            {#if rs.status === 'failed' && stepsById.has(rs.stepId)}
              <button class="btn sm" onclick={() => rerecord(rs.stepId)} disabled={u.busy || locked}>บันทึกใหม่จากตรงนี้</button>
            {/if}
            {#if rs.expected != null}<div>ควรเป็น <span class="mono">{rs.expected}</span></div>{/if}
            {#if rs.actual != null}<div>แต่เป็น <span class="mono">{rs.actual}</span></div>{/if}
          </div>
        {/if}
        {#each rs.checks ?? [] as cr (cr.checkId)}
          {@const c = checkById.get(cr.checkId)}
          <div class="check" class:bad={!cr.passed}>
            <span class="mono small">{cr.passed ? '✓' : '✗'} {c ? describeCheck(c) : cr.checkId}</span>
            {#if !cr.passed}
              <div class="note err fail">
                <div>ควรเป็น <span class="mono">{cr.expected}</span></div>
                <div>แต่เป็น <span class="mono">{cr.actual}</span></div>
              </div>
            {/if}
          </div>
        {/each}
        {#if rs.requests.length || rs.events.length}
          <details>
            <summary class="small muted">request {rs.requests.length} · event {rs.events.length}</summary>
            <ul class="mono">
              {#each rs.requests as r}
                <li>{r.method ?? ''} {r.path ?? r.op ?? ''} {r.status ?? r.error ?? ''}</li>
              {/each}
              {#each rs.events as name}
                <li>{name}</li>
              {/each}
            </ul>
          </details>
        {/if}
      </div>
    {/each}
  </div>
</section>

<style>
  .report { display: flex; flex-direction: column; gap: 8px; }
  .head { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
  .rows { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: var(--surface); overflow: hidden; }
  .row { display: flex; flex-direction: column; gap: 8px; padding: 8px 12px; border-bottom: 1px solid var(--ink-100); }
  .row:last-child { border-bottom: 0; }
  .line { display: flex; gap: 12px; align-items: center; }
  .n { width: 32px; color: var(--fg-3); flex: none; }
  .thumb { display: block; width: 160px; height: 90px; flex: none; object-fit: cover; border: 1px solid var(--ink-200); border-radius: var(--radius-md); background: var(--ink-100); }
  .desc { flex: 1; min-width: 0; overflow-wrap: anywhere; color: var(--fg-1); }
  .dur { width: 64px; flex: none; text-align: right; }
  .check { margin-left: 44px; display: flex; flex-direction: column; gap: 4px; }
  .check.bad > span { color: var(--err-fg); }
  .check .fail { margin-left: 0; }
  .fail { margin-left: 44px; }
  details { margin-left: 44px; }
  summary { cursor: pointer; }
  ul { margin: 4px 0 0; padding-left: 16px; word-break: break-all; }
</style>
