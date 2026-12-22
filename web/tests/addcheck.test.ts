import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CHECK_MENU, checkLine, checkSummary, elementWhat, failLine, hasApiError, highlightBox, kindsFor, textVerdict } from '../src/lib/addcheck.ts'
import { LAUNCH_ID, TRAIT_BUTTON } from '../src/lib/ui.ts'
import { setLangSource, t, type Lang } from '../src/lib/i18n.ts'
import type { Check, CheckKind, CheckResult, PlayerState, StepScreen } from '../src/lib/types.ts'

test('CHECK_MENU puts apiMatchesRecording last in the API group', () => {
  assert.equal(CHECK_MENU[1].kinds.at(-1)!.kind, 'apiMatchesRecording')
  assert.deepEqual(CHECK_MENU[0].kinds.map((k) => k.kind), ['textIs', 'textContains', 'visible', 'focusIs'])
})

test('kindsFor disables on-screen kinds without a snapshot', () => {
  const screen: StepScreen = { snapshot: null, focused: null, requests: [{ method: 'GET', host: 'api.example.com', path: '/a' }], events: [] }
  const off = new Map(kindsFor(screen).map((k) => [k.kind, k.disabled]))
  for (const k of ['textIs', 'visible', 'focusIs', 'eventSent'] as const) assert.equal(off.get(k), true, k)
  for (const k of ['apiCalled', 'noApiErrors', 'apiMatchesRecording'] as const) assert.equal(off.get(k), false, k)
})

test('textVerdict', () => {
  assert.equal(textVerdict('textIs', 'Watch now', 'Watch now!'), false)
  assert.equal(textVerdict('textContains', 'Watch now!', 'Watch'), true)
})

test('highlightBox maps points to percent with padding', () => {
  assert.deepEqual(highlightBox({ x: 4, y: 4, w: 952, h: 532 }), { left: 0, top: 0, width: 50, height: 50 })
  assert.equal(highlightBox({ x: -50, y: 0, w: 10, h: 10 }).left, 0)
})

test('checkSummary', () => {
  assert.equal(checkSummary(3, 'textIs', { what: 'button "Watch now"', text: 'Watch now!' }), 'After step #3 · button "Watch now" must show "Watch now!"')
  assert.equal(checkSummary(3, 'apiMatchesRecording', {}), 'During step #3 · the APIs called must match the recording')
})

test('checkSummary for the opening screen', () => {
  assert.equal(checkSummary(LAUNCH_ID, 'textIs', { what: 'button "Watch now"', text: 'Watch now!' }), 'When the app opens · button "Watch now" must show "Watch now!"')
  assert.equal(checkSummary(LAUNCH_ID, 'apiCalled', { api: 'gql:Home' }), 'When the app opens · must call gql:Home')
})

