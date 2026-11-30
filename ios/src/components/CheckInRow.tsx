// One waiting bank row in the check-in: Tally's guess with its category (and the other account of a move) to change,
// and Add. Like Mail, the row swipes right to add it as shown and left to skip it. A row Tally isn't sure about
// (`guess.unclear`: Venmo, a name that reads like the bank's text, a catch-all category) asks its question instead
// and takes a name, a note and, when the merchant has history, "Same for all past ones" (names/apply).
import { useRef, useState } from 'react'
import { ActivityIndicator, Switch, TextInput, View } from 'react-native'
import Animated, { FadeOut } from 'react-native-reanimated'
import ReanimatedSwipeable, { type SwipeableMethods } from 'react-native-gesture-handler/ReanimatedSwipeable'
import { api, type BankRow, type CatType, type NameBefore } from '@/lib/api'
import { refreshBank } from '@/lib/bank'
import { dayLabel } from '@/lib/dates'
import { useBusy } from '@/design/busy'
import { already, rowPlan, why, type RowPick } from '@/design/checkin'
import { accountChoices, categoryChoices, fromKinds, offered, toKinds } from '@/design/compose'
import { failure, success, thump, tick, warning } from '@/design/haptics'
import { useLedger } from '@/design/ledger'
import { SETTLE } from '@/design/motion'
import { amountLook, categoryLook, wantsLogo } from '@/design/look'
import { answerBody, pastBody, prefill, sameLabel } from '@/design/names'
import { radius, space, usePalette } from '@/design/theme'
import { Logo } from '@/design/ui/Logo'
import { Money } from '@/design/ui/Money'
import { Choice } from '@/design/ui/native/Choice'
import { notify } from '@/design/ui/Notice'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Txt } from '@/design/ui/Txt'

const oops = { symbol: 'exclamationmark.triangle.fill', hue: 'orange' } as const

