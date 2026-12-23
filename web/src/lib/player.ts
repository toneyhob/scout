import type { t } from './i18n.ts'
import type { MessageKey } from './messages/index.ts'
import type { Check, CheckKind, PlayerCheckKind, PlayerEvent, PlayerSettings, PlayerState, PlayerStatus, StepScreen } from './types'

export type Translate = typeof t

export const isPlayerKind = (k: CheckKind): k is PlayerCheckKind => k.startsWith('player')

/** Same rule as PlayerWindow.hadPlayer on the Host: an `answer` is the server's, so it does not show a player. */
export function hasPlayer(s: StepScreen): boolean {
  return s.player != null || (s.playerEvents ?? []).some((e) => e.kind !== 'answer')
}

/** Every player that was the main one at some time. The Host also knows it from samples, which a step does not keep. */
const mainPlayers = (events: PlayerEvent[]) => new Set(events.filter((e) => e.main).map((e) => e.player))

/** What a new check of this kind expects at first: what the recording did. A field it does not know stays out. */
export function draftCheck(kind: CheckKind, s: StepScreen): Partial<Check> {
  const p = s.player
  const events = s.playerEvents ?? []
  const main = mainPlayers(events)
  const counted = (k: PlayerEvent['kind']) => events.filter((e) => e.kind === k && main.has(e.player))
  switch (kind) {
    case 'playerStatus':
      return { status: p?.status === 'paused' || p?.status === 'ended' ? p.status : 'playing' }
    case 'playerPosition':
      return { compare: 'at', seconds: p && hasPosition(p) ? Math.max(0, Math.floor(p.position)) : undefined }
    case 'playerSkipped': {
      const sum = counted('jump').reduce((n, e) => n + (e.to ?? 0) - (e.from ?? 0), 0)
      return { seconds: Math.round(sum) || undefined }
    }
    case 'playerAudio':
      return { option: p?.audio }
    case 'playerSubtitles':
      return { option: p?.subtitle ?? (p && hasTracks(p) ? null : undefined) }
    case 'playerSubtitleText':
      return { text: p?.subtitleText ?? '' }
    case 'playerPicture':
      return { compare: 'atLeast', number: p?.videoHeight }
    case 'playerLoads':
      return { compare: 'exactly', number: counted('load').length }
    case 'playerError': {
      const e = counted('error').at(-1)
      return { code: e?.http ?? e?.code }
    }
    default:
      return {}
  }
}

export const withinOk = (within: number | null | undefined): boolean => within == null || (within >= 1 && within <= 600)

/** The check to send for a filled-in form, or null when the Host would refuse it (Check.validationError). */
export function playerCheck(kind: PlayerCheckKind, d: Partial<Check>): Check | null {
  const number = d.number ?? NaN
  const ok = withinOk(d.within) && {
    playerStatus: d.status != null,
    playerPosition: d.seconds != null && d.seconds >= 0,
    playerSkipped: !!d.seconds,
    playerAudio: d.option != null,
    playerSubtitles: d.option !== undefined,
    playerSubtitleText: !!d.text,
    playerPicture: Number.isSafeInteger(number) && number > 0,
    playerLoads: Number.isSafeInteger(number) && number >= 0,
    playerError: d.code == null || Number.isSafeInteger(d.code),
    playerNoErrors: true,
  }[kind]
  if (!ok) return null
  // An emptied number field holds null, and so do subtitles off.
  const given = Object.fromEntries(Object.entries(d).filter(([, v]) => v != null))
  return { ...given, id: '', kind }
}

/** Seconds from `1:02:03`, `0:30`, `45` or `-10`; null for anything else. */
export function parseTime(text: string): number | null {
  const m = /^([+-]?)(?:(?:(\d+):)?(\d+):)?(\d+)$/.exec(text.trim())
  if (!m) return null
  const [, sign, h, min, s] = m
  // Below the largest unit, two digits up to 59.
  const part = (x: string) => x.length === 2 && Number(x) < 60
  if ((min != null && !part(s)) || (h != null && !part(min))) return null
  const total = Number(h ?? 0) * 3600 + Number(min ?? 0) * 60 + Number(s)
  return sign === '-' && total ? -total : total
}

/** `0:30`, `1:02:03`; parts of a second are left out. */
export function formatTime(seconds: number): string {
  const s = Math.floor(Math.abs(seconds))
  const two = (n: number) => String(n).padStart(2, '0')
  const h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60
  return `${seconds < 0 && s ? '-' : ''}${h ? `${h}:${two(m)}` : m}:${two(s % 60)}`
}

/** `+10`, `-10`. */
export const signedSeconds = (seconds: number): string => `${seconds > 0 ? '+' : ''}${Math.round(seconds)}`

