import { test } from 'node:test'
import assert from 'node:assert/strict'
import { setLangSource, t, type Lang } from '../src/lib/i18n.ts'
import { messages } from '../src/lib/messages/index.ts'
import { testBadge } from '../src/lib/ui.ts'

test('English by default, Thai once the source says so', () => {
  assert.equal(t('common.passed'), 'Passed')
  let lang: Lang = 'th'
  setLangSource(() => lang)
  assert.equal(t('common.passed'), 'ผ่าน')
  assert.deepEqual(testBadge(undefined), { label: 'ยังไม่เล่น', tone: 'neutral' })
  lang = 'en'
  assert.equal(t('common.passed'), 'Passed')
  setLangSource(() => 'en')
})

test('t fills each {name} and leaves unknown ones', () => {
  assert.equal(t('common.nFailed', { n: 3 }), '3 failed')
  assert.equal(t('common.launchFailed'), "Couldn't open the app: {error}")
})

test('every message has text in both languages with the same placeholders', () => {
  const names = (s: string) => [...s.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort()
  for (const [key, m] of Object.entries(messages)) {
    assert.ok(m.en.trim() && m.th.trim(), `${key} is empty`)
    assert.deepEqual(names(m.en), names(m.th), `${key} placeholders differ`)
  }
})
