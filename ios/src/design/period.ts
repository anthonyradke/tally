// Summary's spent card read by day, week, month or year, stepped back in time with its arrows: which dates a period
// covers, what to call it, and how it compares with the usual one (the periods just before it, inside the ledger).
// Pure, so it's tested on its own (test/period.test.ts).
import { addDays, fromISO, lastOfMonth, monthOf, toISO } from '@/lib/dates'

export type Period = 'D' | 'W' | 'M' | 'Y'
export const PERIODS: [Period, string][] = [['D', 'Day'], ['W', 'Week'], ['M', 'Month'], ['Y', 'Year']]
const UNIT: Record<Period, string> = { D: 'day', W: 'week', M: 'month', Y: 'year' }

/** A run of days, both ends included. */
export interface Span { start: string; end: string }

const addMonths = (iso: string, n: number) => { const d = fromISO(iso); return toISO(new Date(d.getFullYear(), d.getMonth() + n, 1)) }
const weekStart = (iso: string) => addDays(iso, -fromISO(iso).getDay()) // Sunday, as the week chart

/** The period `offset` steps from the one holding `today` (0 is now, -1 the one before). */
export function spanOf(period: Period, today: string, offset: number): Span {
  if (period === 'D') { const d = addDays(today, offset); return { start: d, end: d } }
  if (period === 'W') { const s = addDays(weekStart(today), offset * 7); return { start: s, end: addDays(s, 6) } }
  if (period === 'M') { const m = addMonths(monthOf(today), offset); return { start: m, end: lastOfMonth(m) } }
  const y = Number(today.slice(0, 4)) + offset
  return { start: `${y}-01-01`, end: `${y}-12-31` }
}

/** Whether there's an earlier period with anything of the ledger in it. */
export const hasEarlier = (period: Period, today: string, offset: number, ledgerStart: string) =>
  spanOf(period, today, offset).start > ledgerStart

const days = (a: string, z: string) => Math.round((fromISO(z).getTime() - fromISO(a).getTime()) / 86_400_000)
const md = (iso: string, o: Intl.DateTimeFormatOptions) => fromISO(iso).toLocaleDateString('en-US', o)

/** The card's title: "Spent Today", "Spent on Mon, Nov 24", "Spent This Week", "Spent Nov 16 – 22", "Spent in
 *  December", "Spent in November 2025", "Spent in 2026". */
export function spanTitle(period: Period, span: Span, offset: number, today: string, relative = true): string {
  const year = today.slice(0, 4)
  if (period === 'D') {
    if (relative && offset === 0) return 'Spent Today'
    if (relative && offset === -1) return 'Spent Yesterday'
    return `Spent on ${md(span.start, { weekday: 'short', month: 'short', day: 'numeric', ...(span.start.slice(0, 4) !== year ? { year: 'numeric' } : {}) })}`
  }
  if (period === 'W') {
    if (relative && offset === 0) return 'Spent This Week'
    if (relative && offset === -1) return 'Spent Last Week'
    const a = md(span.start, { month: 'short', day: 'numeric' })
    const z = span.start.slice(0, 7) === span.end.slice(0, 7) ? String(Number(span.end.slice(8))) : md(span.end, { month: 'short', day: 'numeric' })
    return `Spent ${a} – ${z}${span.end.slice(0, 4) !== year ? `, ${span.end.slice(0, 4)}` : ''}`
  }
  if (period === 'M') return `Spent in ${md(span.start, { month: 'long', ...(span.start.slice(0, 4) !== year ? { year: 'numeric' } : {}) })}`
  return `Spent in ${span.start.slice(0, 4)}`
}

/** The periods a usual one is the average of: up to 28 days, 4 weeks, 3 months or 2 years just before `span`, each
 *  wholly inside the ledger. A ledger's first month is often partial (a bank gives two years back from the day it's
 *  linked), so a month or year has to start on or after the ledger's first full month. */
