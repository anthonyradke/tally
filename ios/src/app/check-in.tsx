// From Your Bank: what the banks brought that Tally wasn't sure of (pick a category, it's added; a row it can't
// file asks its question, components/CheckInRow), bank accounts it doesn't know yet, and what it added by itself
// this week, to look over or take back. Like Mail, a row swipes right to add it as shown and left to skip it.
import { useCallback, useEffect, useState } from 'react'
import { ActivityIndicator, RefreshControl, ScrollView, View } from 'react-native'
import Animated, { FadeOut } from 'react-native-reanimated'
import ReanimatedSwipeable from 'react-native-gesture-handler/ReanimatedSwipeable'
import { useQuery } from '@tanstack/react-query'
import { router } from 'expo-router'
import { api, ApiError, type BankAsk, type BankRecent, type Txn } from '@/lib/api'
import { Waiting } from '@/components/CheckInRow'
import { newestId, refreshBank, useBank, useBankInbox } from '@/lib/bank'
import { dayLabel, todayISO } from '@/lib/dates'
import { useServer } from '@/lib/server'
import { useBusy } from '@/design/busy'
import { addAllPlan, already, saveSeenFor, why, type RowPick } from '@/design/checkin'
import { failure, success, warning } from '@/design/haptics'
import { useLedger } from '@/design/ledger'
import { SETTLE } from '@/design/motion'
import { amountLook, categoryLook, KIND_LOOK, wantsLogo } from '@/design/look'
import { space, usePalette } from '@/design/theme'
import { Button } from '@/design/ui/Button'
import { Empty, Section } from '@/design/ui/List'
import { Logo } from '@/design/ui/Logo'
import { Money } from '@/design/ui/Money'
import { Choice } from '@/design/ui/native/Choice'
import { notify } from '@/design/ui/Notice'
import { Press } from '@/design/ui/Press'
import { SheetHeader } from '@/design/ui/SheetHeader'
import { Txt } from '@/design/ui/Txt'

const LEAVE = SETTLE
const NOT_TRACKED = -1
const oops = { symbol: 'exclamationmark.triangle.fill', hue: 'orange' } as const

function Ask({ a }: { a: BankAsk }) {
  const p = usePalette()
  const L = useLedger()
  const bank = useBank().data
  const busy = useBusy()
  const taken = new Set((bank?.items ?? []).flatMap((i) => i.accounts.map((x) => x.tally_account_id)))
  const options: [number, string][] = [...(L.b?.accounts ?? []).filter((x) => x.active && a.kinds.includes(x.kind) && !taken.has(x.id)).map((x) => [x.id, x.name] as [number, string]),
    [NOT_TRACKED, 'Not Tracked']]
  const look = KIND_LOOK[a.kinds[0] ?? 'cash']
  const place = (v: number) => busy.run(async () => {
    try {
      await api.bank.mapAccount(a.id, v === NOT_TRACKED ? null : v)
      success()
      await refreshBank()
      // Undo asks about the account again (ask: true clears the server's "not tracked" mark).
      if (v === NOT_TRACKED) notify({ text: `${a.name} Not Tracked`, symbol: 'eye.slash.fill', hue: 'gray', action: { label: 'Undo', run: async () => {
        await api.bank.mapAccount(a.id, null, true)
        await refreshBank()
      } } })
    } catch (e) {
      failure()
      notify({ text: why(e, "Couldn't place it"), ...oops })
    }
  })
  return (
    <Animated.View exiting={FadeOut.duration(180)} layout={LEAVE} style={{ flexDirection: 'row', alignItems: 'center', gap: space.m, paddingHorizontal: space.l, paddingVertical: space.m }}>
      <Logo symbol={look.symbol} color={p[look.hue]} size={36} />
      <View style={{ flex: 1 }}>
        <Txt v="body" numberOfLines={1}>{a.name}{a.mask ? ` ••${a.mask}` : ''}</Txt>
        <Txt v="subhead" tone="label2" numberOfLines={1}>{a.institution ?? 'Bank'}</Txt>
      </View>
      {busy.on ? <ActivityIndicator color={p.label2} /> : <Choice options={options} value={null} none="Which Account?" onChange={place} />}
    </Animated.View>
  )
}

