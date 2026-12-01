// Ask's work log: polls merged into the answer being written, the rows they make, the folded summary and the timer.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { AskEvent, AskJob } from '@/lib/api'
import { absorb, elapsed, liveWork, phase, stepTime, toolSymbol, workRows, workSummary } from '@/design/askWork'

const base: AskJob = { id: 'j1', conversation_id: 'c1', status: 'running', text: '', tool: null, proposals: [], error: null, message_id: null }
const tool = (id: string, seq: number, x: Partial<Extract<AskEvent, { kind: 'tool' }>> = {}): AskEvent =>
  ({ id, seq, kind: 'tool', name: 'search_entries', label: 'Searching entries', status: 'running', start_ms: seq * 100, end_ms: null, ...x })

test('polls merge by id: a changed tool replaces its row, new ones add rows', () => {
  const first = absorb(null, { ...base, events: [{ id: 'status', seq: 1, kind: 'status', status: 'running', at_ms: 0 }, tool('a', 2)], seq: 2, elapsed_ms: 1500 }, 10_000)
  assert.equal(first.startedAt, 8_500)
  assert.equal(first.seq, 2)
  assert.deepEqual(workRows(first.events).map((r) => [r.id, r.status]), [['a', 'running']])
  assert.equal(phase(first), 'tool')
  // Next poll (after=2): the first finished with its details, a second started.
  const next = absorb(first, { ...base, events: [tool('a', 3, { status: 'done', label: 'Searching entries · Pebble', start_ms: 200, end_ms: 650 }), tool('b', 4, { name: 'month_summary', label: 'Month summary · Oct 2026', start_ms: 700 })], seq: 4, elapsed_ms: 1800 }, 20_000)
  assert.equal(next.startedAt, 8_500) // worked out once, so the timer never jumps
  assert.equal(next.seq, 4)
  const rows = workRows(next.events)
  assert.deepEqual(rows.map((r) => [r.label, r.status, r.ms]), [['Searching entries · Pebble', 'done', 450], ['Month summary · Oct 2026', 'running', null]])
  // A poll with nothing new keeps everything; an old copy arriving late never replaces a newer one.
  const quiet = absorb(next, { ...base, text: 'You spent', events: [tool('a', 2)], seq: 4 })
  assert.equal(workRows(quiet.events)[0].status, 'done')
  assert.equal(quiet.text, 'You spent')
  // A different job starts over.
  assert.equal(absorb(next, { ...base, id: 'j2', events: [], seq: 0 }).events.length, 0)
})

test('what the answer is doing: thinking, a tool, then writing', () => {
  const j = absorb(null, { ...base, events: [] })
  assert.equal(phase(j), 'thinking')
  assert.equal(phase({ ...j, text: 'You' }), 'writing')
  assert.equal(phase({ ...j, events: [tool('a', 1, { status: 'done', end_ms: 300 })] }), 'thinking')
  // An older server sends no events at all.
  assert.deepEqual(absorb(null, base).events, [])
})

test('a finished answer folds into one line', () => {
  const t = (status: 'done' | 'error') => ({ name: 'search_entries', label: 'x', status, start_ms: 0, end_ms: 10 })
  assert.equal(workSummary({ tools: [t('done'), t('done'), t('done')], duration_ms: 4200 }), 'Used 3 tools · 4s')
  assert.equal(workSummary({ tools: [t('done')], duration_ms: 300 }), 'Used 1 tool · 1s')
  assert.equal(workSummary({ tools: [t('done'), t('error')], duration_ms: 65_000 }), 'Used 2 tools, 1 failed · 1m 05s')
  assert.equal(workSummary({ tools: [], duration_ms: 3000 }), null)
  assert.equal(workSummary(null), null)
  assert.equal(workSummary(undefined), null) // answers from before 4.8.0
  const j = absorb(null, { ...base, status: 'done', events: [tool('a', 1, { status: 'done', end_ms: 400 })], elapsed_ms: 2100 })
  assert.equal(workSummary(liveWork(j)), 'Used 1 tool · 2s')
})

test('times read like T3: the working timer and each step', () => {
  assert.deepEqual([0, 999, 12_400, 65_000, 3_725_000].map(elapsed), ['0s', '0s', '12s', '1m 05s', '1h 02m'])
  assert.deepEqual([null, 20, 450, 9_960, 12_000].map(stepTime), ['', '0.1s', '0.5s', '10.0s', '12s'])
  assert.equal(toolSymbol('month_summary'), 'calendar')
  assert.equal(toolSymbol('something_new'), 'wrench.and.screwdriver')
})
