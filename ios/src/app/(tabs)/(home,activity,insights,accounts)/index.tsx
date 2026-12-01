// Summary: what a day, week, month or year has cost against a usual one (this month by default; the arrows step back
// through earlier ones, and a month can be watched as a story), then pages of charts (this month against last month
// day by day, the week day by day), what just happened, and anything from the bank.
import { useMemo, useState } from 'react'
import { RefreshControl, View } from 'react-native'
import Animated, { FadeIn, FadeOut } from 'react-native-reanimated'
import { router } from 'expo-router'
import { useQuery } from '@tanstack/react-query'
import { api } from '@/lib/api'
import { useBank } from '@/lib/bank'
import { useTransactions } from '@/lib/data'
import { addDays, fromISO, monthOf } from '@/lib/dates'
import { formatCents } from '@/lib/money'
import { useRefresh } from '@/design/feed'
import { useLedger } from '@/design/ledger'
import { categoryLook } from '@/design/look'
import { onPhone, SETTLE } from '@/design/motion'
import { space, usePalette } from '@/design/theme'
import { fetchFrom, hasEarlier, paceLines, PERIODS, ringsOf, spanOf, spanPace, spanTitle, type Period } from '@/design/period'
import { addMonths, monthCompare, weekDays } from '@/design/trends'
import { Card, Empty, Row, Section, Tile } from '@/design/ui/List'
import { loadGate } from '@/design/ui/LoadState'
import { Rolling } from '@/design/ui/Money'
import { MonthCompareChart } from '@/design/ui/MonthCompareChart'
import { Segmented } from '@/design/ui/native/Segmented'
import { Pager } from '@/design/ui/Pager'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { WatchButton } from '@/design/ui/WatchButton'
import { Rings } from '@/design/ui/Ring'
import { PageTitle, TAB_TOOLBAR, TickerBar, TOP_SPACE, useTabScroll } from '@/design/ui/TopBar'
import { Txt } from '@/design/ui/Txt'
import { TxnRow } from '@/design/ui/TxnRow'
import { WeekChart, type Day } from '@/design/ui/WeekChart'

const weekday = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { weekday: 'long' })
const monthDay = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { month: 'short', day: 'numeric' })
/** "Nov 22 – 28", or "Nov 29 – Dec 5" across a month's end. */
const span = (a: string, z: string) => (a.slice(0, 7) === z.slice(0, 7) ? `${monthDay(a)} – ${Number(z.slice(8))}` : `${monthDay(a)} – ${monthDay(z)}`)
const whole = (c: number) => formatCents(c, { cents: false })

