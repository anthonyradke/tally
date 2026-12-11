import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { Category } from '@/lib/api'
import { cashFlow, dailyRows } from '@/design/daily'
import { monthCompare, dayBars, monthBars } from '@/design/trends'
import { signedScale } from '@/design/ui/chart'
import { spanOf, spanPace } from '@/design/period'
import type { MonthRow } from '@/lib/api'

const cats = new Map([[1, { type: 'Spending', active: false }], [2, { type: 'Money in' }], [3, { type: 'Transfer' }]]) as Map<number, Category>
const rows = dailyRows({
  '2026-01-02': { '1': 3300, '2': 100000 },
  '2026-02-01': { '1': 2500, '2': 5000, '3': 100 },
  '2026-02-05': { '1': -3500 },
  '2026-02-11': { '1': 7600 },
})
const today = '2026-02-07'

test('cash flow includes inactive categories, credits and income, excludes transfers and later dates', () => {
  const span = spanOf('M', today, 0)
  const { spending, ...amounts } = cashFlow(rows, cats, span, today)
  assert.deepEqual(amounts, { spent: -1000, income: 5000, left: 6000 })
  assert.equal(spanPace('M', span, spending, today, '2026-01-01').usual?.byNow, 3300)
  const chart = monthCompare(spending, today, '2026-01-01')
  assert.equal(chart.cur.at(-1), -1000)
  assert.equal(chart.prev?.at(-1), 3300)
  assert.equal(chart.cur.length, 7)
})

test('a past month has its own complete line and totals', () => {
  const span = spanOf('M', today, -1)
  const flow = cashFlow(rows, cats, span, today)
  const chart = monthCompare(flow.spending, span.end, '2026-01-01')
  assert.equal(chart.cur.length, 31)
  assert.equal(chart.cur.at(-1), 3300)
  assert.equal(chart.prev, null)
  assert.equal(flow.left, 96700)
})

test('negative days and months keep their signs through selection and scale on both sides of zero', () => {
  const month = '2026-02-01'
  const charges = rows.filter((r) => r.category_id === 1)
  assert.equal(dayBars(month, charges, today)[4].value, -3500)
  const map = new Map([[month, { spent: -1000 } as MonthRow]])
  assert.equal(monthBars(map, [month], (m) => m.spent, 'Y')[0].value, -1000)
  const both = signedScale([1000, -1000], 120)
  assert.equal(both.zero, 60)
  assert.equal(both.extent, 2000)
  assert.equal(signedScale([-3000], 120).zero, 0)
  assert.equal(signedScale([3000], 120).zero, 120)
})
