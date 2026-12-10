import { test } from 'node:test'
import assert from 'node:assert/strict'
import { CHECK_MENU, checkLine, checkSummary, elementWhat, failLine, hasApiError, highlightBox, kindsFor, textVerdict } from '../src/lib/addcheck.ts'
import { LAUNCH_ID, TRAIT_BUTTON } from '../src/lib/ui.ts'
import { setLangSource, t, type Lang } from '../src/lib/i18n.ts'
import type { Check, CheckResult, StepScreen } from '../src/lib/types.ts'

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