export default function Summary() {
  const p = usePalette()
  const L = useLedger()
  const gate = loadGate(L.q)
  const bank = useBank().data
  const recent = useQuery({ queryKey: ['bank', 'recent'], queryFn: () => api.bank.recent(7), enabled: !!bank })
  const { refreshing, refresh } = useRefresh()
  const scroll = useTabScroll('Summary')
  const [picked, setPicked] = useState<number | null>(null)

  // The week so far: posted spending only, refunds netted out as the month's figure nets them.
  const start = addDays(L.today, -fromISO(L.today).getDay())
  const week = useTransactions({ type: 'Spending', start, end: L.today, limit: 500 })
  const latest = useTransactions({ end: L.today, sort: 'date', dir: 'desc', limit: 6 })
  const days: Day[] = useMemo(() => {
    const entries = (week.data?.items ?? []).map((t) => ({ date: t.date, amount: t.amount, key: p[categoryLook(L.cat.get(t.category_id)).hue] }))
    return weekDays(start, L.today, entries).map((d, i) => ({
      date: d.date, letter: 'SMTWTFS'[i], today: d.date === L.today, total: d.total, future: d.future,
      parts: d.parts.map((x) => ({ color: x.key, cents: x.cents })),
      a11y: `${weekday(d.date)}, ${d.future ? 'still to come' : formatCents(d.total)}`,
    }))
  }, [week.data, start, L.today, L.cat, p])
  const weekTotal = days.reduce((n, d) => n + d.total, 0)

  // This month against last month, added up day by day: the posted spending of both, refunds netted out.
  const ym = monthOf(L.today)
  const two = useTransactions({ type: 'Spending', start: addMonths(ym, -1), end: L.today, limit: 5000 }, !!L.b)
  const compare = useMemo(() => (two.data && L.b ? monthCompare(two.data.items, L.today, L.b.start) : null), [two.data, L.today, L.b])
  const spent = L.month?.spent ?? 0

  // The spent card: a day, week, month or year (`period`), `offset` steps back from the one holding today, against
  // the usual one (the periods just before it). Rent on the 1st is in both, so a month's start doesn't read ahead.
  const [period, setPeriod] = useState<Period>('M')
  const [offset, setOffset] = useState(0)
  const ledgerStart = L.b?.start ?? L.today
  const shown = spanOf(period, L.today, offset)
  const rows = useTransactions({ type: 'Spending', start: fetchFrom(period, shown, ledgerStart), end: shown.end < L.today ? shown.end : L.today, limit: 20000 }, !!L.b)
  // Worked out only from this period's own rows (not the last period's, kept while these load); until they come,
  // the figure stays on the last one worked out and the rings and lines wait.
  const fresh = !!rows.data && !rows.isPlaceholderData
  const sp = useMemo(() => (fresh && rows.data ? spanPace(period, shown, rows.data.items, L.today, ledgerStart) : null),
    [fresh, rows.data, period, shown.start, shown.end, L.today, ledgerStart]) // eslint-disable-line react-hooks/exhaustive-deps
  const [kept, setKept] = useState(sp)
  if (sp && sp !== kept) setKept(sp)
  const ready = !!sp
  const ring = sp ? ringsOf(sp) : { outer: 0, inner: 0, state: 'ok' as const }
  const ringColor = ring.state === 'over' ? p.red : ring.state === 'ahead' ? p.orange : p.tint
  const legend = ready && sp ? paceLines(period, sp, whole) : ['', '']
  const older = !!L.b && hasEarlier(period, L.today, offset, ledgerStart)
  const step = (by: number) => setOffset((o) => Math.min(0, o + by))
  const choosePeriod = (x: Period) => { setPeriod(x); setOffset(0) }
  const waiting = bank?.waiting ?? 0
  const added = recent.data?.length ?? 0

  return (
    <>
      {TAB_TOOLBAR}
      {scroll.header}
      <Animated.ScrollView contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: 'transparent' }} onScroll={scroll.onScroll} scrollEventThrottle={16}
        contentContainerStyle={{ padding: space.l, paddingTop: TOP_SPACE, gap: space.xxl, paddingBottom: 120 }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh} />}>
        <PageTitle at={scroll.title}>Summary</PageTitle>
        {gate.block ?? (L.b && !L.b.accounts.length ? (
          <Empty symbol="building.columns" title="No Accounts" body={bank ? 'Connect a bank in Settings.' : undefined} />
        ) : (
          <>
            {gate.note}
            {/* The bank's card comes in softly and the cards under it glide down to make room, rather than the page
                jumping when the bank answers a moment after it opens. */}
            {bank && (waiting > 0 || added > 0) && (
              <Animated.View entering={onPhone(FadeIn.duration(320).delay(80))} exiting={onPhone(FadeOut.duration(200))}>
              <Card>
                <Row leading={<Tile symbol={waiting ? 'tray.full.fill' : 'checkmark'} color={waiting ? p.tint : p.green} />}
                  title="From Your Bank" chevron onPress={() => router.push('/check-in')}
                  subtitle={[waiting ? `${waiting} to review` : '', added ? `${added} added` : ''].filter(Boolean).join(' · ')} />
              </Card>
              </Animated.View>
            )}

            <Animated.View layout={onPhone(SETTLE)} style={{ gap: space.m }}>
              <Segmented options={PERIODS} value={period} onChange={choosePeriod} />
              <Card pad style={{ gap: space.l, paddingTop: space.l, paddingBottom: space.xl }}>
                <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s }}>
                  <Txt v="subhead" tone="label2" weight="600" numberOfLines={1} style={{ flex: 1 }}>{spanTitle(period, shown, offset, L.today)}</Txt>
                  <Arrow symbol="chevron.left" label="Earlier" disabled={!older} onPress={() => step(-1)} />
                  <Arrow symbol="chevron.right" label="Later" disabled={offset === 0} onPress={() => step(1)} />
                </View>
                <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.l, marginTop: -space.s }}>
                  <View style={{ flex: 1, gap: space.xs }}>
                    <Rolling cents={(sp ?? kept)?.spent ?? 0} />
                    <View style={{ gap: 3, marginTop: space.xs }}>
                      <Legend color={ringColor} text={legend[0]} />
                      <Legend color={p.indigo} text={legend[1]} />
                    </View>
                  </View>
                  <View accessible accessibilityRole="image" accessibilityLabel={legend.filter(Boolean).join('. ')}>
                    <Rings rings={ready ? [{ value: ring.outer, color: ringColor }, { value: ring.inner, color: p.indigo }] : [{ value: 0, color: ringColor }, { value: 0, color: p.indigo }]} />
                  </View>
                </View>
                {period === 'M' && ready && (sp?.spent ?? 0) > 0 && (
                  <WatchButton month={shown.start} going={offset === 0} />
                )}
              </Card>
            </Animated.View>

            <Animated.View layout={onPhone(SETTLE)}>
            <Pager remember="tally.summaryPage" labels={['This Month', 'This Week']} pages={[
              <Card key="month" pad style={{ flex: 1 }}>
                <MonthCompareChart data={compare} spent={spent} />
              </Card>,
              <Card key="week" pad style={{ flex: 1, gap: space.l }}>
                <View>
                  <Txt v="subhead" tone="label2" weight="600">{picked === null ? 'This Week' : weekday(days[picked].date)}</Txt>
                  <Rolling cents={picked === null ? weekTotal : days[picked].total} v="title1" />
                  <Txt v="subhead" tone="label2" num>{picked === null ? span(start, addDays(start, 6)) : monthDay(days[picked].date)}</Txt>
                </View>
                <View style={{ flex: 1, justifyContent: 'flex-end' }}>
                  <WeekChart days={days} picked={picked} onPick={setPicked} height={170} />
                </View>
              </Card>,
            ]} />
            </Animated.View>

            <Animated.View layout={onPhone(SETTLE)}>
            <Section title="Latest" action={{ label: 'See All', onPress: () => router.navigate('/(tabs)/(activity)/activity') }} inset={70}>
              {(latest.data?.items ?? []).map((t) => <TxnRow key={t.id} t={t} showDate />)}
            </Section>
            </Animated.View>
            {latest.data && !latest.data.items.length && <Empty symbol="list.bullet.rectangle" title="No Transactions Yet" />}
          </>
        ))}
      </Animated.ScrollView>
      <TickerBar scroll={scroll} />
    </>
  )
}

/** One of the card's arrows: a round button, dimmed where there's no further to go. */
function Arrow({ symbol, label, disabled, onPress }: { symbol: 'chevron.left' | 'chevron.right'; label: string; disabled: boolean; onPress: () => void }) {
  const p = usePalette()
  return (
    <Press onPress={onPress} disabled={disabled} hitSlop={8} accessibilityLabel={label}
      style={{ width: 32, height: 32, borderRadius: 16, backgroundColor: p.fill3, alignItems: 'center', justifyContent: 'center', opacity: disabled ? 0.35 : 1 }}>
      <SF name={symbol} size={14} weight="semibold" color={p.tint} />
    </Press>
  )
}

function Legend({ color, text }: { color: string; text: string }) {
  return (
    <View style={{ flexDirection: 'row', alignItems: 'center', gap: 6, minHeight: 18 }}>
      <View style={{ width: 8, height: 8, borderRadius: 4, backgroundColor: color, opacity: text ? 1 : 0 }} />
      <Txt v="footnote" tone="label2" numberOfLines={1}>{text}</Txt>
    </View>
  )
}