function Added({ x }: { x: BankRecent }) {
  const p = usePalette()
  const L = useLedger()
  const busy = useBusy()
  const c = L.cat.get(x.category_id)
  const look = categoryLook(c)
  const amt = amountLook(c?.type, x.amount)
  const remove = () => busy.run(async () => {
    try {
      const row = await api.deleteTxn(x.txn_id)
      warning()
      await refreshBank()
      notify({ text: `Removed ${x.what}`, symbol: 'trash.fill', hue: 'red', action: { label: 'Undo', run: async () => {
        await api.restore([row])
        // Removing it marked the bank row as taken back; tie it to the entry again so it isn't asked about or added
        // twice, still listed under Added Automatically.
        await api.bank.reset(x.id).catch(() => {})
        await api.bank.pair(x.id, row.id, 'auto').catch(() => {}) // 409: the next sync paired it already
        await refreshBank()
        success()
      } } })
    } catch (e) {
      if (already(e)) { await refreshBank(); return }
      failure()
      notify({ text: why(e, "Couldn't remove it"), ...oops })
    }
  })
  return (
    <Animated.View exiting={FadeOut.duration(180)} layout={LEAVE}>
      <ReanimatedSwipeable friction={1.6} rightThreshold={80} overshootRight={false}
        renderRightActions={() => (
          <Press feel="none" onPress={remove} disabled={busy.on} accessibilityLabel={`Remove ${x.what}`}
            style={{ width: 96, backgroundColor: p.red, alignItems: 'center', justifyContent: 'center' }}>
            {busy.on ? <ActivityIndicator color="#FFFFFF" /> : <Txt v="subhead" weight="600" color="#FFFFFF">Remove</Txt>}
          </Press>
        )}>
        <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.m, paddingHorizontal: space.l, paddingVertical: 10, backgroundColor: p.card }}>
          <Logo name={wantsLogo(c?.type) ? x.what : undefined} symbol={look.symbol} color={p[look.hue]} size={42} />
          <View style={{ flex: 1, gap: 2 }}>
            <Txt v="body" numberOfLines={1}>{x.what}</Txt>
            <Txt v="subhead" tone="label2" numberOfLines={1}>{c?.name} · {dayLabel(x.date, L.today)}</Txt>
          </View>
          <Money cents={amt.cents} plus={amt.plus} tone={amt.tone} />
        </View>
      </ReanimatedSwipeable>
    </Animated.View>
  )
}

