export type Json = null | boolean | number | string | Json[] | { [key: string]: Json }

const isContainer = (v: unknown): v is Json[] | { [key: string]: Json } => typeof v === 'object' && v !== null

/** Keys joined by "."; "." and "\" inside a key are escaped with "\". Array indexes are plain numbers. */
export const childPath = (path: string, key: string | number) =>
  (path === '' ? '' : path + '.') + String(key).replace(/[\\.]/g, '\\$&')

export function summary(value: Json): { kind: 'object' | 'array'; count: number } {
  return Array.isArray(value)
    ? { kind: 'array', count: value.length }
    : { kind: 'object', count: Object.keys(value as object).length }
}

export const lineCount = (value: Json) => JSON.stringify(value, null, 2).split('\n').length

const MAX_LINES = 40
const MAX_OPEN_DEPTH = 1

/** Paths of the non-empty containers at `depth` (root is 0) and below that start folded. */
function walk(value: Json, path: string, depth: number, out: Set<string>, fromDepth: number) {
  if (!isContainer(value)) return
  const children: [string | number, Json][] = Array.isArray(value) ? value.map((v, i) => [i, v]) : Object.entries(value)
  if (children.length === 0) return
  if (depth >= fromDepth) out.add(path)
  for (const [k, v] of children) walk(v, childPath(path, k), depth + 1, out, fromDepth)
}

/** Small values start fully open; larger ones keep the root and its children open and fold deeper groups. */
export function initialCollapsed(value: Json): Set<string> {
  const out = new Set<string>()
  if (lineCount(value) > MAX_LINES) walk(value, '', 0, out, MAX_OPEN_DEPTH + 1)
  return out
}

/** Every non-empty container below the root, for "Collapse all". */
export function allFoldable(value: Json): Set<string> {
  const out = new Set<string>()
  walk(value, '', 0, out, 1)
  return out
}
