import { useMemo } from 'react'
import { useQuery } from '@tanstack/react-query'
import { api, type Bootstrap } from '@/lib/api'
import { dailyRows, type DayAmount } from './daily'

// Older servers and saved bootstraps lack daily totals. Fetch just this window and cache
// the same fields as a daily amount, without merchant text or notes.
async function legacyRows(start: string, end: string): Promise<DayAmount[]> {
  const out: DayAmount[] = []
  for (;;) {
    const page = await api.transactions({ type: 'Spending,Money in', start, end, limit: 2000, offset: out.length })
    for (const { date, category_id, amount } of page.items) out.push({ date, category_id, amount })
    if (out.length >= page.total) return out
    if (!page.items.length) throw new Error('Incomplete history')
  }
}

export function useDaily(b: Bootstrap | undefined, start: string, end: string, enabled = true) {
  const days = b?.daily
  const fallback = useQuery({
    queryKey: ['transactions', 'daily', { start, end }],
    queryFn: () => legacyRows(start, end),
    enabled: enabled && !!b && !days,
  })
  const data = useMemo(() => days ? dailyRows(days) : fallback.data, [days, fallback.data])
  return { data, error: days ? null : fallback.error, dataUpdatedAt: fallback.dataUpdatedAt, refetch: fallback.refetch }
}
