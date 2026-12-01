// The build's version and id on every request (src/lib/build.ts), for phone build reminders (app/app_seen.py).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { buildHeaders } from '@/lib/build'
import { authHeaders, useServer } from '@/lib/server'

test('the version and build id go out as headers', () => {
  assert.deepEqual(buildHeaders({ version: '4.9.0', extra: { buildId: '20261201T183012Z' } }),
    { 'X-Tally-App-Version': '4.9.0', 'X-Tally-Build': '20261201T183012Z' })
})

test('nothing is sent when either is missing or odd', () => {
  for (const c of [null, {}, { version: '4.9.0' }, { version: '4.9.0', extra: { buildId: 5 } },
    { version: 'dev', extra: { buildId: 'b1' } }, { version: '4.9.0', extra: { buildId: 'a b' } },
    { version: '4.9.0', extra: { buildId: 'x'.repeat(41) } }, { version: '4.9.0', extra: null }]) {
    assert.deepEqual(buildHeaders(c), {})
  }
})

test('every authenticated request carries them, with the token', () => {
  useServer.setState({ token: 'tok' })
  assert.deepEqual(authHeaders(), { 'X-Tally-App-Version': '1.2.3', 'X-Tally-Build': '20260101T000000Z', Authorization: 'Bearer tok' })
  useServer.setState({ token: '' })
  assert.deepEqual(authHeaders(), { 'X-Tally-App-Version': '1.2.3', 'X-Tally-Build': '20260101T000000Z' })
})

test('app.config stamps a build id the server accepts', async () => {
  const { createRequire } = await import('node:module')
  const load = createRequire(import.meta.url)
  const make = load('../app.config.js') as (x: { config: Record<string, unknown> }) => { extra: { buildId: string } }
  const id = make({ config: { plugins: [], extra: { keep: 1 } } }).extra.buildId
  assert.match(id, /^\d{8}T\d{6}Z$/)
  assert.deepEqual(make({ config: { plugins: [], extra: { keep: 1 } } }).extra, { keep: 1, buildId: id })
})