/** Why the custom URL cannot be used, by the Host's rule: https, or http on this Mac. */
export function videoError(p: PlayerSettings): 'needUrl' | 'badUrl' | null {
  if (p.video !== 'url') return null
  const url = p.url?.trim()
  if (!url) return 'needUrl'
  // Not only `new URL`: it reads `https:///a.m3u8` as host `a.m3u8`.
  const m = /^(https?):\/\/([^/?#\s]+)[^\s]*$/i.exec(url)
  if (!m || !URL.canParse(url)) return 'badUrl'
  // As typed: `new URL` reads `127.1` as 127.0.0.1, and the Host does not.
  const host = m[2].replace(/^.*@/, '').replace(/:\d*$/, '').toLowerCase()
  return m[1].toLowerCase() === 'https' || host === '127.0.0.1' || host === 'localhost' ? null : 'badUrl'
}

export const failLoadsOk = (p: PlayerSettings): boolean =>
  p.fail?.loads === undefined || (Number.isSafeInteger(p.fail.loads) && p.fail.loads >= 1)

export const videoReady = (p: PlayerSettings): boolean => !videoError(p) && failLoadsOk(p)

/** What the test stores for a choice: nothing for the app's own video, as in a test that never had one, and no URL
 *  that is not used. */
export function storedVideo(p: PlayerSettings | undefined): PlayerSettings | undefined {
  if (!p || (p.video === 'app' && !p.fail)) return undefined
  return { video: p.video, ...(p.video === 'url' && { url: p.url?.trim() }), ...(p.fail && { fail: { ...p.fail } }) }
}

/** Whether two choices would be stored the same. */
export const sameVideo = (a: PlayerSettings | undefined, b: PlayerSettings | undefined): boolean => {
  const key = (p: PlayerSettings | undefined) => {
    const s = storedVideo(p)
    return JSON.stringify([s?.video, s?.url, s?.fail?.status, String(s?.fail?.loads)])
  }
  return key(a) === key(b)
}

const VIDEO: Record<PlayerSettings['video'], MessageKey> = { app: 'uitests.videoApp', scout: 'uitests.videoScout', url: 'uitests.videoUrl' }

/** `SCOUT test video`, or `SCOUT test video, fails`. */
export function videoText(p: PlayerSettings | undefined, t: Translate): string {
  const choice = t(VIDEO[p?.video ?? 'app'])
  return p?.fail ? t('uitests.videoFails', { choice }) : choice
}

/** A player check as part of a sentence: `the position must be at 0:30`. */
export function playerCheckText(c: Check, t: Translate): string {
  const text = mustText(c, t)
  return c.within == null ? text : t('uitests.playerWithin', { check: text, s: c.within })
}

function mustText(c: Check, t: Translate): string {
  const n = c.number ?? 0
  switch (c.kind) {
    case 'playerStatus':
      return t(c.status === 'paused' ? 'uitests.playerMustPause' : c.status === 'ended' ? 'uitests.playerMustEnd' : 'uitests.playerMustPlay')
    case 'playerPosition':
      return t(c.compare === 'atLeast' ? 'uitests.playerMustReach' : 'uitests.playerMustBeAt', { time: formatTime(c.seconds ?? 0) })
    case 'playerSkipped': return t('uitests.playerMustSkip', { s: signedSeconds(c.seconds ?? 0) })
    case 'playerAudio': return t('uitests.playerMustAudio', { name: c.option?.name ?? '' })
    case 'playerSubtitles':
      return c.option ? t('uitests.playerMustSubtitles', { name: c.option.name }) : t('uitests.playerMustSubtitlesOff')
    case 'playerSubtitleText': return t('uitests.playerMustSubtitleText', { text: c.text ?? '' })
    case 'playerPicture': return t(c.compare === 'atMost' ? 'uitests.playerMustPictureMax' : 'uitests.playerMustPictureMin', { n })
    case 'playerLoads':
      return t(c.compare === 'atLeast' ? 'uitests.playerMustLoadMin' : c.compare === 'atMost' ? 'uitests.playerMustLoadMax' : 'uitests.playerMustLoad', { n })
    case 'playerError': return c.code == null ? t('uitests.playerMustFail') : t('uitests.playerMustFailCode', { code: c.code })
    case 'playerNoErrors': return t('uitests.playerMustNotFail')
    default: return ''
  }
}

const STATUS: Record<PlayerStatus, MessageKey> = {
  none: 'uitests.playerStatusNone',
  loading: 'uitests.playerStatusLoading',
  playing: 'uitests.playerStatusPlaying',
  paused: 'uitests.playerStatusPaused',
  buffering: 'uitests.playerStatusBuffering',
  ended: 'uitests.playerStatusEnded',
  failed: 'uitests.playerStatusFailed',
}

/** Until the item has loaded, `position` says nothing. */
const hasPosition = (s: PlayerState) => s.status !== 'loading' && s.status !== 'none'

/** Until the audio and subtitle lists are loaded, none of either means "not known". */
const hasTracks = (s: PlayerState) => s.status !== 'loading' && s.tracksKnown !== false

/** `Playing 0:22 / 1:00 · Audio English · Subtitles French`. */
export function playerLine(s: PlayerState, t: Translate): string {
  let head = t(STATUS[s.status])
  if (hasPosition(s)) head += ` ${formatTime(s.position)}${s.duration == null ? '' : ` / ${formatTime(s.duration)}`}`
  const parts = [head]
  if (hasTracks(s)) {
    if (s.audio && s.audioOptions.length) parts.push(t('uitests.playerLineAudio', { name: s.audio.name }))
    if (s.subtitle) parts.push(t('uitests.playerLineSubtitles', { name: s.subtitle.name }))
    else if (s.subtitleOptions.length) parts.push(t('uitests.playerLineSubtitlesOff'))
  }
  if (s.players > 1) parts.push(t('uitests.playerLinePlayers', { n: s.players }))
  return parts.join(' · ')
}

/** What the players did, with times counted from `from`, else from the first row. A load takes in the first answer to it and how soon it
 *  played; an answer that belongs to no load has its own row. Rows of a player the checks do not count say so, unless
 *  the step has only one player. */
export function eventRows(events: PlayerEvent[], from: number | undefined, t: Translate): { at: string; text: string }[] {
  const all = [...events].sort((a, b) => a.ts - b.ts)
  const players = new Set(all.filter((e) => e.kind !== 'answer').map((e) => e.player))
  const main = players.size === 1 ? players : mainPlayers(all)
  const used = new Set<PlayerEvent>()
  let loads = 0

  function loadText(e: PlayerEvent, i: number): string {
    if (!main.has(e.player)) return t('uitests.playerRowLoadOther')
    const next = all.findIndex((x, j) => j > i && x.kind === 'load' && main.has(x.player))
    const until = all.slice(i + 1, next < 0 ? undefined : next)
    const answer = until.find((x) => x.kind === 'answer' && !used.has(x) && (!x.name || !e.name || x.name === e.name))
    const playing = until.find((x) => x.kind === 'state' && x.status === 'playing' && x.player === e.player)
    const parts = [t('uitests.playerRowLoad', { n: ++loads })]
    if (answer) used.add(answer)
    // "Playing after" already says that a good answer came.
    if (answer?.http != null && (answer.http >= 400 || !playing)) parts.push(String(answer.http))
    if (playing) {
      used.add(playing)
      parts.push(t('uitests.playerRowPlaying', { s: (playing.ts - e.ts).toFixed(1) }))
    }
    return parts.join(' · ')
  }

  function text(e: PlayerEvent, i: number): string | null {
    switch (e.kind) {
      case 'load': return loadText(e, i)
      case 'answer': return t('uitests.playerRowAnswer', { name: e.name ?? '', status: e.http ?? '' })
      case 'jump': {
        const a = e.from ?? 0, b = e.to ?? 0
        return t('uitests.playerRowSkip', { s: signedSeconds(b - a), from: formatTime(a), to: formatTime(b) })
      }
      case 'audio': return t('uitests.playerLineAudio', { name: e.name ?? '' })
      case 'subtitle': return e.name ? t('uitests.playerLineSubtitles', { name: e.name }) : t('uitests.playerLineSubtitlesOff')
      case 'stall': return t('uitests.playerRowStall')
      case 'ended': return t('uitests.playerRowEnded')
      case 'error': {
        const code = [t('uitests.playerRowError'), e.domain, e.code].filter((x) => x != null).join(' ')
        return [code, e.http != null && `HTTP ${e.http}`, e.name].filter(Boolean).join(' · ')
      }
      case 'state': {
        const told = (kind: PlayerEvent['kind']) => all.some((x) => x.kind === kind && x.player === e.player)
        // Said by the load, `ended` and `error` rows.
        if (!e.status || e.status === 'loading' || (e.status === 'ended' && told('ended')) || (e.status === 'failed' && told('error'))) return null
        return t(STATUS[e.status])
      }
    }
  }

  const rows = all.flatMap((e, i) => {
    const line = used.has(e) ? null : text(e, i)
    if (line == null) return []
    const other = e.kind !== 'answer' && !main.has(e.player)
    return [{ ts: e.ts, text: other ? t('uitests.playerRowOther', { text: line }) : line }]
  })
  const zero = from ?? rows[0]?.ts ?? 0
  return rows.map(({ ts, text }) => {
    const at = ts - zero
    return { at: `${at < 0 ? '-' : '+'}${Math.abs(at).toFixed(1)} s`, text }
  })
}
