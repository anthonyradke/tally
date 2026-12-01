// Select mode on a list of entries (Activity, an account's or a category's page): started from a row's menu
// ("Select"; in the web preview, a long press), rows then take a tap to choose them, and a glass bar floats over the
// bottom of the page with how many are chosen, Cancel, and Ask About These. Leaving the page ends it.
import { createContext, useCallback, useContext } from 'react'
import { View } from 'react-native'
import { useFocusEffect, useRoute } from 'expo-router'
import Animated, { FadeOut, Keyframe } from 'react-native-reanimated'
import { useSafeAreaInsets } from 'react-native-safe-area-context'
import { BlurView } from 'expo-blur'
import { GlassView, isLiquidGlassAvailable } from 'expo-glass-effect'
import { CITE_MAX, citeOf, endSelect, useSelect } from '../askCite'
import { tick } from '../haptics'
import { useLedger } from '../ledger'
import { EASE } from '../motion'
import { space, usePalette } from '../theme'
import { askAbout } from './CiteChip'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

/** The page a row is on, for select mode (null: a list that doesn't select, like an entry's "More at"). */
export const SelectScope = createContext<string | null>(null)
export const useSelectScope = () => useContext(SelectScope)

/** This page's select scope; select mode ends when the page loses focus (another tab, a pushed page). */
export function usePageScope(): string {
  const scope = useRoute().key
  useFocusEffect(useCallback(() => () => endSelect(scope), [scope]))
  return scope
}

const glass = process.env.EXPO_OS === 'ios' && isLiquidGlassAvailable()
const ENTER = new Keyframe({
  0: { opacity: 0, transform: [{ translateY: 16 }, { scale: 0.97 }] },
  100: { opacity: 1, transform: [{ translateY: 0 }, { scale: 1 }], easing: EASE },
}).duration(300)
/** Room for the tab bar under the bar. */
const TAB_BAR = 58

export function SelectBar({ scope }: { scope: string }) {
  const p = usePalette()
  const L = useLedger()
  const insets = useSafeAreaInsets()
  const on = useSelect((s) => s.scope === scope)
  const rows = useSelect((s) => (s.scope === scope ? s.rows : null))
  if (!on || !rows) return null
  const n = rows.length
  const ask = () => {
    const cites = rows.map((t) => {
      const c = L.cat.get(t.category_id)
      return citeOf(t, c?.type, c?.name)
    })
    endSelect(scope)
    askAbout(cites)
  }
  const body = (
    <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s, paddingLeft: space.s, paddingRight: 6, height: 52 }}>
      <Press feel="none" haptic={false} hitSlop={6} onPress={() => { tick(); endSelect(scope) }} accessibilityLabel="Cancel selecting"
        style={{ paddingHorizontal: space.m, height: 40, justifyContent: 'center' }}>
        <Txt v="body" tone="tint">Cancel</Txt>
      </Press>
      <View style={{ flex: 1 }} accessibilityLiveRegion="polite">
        <Txt v="subhead" weight="600" center numberOfLines={1}>{n === 0 ? 'Select Entries' : `${n} Selected`}</Txt>
        {n >= CITE_MAX ? <Txt v="caption2" tone="label2" center>Up to {CITE_MAX}</Txt> : null}
      </View>
      <Press onPress={ask} disabled={n === 0} accessibilityLabel={n === 1 ? 'Ask about this entry' : `Ask about these ${n} entries`}
        style={{ flexDirection: 'row', alignItems: 'center', gap: 6, paddingHorizontal: 14, height: 40, borderRadius: 20,
          backgroundColor: p.tintFill, opacity: n === 0 ? 0.4 : 1 }}>
        <SF name="bubble.left.and.text.bubble.right" size={15} color="#FFFFFF" weight="semibold" />
        <Txt v="subhead" weight="600" color="#FFFFFF">{n === 1 ? 'Ask About This' : 'Ask About These'}</Txt>
      </Press>
    </View>
  )
  return (
    <View pointerEvents="box-none" style={{ position: 'absolute', left: 0, right: 0, bottom: insets.bottom + TAB_BAR, alignItems: 'center' }}>
      <Animated.View entering={ENTER} exiting={FadeOut.duration(160)}
        style={{ width: '92%', maxWidth: 440, borderRadius: 26, shadowColor: '#000', shadowOpacity: 0.15, shadowRadius: 16, shadowOffset: { width: 0, height: 6 } }}>
        <View style={{ borderRadius: 26, overflow: 'hidden' }}>
          {glass ? <GlassView style={{ borderRadius: 26 }}>{body}</GlassView>
            : process.env.EXPO_OS === 'web' ? <View style={{ backgroundColor: p.card2 }}>{body}</View> // the list showed through the web's blur
            : <BlurView intensity={60} tint="systemChromeMaterial">{body}</BlurView>}
        </View>
      </Animated.View>
    </View>
  )
}
