import { setLangSource, type Lang } from './i18n.ts'

const KEY = 'scout.lang'

function readSaved(): string | null {
  try { return localStorage.getItem(KEY) } catch { return null }
}

/** English unless the user picked Thai. */
let value = $state<Lang>(readSaved() === 'th' ? 'th' : 'en')
document.documentElement.lang = value
setLangSource(() => value)

export const lang = {
  get value(): Lang { return value },
  toggle() {
    value = value === 'en' ? 'th' : 'en'
    document.documentElement.lang = value
    try { localStorage.setItem(KEY, value) } catch { /* private mode: the choice lasts until reload */ }
  },
}
