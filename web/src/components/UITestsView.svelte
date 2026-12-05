<script lang="ts">
  import { untrack } from 'svelte'
  import { api } from '../lib/api'
  import { describeStep, RUN_STATUS, shortDate, stepStatus } from '../lib/format'
  import { session as s } from '../lib/session.svelte'
  import { uitests as u } from '../lib/uitests.svelte'
  import type { RunStep, TestSummary } from '../lib/types'
  import RunReport from './RunReport.svelte'

  const isIOS = $derived(s.platform === 'iOS')
  const ready = $derived(!!s.udid && !!s.bundleId)

  $effect(() => { const [b, d] = [s.bundleId, s.udid]; untrack(() => u.load(b, d)) })

  /** The running recording belongs to the open test: its live steps follow the saved ones. */
  const live = $derived(u.recording && u.current && u.recording.testId === u.current.id ? u.recording : null)
  const steps = $derived.by(() => {
    const saved = u.current?.steps ?? []
    const ids = new Set(saved.map((s) => s.id))
    return [...saved, ...(live?.steps ?? []).filter((s) => !ids.has(s.id))]
  })
  const recText = $derived(u.recording?.connected ? 'กำลังบันทึก — ใช้แอปในหน้าต่าง Simulator ได้เลย' : 'กำลังเปิดแอป…')

  /** Recording and replay exclude each other. */
  const locked = $derived(!!u.recording || !!u.run)
  /** The open test is being played: its steps show their live status. */
  const playing = $derived(u.run?.current && u.current && u.run.current.testId === u.current.id ? u.run.current : null)
  const liveSteps = $derived(new Map<string, RunStep>((playing?.steps ?? []).map((r) => [r.stepId, r])))

  const runText = $derived.by(() => {
    const r = u.run
    if (!r) return ''
    const name = r.queue.length > 1 ? `${u.list.find((t) => t.id === r.queue[r.index])?.name ?? ''} (${r.index + 1}/${r.queue.length}) · ` : ''
    if (r.phase === 'preparing') return 'กำลังเตรียมตัวควบคุม… (ครั้งแรกอาจใช้เวลาราว 15–30 วินาที)'
    if (r.phase === 'launching' || !r.current) return name + 'กำลังเปิดแอป…'
    const n = r.current.steps.length
    const pending = r.current.steps.findIndex((x) => x.status === 'pending')
    return name + `กำลังเล่น step ${pending < 0 ? n : pending + 1} จาก ${n}`
  })

  /** The queue's result wins over the stored one; the test being played shows `กำลังเล่น`. */
  function lastResult(t: TestSummary) {
    const done = u.run?.finished[t.id]
    if (done) return { ...RUN_STATUS[done.status], ts: done.finishedAt ?? done.startedAt }
    if (u.run?.current?.testId === t.id) return { ...RUN_STATUS.running, ts: u.run.current.startedAt }
    const last = t.lastRun
    return last ? { ...RUN_STATUS[last.status], ts: last.finishedAt ?? last.startedAt } : null
  }

  function removeTest(t: TestSummary) {
    if (window.confirm(`ลบ test "${t.name}"? step รูป และผลการเล่นทั้งหมดจะหายไป กู้คืนไม่ได้`)) u.remove(t.id)
  }

  function newTest() {
    const name = window.prompt('ชื่อ test')?.trim()
    if (name) u.create(name)
  }
</script>