export function earlier(period: Period, span: Span, ledgerStart: string): Span[] {
  const n = { D: 28, W: 4, M: 3, Y: 2 }[period]
  // Days and weeks just need to start inside the ledger; months and years, inside its first full month.
  const first = period === 'D' || period === 'W' || ledgerStart.slice(8) === '01' ? ledgerStart : addMonths(monthOf(ledgerStart), 1)
  const out: Span[] = []
  for (let k = 1; k <= n; k++) {
    const s = period === 'D' ? { start: addDays(span.start, -k), end: addDays(span.start, -k) }
      : period === 'W' ? { start: addDays(span.start, -7 * k), end: addDays(span.start, -7 * k + 6) }
        : period === 'M' ? { start: addMonths(span.start, -k), end: lastOfMonth(addMonths(span.start, -k)) }
          : { start: `${Number(span.start.slice(0, 4)) - k}-01-01`, end: `${Number(span.start.slice(0, 4)) - k}-12-31` }
    if (s.start >= first) out.push(s)
  }
  return out.reverse()
}

/** How far into `span` today is, 0–1 (1 for a period that's over). */
function progress(period: Period, span: Span, today: string): { gone: number; over: boolean } {
  if (today > span.end) return { gone: 1, over: true }
  if (today < span.start) return { gone: 0, over: false }
  return { gone: (days(span.start, today) + 1) / (days(span.start, span.end) + 1), over: period === 'D' }
}

/** Whether a day of an earlier period `s` is on or before the point today is at in its own: the same day of the
 *  week, of the month (all of it on a month's last day) or of the year. */
function byNow(period: Period, s: Span, date: string, today: string, cur: Span): boolean {
  if (period === 'M') {
    const d = Number(today.slice(8))
    return d === Number(lastOfMonth(today).slice(8)) || Number(date.slice(8)) <= d // on the last day, all of it
  }
  return days(s.start, date) <= days(cur.start, today)
}

export interface SpanPace {
  spent: number
  /** What a usual period came to by the same point, and in all; null with nothing earlier to go by. */
  usual: { byNow: number; whole: number } | null
  gone: number
  /** The period is over (or it's a day: a day has no "by now"). */
  over: boolean
}

/** A period's spending so far (posted entries up to today, refunds netted out) and the usual for it. `entries`: the
 *  spending rows from the earliest comparison period through the end of this one. */
export function spanPace(period: Period, span: Span, entries: { date: string; amount: number }[], today: string, ledgerStart: string): SpanPace {
  const inside = (s: Span, d: string) => d >= s.start && d <= s.end && d <= today
  const spent = entries.reduce((n, e) => n + (inside(span, e.date) ? e.amount : 0), 0)
  const { gone, over } = progress(period, span, today)
  const before = earlier(period, span, ledgerStart)
  if (!before.length) return { spent, usual: null, gone, over }
  let now = 0, whole = 0
  for (const s of before) {
    for (const e of entries) {
      if (!inside(s, e.date)) continue
      whole += e.amount
      if (over || byNow(period, s, e.date, today, span)) now += e.amount
    }
  }
  return { spent, gone, over, usual: { byNow: Math.round(now / before.length), whole: Math.round(whole / before.length) } }
}

/** The two lines beside the rings. */
export function paceLines(period: Period, sp: SpanPace, money: (c: number) => string): [string, string] {
  const unit = UNIT[period]
  if (!sp.usual || sp.usual.whole <= 0) return ['Nothing to compare yet', sp.over ? '' : `${Math.round(sp.gone * 100)}% of the ${unit} gone`]
  const u = sp.usual
  const first = sp.spent > u.whole ? `${money(sp.spent - u.whole)} over a usual ${unit}` : `${Math.round((sp.spent / u.whole) * 100)}% of a usual ${unit}`
  return [first, sp.over ? `Usually ${money(u.whole)} a ${unit}` : `Usually ${money(u.byNow)} by today`]
}

/** Where the comparison rows start: the first earlier period's start, or the period's own. */
export const fetchFrom = (period: Period, span: Span, ledgerStart: string) => earlier(period, span, ledgerStart)[0]?.start ?? span.start

/** The rings: outer, this period against a usual one; inner, where a usual one is by now (the share of the period
 *  gone, with nothing to go by). `ahead` once past the usual by now by a tenth, `over` past a whole usual period. */
export function ringsOf(sp: SpanPace): { outer: number; inner: number; state: 'ok' | 'ahead' | 'over' } {
  if (!sp.usual || sp.usual.whole <= 0) return { outer: 0, inner: sp.gone, state: 'ok' }
  const outer = sp.spent / sp.usual.whole
  const inner = Math.max(0, sp.usual.byNow) / sp.usual.whole
  return { outer, inner, state: outer >= 1 ? 'over' : outer > inner + 0.1 ? 'ahead' : 'ok' }
}