export function Waiting({ r, pick, onPick }: { r: BankRow; pick: RowPick | undefined; onPick: (p: RowPick) => void }) {
  const p = usePalette()
  const L = useLedger()
  const plan = rowPlan(r, pick, (id) => L.cat.get(id))
  const { cat, other, out, moving, ready } = plan
  const busy = useBusy()
  const ask = r.guess?.unclear ?? null
  const [what, setWhat] = useState(() => prefill(r))
  const [note, setNote] = useState('')
  const [past, setPast] = useState(false)
  const c = cat !== null ? L.cat.get(cat) : undefined
  const look = categoryLook(c)
  // Money out: spending first, then moves; money in: income, moves, then refunds. A hidden category Tally guessed
  // stays in the list, so the picker shows where it would go.
  const types: CatType[] = out ? ['Spending', 'Transfer', 'Loan', 'Saving'] : ['Money in', 'Transfer', 'Spending']
  const options = categoryChoices(L.b?.categories ?? [], types, cat).sort((a, b) => types.indexOf(a.type) - types.indexOf(b.type))
  // The other side of a move: where money out went (by the category, like the composer), or where money in came from.
  const sideKinds = (cc = c) => (out ? toKinds('move', cc) : fromKinds('move'))
  const accounts = accountChoices(L.b?.accounts ?? [], sideKinds(), other, r.account_id)
  const name = (ask && what.trim()) || r.guess?.what || r.merchant || r.raw
  const sw = useRef<SwipeableMethods>(null)
  const setCat = (id: number) => {
    const keep = other !== null && offered(accountChoices(L.b?.accounts ?? [], sideKinds(L.cat.get(id)), null, r.account_id), other)
    onPick({ cat: id, other: keep ? other : null })
  }
  const skip = () => busy.run(async () => {
    try {
      await api.bank.ignore(r.id)
      success()
      await refreshBank()
      notify({ text: `Skipped ${name}`, symbol: 'eye.slash.fill', hue: 'gray', action: { label: 'Undo', run: async () => { await api.bank.reset(r.id); await refreshBank() } } })
    } catch (e) {
      sw.current?.close()
      if (already(e)) { await refreshBank(); return }
      failure()
      notify({ text: why(e, "Couldn't skip it"), ...oops })
    }
  })
  const add = () => busy.run(async () => {
    if (!ready) { warning(); sw.current?.close(); return }
    try {
      const e = await api.bank.accept(r.id, ask ? answerBody(r, plan.body, { what, note }) : plan.body)
      // The merchant's past entries follow the answer: one change, one Undo with the entry.
      let before: NameBefore[] = []
      let missed = ''
      if (ask && past && r.same) {
        try { before = (await api.names.apply(pastBody(r.same, e))).before } catch (err) { missed = why(err, '') }
      }
      if (missed) warning(); else success()
      await refreshBank()
      const more = before.length ? ` · ${before.length} More` : ''
      notify({ text: missed ? `Added ${e.what} · Past Ones Not Changed` : `Added ${e.what}${more}`, symbol: 'checkmark.circle.fill',
        action: { label: 'Undo', run: async () => {
          if (before.length) await api.names.revert(before)
          await api.deleteTxn(e.id); await api.bank.reset(r.id); await refreshBank()
        } } })
    } catch (err) {
      sw.current?.close()
      if (already(err)) { await refreshBank(); return } // a second tap, or the other side of a transfer got there first
      failure()
      notify({ text: why(err, "Couldn't add it"), ...oops })
    }
  })
  const amt = amountLook(out ? 'Spending' : 'Money in', out ? r.amount : -r.amount)
  const field = { height: 36, paddingHorizontal: 12, borderRadius: radius.control, backgroundColor: p.fill3, color: p.label, fontSize: 17 }
  return (
    <Animated.View exiting={FadeOut.duration(180)} layout={SETTLE}>
      {/* gesture-handler reports the direction the row moved: dragged right shows the Add panel on the left. */}
      <ReanimatedSwipeable ref={sw} friction={1.4} leftThreshold={90} rightThreshold={90} overshootLeft={false} overshootRight={false}
        onSwipeableWillOpen={() => thump()}
        onSwipeableOpen={(d) => { if (d === 'right') add(); else skip() }}
        renderLeftActions={() => <SwipeAction label="Add" symbol="checkmark" color={ready ? p.green : p.gray} align="flex-start" />}
        renderRightActions={() => <SwipeAction label="Skip" symbol="eye.slash.fill" color={p.gray} align="flex-end" />}>
      <View style={{ paddingHorizontal: space.l, paddingVertical: space.m, gap: space.m, backgroundColor: p.card }}>
      <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.m }}>
        <Logo name={wantsLogo(c?.type ?? 'Spending') ? (r.merchant || name) : undefined} symbol={look.symbol} color={c ? p[look.hue] : p.gray} size={42} />
        <View style={{ flex: 1, gap: 2 }}>
          <Txt v="body" numberOfLines={1}>{name}</Txt>
          <Txt v="subhead" tone="label2" numberOfLines={1}>{dayLabel(r.authorized_date ?? r.date, L.today)} · {L.acct.get(r.account_id)?.name ?? r.bank_account}</Txt>
        </View>
        <Money cents={amt.cents} plus={amt.plus} tone={amt.tone} />
      </View>
      {ask && (
        <View style={{ paddingLeft: 54, gap: space.s }}>
          <View style={{ gap: 2 }}>
            <Txt v="subhead" weight="600">{ask.question}</Txt>
            <Txt v="footnote" tone="label2">{ask.reason}</Txt>
          </View>
          <TextInput value={what} onChangeText={setWhat} placeholder={r.guess?.what || 'Name'} placeholderTextColor={p.label3}
            accessibilityLabel="Name" autoCorrect={false} returnKeyType="done" style={field} />
          <TextInput value={note} onChangeText={setNote} placeholder="Note" placeholderTextColor={p.label3}
            accessibilityLabel="Note" returnKeyType="done" style={field} />
        </View>
      )}
      <View style={{ flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingLeft: 54, gap: space.s }}>
        <View style={{ flex: 1, gap: space.xs, alignItems: 'flex-start' }}>
          <Choice options={options.map((x) => [x.id, x.name])} value={cat} onChange={setCat} none="Choose Category" />
          {moving && <Choice options={accounts.map((x) => [x.id, x.name])} value={other} onChange={(v) => onPick({ cat, other: v })} none="Choose Account" />}
        </View>
        <Press onPress={add} disabled={!ready || busy.on} accessibilityLabel={`Add ${name}`}
          style={{ height: 32, minWidth: 58, paddingHorizontal: 14, borderRadius: 16, alignItems: 'center', justifyContent: 'center', backgroundColor: ready ? p.tint : p.fill3 }}>
          {busy.on ? <ActivityIndicator color={ready ? '#FFFFFF' : p.label3} size="small" /> : <Txt v="subhead" weight="600" color={ready ? '#FFFFFF' : p.label3}>Add</Txt>}
        </Press>
      </View>
      {ask && r.same && (
        <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.m, paddingLeft: 54 }}>
          <Txt v="subhead" tone="label2" numberOfLines={2} style={{ flex: 1 }}>{sameLabel(r.same, true)}</Txt>
          <Switch value={past} onValueChange={(v) => { tick(); setPast(v) }} accessibilityLabel={sameLabel(r.same, true)} />
        </View>
      )}
      </View>
      </ReanimatedSwipeable>
    </Animated.View>
  )
}

/** What shows under a row as it's swiped: the action's color with its symbol and name at the edge. */
function SwipeAction({ label, symbol, color, align }: { label: string; symbol: 'checkmark' | 'eye.slash.fill'; color: string; align: 'flex-start' | 'flex-end' }) {
  return (
    <View style={{ flex: 1, backgroundColor: color, justifyContent: 'center', alignItems: align, paddingHorizontal: 28 }}>
      <View style={{ alignItems: 'center', gap: 2 }}>
        <SF name={symbol} size={20} color="#FFFFFF" weight="semibold" />
        <Txt v="footnote" weight="600" color="#FFFFFF">{label}</Txt>
      </View>
    </View>
  )
}