export default function CheckIn() {
  const p = usePalette()
  const L = useLedger()
  const server = useServer((s) => s.url)
  const inbox = useBankInbox()
  const bankQ = useBank()
  const bank = bankQ.data
  const recent = useQuery({ queryKey: ['bank', 'recent'], queryFn: () => api.bank.recent(7), enabled: bank !== null })
  const [refreshing, setRefreshing] = useState(false)
  const [picks, setPicks] = useState<Record<number, RowPick>>({})
  const onPick = useCallback((id: number, pk: RowPick) => setPicks((x) => ({ ...x, [id]: pk })), [])
  const rows = inbox.data
  const posted = (rows ?? []).filter((r) => !r.pending)
  const pending = (rows?.length ?? 0) - posted.length
  const asks = bank?.ask ?? []
  const added = recent.data ?? []
  const all = addAllPlan(posted, picks, (id) => L.cat.get(id))
  const adding = useBusy()

  // Opening the check-in counts as having seen what's in it, however it was opened (setup's last page, Summary).
  useEffect(() => { if (rows) saveSeenFor(server, { day: todayISO(), maxId: newestId(rows) }) }, [rows, server])

  const addAll = () => adding.run(async () => {
    const plan = addAllPlan(posted, picks, (id) => L.cat.get(id))
    const made: Txn[] = []
    let missed = 0
    let error: unknown = null
    try {
      if (plan.ids.length) made.push(...await api.bank.acceptMany(plan.ids))
      for (const x of plan.each) {
        try { made.push(await api.bank.accept(x.id, x.body)) } catch (e) { if (!already(e)) { missed++; error ??= e } }
      }
    } catch (e) { error = e; missed = plan.count - made.length }
    await refreshBank().catch(() => {})
    if (made.length) {
      if (missed) warning(); else success()
      notify({ text: missed ? `Added ${made.length} · ${missed} Not Added` : `Added ${made.length}`, symbol: 'checkmark.circle.fill',
        action: { label: 'Undo', run: async () => { await api.bulk({ ids: made.map((t) => t.id), action: 'delete' }); await refreshBank() } } })
    } else if (error) {
      failure()
      notify({ text: why(error, "Couldn't add them"), ...oops })
    }
  })
  // Ask goes through the rows with the person: plain ones in one card, a question for the rest, nothing filed until Apply.
  const catchUp = () => router.push({ pathname: '/ask/[id]', params: { id: 'new', q: 'Help me catch up on my check-in.' } })
  const reload = async () => { await Promise.all([inbox.refetch(), bankQ.refetch(), recent.refetch()]) }
  const refresh = async () => { setRefreshing(true); try { await api.bank.sync(0).catch(() => {}); await refreshBank() } finally { setRefreshing(false) } }

  const off = bank === null || (inbox.error instanceof ApiError && inbox.error.status === 404)
  const done = rows && !posted.length && !asks.length
  let body
  if (off) body = <Empty symbol="building.columns" title="No Bank Connections" body="This server doesn’t connect to banks." />
  else if (!rows && inbox.isError) {
    body = (
      <Empty symbol="icloud.slash" title="Can’t Reach Tally" body={why(inbox.error, 'Check your connection and try again.')}>
        <Button label="Try Again" kind="tinted" onPress={reload} style={{ marginTop: space.l, alignSelf: 'stretch' }} />
      </Empty>
    )
  } else if (!rows) body = <ActivityIndicator style={{ marginTop: 80 }} color={p.label2} />
  else {
    body = (
      <>
        {done && <Empty symbol="checkmark.circle" title="You’re All Caught Up" body={pending ? `${pending} pending at the bank.` : 'Everything from your banks is in Tally.'} />}
        {posted.length > 0 && (
          <Section title="To Review" compact inset={70} footer={`Swipe right to add, left to skip.${pending ? ` ${pending} pending at the bank.` : ''}`}>
            {posted.map((r) => <Waiting key={r.id} r={r} pick={picks[r.id]} onPick={(pk) => onPick(r.id, pk)} />)}
          </Section>
        )}
        {(all.count > 1 || posted.length > 0) && (
          <View style={{ gap: space.m }}>
            {all.count > 1 && <Button label={`Add All ${all.count}`} kind="tinted" onPress={addAll} busy={adding.on} />}
            {posted.length > 0 && <Button label="Catch Up in Chat" kind="plain" onPress={catchUp} />}
          </View>
        )}
        {asks.length > 0 && (
          <Section title="New Accounts" compact inset={64} footer="Choose where each account belongs.">
            {asks.map((a) => <Ask key={a.id} a={a} />)}
          </Section>
        )}
        {added.length > 0 && (
          <Section title="Added Automatically" compact inset={70} footer="This week. Swipe left to remove one.">
            {added.slice(0, 30).map((x) => <Added key={x.id} x={x} />)}
          </Section>
        )}
      </>
    )
  }

  return (
    <View style={{ flex: 1, backgroundColor: p.bg }}>
      <ScrollView contentContainerStyle={{ paddingBottom: 60, gap: space.xxl }}
        refreshControl={off ? undefined : <RefreshControl refreshing={refreshing} onRefresh={refresh} />}>
        <SheetHeader title="From Your Bank" subtitle={posted.length ? `${posted.length} to review` : undefined} />
        <View style={{ paddingHorizontal: space.l, gap: space.xxl }}>{body}</View>
      </ScrollView>
    </View>
  )
}
