// Summary's spent card by day, week, month or year: the dates, the titles, and the usual period to compare with.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { earlier, fetchFrom, hasEarlier, paceLines, ringsOf, spanOf, spanPace, spanTitle } from '@/design/period'

const today = '2026-12-10' // a Thursday

test('each period steps back from the one holding today', () => {
  assert.deepEqual(spanOf('D', today, 0), { start: '2026-12-10', end: '2026-12-10' })
  assert.deepEqual(spanOf('D', today, -10), { start: '2026-11-30', end: '2026-11-30' })
  assert.deepEqual(spanOf('W', today, 0), { start: '2026-12-06', end: '2026-12-12' })
  assert.deepEqual(spanOf('W', today, -1), { start: '2026-11-29', end: '2026-12-05' })
  assert.deepEqual(spanOf('M', today, -1), { start: '2026-11-01', end: '2026-11-30' })
  assert.deepEqual(spanOf('M', today, -12), { start: '2025-12-01', end: '2025-12-31' })
  assert.deepEqual(spanOf('Y', today, -1), { start: '2025-01-01', end: '2025-12-31' })
})

test('the arrow back stops at the ledger’s first period', () => {
  assert.equal(hasEarlier('M', today, 0, '2026-10-15'), true)
  assert.equal(hasEarlier('M', today, -2, '2026-10-15'), false) // October holds the start
  assert.equal(hasEarlier('Y', today, 0, '2024-11-03'), true)
  assert.equal(hasEarlier('Y', today, -2, '2024-11-03'), false)
})

test('titles read like Apple’s', () => {
  assert.equal(spanTitle('D', spanOf('D', today, 0), 0, today), 'Spent Today')
  assert.equal(spanTitle('D', spanOf('D', today, -1), -1, today), 'Spent Yesterday')
  assert.equal(spanTitle('D', spanOf('D', today, -3), -3, today), 'Spent on Mon, Dec 7')
  assert.equal(spanTitle('W', spanOf('W', today, -1), -1, today), 'Spent Last Week')
  assert.equal(spanTitle('W', spanOf('W', today, -2), -2, today), 'Spent Nov 22 – 28')
  assert.equal(spanTitle('W', { start: '2026-11-29', end: '2026-12-05' }, -9, today), 'Spent Nov 29 – Dec 5')
  assert.equal(spanTitle('M', spanOf('M', today, 0), 0, today), 'Spent in December')
  assert.equal(spanTitle('M', spanOf('M', today, -12), -12, today), 'Spent in December 2025')
  assert.equal(spanTitle('Y', spanOf('Y', today, 0), 0, today), 'Spent in 2026')
})

test('the usual period comes from whole periods inside the ledger', () => {
  const m = spanOf('M', today, 0)
  assert.deepEqual(earlier('M', m, '2026-08-01').map((s) => s.start), ['2026-09-01', '2026-10-01', '2026-11-01'])
  // A ledger begun mid-September: September is partial, so it doesn't count.
  assert.deepEqual(earlier('M', m, '2026-09-14').map((s) => s.start), ['2026-10-01', '2026-11-01'])
  assert.deepEqual(earlier('Y', spanOf('Y', today, 0), '2024-11-03').map((s) => s.start), ['2025-01-01'])
  assert.equal(earlier('D', spanOf('D', today, 0), '2026-01-01').length, 28)
  assert.equal(fetchFrom('W', spanOf('W', today, 0), '2026-01-01'), '2026-11-08')
  assert.equal(fetchFrom('M', m, '2026-12-01'), '2026-12-01') // nothing earlier: just the month
})

test('a month still going compares with earlier months by the same day', () => {
  const rows = [
    { date: '2026-09-01', amount: 150000 }, { date: '2026-09-20', amount: 50000 },
    { date: '2026-10-01', amount: 150000 }, { date: '2026-10-20', amount: 70000 },
    { date: '2026-11-01', amount: 150000 }, { date: '2026-11-05', amount: 3000 }, { date: '2026-11-20', amount: 60000 },
    { date: '2026-12-01', amount: 150000 }, { date: '2026-12-04', amount: 2500 }, { date: '2026-12-11', amount: 9999 }, // after today
  ]
  const sp = spanPace('M', spanOf('M', today, 0), rows, today, '2026-09-01')
  assert.equal(sp.spent, 152500)
  assert.deepEqual(sp.usual, { byNow: 151000, whole: 211000 })
  assert.equal(sp.over, false)
  assert.equal(ringsOf(sp).state, 'ok')
  assert.deepEqual(paceLines('M', sp, (c) => `$${c / 100}`), ['72% of a usual month', 'Usually $1510 by today'])
  // November, over: against whole usual months (September and October).
  const nov = spanPace('M', spanOf('M', today, -1), rows, today, '2026-09-01')
  assert.equal(nov.over, true)
  assert.deepEqual(nov.usual, { byNow: 210000, whole: 210000 })
  assert.equal(paceLines('M', nov, (c) => `$${c / 100}`)[1], 'Usually $2100 a month')
  assert.equal(ringsOf(nov).state, 'over')
})

test('a week compares by weekday, a day with the days before it', () => {
  const rows = [
    { date: '2026-11-29', amount: 1000 }, { date: '2026-12-03', amount: 5000 }, // last week: Sun, Thu
    { date: '2026-12-06', amount: 2000 }, { date: '2026-12-10', amount: 500 },
  ]
  const wk = spanPace('W', spanOf('W', today, 0), rows, today, '2026-11-29')
  assert.equal(wk.spent, 2500)
  assert.deepEqual(wk.usual, { byNow: 6000, whole: 6000 }) // Thursday counts: today is a Thursday
  const day = spanPace('D', spanOf('D', today, 0), rows, today, '2026-12-03')
  assert.equal(day.over, true)
  assert.equal(day.usual!.whole, Math.round(7000 / 7)) // Dec 3 – 9
  assert.deepEqual(paceLines('D', { spent: 0, usual: null, gone: 1, over: true }, String), ['Nothing to compare yet', ''])
})
