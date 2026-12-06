import { test } from 'node:test'
import assert from 'node:assert/strict'
import { highlightJson } from '../src/lib/format.ts'

test('highlightJson colours punctuation, keys, strings and literals without changing the text', () => {
  const text = '{\n  "a": "x<y",\n  "n": [1.5, true, null]\n}'
  assert.equal(highlightJson(text),
    '<span class="j-p">{</span>\n  <span class="j-key">"a"</span><span class="j-p">:</span> <span class="j-str">"x&lt;y"</span><span class="j-p">,</span>\n' +
    '  <span class="j-key">"n"</span><span class="j-p">:</span> <span class="j-p">[</span><span class="j-lit">1.5</span><span class="j-p">,</span> ' +
    '<span class="j-lit">true</span><span class="j-p">,</span> <span class="j-lit">null</span><span class="j-p">]</span>\n<span class="j-p">}</span>')
})

test('highlightJson leaves braces inside strings alone', () => {
  assert.equal(highlightJson('{"s":"{[:,]}"}'),
    '<span class="j-p">{</span><span class="j-key">"s"</span><span class="j-p">:</span><span class="j-str">"{[:,]}"</span><span class="j-p">}</span>')
})

test('highlightJson keeps text that is not JSON, or is too big, plain', () => {
  assert.equal(highlightJson('not <json>'), 'not &lt;json&gt;')
  const big = JSON.stringify({ a: 'x'.repeat(400 * 1024) })
  assert.equal(highlightJson(big), big)
})
