// Settings › Cleanup: names worth fixing across the whole ledger (app/cleanup.py). One merchant under several names,
// names that read like the bank's text, and a merchant's entries split across categories. Each shows the bank's own
// text and a fix that one tap applies to all its entries (Undo puts them back); a name can be changed first.
// Dismiss hides a suggestion for good, with Undo.
import { useState } from 'react'
import { ActivityIndicator, RefreshControl, ScrollView, TextInput, View } from 'react-native'
import Animated, { FadeOut } from 'react-native-reanimated'
import { api, ApiError, type CleanupItem } from '@/lib/api'
import { CLEANUP_KEY as KEY, invalidateAll, queryClient, useCleanup } from '@/lib/data'
import { useBusy } from '@/design/busy'
import { why } from '@/design/checkin'
import { failure, success } from '@/design/haptics'
import { useLedger } from '@/design/ledger'
import { SETTLE } from '@/design/motion'
import { KIND_TITLE } from '@/design/names'
import { radius, space, usePalette } from '@/design/theme'
import { Button } from '@/design/ui/Button'
import { Empty, Section } from '@/design/ui/List'
import { notify } from '@/design/ui/Notice'
import { Press } from '@/design/ui/Press'
import { Txt } from '@/design/ui/Txt'

const oops = { symbol: 'exclamationmark.triangle.fill', hue: 'orange' } as const
const FOOTER: Record<CleanupItem['kind'], string> = {
  names: 'One merchant filed under more than one name.',
  weak: 'Names that came in as the bank’s own text.',
  split: 'One merchant’s entries in more than one category.',
}

function Suggestion({ s }: { s: CleanupItem }) {
  const p = usePalette()
  const L = useLedger()
  const busy = useBusy()
  const [name, setName] = useState(s.fix.what ?? '')
  const move = s.fix.category_id !== undefined ? L.cat.get(s.fix.category_id) : undefined
  const renaming = s.kind !== 'split'
  // Several names: the others take the one shown. A name from the bank: a new one, typed or suggested.
  const ready = renaming ? !!name.trim() && (s.kind === 'names' || name.trim() !== s.title) : !!move
  const entries = `${s.count} ${s.count === 1 ? 'Entry' : 'Entries'}`
  const apply = () => busy.run(async () => {
    try {
      const r = await api.names.apply(renaming ? { ids: s.ids, what: name.trim() } : { ids: s.ids, category_id: s.fix.category_id })
      success()
      await invalidateAll()
      notify({ text: `${renaming ? 'Renamed' : 'Moved'} ${r.count}`, symbol: 'checkmark.circle.fill',
        action: { label: 'Undo', run: async () => { await api.names.revert(r.before); await invalidateAll() } } })
    } catch (e) { failure(); notify({ text: why(e, 'Couldn’t change them'), ...oops }) }
  })
  const dismiss = () => busy.run(async () => {
    try {
      await api.names.dismiss(s.id)
      await queryClient.invalidateQueries({ queryKey: KEY })
      notify({ text: 'Dismissed', symbol: 'eye.slash.fill', hue: 'gray',
        action: { label: 'Undo', run: async () => { await api.names.dismiss(s.id, true); await queryClient.invalidateQueries({ queryKey: KEY }) } } })
    } catch (e) { failure(); notify({ text: why(e, 'Couldn’t dismiss it'), ...oops }) }
  })
  return (
    <Animated.View exiting={FadeOut.duration(180)} layout={SETTLE} style={{ paddingHorizontal: space.l, paddingVertical: space.m, gap: space.s }}>
      <View style={{ flexDirection: 'row', alignItems: 'baseline', gap: space.s }}>
        <Txt v="body" weight="600" numberOfLines={1} style={{ flex: 1 }}>{s.title}</Txt>
        <Txt v="subhead" tone="label2" num>{entries}</Txt>
      </View>
      <Txt v="subhead" tone="label2">{s.detail}</Txt>
      {s.raw ? <Txt v="footnote" tone="label3" numberOfLines={1}>Bank: {s.raw}</Txt> : null}
      {renaming ? (
        <TextInput value={name} onChangeText={setName} placeholder="New Name" placeholderTextColor={p.label3} accessibilityLabel={`New name for ${s.title}`}
          autoCorrect={false} returnKeyType="done" style={{ height: 36, paddingHorizontal: 12, borderRadius: radius.control, backgroundColor: p.fill3, color: p.label, fontSize: 17 }} />
      ) : (
        <Txt v="subhead">Move to {move?.name ?? 'its usual category'}</Txt>
      )}
      <View style={{ flexDirection: 'row', alignItems: 'center', justifyContent: 'flex-end', gap: space.m }}>
        <Press feel="none" haptic={false} hitSlop={8} onPress={dismiss} disabled={busy.on} accessibilityLabel={`Dismiss ${s.title}`}>
          <Txt v="subhead" tone="label2">Dismiss</Txt>
        </Press>
        <Press onPress={apply} disabled={!ready || busy.on} accessibilityLabel={`${renaming ? 'Rename' : 'Move'} ${entries}`}
          style={{ height: 32, minWidth: 72, paddingHorizontal: 14, borderRadius: 16, alignItems: 'center', justifyContent: 'center', backgroundColor: ready ? p.tint : p.fill3 }}>
          {busy.on ? <ActivityIndicator color={ready ? '#FFFFFF' : p.label3} size="small" />
            : <Txt v="subhead" weight="600" color={ready ? '#FFFFFF' : p.label3}>{renaming ? 'Rename' : 'Move'}</Txt>}
        </Press>
      </View>
    </Animated.View>
  )
}

export default function Cleanup() {
  const p = usePalette()
  const q = useCleanup()
  const [refreshing, setRefreshing] = useState(false)
  const refresh = async () => { setRefreshing(true); try { await q.refetch() } finally { setRefreshing(false) } }
  const items = q.data ?? []
  let body
  if (!q.data && q.isError) {
    const old = q.error instanceof ApiError && q.error.status === 404
    body = (
      <Empty symbol={old ? 'arrow.down.circle' : 'icloud.slash'} title={old ? 'Update Tally' : 'Can’t Reach Tally'}
        body={old ? 'Tally on the server needs updating for Cleanup.' : why(q.error, 'Check your connection and try again.')}>
        {!old && <Button label="Try Again" kind="tinted" onPress={() => q.refetch()} style={{ marginTop: space.l, alignSelf: 'stretch' }} />}
      </Empty>
    )
  } else if (!q.data) body = <ActivityIndicator style={{ marginTop: 80 }} color={p.label2} />
  else if (!items.length) body = <Empty symbol="sparkles" title="All Tidy" body="Every merchant has one name and one category." />
  else {
    body = (['names', 'weak', 'split'] as const).map((k) => {
      const some = items.filter((s) => s.kind === k)
      return some.length ? (
        <Section key={k} title={KIND_TITLE[k]} compact footer={FOOTER[k]}>
          {some.map((s) => <Suggestion key={s.id} s={s} />)}
        </Section>
      ) : null
    })
  }
  return (
    <ScrollView contentInsetAdjustmentBehavior="automatic" keyboardShouldPersistTaps="handled" style={{ backgroundColor: p.bg }}
      contentContainerStyle={{ padding: space.l, gap: space.xxl, paddingBottom: 60 }}
      refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh} />}>
      {body}
    </ScrollView>
  )
}
