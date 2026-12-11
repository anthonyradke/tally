// One period owns the title, figure, comparison and chart. Scrubbing never changes the period's cash flow.
import { useMemo, useState } from 'react'
import { Pressable, View } from 'react-native'
import { addDays, fromISO } from '@/lib/dates'
import { formatCents } from '@/lib/money'
import type { DayAmount } from '../daily'
import { categoryLook } from '../look'
import { useLedger } from '../ledger'
import { PERIODS, ringsOf, spanPace, spanTitle, type Period, type Span } from '../period'
import { space, usePalette } from '../theme'
import { compareOn, monthCompare, weekDays } from '../trends'
import { MonthCompareChart } from './MonthCompareChart'
import { Rolling } from './Money'
import { Rings } from './Ring'
import { muted, paper, PeriodArrows, RangePicker, Statement } from './Statement'
import { Txt } from './Txt'
import { WeekChart } from './WeekChart'
import { signedScale } from './chart'

const short = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { month: 'short' })
const whole = (value: number) => formatCents(value, { cents: false })

export function Spending({ period, offset, span, rows, today, start, older, step, choose, openMonth, openDay }: {
  period: Period; offset: number; span: Span; rows: DayAmount[]; today: string; start: string
  older: boolean; step: (by: -1 | 1) => void; choose: (period: Period) => void; openMonth: (offset: number) => void; openDay: (offset: number) => void
}) {
  const p = usePalette()
  const { cat, today: phone } = useLedger()
  const key = period + span.start
  const [selection, setSelection] = useState<{ key: string; day: number | null }>()
  const pick = selection?.key === key ? selection.day : null
  const setPick = (day: number | null) => setSelection({ key, day })
  const pace = useMemo(() => spanPace(period, span, rows, today, start), [period, span, rows, today, start])
  const rings = ringsOf(pace)
  const usual = pace.usual
  const current = span.end < today ? span.end : today
  const month = useMemo(() => period === 'M' ? monthCompare(rows, current, start) : null, [period, rows, current, start])
  const single = period === 'D'
  const days = period === 'W' || single ? weekDays(single ? addDays(span.start, -6) : span.start, today,
    rows.map((e) => ({ ...e, key: p[categoryLook(cat.get(e.category_id)).hue] }))).map((d) => ({
      ...d, letter: 'SMTWTFS'[fromISO(d.date).getDay()], today: d.date === today, future: d.future || d.date < start,
      parts: d.parts.map((x) => ({ color: x.key, cents: x.cents })),
    })) : null
  const comparison = month && compareOn(month, pick ?? month.cur.length)
  const day = days && pick !== null ? days[pick] : null
  const prevOnly = comparison?.cur === null
  const amount = day?.total ?? comparison?.cur ?? comparison?.prev ?? pace.spent
  const title = day ? fromISO(day.date).toLocaleDateString('en-US', { weekday: 'long', day: 'numeric', month: 'short' })
    : month && pick ? `Through ${short(prevOnly ? month.prevMonth : month.month)} ${pick}`
      : spanTitle(period, span, offset, today, phone === today)
  const prev = month && !pick && current === span.end ? month.prev?.at(-1) : comparison?.prev
  const reference = prevOnly ? null : month ? prev : day ? null : usual?.byNow
  const diff = amount - (reference ?? 0)
  const through = Math.min(pick ?? month?.cur.length ?? 0, month?.prev?.length ?? 0)
  const vs = month ? short(month.prevMonth) + (pick || current !== span.end ? (through === 1 ? ' 1' : ` 1–${through}`) : '') : 'usual'
  const caption = prevOnly ? 'Previous month' : day ? 'Daily spending'
    : reference == null ? 'No earlier period to compare'
      : diff === 0 ? `Same as ${vs}` : `${formatCents(Math.abs(diff))} ${diff < 0 ? 'less' : 'more'} than ${vs}`
  const year = period === 'Y' ? Array<number>(12).fill(0) : []
  if (period === 'Y') for (const e of rows) if (e.date >= span.start && e.date <= current) year[Number(e.date.slice(5, 7)) - 1] += e.amount
  const scale = signedScale(year, 148)
  return (
    <Statement>
      <View style={{ gap: 2 }}>
        <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s }}>
          <Txt v="callout" weight="600" color={paper} style={{ flex: 1 }}>{title}</Txt>
          <PeriodArrows dark older={older} newer={offset < 0} step={(by) => { setPick(null); step(by) }} />
        </View>
        <Rolling statement cents={amount} color={paper} instant={pick !== null} />
        <Txt v="footnote" color={muted} num>{caption}</Txt>
      </View>
      {month && <MonthCompareChart key={key} data={month} day={pick} onDay={setPick} />}
      {days && <WeekChart days={days} picked={single ? 6 : pick}
        onPick={single ? (i) => { if (i !== null) openDay(offset + i - 6) } : setPick} height={132} />}
      {!!year.length && (
        <View style={{ flexDirection: 'row', gap: 5 }}>
          {year.map((total, i) => {
            const by = offset * 12 + i - fromISO(today).getMonth()
            const name = fromISO(span.start)
            name.setMonth(i)
            const before = name < fromISO(start.slice(0, 7) + '-01')
            const unavailable = by > 0 || before
            const height = Math.abs(total) / scale.extent * 148
            return (
              <Pressable key={i} disabled={unavailable} accessibilityRole="button" onPress={() => openMonth(by)}
                accessibilityLabel={name.toLocaleDateString('en-US', { month: 'long' }) + (unavailable ? before ? ', no history' : ', upcoming' : ', ' + formatCents(total))}
                style={{ flex: 1, height: 183, justifyContent: 'flex-end', alignItems: 'center', gap: space.s, opacity: unavailable ? 0.4 : 1 }}>
                {!unavailable && <View style={{ position: 'absolute', top: scale.zero - (total >= 0 ? Math.max(2, height) : 0),
                  height: Math.max(2, height), width: '78%', backgroundColor: total ? p.plot : muted, borderRadius: 5 }} />}
                <Txt v="caption" color={muted}>{'JFMAMJJASOND'[i]}</Txt>
              </Pressable>
            )
          })}
        </View>
      )}
      <RangePicker dark options={PERIODS} value={period} onChange={(next) => { if (next !== period || offset !== 0) { setPick(null); choose(next) } }} />
      {usual && usual.whole > 0 && (
        <View style={{ flexDirection: 'row', gap: 9, alignItems: 'center' }}>
          <Rings size={29} stroke={4} label={`Spent ${whole(pace.spent)}, usually ${whole(usual.byNow)}`}
            rings={[{ value: rings.outer, color: rings.state === 'ok' ? p.plot : '#FFB584' }, { value: rings.inner, color: '#959BFF' }]} />
          <Txt v="footnote" color={muted} style={{ flex: 1 }}>
            {pace.over ? `Usually ${whole(usual.whole)}` : `Usually ${whole(usual.byNow)} by now`}
            {!pace.over && `  ·  ${whole(usual.whole)} in total`}
          </Txt>
        </View>
      )}
    </Statement>
  )
}
