// Watching a month: the facts its pages tell.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { buildStory } from '@/design/story'
import { cat, month, row } from './fixtures'

const cats = [cat(1, 'Money in', { name: 'Paycheck' }), cat(2, 'Spending', { name: 'Dining' }), cat(3, 'Spending', { name: 'Rent' }), cat(4, 'Spending', { name: 'Groceries' })]
const months = [month('2026-10-01', { net_worth: 100000 }), month('2026-11-01', { net_worth: 130000 })]
const rows = [
  row('2026-10-03', 2000, { category_id: 2, what: 'Cafe' }),
  row('2026-10-25', 9000, { category_id: 4, what: 'Market' }),
  row('2026-11-01', 140000, { category_id: 3, what: 'Rent' }),
  row('2026-11-01', 200000, { category_id: 1, what: 'Acme', from_id: null, to_id: 1 }),
  row('2026-11-02', 1200, { category_id: 2, what: 'Cafe #1234' }),
  row('2026-11-09', 1400, { category_id: 2, what: 'Cafe' }),
  row('2026-11-09', 8000, { category_id: 4, what: 'Market' }),
  row('2026-11-20', -500, { category_id: 4, what: 'Market' }), // a refund
]

test('a finished month: totals, where it went, its biggest day with bills aside, the regular', () => {
  const s = buildStory(months, cats, '2026-11-01', rows, '2026-12-05')!
  assert.equal(s.going, false)
  assert.equal(s.spent, 140000 + 1200 + 1400 + 8000 - 500)
  assert.equal(s.moneyIn, 200000)
  assert.equal(s.purchases, 4)
  assert.deepEqual(s.top.map((x) => x.c.name), ['Rent', 'Groceries', 'Dining'])
  assert.equal(s.biggestDay!.date, '2026-11-09') // the rent day costs most, but rent is a bill
  assert.equal(s.biggestDay!.cents, 9400)
  assert.deepEqual(s.favorite, { what: 'Cafe #1234', visits: 2, cents: 2600 })
  assert.equal(s.quiet.of, 30)
  assert.equal(s.quiet.days, 27) // spent on the 1st, 2nd and 9th; the 20th netted below zero
  assert.equal(s.vs!.before, 11000)
  assert.equal(s.movers.up!.c.name, 'Rent')
  assert.equal(s.worth!.change, 30000)
})

test('a month still going stops at today and compares with the month before by the same day', () => {
  const s = buildStory(months, cats, '2026-11-01', rows, '2026-11-05')!
  assert.equal(s.going, true)
  assert.equal(s.through, '2026-11-05')
  assert.equal(s.spent, 141200)
  assert.equal(s.vs!.before, 2000) // October 1–5 only
  assert.equal(s.quiet.of, 5)
  assert.equal(buildStory(months, cats, '2026-12-01', rows, '2026-11-05'), null)
})