{#if u.run}
  <div class="note info rec">
    <span>{runText}</span>
    <button class="btn sm primary" onclick={() => u.stopRun()} disabled={u.busy}>■ หยุด</button>
  </div>
{/if}
{#if u.recording && !live}
  <div class="note info rec">
    <span>{recText}</span>
    <button class="btn sm primary" onclick={() => u.stopRecording()} disabled={u.busy}>■ หยุดบันทึก</button>
  </div>
{/if}
{#if !ready}
  <p class="empty muted">เลือก Simulator และแอปก่อน</p>
{:else}
  {#if isIOS}
    <div class="note info">UI Tests รองรับ tvOS ก่อน — iOS ตามมาเร็วๆ นี้</div>
  {/if}
  {#if u.error}
    <div class="note err" role="alert">{u.error}</div>
  {/if}

  <div class="split">
    <div class="side">
      <div class="actions">
        <button class="btn" onclick={newTest} disabled={isIOS || !!u.recording}>+ Test ใหม่</button>
        <button class="btn" onclick={() => u.play()} disabled={isIOS || u.busy || locked || !u.list.length}>▶ เล่นทั้งหมด</button>
      </div>
      <div class="tests">
        {#each u.list as t (t.id)}
          {@const last = lastResult(t)}
          <div class="row">
            <button class="test" aria-pressed={u.current?.id === t.id} onclick={() => u.open(t.id)}>
              <span class="label">{t.name}</span>
              <span class="small muted">{t.stepCount} step · {shortDate(t.updatedAt)}</span>
              {#if last}
                <span class="small"><span class="pill {last.pill}">{last.text}</span> <span class="muted">{shortDate(last.ts)}</span></span>
              {/if}
            </button>
            <button class="btn sm" onclick={() => removeTest(t)} disabled={locked} aria-label="ลบ test {t.name}">ลบ</button>
          </div>
        {:else}
          <p class="empty muted">ยังไม่มี test — กด + Test ใหม่</p>
        {/each}
      </div>
    </div>

    <div class="main">
      {#if u.current}
        <div class="top">
          <strong class="title">{u.current.name}</strong>
          {#if live}
            <button class="btn primary" onclick={() => u.stopRecording()} disabled={u.busy}>■ หยุดบันทึก</button>
          {:else}
            <button class="btn" onclick={() => u.play([u.current!.id])} disabled={isIOS || u.busy || locked || !u.current.steps.length}>▶ เล่น</button>
            <button class="btn primary" onclick={() => u.startRecording()} disabled={isIOS || u.busy || locked}>● บันทึก</button>
          {/if}
        </div>
        {#if live}
          <div class="note info">{recText}</div>
        {/if}
        <div class="steps">
          {#each steps as step, i (step.id)}
            {@const rs = liveSteps.get(step.id)}
            <div class="step">
              <span class="mono n">#{i + 1}</span>
              {#if step.screenshot}
                <img class="thumb" src={api.tests.stepImage(u.current.bundleId, u.current.id, step.id)} alt="หน้าจอหลัง step {i + 1}" loading="lazy" />
              {:else}
                <span class="thumb ph" aria-hidden="true"></span>
              {/if}
              <span class="mono desc">{describeStep(step)}</span>
              {#if rs}
                {@const st = stepStatus(rs)}
                <span class="pill {st.pill}">{st.text}</span>
              {/if}
              <button class="btn sm" onclick={() => u.deleteStep(step.id)} disabled={locked}>ลบ</button>
            </div>
          {:else}
            <p class="empty muted">ยังไม่มี step — กด ● บันทึก แล้วกดรีโมตใน Simulator</p>
          {/each}
        </div>
        {#if u.report && u.report.testId === u.current.id && !playing}
          <RunReport run={u.report} test={u.current} />
        {/if}
      {:else}
        <p class="empty muted">เลือก test ทางซ้าย หรือสร้างใหม่</p>
      {/if}
    </div>
  </div>
{/if}

<style>
  .split { display: flex; flex-wrap: wrap; gap: 12px; align-items: flex-start; }
  .actions { display: flex; flex-wrap: wrap; gap: 8px; }
  .actions > .btn { flex: 1 1 auto; }
  .side { flex: 1 1 210px; max-width: 300px; min-width: 0; display: flex; flex-direction: column; gap: 8px; }
  .tests { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); padding: 8px; display: flex; flex-direction: column; gap: 2px; max-height: 480px; overflow-y: auto; }
  .row { display: flex; gap: 4px; align-items: center; }
  .test {
    flex: 1;
    display: flex; flex-direction: column; align-items: flex-start; min-height: 48px; padding: 4px 8px; justify-content: center;
    border: 0; border-radius: var(--radius-md); background: transparent; text-align: left; cursor: pointer; min-width: 0;
  }
  .test:hover:not([aria-pressed='true']) { background: var(--ink-050); }
  .test[aria-pressed='true'] { background: var(--accent-soft); color: var(--brand-blue); font-weight: 600; }
  .label { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

  .main { flex: 999 1 440px; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
  .rec { display: flex; gap: 12px; align-items: center; justify-content: space-between; }
  .top { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
  .title { flex: 1 1 200px; min-width: 0; word-break: break-all; }
  .steps { border: 1px solid var(--ink-200); border-radius: var(--radius-lg); background: #fff; overflow: hidden; }
  .step { display: flex; gap: 12px; align-items: center; padding: 8px 12px; border-bottom: 1px solid var(--ink-100); }
  .step:last-child { border-bottom: 0; }
  .n { width: 32px; color: var(--fg-3); flex: none; }
  .thumb { width: 160px; height: 90px; flex: none; object-fit: cover; border: 1px solid var(--ink-200); border-radius: var(--radius-md); background: var(--ink-100); }
  .desc { flex: 1; min-width: 0; word-break: break-all; color: var(--fg-1); }
  .empty { padding: 24px 16px; margin: 0; font-size: 13px; }
</style>
