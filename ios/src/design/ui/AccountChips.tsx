// Activity's second filter: every shown account as a chip with its bank's logo, in one row that scrolls sideways.
// A tap turns an account on or off at once (several can be on); with any on, a round × at the front clears them.
import { ScrollView, View } from 'react-native'
import Animated, { FadeIn, FadeOut, LinearTransition } from 'react-native-reanimated'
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
const MOVE = LinearTransition.duration(220)

/** `on`: the chosen accounts' ids. */
export function AccountChips({ accounts, on, onChange }: { accounts: Account[]; on: number[]; onChange: (ids: number[]) => void }) {
  const p = usePalette()
  if (accounts.length < 2) return null
  const flip = (id: number) => { tick(); onChange(on.includes(id) ? on.filter((x) => x !== id) : [...on, id]) }
  return (
    <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled"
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
            <Press onPress={() => flip(a.id)} haptic={false} accessibilityLabel={a.name} accessibilityState={{ selected: chosen }}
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
    </ScrollView>
  )
}
