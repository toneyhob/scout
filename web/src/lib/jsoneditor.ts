import { defaultKeymap, history, historyKeymap } from '@codemirror/commands'
import { json, jsonParseLinter } from '@codemirror/lang-json'
import { foldEffect, foldGutter, foldKeymap, HighlightStyle, syntaxHighlighting, unfoldAll } from '@codemirror/language'
import { linter } from '@codemirror/lint'
import { EditorState } from '@codemirror/state'
import { drawSelection, EditorView, highlightActiveLine, keymap } from '@codemirror/view'
import { tags } from '@lezer/highlight'
import { collapseAllRanges, initialFoldRanges, type FoldRange } from './jsonfold'

export interface JsonEditor {
  expandAll: () => void
  collapseAll: () => void
  destroy: () => void
}

// The same variables as the .j-* classes in app.css, so light and dark follow the page.
const highlight = HighlightStyle.define([
  { tag: tags.propertyName, color: 'var(--accent-fg)' },
  { tag: tags.string, color: 'var(--ok-fg)' },
  { tag: [tags.number, tags.bool, tags.null], color: 'var(--write-fg)' },
  { tag: [tags.punctuation, tags.separator, tags.squareBracket, tags.brace], color: 'var(--text-2)' },
])

const theme = EditorView.theme({
  '&': { color: 'var(--text-1)', backgroundColor: 'var(--surface)', fontSize: '12px', maxHeight: '60vh' },
  '&.cm-focused': { outline: 'none' },
  '.cm-scroller': { fontFamily: 'var(--mono)', lineHeight: '1.5', overflow: 'auto' },
  '.cm-content': { caretColor: 'var(--text-1)', padding: '8px 0' },
  '.cm-cursor': { borderLeftColor: 'var(--text-1)' },
  '.cm-activeLine': { backgroundColor: 'var(--bg-page)' },
  '.cm-gutters': { backgroundColor: 'var(--surface)', color: 'var(--text-3)', border: 'none' },
  '.cm-foldGutter span': { cursor: 'pointer', padding: '0 4px' },
  '&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground': { backgroundColor: 'var(--get-bg)' },
})

/** Mounts the editor in `parent`. `onchange` runs on every edit, never for the initial text. */
export function createJsonEditor(parent: HTMLElement, opts: { doc: string; readOnly: boolean; label: string; onchange: (text: string) => void }): JsonEditor {
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc: opts.doc,
      extensions: [
        json(),
        syntaxHighlighting(highlight),
        linter(jsonParseLinter()),
        foldGutter(),
        history(),
        drawSelection(),
        highlightActiveLine(),
        EditorView.lineWrapping,
        keymap.of([...defaultKeymap, ...historyKeymap, ...foldKeymap]),
        EditorState.readOnly.of(opts.readOnly),
        EditorView.editable.of(!opts.readOnly),
        EditorView.contentAttributes.of(opts.readOnly ? { 'aria-label': opts.label, tabindex: '0' } : { 'aria-label': opts.label }),
        theme,
        EditorView.updateListener.of((u) => { if (u.docChanged) opts.onchange(u.state.doc.toString()) }),
      ],
    }),
  })
  const fold = (ranges: FoldRange[]) => view.dispatch({ effects: ranges.map((r) => foldEffect.of(r)) })
  fold(initialFoldRanges(view.state))
  return {
    expandAll: () => unfoldAll(view),
    collapseAll: () => fold(collapseAllRanges(view.state)),
    destroy: () => view.destroy(),
  }
}
