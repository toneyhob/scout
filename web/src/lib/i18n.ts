import { messages, type MessageKey } from './messages/index.ts'

export type Lang = 'en' | 'th'

let current: () => Lang = () => 'en'

/** Where t() reads the language. lang.svelte.ts points it at its rune, so text in templates and $derived
 *  follows a switch; plain modules and the node tests keep the English default. */
export function setLangSource(get: () => Lang) {
  current = get
}

/** The text of `key` in the current language, with each `{name}` replaced from `vars`. */
export function t(key: MessageKey, vars?: Record<string, string | number>): string {
  const text = messages[key][current()]
  return vars ? text.replace(/\{(\w+)\}/g, (m, k: string) => (k in vars ? String(vars[k]) : m)) : text
}
