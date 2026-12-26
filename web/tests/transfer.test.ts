import { test } from 'node:test'
import assert from 'node:assert/strict'
import { afterImport, attachmentName, importActions } from '../src/lib/transfer.ts'
import type { ImportPreview } from '../src/lib/types.ts'

test('attachmentName reads the UTF-8 name, here a Thai one', () => {
  const header = `attachment; filename="____.scout"; filename*=UTF-8''${encodeURIComponent('เปิดแอป 1.scout')}`
  assert.equal(attachmentName(header), 'เปิดแอป 1.scout')
})

test('attachmentName falls back when the header is missing or malformed', () => {
  assert.equal(attachmentName(null), 'test.scout')
  assert.equal(attachmentName('attachment; filename="a.scout"'), 'test.scout')
  assert.equal(attachmentName("attachment; filename*=UTF-8''%E0%A4%A.scout"), 'test.scout')
  assert.equal(attachmentName(null, 'report.html'), 'report.html')
})

test('importActions offers a copy or a replace only for a test that exists', () => {
  const preview = { token: 't' } as ImportPreview
  assert.deepEqual(importActions(preview), ['new'])
  assert.deepEqual(importActions({ ...preview, existing: { name: 'a', changedAt: 0 } }), ['copy', 'replace'])
})

test('afterImport opens, asks to select, or asks to install', () => {
  const installed = ['com.example.app', 'com.example.other']
  assert.equal(afterImport('com.example.app', 'com.example.app', installed), 'open')
  assert.equal(afterImport('com.example.app', 'com.example.app', []), 'open')
  assert.equal(afterImport('com.example.app', 'com.example.other', installed), 'select')
  assert.equal(afterImport('com.example.app', '', installed), 'select')
  assert.equal(afterImport('com.example.missing', 'com.example.app', installed), 'install')
  // A Simulator that is shut down, or none at all, lists no apps.
  assert.equal(afterImport('com.example.app', 'com.example.other', []), 'select')
  assert.equal(afterImport('com.example.app', '', []), 'select')
})
