// One category over time: its months as bars (six months, a year or everything, paged back by a swipe), the
// average of its full months, and its entries, newest first; picking a month narrows them to it. Opened from
// Insights, it starts on the month that was being read there.
import { useMemo, useState } from 'react'
import { ScrollView, View } from 'react-native'
import { Stack, useLocalSearchParams } from 'expo-router'
import type { MonthRow } from '@/lib/api'
import { fromISO, lastOfMonth, monthOf } from '@/lib/dates'
import { useLedger } from '@/design/ledger'
import { categoryLook } from '@/design/look'
import { space, usePalette } from '@/design/theme'
import { averaged, counted, locate, monthBars, monthName, rangeLabel, window, type Range } from '@/design/trends'
import { BarChart } from '@/design/ui/BarChart'
import { EntryList } from '@/design/ui/EntryList'
import { Card, Empty } from '@/design/ui/List'
import { loadGate } from '@/design/ui/LoadState'
import { Rolling } from '@/design/ui/Money'
import { PeriodArrows, RangePicker } from '@/design/ui/Statement'
import { useDaily } from '@/design/useDaily'
import { formatCents } from '@/lib/money'
import { Txt } from '@/design/ui/Txt'

type Span = Exclude<Range, 'M'>
const RANGES: [Span, string][] = [['6M', '6 months'], ['Y', 'Year'], ['All', 'All']]
const isSpan = (r: string | undefined): r is Span => r === '6M' || r === 'Y' || r === 'All'

export default function CategoryPage() {
  const params = useLocalSearchParams<{ id: string; month?: string; range?: string; offset?: string; day?: string }>()
  const cid = Number(params.id)
  const p = usePalette()
  const L = useLedger()
  const gate = loadGate(L.q)
  const c = L.cat.get(cid)
  const today = L.b?.today ?? L.today
  const current = monthOf(today)
  const [start] = useState(() => {
    const range: Span = isSpan(params.range) ? params.range : '6M'
    const at = params.month ? locate(current, params.month, range, L.b?.start ?? params.month) : null
    const offset = Number(params.offset)
    const valid = Number.isInteger(offset) && offset <= 0 && offset >= -(L.b?.months.length ?? 0)
    return { range, offset: at?.offset ?? (valid ? offset : 0), index: at?.index ?? null }
  })
  const [range, setRange] = useState<Span>(start.range)
  const [offset, setOffset] = useState(start.offset)
  const [picked, setPicked] = useState<number | null>(start.index)
  const [day, setDay] = useState(params.day && /^\d{4}-\d\d-\d\d$/.test(params.day) && params.day <= today && monthOf(params.day) === params.month ? params.day : undefined)
  const daily = useDaily(L.b, day ? monthOf(day) : current, day && lastOfMonth(day) < today ? lastOfMonth(day) : today, !!day)
  const days = loadGate(daily)
  const rows = useMemo(() => new Map((L.b?.months ?? []).map((m) => [m.month, m] as [string, MonthRow])), [L.b])
  if (gate.block) return <ScrollView contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: p.bg }}>{gate.block}</ScrollView>
  if (!c || !L.b) return <Empty symbol="questionmark.circle" title="Category Not Found" />
  const look = categoryLook(c)
  const win = window(L.b, current, range, offset)
  const value = (m: MonthRow) => m.by_category[String(cid)] ?? 0
  const bars = monthBars(rows, win.months, value, range, current)
  const live = counted(L.b, win.months, today)
  const span = averaged(L.b, win.months, today)
  const average = span.length ? span.reduce((n, m) => n + (rows.get(m) ? value(rows.get(m)!) : 0), 0) / span.length : 0
  // Only a month with something behind it can be picked: not one still to come or before the ledger.
  const month = picked !== null && live.includes(win.months[picked]) ? win.months[picked] : null

  const select = (i: number | null) => {
    setDay(undefined)
    setPicked(i !== null && live.includes(win.months[i]) ? i : null)
  }
  const page = (dir: -1 | 1) => {
    if (dir < 0 ? !win.older : !win.newer) return false
    select(null)
    setOffset(offset + dir)
    return true
  }
  const date = day ? fromISO(day).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' }) : null
  const dayTotal = daily.data?.reduce((n, x) => x.date === day && x.category_id === cid ? n + x.amount : n, 0)
  const header = (
    <View style={{ gap: space.l }}>
      {gate.note}
      <Card pad style={{ gap: space.l }}>
        <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.m }}>
          <View style={{ flex: 1, gap: 2 }}>
            <Txt v="subhead" tone="label2" weight="500">{month ? 'Total' : 'Monthly average'}</Txt>
            {day && dayTotal === undefined ? days.block : (
              <Rolling cents={day ? dayTotal! : month ? bars[picked!].value : Math.round(average)} v="largeTitle" instant={picked !== null} />
            )}
            <Txt v="footnote" tone="label2">{date ?? (month ? monthName(month) : rangeLabel(span.length ? span : win.months, range))}</Txt>
          </View>
          {range !== 'All' && <PeriodArrows older={win.older} newer={win.newer} step={page} />}
        </View>
        <BarChart bars={bars} color={p[look.hue]} average={average} selected={month ? picked : null}
          describe={(i) => monthName(bars[i].key) + ', ' + (bars[i].future ? 'upcoming' : formatCents(bars[i].value))}
          onSelect={select} onPage={page} />
        <RangePicker options={RANGES} value={range} onChange={(r) => { setRange(r); setOffset(0); select(null) }} />
      </Card>
    </View>
  )
  return (
    <>
      <Stack.Screen options={{ title: c.name }} />
      <EntryList header={header} aside={date ?? (month ? monthName(month).split(' ')[0] : undefined)}
        query={{ category: cid, start: day ?? month ?? win.months[0], end: day ?? lastOfMonth(month ?? win.months[win.months.length - 1]) }}
        scheduled={!day && (month === current || (!month && live.includes(current)))} />
    </>
  )
}
