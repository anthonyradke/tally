// A change Ask proposed, as a card under its answer. Nothing changes until Apply, which goes through the server's own
// checks; Undo (on the card, or the notice) puts it back. Cards in an answer still being written wait for it.
import { ActivityIndicator, View } from 'react-native'
import { api, type AskCard as Card } from '@/lib/api'
import { invalidateAll, queryClient } from '@/lib/data'
import { appliedText, cardAction, cardFailure, entryLine } from '../ask'
import { useBusy } from '../busy'
import { failure, success } from '../haptics'
import { notify } from '../notify'
import { space, usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

const oops = { symbol: 'exclamationmark.triangle.fill', hue: 'orange' } as const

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
  return (
    <View style={{ backgroundColor: p.card, borderRadius: 20, borderCurve: 'continuous', padding: space.l, gap: space.s }}>
      <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s }}>
        <SF name={card.kind === 'add' ? 'plus.circle.fill' : 'pencil.circle.fill'} size={20} color={p.tint} weight="semibold" />
        <Txt v="headline" numberOfLines={2} style={{ flex: 1 }}>{card.title}</Txt>
      </View>
      <Txt v="subhead" tone="label2">{card.detail}</Txt>
      {card.summary ? <Txt v="subhead">{card.summary}</Txt> : null}
      {card.kind === 'names' && card.entries.length > 0 && (
        <View style={{ gap: 2 }}>
          {card.entries.map((e, i) => <Txt key={e.id ?? i} v="footnote" tone="label2" num numberOfLines={1}>{entryLine(e)}</Txt>)}
          {more > 0 ? <Txt v="footnote" tone="label3">and {more} more</Txt> : null}
        </View>
      )}
      <View style={{ flexDirection: 'row', alignItems: 'center', justifyContent: 'flex-end', gap: space.m, marginTop: space.xs }}>
        {done ? (
          <View style={{ flexDirection: 'row', alignItems: 'center', gap: 4, flex: 1 }}>
            <SF name={card.state === 'applied' ? 'checkmark.circle.fill' : 'arrow.uturn.backward.circle'} size={15} color={card.state === 'applied' ? p.green : p.label2} />
            <Txt v="subhead" tone="label2">{done}</Txt>
          </View>
        ) : null}
        <Press onPress={press} disabled={off || busy.on} accessibilityLabel={`${label}: ${card.title}`}
          style={{ height: 34, minWidth: 84, paddingHorizontal: 16, borderRadius: 17, alignItems: 'center', justifyContent: 'center', backgroundColor: primary && !off ? p.tintFill : p.fill3, opacity: off ? 0.5 : 1 }}>
          {busy.on ? <ActivityIndicator size="small" color={primary ? '#FFFFFF' : p.label2} />
            : <Txt v="subhead" weight="600" color={primary && !off ? '#FFFFFF' : p.tint}>{label}</Txt>}
        </Press>
      </View>
    </View>
  )
}
