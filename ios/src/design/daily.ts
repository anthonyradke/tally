import type { Bootstrap, Category, Txn } from '@/lib/api'
import type { Span } from './period'

export type DayAmount = Pick<Txn, 'date' | 'category_id' | 'amount'>

/** Keep dates as ledger dates. A refund contributes negative spending, never income. */
export function dailyRows(days: NonNullable<Bootstrap['daily']>): DayAmount[] {
  return Object.entries(days).flatMap(([date, sums]) =>
    Object.entries(sums).map(([id, amount]) => ({ date, category_id: Number(id), amount })))
}

export function cashFlow(rows: DayAmount[], categories: Map<number, Category>, span: Span, today: string) {
  let income = 0, spent = 0
  const spending: DayAmount[] = []
  for (const row of rows) {
    if (row.date > today || row.date > span.end) continue
    const kind = categories.get(row.category_id)?.type
    if (kind === 'Spending') {
      spending.push(row)
      if (row.date >= span.start) spent += row.amount
    } else if (kind === 'Money in' && row.date >= span.start) income += row.amount
  }
  return { spending, income, spent, left: income - spent }
}
