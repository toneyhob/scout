import { test } from 'node:test'
import assert from 'node:assert/strict'
import { t } from '../src/lib/i18n.ts'
import { draftCheck, eventRows, formatTime, hasPlayer, parseTime, playerCheck, playerLine, storedVideo, videoError, videoReady } from '../src/lib/player.ts'
import type { PlayerEvent, PlayerSettings, PlayerState, StepScreen } from '../src/lib/types.ts'

const english = { name: 'English', language: 'en' }
const french = { name: 'French', language: 'fr' }

const state = (over: Partial<PlayerState> = {}): PlayerState => ({
  status: 'playing', position: 22.7, duration: 60, rate: 1, muted: false, audio: english, audioOptions: [english, french],
  subtitle: french, subtitleOptions: [english, french], subtitleText: 'Hello there', videoHeight: 720, stalls: 0, droppedFrames: 0,
  players: 1, tracksKnown: true, ...over,
})
const event = (kind: PlayerEvent['kind'], ts: number, over: Partial<PlayerEvent> = {}): PlayerEvent => ({ ts, player: 1, main: true, kind, ...over })
const answer = (ts: number, http: number): PlayerEvent => event('answer', ts, { player: 0, main: false, http, name: 'example.com/a.m3u8' })
const screen = (player?: PlayerState, playerEvents?: PlayerEvent[]): StepScreen => ({ snapshot: null, focused: null, requests: [], events: [], player, playerEvents })

test('hasPlayer needs a state, or an event that is not the server\'s answer', () => {
  assert.equal(hasPlayer(screen()), false)
  assert.equal(hasPlayer(screen(undefined, [answer(1, 404)])), false)
  assert.equal(hasPlayer(screen(undefined, [answer(1, 404), event('error', 2)])), true)
  assert.equal(hasPlayer(screen(state())), true)
})

test('draftCheck fills in what was recorded', () => {
  const s = screen(state(), [
    event('load', 1), event('jump', 2, { from: 5, to: 15.2 }), event('jump', 3, { from: 16, to: 25.9 }), event('load', 4),
    // A player that was never the main one does not count, as on the Host.
    event('load', 4, { player: 2, main: false }), event('jump', 5, { player: 2, main: false, from: 0, to: 50 }),
  ])
  assert.deepEqual(draftCheck('playerStatus', s), { status: 'playing' })
  assert.deepEqual(draftCheck('playerPosition', s), { compare: 'at', seconds: 22 })
  assert.deepEqual(draftCheck('playerSkipped', s), { seconds: 20 })
  assert.deepEqual(draftCheck('playerAudio', s), { option: english })
  assert.deepEqual(draftCheck('playerSubtitles', s), { option: french })
  assert.deepEqual(draftCheck('playerSubtitleText', s), { text: 'Hello there' })
  assert.deepEqual(draftCheck('playerPicture', s), { compare: 'atLeast', number: 720 })
  assert.deepEqual(draftCheck('playerLoads', s), { compare: 'exactly', number: 2 })
  assert.deepEqual(draftCheck('playerNoErrors', s), {})
})

test('draftCheck counts an event sent before its player became the main one', () => {
  const s = screen(undefined, [event('load', 1, { main: false }), event('state', 2, { status: 'playing' })])
  assert.deepEqual(draftCheck('playerLoads', s), { compare: 'exactly', number: 1 })
})

test('draftCheck takes the HTTP status of an error, else its code', () => {
  assert.deepEqual(draftCheck('playerError', screen(undefined, [event('error', 1, { code: -1100, http: 404 })])), { code: 404 })
  assert.deepEqual(draftCheck('playerError', screen(undefined, [event('error', 1, { code: -1100 })])), { code: -1100 })
  assert.deepEqual(draftCheck('playerError', screen(state())), { code: undefined })
})

test('draftCheck leaves out what the recording does not know', () => {
  const loading = screen(state({ status: 'loading', position: 0, audio: undefined, subtitle: undefined, subtitleText: undefined, videoHeight: undefined, tracksKnown: false }))
  assert.deepEqual(draftCheck('playerStatus', loading), { status: 'playing' })
  assert.equal(draftCheck('playerPosition', loading).seconds, undefined)
  assert.equal(draftCheck('playerSkipped', loading).seconds, undefined)
  assert.equal(draftCheck('playerSubtitleText', loading).text, '')
  assert.equal(draftCheck('playerPicture', loading).number, undefined)
})

test('subtitles off are expected only when the recording knows them; else nothing is chosen', () => {
  const off = draftCheck('playerSubtitles', screen(state({ subtitle: undefined })))
  assert.deepEqual(playerCheck('playerSubtitles', off), { id: '', kind: 'playerSubtitles' })
  const unknown = { subtitle: undefined, subtitleOptions: [] }
  for (const s of [
    screen(state({ ...unknown, tracksKnown: false })), screen(state({ ...unknown, tracksKnown: undefined, status: 'loading' })),
    screen(undefined, [event('load', 1)]),
  ]) {
    assert.equal(playerCheck('playerSubtitles', draftCheck('playerSubtitles', s)), null)
  }
})

