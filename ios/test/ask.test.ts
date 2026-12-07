// Ask: the answer's markdown, the thread with an answer still being written, what cards say, and failures.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { ApiError, type AskCard, type AskJob, type AskMessage } from '@/lib/api'
import { appliedText, askFailure, blocks, cardAction, cardFailure, entryLine, landed, plain, spans, thread, whenLabel } from '@/design/ask'
import { absorb } from '@/design/askWork'

const msg = (id: number, role: AskMessage['role'], text = ''): AskMessage => ({ id, role, text, error: null, created_at: '2026-11-30T10:00:00+00:00', proposals: [] })
const job = (x: Partial<AskJob> = {}) => absorb(null, { id: 'j1', conversation_id: 'c1', status: 'running', text: '', tool: null, proposals: [], error: null, message_id: null, ...x } as AskJob)
const card = (x: Partial<AskCard> = {}): AskCard => ({ id: 'p1', kind: 'names', title: 'Rename to Pebble Store', summary: '', detail: '9 entries', count: 9, entries: [], state: 'proposed', ...x })

test('inline markdown: bold, italic and code, the rest as typed', () => {
  assert.deepEqual(spans('You spent **$84.10** at *Pebble* on `Nov 12`.'), [
    { text: 'You spent ' }, { text: '$84.10', bold: true }, { text: ' at ' }, { text: 'Pebble', italic: true },
    { text: ' on ' }, { text: 'Nov 12', code: true }, { text: '.' }])
  assert.deepEqual(spans('2 * 3 = 6 and file_name_here'), [{ text: '2 * 3 = 6 and file_name_here' }])
  assert.deepEqual(spans('**unclosed'), [{ text: '**unclosed' }])
})

test('a backslash before a markdown character shows the character itself', () => {
  assert.deepEqual(spans('The bank wrote "SQ \\*TAQUERIA 0042" and \\*\\*not bold\\*\\*.'), [{ text: 'The bank wrote "SQ *TAQUERIA 0042" and **not bold**.' }])
  assert.deepEqual(spans('**AMZN Mktp\\*12** paid'), [{ text: 'AMZN Mktp*12', bold: true }, { text: ' paid' }])
  assert.deepEqual(spans('a \\_b\\_ c \\\\ d'), [{ text: 'a _b_ c \\ d' }])
})

test('blocks: paragraphs, lists and headings', () => {
  const b = blocks('## Dining\nYou spent $210.\nUp from last month.\n\n- **Pebble** · $84.10\n* Corner Cafe · $12.00\n1. First\n2) Second\n\n---\nDone.')
  assert.deepEqual(b.map((x) => [x.kind, x.bullet ?? x.number ?? null, x.spans.map((s) => s.text).join('')]), [
    ['p', null, 'Dining'], ['p', null, 'You spent $210.\nUp from last month.'], ['li', true, 'Pebble · $84.10'],
    ['li', true, 'Corner Cafe · $12.00'], ['li', 1, 'First'], ['li', 2, 'Second'], ['p', null, 'Done.']])
  assert.equal(b[0].spans[0].bold, true)
  assert.equal(plain('**A**\n\n- b'), 'A\nb')
  assert.deepEqual(blocks(''), [])
})

test('the thread shows the question just sent and the answer being written, once each', () => {
  const sent = msg(5, 'user', 'how much?')
  assert.deepEqual(thread([msg(1, 'user')], sent, job({ text: 'Look' })).map((i) => i.key), ['m1', 'm5', 'jj1'])
  // The server has the question now: it isn't drawn twice.
  assert.deepEqual(thread([msg(1, 'user'), sent], sent, job()).map((i) => i.key), ['m1', 'm5', 'jj1'])
  // The answer is stored: the live bubble goes.
  const done = job({ status: 'done', message_id: 6 })
  assert.deepEqual(thread([sent, msg(6, 'assistant', 'All of it.')], sent, done).map((i) => i.key), ['m5', 'm6'])
  assert.equal(landed(done, [sent]), false)
  assert.equal(landed(done, [sent, msg(6, 'assistant')]), true)
  assert.equal(landed(job(), [sent]), false)
  const failed = thread([], null, job({ status: 'error', error: 'Ask isn’t signed in on the server.' }))[0]
  assert.equal(failed.message.error, 'Ask isn’t signed in on the server.')
})

test('cards: button, state line and the notice after Apply', () => {
  assert.deepEqual(cardAction(card()), { label: 'Apply', done: null })
  assert.deepEqual(cardAction(card({ state: 'applied' })), { label: 'Undo', done: 'Applied' })
  assert.deepEqual(cardAction(card({ state: 'applied', kind: 'add' })), { label: 'Undo', done: 'Added' })
  assert.deepEqual(cardAction(card({ state: 'undone' })), { label: 'Apply Again', done: 'Undone' })
  assert.equal(appliedText(card(), 9), 'Renamed 9')
  assert.equal(appliedText(card({ title: 'Move to Dining' }), 3), 'Moved 3')
  assert.equal(appliedText(card({ title: 'Rename to Pebble and move to Dining' }), 2), 'Changed 2')
  const entry = { id: null, date: '2026-11-12', what: 'Coffee', category: 'Dining', type: 'Spending' as const, from: 'Card', to: null, amount: 4.5 }
  assert.equal(appliedText(card({ kind: 'add', entries: [entry] }), 1), 'Added Coffee')
  assert.deepEqual(cardAction(card({ state: 'applied', kind: 'answer' })), { label: 'Undo', done: 'Filed' })
  assert.deepEqual(cardAction(card({ state: 'applied', kind: 'accept' })), { label: 'Undo', done: 'Added' })
  assert.equal(appliedText(card({ kind: 'answer', entries: [entry] }), 1), 'Filed Coffee')
  assert.equal(appliedText(card({ kind: 'accept', entries: [entry] }), 4), 'Added 4')
  assert.equal(entryLine(entry), 'Nov 12 · Coffee · $4.50')
  assert.equal(entryLine({ ...entry, amount: -12 }), 'Nov 12 · Coffee · −$12.00')
})

test('failures: offline is never queued, the server’s reason otherwise', () => {
  assert.equal(askFailure(new TypeError('Network request failed')).offline, true)
  assert.equal(askFailure(new ApiError(502, ['x'])).offline, true)
  assert.deepEqual(askFailure(new ApiError(501, ['Ask isn’t set up on this server.'])), { text: 'Ask isn’t set up on this server.', offline: false })
  assert.match(askFailure(new ApiError(404, ['Not Found'])).text, /needs updating/)
  assert.equal(cardFailure(new ApiError(404, ['Those entries are gone. Pull to refresh.'])), 'Those entries are gone. Pull to refresh.')
  assert.equal(cardFailure(new TypeError('x')), 'Can’t reach Tally')
  assert.equal(cardFailure(new ApiError(500, ['boom']), true), 'Couldn’t undo it')
})

test('conversation dates read like Messages', () => {
  const now = new Date(2026, 10, 30, 15, 0)
  assert.match(whenLabel(new Date(2026, 10, 30, 9, 41).toISOString(), now), /^9:41\sAM$/)
  assert.equal(whenLabel(new Date(2026, 10, 29, 9).toISOString(), now), 'Yesterday')
  assert.equal(whenLabel(new Date(2026, 10, 26, 9).toISOString(), now), 'Thursday')
  assert.equal(whenLabel(new Date(2026, 10, 2, 9).toISOString(), now), 'Nov 2')
  assert.equal(whenLabel(new Date(2025, 10, 2, 9).toISOString(), now), 'Nov 2, 2025')
  assert.equal(whenLabel('nonsense', now), '')
})
