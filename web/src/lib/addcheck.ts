import { describeTarget, eventText } from './format.ts'
import { t } from './i18n.ts'
import type { MessageKey } from './messages/index'
import { hasPlayer, isPlayerKind, playerCheckText } from './player.ts'
import { LAUNCH_ID, nodeGroup, type NodeGroup } from './ui.ts'
import type { AXNode, Check, CheckKind, CheckResult, PlayerCheckKind, Rect, RunRequest, StepScreen } from './types'

/** The "What to check" menu: on-screen kinds, then API and Firebase kinds, then player kinds. */
export const CHECK_MENU: { group: MessageKey; kinds: { kind: CheckKind; text: MessageKey }[] }[] = [
  {
    group: 'uitests.onScreen',
    kinds: [
      { kind: 'textIs', text: 'uitests.kindTextIs' },
      { kind: 'textContains', text: 'uitests.kindTextContains' },
      { kind: 'visible', text: 'uitests.kindVisible' },
      { kind: 'focusIs', text: 'uitests.kindFocusIs' },
    ],
  },
  {
    group: 'uitests.groupApi',
    kinds: [
      { kind: 'apiCalled', text: 'uitests.kindApiCalled' },
      { kind: 'noApiErrors', text: 'uitests.kindNoApiErrors' },
      { kind: 'eventSent', text: 'uitests.kindEventSent' },
      { kind: 'apiMatchesRecording', text: 'uitests.kindApiMatches' },
    ],
  },
  {
    group: 'uitests.groupPlayer',
    kinds: [
      { kind: 'playerStatus', text: 'uitests.kindPlayerStatus' },
      { kind: 'playerPosition', text: 'uitests.kindPlayerPosition' },
      { kind: 'playerSkipped', text: 'uitests.kindPlayerSkipped' },
      { kind: 'playerAudio', text: 'uitests.kindPlayerAudio' },
      { kind: 'playerSubtitles', text: 'uitests.kindPlayerSubtitles' },
      { kind: 'playerSubtitleText', text: 'uitests.kindPlayerSubtitleText' },
      { kind: 'playerPicture', text: 'uitests.kindPlayerPicture' },
      { kind: 'playerLoads', text: 'uitests.kindPlayerLoads' },
      { kind: 'playerError', text: 'uitests.kindPlayerError' },
      { kind: 'playerNoErrors', text: 'uitests.kindPlayerNoErrors' },
    ],
  },
]

export const isScreenKind = (k: CheckKind): boolean => CHECK_MENU[0].kinds.some((x) => x.kind === k)

/** Every kind on offer, with whether the step's data can support it. Player kinds are left out of a step without a player. */
export function kindsFor(screen: StepScreen): { kind: CheckKind; disabled: boolean }[] {
  const player = hasPlayer(screen)
  return CHECK_MENU.flatMap((g) => g.kinds).filter(({ kind }) => player || !isPlayerKind(kind)).map(({ kind }) => ({
    kind,
    disabled: isScreenKind(kind) ? !screen.snapshot
      : kind === 'apiCalled' ? !screen.requests.length
      : kind === 'eventSent' ? !screen.events.length
      : kind === 'playerAudio' ? !screen.player?.audioOptions.length
      : false,
  }))
}

/** Same rule as the Host's noApiErrors: any error counts, "cancelled" included. */
export const hasApiError = (r: RunRequest): boolean => (r.status ?? 0) >= 400 || r.error != null

export const textVerdict = (kind: 'textIs' | 'textContains', current: string, want: string): boolean =>
  kind === 'textIs' ? current === want : current.includes(want)

export const TVOS_SCREEN = { w: 1920, h: 1080 }

/** The frame as percent of the screenshot, padded by 4 points on each side and kept inside the image. */
export function highlightBox(frame: Rect, screen = TVOS_SCREEN): { left: number; top: number; width: number; height: number } {
  const pad = 4
  const clamp = (v: number) => Math.min(100, Math.max(0, v))
  const left = clamp(((frame.x - pad) / screen.w) * 100)
  const top = clamp(((frame.y - pad) / screen.h) * 100)
  const right = clamp(((frame.x + frame.w + pad) / screen.w) * 100)
  const bottom = clamp(((frame.y + frame.h + pad) / screen.h) * 100)
  return { left, top, width: right - left, height: bottom - top }
}

