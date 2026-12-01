// "Ask about this" on screen: an attached entry as a compact chip (a tint bar like a quoted reply, the name, then
// the day and amount), the row of them above Ask's input (each removable), the same chips over a sent question, and
// the hand-off that opens Ask with them.
import { useState } from 'react'
import { ScrollView, View } from 'react-native'
import { router } from 'expo-router'
import Animated, { FadeIn, FadeOut, LinearTransition } from 'react-native-reanimated'
import { citeDetail, citeSpoken, handOff, type Cite } from '../askCite'
import { tap, tick } from '../haptics'
import { EASE, onPhone } from '../motion'
import { usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

/** Opens Ask on a new question with these entries attached (the chat offers the conversation looked at last). */
export function askAbout(cites: Cite[]) {
  if (!cites.length) return
  tap()
  handOff(cites)
  router.push({ pathname: '/ask/[id]', params: { id: 'new', cite: '1' } })
}

/** Opens an entry from Ask (its own copy of the entry page, inside the Ask sheet). */
export const openCited = (id: number) => router.push({ pathname: '/ask/entry/[id]', params: { id: String(id) } })

export function CiteChip({ c, onRemove, onPress, on = 'fill' }: { c: Cite; onRemove?: () => void; onPress?: () => void; on?: 'fill' | 'card' }) {
  const p = usePalette()
  const spoken = citeSpoken(c)
  return (
    <View style={{ flexDirection: 'row', alignItems: 'center', borderRadius: 12, borderCurve: 'continuous', maxWidth: 230,
      backgroundColor: on === 'card' ? p.card : p.fill3, overflow: 'hidden' }}>
      <Press feel="highlight" haptic={false} onPress={onPress ? () => { tick(); onPress() } : undefined} disabled={!onPress}
        accessibilityRole={onPress ? 'button' : 'text'} accessibilityLabel={`Attached: ${spoken}`}
        accessibilityHint={onPress ? 'Opens the entry' : undefined}
        style={{ flexDirection: 'row', alignItems: 'center', gap: 8, paddingLeft: 8, paddingRight: onRemove ? 2 : 10, paddingVertical: 6, flexShrink: 1 }}>
        <View style={{ width: 3, alignSelf: 'stretch', borderRadius: 1.5, backgroundColor: p.tint }} />
        <View style={{ flexShrink: 1 }}>
          <Txt v="footnote" weight="600" numberOfLines={1}>{c.what || c.category || 'Entry'}</Txt>
          <Txt v="caption" tone="label2" num numberOfLines={1}>{citeDetail(c)}</Txt>
        </View>
      </Press>
      {onRemove ? (
        <Press haptic={false} hitSlop={8} onPress={() => { tick(); onRemove() }} accessibilityLabel={`Remove ${spoken}`}
          style={{ width: 30, alignSelf: 'stretch', alignItems: 'center', justifyContent: 'center' }}>
          <View style={{ width: 18, height: 18, borderRadius: 9, alignItems: 'center', justifyContent: 'center', backgroundColor: p.fill }}>
            <SF name="xmark" size={8} color={p.label2} weight="bold" />
          </View>
        </Press>
      ) : null}
    </View>
  )
}

/** The chips above Ask's input, side by side, scrolling sideways when there are many. */
export function CiteStrip({ cites, onRemove, onOpen }: { cites: Cite[]; onRemove: (id: number) => void; onOpen: (id: number) => void }) {
  if (!cites.length) return null
  return (
    <Animated.View entering={onPhone(FadeIn.duration(200).easing(EASE))} exiting={onPhone(FadeOut.duration(150))}>
      <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled"
        accessibilityLabel={cites.length === 1 ? '1 entry attached' : `${cites.length} entries attached`}
        contentContainerStyle={{ gap: 6, paddingRight: 8 }}>
        {cites.map((c) => (
          <Animated.View key={c.id} layout={onPhone(LinearTransition.duration(200))} exiting={onPhone(FadeOut.duration(150))}>
            <CiteChip c={c} onRemove={() => onRemove(c.id)} onPress={() => onOpen(c.id)} />
          </Animated.View>
        ))}
      </ScrollView>
    </Animated.View>
  )
}

const FOLDED = 3

/** The entries a sent question is about, over its bubble on the right: three, then "+N More" to see the rest. */
export function QuotedEntries({ cites, onOpen }: { cites: Cite[]; onOpen: (id: number) => void }) {
  const p = usePalette()
  const [all, setAll] = useState(false)
  if (!cites.length) return null
  const shown = all || cites.length <= FOLDED + 1 ? cites : cites.slice(0, FOLDED)
  const rest = cites.length - shown.length
  return (
    <View style={{ alignSelf: 'flex-end', maxWidth: '86%', flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'flex-end', gap: 6 }}>
      {shown.map((c) => <CiteChip key={c.id} c={c} on="card" onPress={() => onOpen(c.id)} />)}
      {rest > 0 ? (
        <Press haptic={false} onPress={() => { tick(); setAll(true) }} accessibilityLabel={`Show ${rest} more attached entries`}
          style={{ borderRadius: 12, borderCurve: 'continuous', backgroundColor: p.card, paddingHorizontal: 12, justifyContent: 'center', minHeight: 44 }}>
          <Txt v="footnote" weight="600" tone="tint">+{rest} More</Txt>
        </Press>
      ) : null}
    </View>
  )
}
