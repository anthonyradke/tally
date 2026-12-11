import { useState } from 'react'
import { RefreshControl, View } from 'react-native'
import Animated from 'react-native-reanimated'
import { router } from 'expo-router'
import { useQuery } from '@tanstack/react-query'
import { api } from '@/lib/api'
import { useBank } from '@/lib/bank'
import { cashFlow } from '@/design/daily'
import { useRefresh } from '@/design/feed'
import { useLedger } from '@/design/ledger'
import { fetchFrom, hasEarlier, PERIODS, spanOf, spanTitle, type Period } from '@/design/period'
import { space, usePalette } from '@/design/theme'
import { addMonths } from '@/design/trends'
import { useDaily } from '@/design/useDaily'
import { CashFlow } from '@/design/ui/CashFlow'
import { Card, Empty, Row, Section, Tile } from '@/design/ui/List'
import { loadGate } from '@/design/ui/LoadState'
import { Spending } from '@/design/ui/Spending'
import { PeriodArrows, RangePicker } from '@/design/ui/Statement'
import { TAB_TOOLBAR, TickerBar, useTabScroll } from '@/design/ui/TopBar'
import { Txt } from '@/design/ui/Txt'
import { TxnRow } from '@/design/ui/TxnRow'

function BankReview() {
  const p = usePalette()
  const bank = useBank().data
  const recent = useQuery({ queryKey: ['bank', 'recent'], queryFn: () => api.bank.recent(7), enabled: !!bank })
  const waiting = bank?.waiting ?? 0
  const accounts = bank?.ask?.length ?? 0
  const added = recent.data?.length ?? 0
  if (!bank || !(waiting || accounts || added)) return null
  const review = [
    waiting ? `${waiting} ${waiting === 1 ? 'entry' : 'entries'}` : '',
    accounts ? `${accounts} ${accounts === 1 ? 'account' : 'accounts'}` : '',
  ].filter(Boolean).join(' and ')
  return (
    <Card>
      <Row leading={<Tile symbol={review ? 'tray.full.fill' : 'checkmark'} color={p.tintFill} />}
        title={review ? 'Bank Check-in' : 'Added by Your Bank'} chevron onPress={() => router.push('/check-in')}
        subtitle={review ? `${review} to review` : `${added}${added === 200 ? '+' : ''} in the last 7 days`} />
    </Card>
  )
}

export default function Summary() {
  const L = useLedger()
  const gate = loadGate(L.q)
  const { refreshing, refresh } = useRefresh()
  const scroll = useTabScroll('Summary')
  const [period, setPeriod] = useState<Period>('M')
  const [offset, setOffset] = useState(0)
  const today = L.b?.today ?? L.today
  const start = L.b?.start ?? today
  const span = spanOf(period, today, offset)
  const end = span.end < today ? span.end : today
  const older = hasEarlier(period, today, offset, start)
  const step = (by: -1 | 1) => setOffset(Math.min(0, offset + by))
  const choose = (v: Period) => { setPeriod(v); setOffset(0) }
  const first = fetchFrom(period, span, start)
  // The month line includes its predecessor even when that month is too short to use for the average.
  const from = period === 'M' && older && first === span.start ? addMonths(span.start, -1) : first
  const daily = useDaily(L.b, from, end)
  const state = loadGate(daily)
  const flow = daily.data && cashFlow(daily.data, L.cat, span, today)
  const query = { start: span.start, end, sort: 'date' as const, dir: 'desc' as const, limit: 6 }
  const latest = useQuery({ queryKey: ['transactions', query], queryFn: () => api.transactions(query), enabled: !!L.b })
  const entries = loadGate(latest)
  return (
    <>
      {TAB_TOOLBAR}
      {scroll.header}
      <Animated.ScrollView contentInsetAdjustmentBehavior="automatic" onScroll={scroll.onScroll} scrollEventThrottle={16}
        contentContainerStyle={{ padding: space.l, paddingTop: 6, gap: space.xl, paddingBottom: 120 }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh} />}>
        <TickerBar scroll={scroll} />
        {gate.block ?? (
          <View style={{ gap: space.xl }}>
            {gate.note}
            {!L.b?.accounts.length ? <Empty symbol="building.columns" title="No Accounts" body="Connect a bank in Settings if bank sync is available." /> : (
              <>
                {state.block ? (
                  <Card pad style={{ gap: space.l }}>
                    <View style={{ flexDirection: 'row', alignItems: 'center' }}>
                      <Txt v="headline" style={{ flex: 1 }}>{spanTitle(period, span, offset, today, L.today === today)}</Txt>
                      <PeriodArrows older={older} newer={offset < 0} step={step} />
                    </View>
                    <RangePicker options={PERIODS} value={period} onChange={choose} />
                    {state.block}
                  </Card>
                ) : flow && (
                  <>
                    {!gate.note && state.note}
                    <Spending period={period} span={span} offset={offset} rows={flow.spending}
                      today={today} start={start} older={older} step={step} choose={choose}
                      openDay={setOffset} openMonth={(by) => { setPeriod('M'); setOffset(by) }} />
                    <BankReview />
                    <CashFlow flow={flow} month={period === 'M' ? span.start : undefined} going={offset === 0} />
                  </>
                )}
                {entries.block ?? (latest.data?.items.length ? (
                  <Section title="Latest" action={{ label: 'All Activity', onPress: () => router.navigate('/(tabs)/(activity)/activity') }} inset={70}>
                    {latest.data.items.map((t) => <TxnRow key={t.id} t={t} showDate />)}
                  </Section>
                ) : <Empty symbol="list.bullet.rectangle" title="No Entries in This Period" />)}
              </>
            )}
          </View>
        )}
      </Animated.ScrollView>
    </>
  )
}
