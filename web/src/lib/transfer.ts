import type { ImportMode, ImportPreview } from './types'

/** The file name in an export's `Content-Disposition`; the Host puts the real one in `filename*`. */
export function attachmentName(header: string | null, fallback = 'test.scout'): string {
  const encoded = header?.match(/filename\*=UTF-8''([^;]+)/i)?.[1]
  try {
    if (encoded) return decodeURIComponent(encoded)
  } catch {}
  return fallback
}

/** Saves a file through the browser's own download. */
export function saveFile({ blob, name }: { blob: Blob; name: string }) {
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = name
  a.click()
  URL.revokeObjectURL(a.href)
}

/** How a previewed file may be installed. */
export function importActions(p: ImportPreview): ImportMode[] {
  return p.existing ? ['copy', 'replace'] : ['new']
}

/** What to do with an imported test of `bundleId`: show it, or say what stands in the way of seeing it.
 *  `installed` is empty when the Simulator is shut down, which says nothing about the app. */
export function afterImport(bundleId: string, selected: string, installed: string[]): 'open' | 'select' | 'install' {
  if (bundleId === selected) return 'open'
  return installed.length && !installed.includes(bundleId) ? 'install' : 'select'
}
