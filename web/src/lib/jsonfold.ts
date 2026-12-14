import { ensureSyntaxTree } from '@codemirror/language'
import type { EditorState } from '@codemirror/state'

export interface FoldRange { from: number; to: number }

/** A document of this many lines or fewer starts fully open. */
const MAX_OPEN_LINES = 40
/** Depth of the shallowest group a long document starts folded (root = 0). */
const FOLD_FROM_DEPTH = 2

/** The inside of every multi-line object or array at `minDepth` (root = 0) or deeper, outermost first. */
function ranges(state: EditorState, minDepth: number): FoldRange[] {
  const tree = ensureSyntaxTree(state, state.doc.length, 5000)
  if (!tree) return []
  const out: FoldRange[] = []
  let depth = -1
  tree.iterate({
    enter(node) {
      if (node.name !== 'Object' && node.name !== 'Array') return
      depth++
      const from = node.from + 1
      const to = node.to - 1
      if (depth >= minDepth && to > from && state.doc.lineAt(from).number !== state.doc.lineAt(to).number) out.push({ from, to })
    },
    leave(node) {
      if (node.name === 'Object' || node.name === 'Array') depth--
    },
  })
  return out
}

/** Short documents start open; longer ones fold every group from depth 2 down. */
export const initialFoldRanges = (state: EditorState) => (state.doc.lines > MAX_OPEN_LINES ? ranges(state, FOLD_FROM_DEPTH) : [])

/** Every group below the root, for "Collapse all". */
export const collapseAllRanges = (state: EditorState) => ranges(state, 1)