test('playerCheck builds what the Host accepts, and nothing else', () => {
  assert.deepEqual(playerCheck('playerStatus', { status: 'paused', within: 60 }), { id: '', kind: 'playerStatus', status: 'paused', within: 60 })
  assert.deepEqual(playerCheck('playerPosition', { compare: 'at', seconds: 0 }), { id: '', kind: 'playerPosition', compare: 'at', seconds: 0 })
  assert.deepEqual(playerCheck('playerSubtitles', { option: null }), { id: '', kind: 'playerSubtitles' })
  assert.deepEqual(playerCheck('playerLoads', { compare: 'exactly', number: 0 }), { id: '', kind: 'playerLoads', compare: 'exactly', number: 0 })
  assert.deepEqual(playerCheck('playerError', { code: undefined }), { id: '', kind: 'playerError' })
  const refused: [Parameters<typeof playerCheck>[0], Parameters<typeof playerCheck>[1]][] = [
    ['playerPosition', { compare: 'at' }], ['playerPosition', { compare: 'at', seconds: -1 }],
    ['playerSkipped', {}], ['playerSkipped', { seconds: 0 }], ['playerAudio', {}], ['playerSubtitleText', { text: '' }],
    ['playerPicture', { compare: 'atLeast', number: 0 }], ['playerPicture', { compare: 'atLeast' }],
    ['playerLoads', { compare: 'exactly', number: -1 }], ['playerLoads', { compare: 'exactly', number: 1.5 }], ['playerError', { code: 1.5 }],
    ['playerNoErrors', { within: 0 }], ['playerNoErrors', { within: 601 }],
  ]
  for (const [kind, draft] of refused) assert.equal(playerCheck(kind, draft), null, `${kind} ${JSON.stringify(draft)}`)
})

test('parseTime', () => {
  const cases: [string, number | null][] = [
    ['1:02:03', 3723], ['0:30', 30], ['45', 45], ['-10', -10], ['+10', 10], [' 0:30 ', 30], ['-1:30', -90], ['75:00', 4500],
    ['abc', null], ['', null], ['1:75', null], ['1:60:00', null], ['1:5', null], ['1:2:3:4', null], ['-', null], ['1.5', null],
  ]
  for (const [text, want] of cases) assert.equal(parseTime(text), want, JSON.stringify(text))
})

test('formatTime', () => {
  assert.equal(formatTime(30), '0:30')
  assert.equal(formatTime(3723), '1:02:03')
  assert.equal(formatTime(22.9), '0:22')
  assert.equal(formatTime(-90), '-1:30')
  assert.equal(formatTime(-0.4), '0:00')
})

test('videoError agrees with the Host', () => {
  for (const url of ['https://example.com/a.m3u8', 'http://127.0.0.1:9000/a.m3u8', 'http://localhost/a.m3u8', 'http://LOCALHOST:9000/a.m3u8', 'http://me@localhost/a.m3u8', ' HTTPS://example.com/a.m3u8 ']) {
    assert.equal(videoError({ video: 'url', url }), null, url)
  }
  for (const url of ['http://example.com/a.m3u8', 'http://127.1/a.m3u8', 'http://0x7f000001/a.m3u8', 'file:///a.m3u8', 'https:///a.m3u8', 'a.m3u8', 'http://localhost.example.com/a.m3u8', 'http://localhost@example.com/a.m3u8', 'https://exa mple.com/a.m3u8']) {
    assert.equal(videoError({ video: 'url', url }), 'badUrl', url)
  }
  for (const url of ['', '  ', undefined]) assert.equal(videoError({ video: 'url', url }), 'needUrl')
  assert.equal(videoError({ video: 'scout', url: 'file:///a.m3u8' }), null)
})

test('videoReady also needs a whole number of failing loads', () => {
  assert.equal(videoReady({ video: 'app' }), true)
  assert.equal(videoReady({ video: 'url', url: '' }), false)
  assert.equal(videoReady({ video: 'app', fail: { status: 404 } }), true)
  assert.equal(videoReady({ video: 'app', fail: { status: 404, loads: 2 } }), true)
  for (const loads of [0, 1.5, NaN]) assert.equal(videoReady({ video: 'app', fail: { status: 404, loads } }), false, String(loads))
})

test('storedVideo stores nothing for the app\'s own video, and no URL that is not used', () => {
  assert.equal(storedVideo({ video: 'app', url: 'https://example.com/a.m3u8' }), undefined)
  assert.equal(storedVideo(undefined), undefined)
  assert.deepEqual(storedVideo({ video: 'scout', url: 'https://example.com/a.m3u8' }), { video: 'scout' })
  assert.deepEqual(storedVideo({ video: 'url', url: ' https://example.com/a.m3u8 ' }), { video: 'url', url: 'https://example.com/a.m3u8' })
  const failing: PlayerSettings = { video: 'app', fail: { status: 503, loads: 2 } }
  assert.deepEqual(storedVideo(failing), failing)
})

