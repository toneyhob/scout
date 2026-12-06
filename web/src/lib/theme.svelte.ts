import { initialTheme } from './ui'

type Theme = 'light' | 'dark'

const KEY = 'scout.theme'

function readSaved(): string | null {
  try { return localStorage.getItem(KEY) } catch { return null }
}

let value = $state<Theme>(initialTheme(readSaved(), matchMedia('(prefers-color-scheme: dark)').matches))
document.documentElement.dataset.theme = value

export const theme = {
  get value(): Theme { return value },
  toggle() {
    value = value === 'dark' ? 'light' : 'dark'
    document.documentElement.dataset.theme = value
    try { localStorage.setItem(KEY, value) } catch { /* private mode: the choice lasts until reload */ }
  },
}
