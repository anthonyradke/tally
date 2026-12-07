// A change Ask proposed, as a compact card under its answer: one title line, the entries, Apply. Nothing changes
// until Apply, which goes through the server's own checks; Undo (on the card, or the notice) puts it back. Cards in
// an answer still being written wait for it.
import { ActivityIndicator, useColorScheme, View } from 'react-native'
import { api, type AskCard as Card } from '@/lib/api'
import { invalidateAll, queryClient } from '@/lib/data'
import { appliedText, cardAction, cardFailure, entryLine } from '../ask'
import { useBusy } from '../busy'
import { failure, success } from '../haptics'
import { notify } from '../notify'
import { usePalette } from '../theme'
import { PROSE } from './AskText'
import { Press } from './Press'
import type { SFSymbol } from 'expo-symbols'
import { SF } from './SF'
import { Txt } from './Txt'

const oops = { symbol: 'exclamationmark.triangle.fill', hue: 'orange' } as const
const SYMBOL: Record<Card['kind'], SFSymbol> = { names: 'pencil.circle.fill', add: 'plus.circle.fill', answer: 'tray.and.arrow.down.fill', accept: 'tray.and.arrow.down.fill' }

export function AskCard({ card, conversationId, waiting }: { card: Card; conversationId: string | null; waiting?: boolean }) {
  const p = usePalette()
  const busy = useBusy()
  const { label, done } = cardAction(card)
  const refresh = () => Promise.all([invalidateAll(), queryClient.invalidateQueries({ queryKey: ['ask', 'conversation', conversationId] })])
  const undo = async () => { await api.assistant.undo(conversationId!, card.id); await refresh() }
  const press = () => busy.run(async () => {
    if (!conversationId) return
    const undoing = card.state === 'applied'
    try {
      if (undoing) {
        await undo()
        success()
        notify({ text: 'Undone', symbol: 'arrow.uturn.backward.circle.fill', hue: 'gray' })
      } else {
        const r = await api.assistant.apply(conversationId, card.id)
        await refresh()
        success()
        notify({ text: appliedText(card, r.count), symbol: 'checkmark.circle.fill', action: { label: 'Undo', run: undo } })
      }
    } catch (e) {
      failure()
      notify({ text: cardFailure(e, undoing), ...oops })
    }
  })
  const primary = card.state !== 'applied'
  const off = waiting || !conversationId
  const more = card.count - card.entries.length
  const dark = useColorScheme() === 'dark'
  // One title line with what it touches beside it; the entries; then what happened and the button. The summary
  // isn't shown: it said the title again, and the answer above already says why.
  return (
    <View style={{ backgroundColor: dark ? p.card : '#FFFFFF', borderRadius: 16, borderCurve: 'continuous', borderWidth: 1,
      borderColor: dark ? 'rgba(255,255,255,0.07)' : 'rgba(0,0,0,0.08)', paddingHorizontal: 12, paddingTop: 10, paddingBottom: 10, gap: 6 }}>
      <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
        <SF name={SYMBOL[card.kind]} size={17} color={p.tint} />
        <Txt numberOfLines={1} weight="600" style={[PROSE, { flex: 1 }]}>{card.title}</Txt>
        {card.kind === 'names' ? <Txt v="footnote" tone="label2" num>{card.detail}</Txt> : null}
      </View>
      {card.kind !== 'names' ? <Txt v="footnote" tone="label2" num numberOfLines={1} style={{ paddingLeft: 25 }}>{card.detail}</Txt> : null}
      {(card.kind === 'names' || card.kind === 'accept') && card.entries.length > 0 && (
        <View style={{ paddingLeft: 25, gap: 1 }}>
          {card.entries.map((e, i) => <Txt key={e.id ?? i} v="footnote" tone="label2" num numberOfLines={1}>{entryLine(e)}</Txt>)}
          {more > 0 ? <Txt v="footnote" tone="label3">and {more} more</Txt> : null}
        </View>
      )}
      <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 4 }}>
        <View style={{ flex: 1, flexDirection: 'row', alignItems: 'center', gap: 4 }}>
          {done ? (
            <>
              <SF name={card.state === 'applied' ? 'checkmark.circle.fill' : 'arrow.uturn.backward.circle'} size={14} color={card.state === 'applied' ? p.green : p.label2} />
              <Txt v="footnote" tone="label2">{done}</Txt>
            </>
          ) : <Txt v="footnote" tone="label3">{waiting ? 'Wait for the answer' : 'Nothing changes until you apply'}</Txt>}
        </View>
        <Press onPress={press} disabled={off || busy.on} accessibilityLabel={`${label}: ${card.title}`}
          style={{ height: 30, minWidth: 72, paddingHorizontal: 14, borderRadius: 15, alignItems: 'center', justifyContent: 'center', backgroundColor: primary && !off ? p.tintFill : p.fill3, opacity: off ? 0.5 : 1 }}>
          {busy.on ? <ActivityIndicator size="small" color={primary ? '#FFFFFF' : p.label2} />
            : <Txt v="footnote" weight="600" color={primary && !off ? '#FFFFFF' : p.tint}>{label}</Txt>}
        </Press>
      </View>
    </View>
  )
}
