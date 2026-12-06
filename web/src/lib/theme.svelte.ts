import { initialTheme } from './ui'

type Theme = 'light' | 'dark'

const KEY = 'scout.theme'

function readSaved(): string | null {
  try { return localStorage.getItem(KEY) } catch { return null }
}

const prefersDark = matchMedia('(prefers-color-scheme: dark)')
const saved = readSaved()
/** True once the user has picked a theme (now or in an earlier session); until then the theme follows the OS. */
let picked = saved === 'light' || saved === 'dark'
let value = $state<Theme>(initialTheme(saved, prefersDark.matches))
document.documentElement.dataset.theme = value

prefersDark.addEventListener('change', (e) => {
  if (picked) return
  value = e.matches ? 'dark' : 'light'
  document.documentElement.dataset.theme = value
})

export const theme = {
  get value(): Theme { return value },
  toggle() {
    picked = true
    value = value === 'dark' ? 'light' : 'dark'
    document.documentElement.dataset.theme = value
    try { localStorage.setItem(KEY, value) } catch { /* private mode: the choice lasts until reload */ }
  },
}