test('every launch summary, in both languages, starts with the launch prefix and keeps no step text', () => {
  const args = { what: 'button "Home"', text: 'Home', api: 'gql:Home', event: 'screen_view' }
  for (const lang of ['en', 'th'] as Lang[]) {
    setLangSource(() => lang)
    try {
      for (const { kind } of CHECK_MENU.flatMap((g) => g.kinds)) {
        const s = checkSummary(LAUNCH_ID, kind, args)
        assert.ok(s.startsWith(`${t('uitests.whenLaunch')} · `), `${lang} ${kind}: ${s}`)
        assert.ok(!/step|#/.test(s), `${lang} ${kind}: ${s}`)
      }
    } finally {
      setLangSource(() => 'en')
    }
  }
})

test('elementWhat uses the node type', () => {
  const frame = { x: 0, y: 0, w: 1, h: 1 }
  assert.equal(elementWhat({ label: 'Watch now', traits: TRAIT_BUTTON, frame }), 'button "Watch now"')
})

test('checkLine and failLine', () => {
  const frame = { x: 0, y: 0, w: 1, h: 1 }
  const c: Check = { id: 'c-1', kind: 'textIs', element: { label: 'Watch now', frame }, text: 'Watch now!' }
  assert.deepEqual(checkLine(c), { tag: 'Text', text: '"Watch now" must be', value: 'Watch now!' })
  const cr: CheckResult = { checkId: 'c-1', passed: false, expected: '"Watch now!"', actual: '"Watch now"' }
  assert.deepEqual(failLine(c, cr), { expected: '"Watch now!"', actual: '"Watch now"', screen: true })
  assert.equal(failLine({ id: 'c-2', kind: 'apiCalled', api: 'gql:Home' }, cr).screen, false)
})

test('hasApiError counts any error like the Host, cancelled included', () => {
  assert.equal(hasApiError({ status: 500 }), true)
  assert.equal(hasApiError({ error: 'cancelled' }), true)
  assert.equal(hasApiError({ status: 200 }), false)
})

const player: PlayerState = { status: 'playing', position: 22, rate: 1, muted: false, audioOptions: [], subtitleOptions: [], stalls: 0, droppedFrames: 0, players: 1 }

test('kindsFor offers the player kinds only when the step had a player', () => {
  const old: StepScreen = { snapshot: null, focused: null, requests: [], events: [] }
  const isPlayer = (k: { kind: CheckKind }) => k.kind.startsWith('player')
  assert.deepEqual(kindsFor(old).filter(isPlayer), [])
  assert.equal(kindsFor(old).length, 8)
  const offered = kindsFor({ ...old, player }).filter(isPlayer)
  assert.equal(offered.length, 10)
  // The only kind that needs a choice from the recording.
  assert.deepEqual(offered.filter((k) => k.disabled).map((k) => k.kind), ['playerAudio'])
  const english = { name: 'English', language: 'en' }
  assert.ok(kindsFor({ ...old, player: { ...player, audioOptions: [english] } }).filter(isPlayer).every((k) => !k.disabled))
})

const PLAYER_TEXTS: [Omit<Check, 'id'>, string, string][] = [
  [{ kind: 'playerStatus', status: 'playing' }, 'the player must be playing', 'วิดีโอต้องเล่นอยู่'],
  [{ kind: 'playerStatus', status: 'paused' }, 'the player must be paused', 'วิดีโอต้องหยุดชั่วคราวอยู่'],
  [{ kind: 'playerStatus', status: 'ended' }, 'the player must have reached the end', 'วิดีโอต้องเล่นจบแล้ว'],
  [{ kind: 'playerPosition', compare: 'at', seconds: 30 }, 'the position must be at 0:30', 'ตำแหน่งต้องอยู่ที่ 0:30'],
  [{ kind: 'playerPosition', compare: 'atLeast', seconds: 30, within: 60 }, 'the position must be at least 0:30, within 60 s', 'ตำแหน่งต้องถึง 0:30 เป็นอย่างน้อย ภายใน 60 วินาที'],
  [{ kind: 'playerSkipped', seconds: 10 }, 'must skip by +10 s', 'ต้องข้ามไป +10 วินาที'],
  [{ kind: 'playerSkipped', seconds: -10 }, 'must skip by -10 s', 'ต้องข้ามไป -10 วินาที'],
  [{ kind: 'playerAudio', option: { name: 'English' } }, 'audio must be English', 'เสียงต้องเป็น English'],
  [{ kind: 'playerSubtitles', option: { name: 'French' } }, 'subtitles must be French', 'คำบรรยายต้องเป็น French'],
  [{ kind: 'playerSubtitles' }, 'subtitles must be off', 'คำบรรยายต้องปิดอยู่'],
  [{ kind: 'playerSubtitleText', text: 'Hello' }, 'a subtitle must contain "Hello"', 'คำบรรยายต้องมีคำว่า “Hello”'],
  [{ kind: 'playerPicture', compare: 'atLeast', number: 720 }, 'the picture must be at least 720 lines', 'ภาพต้องละเอียดอย่างน้อย 720 เส้น'],
  [{ kind: 'playerPicture', compare: 'atMost', number: 720 }, 'the picture must be at most 720 lines', 'ภาพต้องละเอียดไม่เกิน 720 เส้น'],
  [{ kind: 'playerLoads', compare: 'exactly', number: 3 }, 'stream loads must be exactly 3', 'ต้องโหลดสตรีม 3 ครั้งพอดี'],
  [{ kind: 'playerLoads', compare: 'atLeast', number: 3 }, 'stream loads must be at least 3', 'ต้องโหลดสตรีมอย่างน้อย 3 ครั้ง'],
  [{ kind: 'playerLoads', compare: 'atMost', number: 3 }, 'stream loads must be at most 3', 'ต้องโหลดสตรีมไม่เกิน 3 ครั้ง'],
  [{ kind: 'playerError', code: 404 }, 'the player must fail with error 404', 'วิดีโอต้อง error ด้วยรหัส 404'],
  [{ kind: 'playerError' }, 'the player must fail with an error', 'วิดีโอต้อง error'],
  [{ kind: 'playerNoErrors' }, 'the player must have no errors or stalls', 'วิดีโอต้องไม่ error และไม่สะดุด'],
]

test('checkSummary and checkLine of each player kind, in both languages', () => {
  assert.equal(new Set(PLAYER_TEXTS.map(([c]) => c.kind)).size, 10)
  for (const lang of ['en', 'th'] as Lang[]) {
    setLangSource(() => lang)
    try {
      for (const [check, en, th] of PLAYER_TEXTS) {
        const c = { id: '', ...check }
        const text = lang === 'en' ? en : th
        assert.equal(checkSummary(3, c.kind, { check: c }), `${lang === 'en' ? 'After step' : 'หลัง step'} #3 · ${text}`)
        assert.equal(checkSummary(LAUNCH_ID, c.kind, { check: c }), `${t('uitests.whenLaunch')} · ${text}`)
        assert.deepEqual(checkLine(c), { tag: t('uitests.tagPlayer'), text: text[0].toUpperCase() + text.slice(1) })
      }
    } finally {
      setLangSource(() => 'en')
    }
  }
})