test('playerLine', () => {
  assert.equal(playerLine(state(), t), 'Playing 0:22 / 1:00 · Audio English · Subtitles French')
  assert.equal(playerLine(state({ duration: undefined, subtitle: undefined }), t), 'Playing 0:22 · Audio English · Subtitles off')
  assert.equal(playerLine(state({ status: 'paused', audio: undefined, audioOptions: [], subtitle: undefined, subtitleOptions: [], players: 2 }), t), 'Paused 0:22 / 1:00 · 2 players')
  assert.equal(playerLine(state({ status: 'loading', position: 0, tracksKnown: false }), t), 'Loading')
})

test('playerLine leaves audio out when there are no audio options', () => {
  assert.equal(playerLine(state({ audioOptions: [] }), t), 'Playing 0:22 / 1:00 · Subtitles French')
})

test('eventRows: loads carry their answer and how soon they played', () => {
  const rows = eventRows([
    event('load', 10), event('state', 10, { status: 'loading' }), answer(10.1, 404),
    event('load', 11.6), answer(11.7, 404),
    event('load', 12.9), answer(13, 200), event('state', 13.3, { status: 'playing' }),
  ], 10, t)
  assert.deepEqual(rows, [
    { at: '+0.0 s', text: 'Load 1 · 404' },
    { at: '+1.6 s', text: 'Load 2 · 404' },
    { at: '+2.9 s', text: 'Load 3 · playing after 0.4 s' },
  ])
})

test('eventRows: an answer without a load gets its own row, and so does every other event', () => {
  const rows = eventRows([
    answer(0.5, 503), event('load', 1, { player: 2, main: false }), event('jump', 2, { from: 10, to: 20 }), event('jump', 2.5, { from: 20, to: 10 }),
    event('audio', 3, { name: 'French' }), event('subtitle', 4), event('stall', 5), event('ended', 6), event('state', 6, { status: 'ended' }),
    event('error', 7, { code: -1100, http: 404, domain: 'NSURLErrorDomain', name: 'example.com/a.m3u8' }), event('state', 8, { status: 'paused' }),
  ], 0, t)
  assert.deepEqual(rows.map((r) => r.text), [
    'example.com/a.m3u8 answered 503', 'Another player: Load', 'Skipped +10 s, 0:10 → 0:20', 'Skipped -10 s, 0:20 → 0:10',
    'Audio French', 'Subtitles off', 'Stalled', 'Played to the end',
    'Error NSURLErrorDomain -1100 · HTTP 404 · example.com/a.m3u8', 'Paused',
  ])
})

test('eventRows: a load that did not play shows its answer, whatever it was', () => {
  const rows = eventRows([event('load', 0), answer(0.1, 200), event('error', 1, { code: -11800 }), event('load', 3)], 0, t)
  assert.deepEqual(rows.map((r) => r.text), ['Load 1 · 200', 'Error -11800', 'Load 2'])
})

test('eventRows: every row of a player the checks do not count says so, but not the server\'s', () => {
  const other = { player: 2, main: false }
  const rows = eventRows([
    event('load', 0), event('load', 1, other), answer(1.1, 200), event('state', 2, { ...other, status: 'playing' }),
    event('jump', 3, { ...other, from: 0, to: 10 }), event('audio', 4, { ...other, name: 'French' }), event('subtitle', 5, other),
    event('stall', 6, other), event('error', 7, { ...other, code: -1 }), event('ended', 8, other), answer(9, 503), event('stall', 10),
  ], 0, t)
  assert.deepEqual(rows.map((r) => r.text), [
    'Load 1 · 200', 'Another player: Load', 'Another player: Playing', 'Another player: Skipped +10 s, 0:00 → 0:10',
    'Another player: Audio French', 'Another player: Subtitles off', 'Another player: Stalled', 'Another player: Error -1',
    'Another player: Played to the end', 'example.com/a.m3u8 answered 503', 'Stalled',
  ])
})

test('eventRows: the only player of a step is not "another" one', () => {
  const only = { player: 2, main: false }
  const rows = eventRows([event('load', 0, only), answer(0.1, 404), event('error', 1, { ...only, code: -1 })], 0, t)
  assert.deepEqual(rows.map((r) => r.text), ['Load 1 · 404', 'Error -1'])
})

test('eventRows: without a time to count from, the first event with a row is the zero', () => {
  const rows = eventRows([event('state', 9, { status: 'loading' }), event('load', 10), event('stall', 12)], undefined, t)
  assert.deepEqual(rows.map((r) => r.at), ['+0.0 s', '+2.0 s'])
  assert.deepEqual(eventRows([], undefined, t), [])
})
