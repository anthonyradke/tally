// The facts behind watching a month (app/story.tsx), back from 3.x: what went out and came in, where it went, the
// biggest day, the favorite place, the quiet days, how it compares with the month before and what it did to net
// worth. Pure, from the bootstrap's month rows and that month's entries (test/story.test.ts).
import type { Category, MonthRow, Txn } from '@/lib/api'
import { addDays, lastOfMonth } from '@/lib/dates'

export interface Story {
  month: string
  /** Still going: everything reads "so far", and comparisons stop at the same day of the month before. */
  going: boolean
  /** The last day counted: today in a month still going, else the month's last day. */
  through: string
  spent: number
  moneyIn: number
  purchases: number
  top: { c: Category; cents: number; share: number }[]
  /** The costliest day of everyday spending (bills aside: rent and the like would win every month). */
  biggestDay: { date: string; cents: number; rows: Txn[] } | null
  biggest: Txn | null
  favorite: { what: string; visits: number; cents: number } | null
  quiet: { days: number; of: number; streak: number }
  /** Spending against the month before, to the same day for a month still going; null without one. */
  vs: { now: number; before: number; prevMonth: string } | null
  movers: { up?: { c: Category; by: number }; down?: { c: Category; by: number } }
  worth: { change: number; values: number[] } | null
}

const BILL = /\b(rent|mortgage|bills?|utilit|insurance|loan|tuition|phone|internet)/i
const key = (what: string) => what.trim().toLowerCase().replace(/\s*#?\d{3,}.*$/, '').replace(/[^\p{L}\p{N}&' ]+/gu, ' ').replace(/\s+/g, ' ').trim()

/** `rows`: every entry from the start of the month before through the end of this one (any type). */
export function buildStory(months: MonthRow[], categories: Category[], month: string, rows: Txn[], today: string): Story | null {
  const i = months.findIndex((m) => m.month === month)
  if (i < 0 || month > today) return null
  const m = months[i], prev = i > 0 ? months[i - 1] : undefined
  const cat = new Map(categories.map((c) => [c.id, c]))
  const end = lastOfMonth(month)
  const going = today < end
  const through = going ? today : end
  const spendRow = (t: Txn) => cat.get(t.category_id)?.type === 'Spending'
  const mine = rows.filter((t) => t.date >= month && t.date <= through)
  const spending = mine.filter(spendRow)
  const spent = spending.reduce((n, t) => n + t.amount, 0)
  const moneyIn = mine.filter((t) => cat.get(t.category_id)?.type === 'Money in').reduce((n, t) => n + t.amount, 0)
  const purchases = spending.filter((t) => t.amount > 0).length

  const byCat = new Map<number, number>()
  for (const t of spending) byCat.set(t.category_id, (byCat.get(t.category_id) ?? 0) + t.amount)
  const top = [...byCat].filter(([, v]) => v > 0).sort((a, z) => z[1] - a[1]).slice(0, 3)
    .map(([id, cents]) => ({ c: cat.get(id)!, cents, share: spent > 0 ? cents / spent : 0 })).filter((x) => x.c)

  const isBill = (t: Txn) => t.recurring_id !== null || BILL.test(cat.get(t.category_id)?.name ?? '')
  const daily = new Map<string, Txn[]>()
  for (const t of spending) if (!isBill(t)) daily.set(t.date, [...(daily.get(t.date) ?? []), t])
  let biggestDay: Story['biggestDay'] = null
  for (const [date, list] of daily) {
    const cents = list.reduce((n, t) => n + t.amount, 0)
    if (cents > 0 && (!biggestDay || cents > biggestDay.cents)) biggestDay = { date, cents, rows: [...list].sort((a, z) => z.amount - a.amount).slice(0, 3) }
  }
  const biggest = spending.filter((t) => !isBill(t)).reduce<Txn | null>((x, t) => (!x || t.amount > x.amount ? t : x), null)

  const visits = new Map<string, { what: string; visits: number; cents: number }>()
  for (const t of spending) {
    if (t.amount <= 0 || isBill(t)) continue
    const k = key(t.what)
    if (!k) continue
    const v = visits.get(k) ?? { what: t.what, visits: 0, cents: 0 }
    visits.set(k, { what: v.what, visits: v.visits + 1, cents: v.cents + t.amount })
  }
  const favorite = [...visits.values()].filter((v) => v.visits >= 2).sort((a, z) => z.visits - a.visits || z.cents - a.cents)[0] ?? null

  const spentOn = new Set<string>()
  const perDay = new Map<string, number>()
  for (const t of spending) perDay.set(t.date, (perDay.get(t.date) ?? 0) + t.amount)
  let quietDays = 0, streak = 0, run = 0, of = 0
  for (let d = month; d <= through; d = addDays(d, 1)) {
    of++
    if ((perDay.get(d) ?? 0) <= 0) { quietDays++; run++; streak = Math.max(streak, run) } else { run = 0; spentOn.add(d) }
  }

  // The month before, to the same day while this one is still going (all of it, all of the categories looked down).
  const day = Number(through.slice(8))
  const before = prev ? rows.filter((t) => t.date >= prev.month && t.date < month && spendRow(t) && (!going || Number(t.date.slice(8)) <= day)) : []
  const vs = prev ? { now: spent, before: before.reduce((n, t) => n + t.amount, 0), prevMonth: prev.month } : null
  const prevBy = new Map<number, number>()
  for (const t of before) prevBy.set(t.category_id, (prevBy.get(t.category_id) ?? 0) + t.amount)
  const movers: Story['movers'] = {}
  if (prev) {
    for (const c of categories) {
      if (c.type !== 'Spending') continue
      const by = (byCat.get(c.id) ?? 0) - (prevBy.get(c.id) ?? 0)
      if (by > 0 && by > (movers.up?.by ?? 0)) movers.up = { c, by }
      if (by < 0 && by < (movers.down?.by ?? 0)) movers.down = { c, by }
    }
  }
  const worth = prev ? { change: m.net_worth - prev.net_worth, values: months.slice(Math.max(0, i - 11), i + 1).map((r) => r.net_worth) } : null

  return { month, going, through, spent, moneyIn, purchases, top, biggestDay, biggest, favorite, quiet: { days: quietDays, of, streak }, vs, movers, worth }
}
