// Activity's second filter: your accounts as chips with their banks' logos, in one row that scrolls sideways and
// fades out at its edges instead of cutting a name off. A tap turns an account on or off at once (several can be on);
// with any on, a round × at the front clears them. The last chip edits the filters: their order, names and which
// accounts show (app/activity-filters.tsx); holding a chip does the same.
import { useRef, useState } from 'react'
import { ScrollView, View, type NativeScrollEvent, type NativeSyntheticEvent } from 'react-native'
import MaskedView from '@react-native-masked-view/masked-view'
import Animated, { FadeIn, FadeOut, LinearTransition } from 'react-native-reanimated'
import Svg, { Defs, LinearGradient, Rect, Stop } from 'react-native-svg'
import type { Account } from '@/lib/api'
import { tick } from '../haptics'
import { accountLook } from '../look'
import { onPhone } from '../motion'
import { space, usePalette } from '../theme'
import { Logo } from './Logo'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

const H = 36
const FADE = 28
const MOVE = LinearTransition.duration(220)

/** `accounts`: in your order, with the names you gave them. `on`: the chosen accounts' ids. */
export function AccountChips({ accounts, on, onChange, onEdit }: { accounts: Account[]; on: number[]; onChange: (ids: number[]) => void; onEdit: () => void }) {
  const p = usePalette()
  const [edges, setEdges] = useState({ left: false, right: false })
  const size = useRef({ x: 0, view: 0, content: 0 })
  // Fade a side only where there's more to scroll to, so the first chip isn't faded at rest.
  const measure = (part: Partial<typeof size.current>) => {
    const m = { ...size.current, ...part }
    size.current = m
    const next = { left: m.x > 4, right: m.view > 0 && m.x + m.view < m.content - 4 }
    setEdges((e) => (e.left === next.left && e.right === next.right ? e : next))
  }
  if (!accounts.length) return null
  const flip = (id: number) => { tick(); onChange(on.includes(id) ? on.filter((x) => x !== id) : [...on, id]) }
  const onScroll = (e: NativeSyntheticEvent<NativeScrollEvent>) => measure({ x: e.nativeEvent.contentOffset.x })
  return (
    <MaskedView maskElement={<Mask left={edges.left} right={edges.right} />}>
      <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled" onScroll={onScroll} scrollEventThrottle={32}
        onContentSizeChange={(w) => measure({ content: w })} onLayout={(e) => measure({ view: e.nativeEvent.layout.width })}
        contentContainerStyle={{ paddingHorizontal: space.l, gap: space.s, alignItems: 'center' }}>
        {on.length > 0 && (
          <Animated.View entering={onPhone(FadeIn.duration(180))} exiting={onPhone(FadeOut.duration(120))} layout={onPhone(MOVE)}>
            <Press onPress={() => { tick(); onChange([]) }} haptic={false} hitSlop={6} accessibilityLabel="Show every account"
              style={{ width: H, height: H, borderRadius: H / 2, backgroundColor: p.fill3, alignItems: 'center', justifyContent: 'center' }}>
              <SF name="xmark" size={13} weight="bold" color={p.label2} />
            </Press>
          </Animated.View>
        )}
        {accounts.map((a) => {
          const chosen = on.includes(a.id)
          const look = accountLook(a)
          return (
            <Animated.View key={a.id} layout={onPhone(MOVE)}>
              <Press onPress={() => flip(a.id)} onLongPress={onEdit} haptic={false} accessibilityLabel={a.name} accessibilityState={{ selected: chosen }}
                style={{ height: H, borderRadius: H / 2, paddingLeft: 4, paddingRight: 14, flexDirection: 'row', alignItems: 'center', gap: 7,
                  backgroundColor: chosen ? p.tintFill : p.fill3 }}>
                <View style={{ borderRadius: 14, borderWidth: chosen ? 1.5 : 0, borderColor: '#FFFFFF' }}>
                  <Logo account={a.id} size={chosen ? 25 : 28} symbol={look.symbol} color={p[look.hue]} />
                </View>
                <Txt v="subhead" weight="600" color={chosen ? '#FFFFFF' : p.label} numberOfLines={1}>{a.name}</Txt>
              </Press>
            </Animated.View>
          )
        })}
        <Animated.View layout={onPhone(MOVE)}>
          <Press onPress={onEdit} hitSlop={6} accessibilityLabel="Edit filters"
            style={{ width: H, height: H, borderRadius: H / 2, backgroundColor: p.fill3, alignItems: 'center', justifyContent: 'center' }}>
            <SF name="slider.horizontal.3" size={15} weight="semibold" color={p.label2} />
          </Press>
        </Animated.View>
      </ScrollView>
    </MaskedView>
  )
}

/** Opaque in the middle, clear at a faded edge: what the chips show through. */
function Mask({ left, right }: { left: boolean; right: boolean }) {
  return (
    <View style={{ flex: 1, flexDirection: 'row' }}>
      <Edge on={left} flip />
      <View style={{ flex: 1, backgroundColor: '#000' }} />
      <Edge on={right} />
    </View>
  )
}

function Edge({ on, flip }: { on: boolean; flip?: boolean }) {
  if (!on) return <View style={{ width: FADE, backgroundColor: '#000' }} />
  const id = flip ? 'chipFadeL' : 'chipFadeR'
  return (
    <Svg width={FADE} height="100%">
      <Defs>
        <LinearGradient id={id} x1={flip ? 1 : 0} y1={0} x2={flip ? 0 : 1} y2={0}>
          <Stop offset={0} stopColor="#000" stopOpacity={1} />
          <Stop offset={1} stopColor="#000" stopOpacity={0} />
        </LinearGradient>
      </Defs>
      <Rect width={FADE} height="100%" fill={`url(#${id})`} />
    </Svg>
  )
}