const ELEMENT_TYPE: Record<NodeGroup, MessageKey> = {
  button: 'uitests.elButton',
  link: 'uitests.elLink',
  heading: 'uitests.elHeading',
  text: 'uitests.elText',
  other: 'uitests.elOther',
}

/** `button "Watch now"`. */
export const elementWhat = (node: AXNode): string => `${t(ELEMENT_TYPE[nodeGroup(node.traits)])} "${node.label || node.value || ''}"`

const SUMMARY: Record<Exclude<CheckKind, PlayerCheckKind>, MessageKey> = {
  textIs: 'uitests.sumTextIs',
  textContains: 'uitests.sumTextContains',
  visible: 'uitests.sumVisible',
  focusIs: 'uitests.sumFocusIs',
  apiCalled: 'uitests.sumApiCalled',
  noApiErrors: 'uitests.sumNoApiErrors',
  eventSent: 'uitests.sumEventSent',
  apiMatchesRecording: 'uitests.sumApiMatches',
}

const SEP = ' · '

/** `n` is the step number, or `LAUNCH_ID` for the opening screen, whose summary swaps the step prefix (the text
 *  before the first ` · `) for its own; a template without one keeps all its text after the launch prefix.
 *  A player kind needs `check`. */
export function checkSummary(n: number | typeof LAUNCH_ID, kind: CheckKind, a: { what?: string; text?: string; api?: string; event?: string; check?: Check }): string {
  const s = t(isPlayerKind(kind) ? 'uitests.sumPlayer' : SUMMARY[kind], {
    check: a.check ? playerCheckText(a.check, t) : '',
    n: n === LAUNCH_ID ? 0 : n, what: a.what ?? '', text: a.text ?? '', api: a.api ?? '', event: a.event ?? '',
  })
  if (n !== LAUNCH_ID) return s
  const cut = s.indexOf(SEP)
  return t('uitests.whenLaunch') + SEP + (cut < 0 ? s : s.slice(cut + SEP.length))
}

const TAG: Record<Exclude<CheckKind, PlayerCheckKind>, MessageKey> = {
  textIs: 'uitests.tagText',
  textContains: 'uitests.tagText',
  visible: 'uitests.tagScreen',
  focusIs: 'uitests.tagFocus',
  apiCalled: 'uitests.tagApi',
  noApiErrors: 'uitests.tagApi',
  apiMatchesRecording: 'uitests.tagApi',
  eventSent: 'uitests.tagFirebase',
}

const capitalized = (s: string) => s.charAt(0).toUpperCase() + s.slice(1)

/** How a saved check reads in the step's check list: tag, sentence and the boxed required value. */
export function checkLine(c: Check): { tag: string; text: string; value?: string } {
  if (isPlayerKind(c.kind)) return { tag: t('uitests.tagPlayer'), text: capitalized(playerCheckText(c, t)) }
  const tag = t(TAG[c.kind])
  // A check on the focused element has no element when it was added without one; Check stores no element type.
  const what = describeTarget(c.element) || (c.onFocus ? t('uitests.focusedElement') : '')
  switch (c.kind) {
    case 'textIs': return { tag, text: t('uitests.lineTextIs', { what }), value: c.text ?? '' }
    case 'textContains': return { tag, text: t('uitests.lineTextContains', { what }), value: c.text ?? '' }
    case 'visible': return { tag, text: t('uitests.lineVisible', { what }) }
    case 'focusIs': return { tag, text: t('uitests.lineFocusIs', { what }) }
    case 'apiCalled': return { tag, text: t('uitests.lineApiCalled'), value: c.api ?? '' }
    case 'noApiErrors': return { tag, text: t('uitests.lineNoApiErrors') }
    case 'eventSent': return { tag, text: t('uitests.lineEventSent'), value: eventText(c.event ?? '', c.params) }
    case 'apiMatchesRecording': return { tag, text: t('uitests.lineApiMatches') }
    default: return { tag, text: '' }
  }
}

/** A failed check: what was expected and what was seen; `screen` picks "but the screen shows" over "but got". */
export const failLine = (c: Check, cr: CheckResult): { expected: string; actual: string; screen: boolean } => ({
  expected: cr.expected,
  actual: cr.actual,
  screen: isScreenKind(c.kind),
})
