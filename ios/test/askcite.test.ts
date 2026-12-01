// "Ask about this": citations as chips show them, the cap, the hand-off to Ask, the conversation a citation offers to
// continue, and select mode's choosing.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { Txn } from '@/lib/api'
import {
  addCites, CITE_MAX, citeDetail, citeFrom, citeOf, citePlaceholder, citeSpoken, citeStarters, endSelect, forgetConversation,
  handOff, recentConversation, RECENT_MS, sawConversation, startSelect, takeHandoff, toggled, toggleSelect, useSelect, type Cite,
} from '@/design/askCite'

const row = (id: number, x: Partial<Txn> = {}): Txn => ({ id, date: '2026-11-12', what: 'Pebble Store', category_id: 1, from_id: 2, to_id: null,
  amount: 8410, note: '', tags: [], split_group: null, receipt: null, recurring_id: null, ...x })
const cite = (id: number): Cite => citeOf(row(id), 'Spending', 'Dining')

test('a row becomes a citation in dollars, and reads like a card line', () => {
  const c = citeOf(row(7), 'Spending', 'Dining')
  assert.deepEqual(c, { id: 7, date: '2026-11-12', what: 'Pebble Store', amount: 84.1, type: 'Spending', category: 'Dining' })
  assert.equal(citeDetail(c), 'Nov 12 · $84.10')
  assert.equal(citeSpoken(c), 'Pebble Store, November 12, $84.10')
  // Money in and refunds carry a +; a nameless entry falls back to its category.
  assert.equal(citeDetail(citeOf(row(8, { amount: 250000 }), 'Money in')), 'Nov 12 · +$2,500.00')
  assert.equal(citeDetail(citeOf(row(9, { amount: -1299 }), 'Spending')), 'Nov 12 · +$12.99')
  assert.equal(citeSpoken(citeOf(row(10, { what: '' }), 'Spending', 'Groceries')), 'Groceries, November 12, $84.10')
})

test('a stored citation from the server becomes a chip; one without an id is left out', () => {
  assert.deepEqual(citeFrom({ id: 3, date: '2026-11-01', what: 'Corner Cafe', category: 'Dining', type: 'Spending', from: 'Card', to: null, amount: 4.5 }),
    { id: 3, date: '2026-11-01', what: 'Corner Cafe', amount: 4.5, type: 'Spending', category: 'Dining' })
  assert.equal(citeFrom({ id: null, date: '2026-11-01', what: 'x', category: 'Dining', type: 'Spending', from: null, to: null, amount: 1 }), null)
})

test('citations: repeats dropped, order kept, at most CITE_MAX', () => {
  const r = addCites([cite(1), cite(2)], [cite(2), cite(3), cite(3)])
  assert.deepEqual(r.cites.map((c) => c.id), [1, 2, 3])
  assert.equal(r.dropped, 0)
  const many = Array.from({ length: 25 }, (_, i) => cite(i + 1))
  const capped = addCites([], many)
  assert.equal(capped.cites.length, CITE_MAX)
  assert.equal(capped.dropped, 5)
  assert.equal(CITE_MAX, 20)
})

test('the composer and the new-question page change with what is attached', () => {
  assert.equal(citePlaceholder(0), 'Ask about your money')
  assert.equal(citePlaceholder(1), 'Ask about this entry')
  assert.equal(citePlaceholder(4), 'Ask about these 4 entries')
  assert.equal(citeStarters(1)[0], 'What is this charge?')
  assert.equal(citeStarters(3)[0], 'What are these?')
})

test('the hand-off is taken once, capped', () => {
  handOff(Array.from({ length: 22 }, (_, i) => cite(i + 1)))
  assert.equal(takeHandoff().length, CITE_MAX)
  assert.deepEqual(takeHandoff(), [])
})

test('the conversation looked at last is offered for a while, and not once deleted', () => {
  const t0 = 1_000_000
  sawConversation('c1', 'Dining in November', t0)
  assert.deepEqual(recentConversation(t0 + 60_000), { id: 'c1', title: 'Dining in November' })
  assert.equal(recentConversation(t0 + RECENT_MS + 1), null)
  sawConversation('c2', 'Groceries', t0)
  forgetConversation('c1') // another one: kept
  assert.equal(recentConversation(t0)?.id, 'c2')
  forgetConversation('c2')
  assert.equal(recentConversation(t0), null)
})

test('select mode: choose, let go, stop at the cap, and only on its own page', () => {
  assert.deepEqual(toggled([row(1)], row(1)).rows, [])
  const full = Array.from({ length: CITE_MAX }, (_, i) => row(i + 1))
  assert.equal(toggled(full, row(99)).result, 'full')
  assert.equal(toggled(full, row(3)).result, 'removed')

  startSelect('activity', row(1))
  assert.equal(toggleSelect('activity', row(2)), 'added')
  assert.equal(toggleSelect('activity', row(1)), 'removed')
  assert.equal(toggleSelect('account-5', row(3)), 'full') // another page isn't selecting
  assert.deepEqual(useSelect.getState().rows.map((t) => t.id), [2])
  endSelect('account-5') // leaving another page leaves this one selecting
  assert.equal(useSelect.getState().scope, 'activity')
  endSelect('activity')
  assert.deepEqual(useSelect.getState(), { scope: null, rows: [] })
})
