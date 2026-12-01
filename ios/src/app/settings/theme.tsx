// Theme: Classic (Apple's own look) or one of the colored themes, each previewed as a little screen in the mode the
// phone is in: its background, its glow, a card and its accent. Choosing one washes the app into it (ThemeWash).
import { ScrollView, StyleSheet, useColorScheme, View, type GestureResponderEvent } from 'react-native'
import Svg, { Defs, RadialGradient, Rect, Stop } from 'react-native-svg'
import { success } from '@/design/haptics'
import { THEMES, type ThemeSpec } from '@/design/themes'
import { paletteFor, space, usePalette, useThemeChoice } from '@/design/theme'
import { Glow } from '@/design/ui/Glow'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Txt } from '@/design/ui/Txt'
import { useThemeWash } from '@/design/ui/ThemeWash'

function Preview({ spec, on }: { spec: ThemeSpec; on: boolean }) {
  const dark = useColorScheme() === 'dark'
  const cur = usePalette()
  const t = paletteFor(spec.id, dark)
  const choose = useThemeChoice((s) => s.set)
  const wash = useThemeWash((s) => s.start)
  const pick = (e: GestureResponderEvent) => {
    if (on) return
    wash({ from: cur.bg, color: t.tint, x: e.nativeEvent.pageX, y: e.nativeEvent.pageY })
    choose(spec.id)
    success()
  }
  const id = spec.id
  return (
    <Press onPress={pick} haptic={false} accessibilityLabel={spec.name} accessibilityState={{ selected: on }}
      style={{ width: '50%', padding: space.s, gap: space.s, alignItems: 'center' }}>
      <View style={{ alignSelf: 'stretch', height: 150, borderRadius: 22, borderCurve: 'continuous', overflow: 'hidden', backgroundColor: t.bg,
        borderWidth: on ? 3 : StyleSheet.hairlineWidth, borderColor: on ? cur.tint : cur.separator }}>
        {t.glow && (
          <Svg style={StyleSheet.absoluteFill}>
            <Defs>
              <RadialGradient id={`a${id}`} cx="10%" cy="10%" rx="90%" ry="70%">
                <Stop offset="0" stopColor={t.glow[0]} stopOpacity={dark ? 0.6 : 0.45} />
                <Stop offset="1" stopColor={t.glow[0]} stopOpacity={0} />
              </RadialGradient>
              <RadialGradient id={`b${id}`} cx="95%" cy="0%" rx="85%" ry="60%">
                <Stop offset="0" stopColor={t.glow[1]} stopOpacity={dark ? 0.55 : 0.4} />
                <Stop offset="1" stopColor={t.glow[1]} stopOpacity={0} />
              </RadialGradient>
            </Defs>
            <Rect width="100%" height="100%" fill={`url(#a${id})`} />
            <Rect width="100%" height="100%" fill={`url(#b${id})`} />
          </Svg>
        )}
        <View style={{ padding: 12, gap: 8 }}>
          <View style={{ width: 64, height: 10, borderRadius: 5, backgroundColor: t.title, marginTop: 14 }} />
          <View style={{ backgroundColor: t.card, borderRadius: 12, borderCurve: 'continuous', padding: 10, gap: 6 }}>
            <View style={{ width: '45%', height: 6, borderRadius: 3, backgroundColor: t.label2 }} />
            <View style={{ width: '70%', height: 10, borderRadius: 5, backgroundColor: t.label }} />
            <View style={{ flexDirection: 'row', gap: 4, alignItems: 'flex-end', height: 22 }}>
              {[0.4, 0.7, 0.5, 1, 0.6, 0.85].map((h, i) => <View key={i} style={{ flex: 1, height: 22 * h, borderRadius: 2, backgroundColor: t.tint }} />)}
            </View>
          </View>
        </View>
        {on && (
          <View style={{ position: 'absolute', right: 8, bottom: 8, backgroundColor: t.card, borderRadius: 12 }}>
            <SF name="checkmark.circle.fill" size={24} color={cur.tint} />
          </View>
        )}
      </View>
      <Txt v="subhead" weight={on ? '600' : '400'} tone={on ? 'label' : 'label2'}>{spec.name}</Txt>
    </Press>
  )
}

export default function ThemePicker() {
  const id = useThemeChoice((s) => s.id)
  return (
    <>
      <Glow />
      <ScrollView contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: 'transparent' }} contentContainerStyle={{ padding: space.s, paddingBottom: 60 }}>
        <View style={{ flexDirection: 'row', flexWrap: 'wrap' }}>
          {THEMES.map((t) => <Preview key={t.id} spec={t} on={t.id === id} />)}
        </View>
        <Txt v="footnote" tone="label2" style={{ paddingHorizontal: space.l, paddingTop: space.s }}>
          Each theme has a light and a dark look and follows the phone’s appearance.
        </Txt>
      </ScrollView>
    </>
  )
}
