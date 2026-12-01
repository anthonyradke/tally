// "Watch December so far": opens a month as a story (app/story.tsx). A capsule in the theme's two glow colors (Classic:
// its emerald into teal), the way 3.x's Watch button was.
import { StyleSheet, View } from 'react-native'
import { router } from 'expo-router'
import Svg, { Defs, LinearGradient, Rect, Stop } from 'react-native-svg'
import { fromISO } from '@/lib/dates'
import { usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

export function storyColors(p: ReturnType<typeof usePalette>): [string, string] {
  return p.glow ? [p.glow[0], p.glow[1]] : [p.tintFill, '#1E8FB8']
}

export function WatchButton({ month, going }: { month: string; going: boolean }) {
  const p = usePalette()
  const [a, b] = storyColors(p)
  const name = fromISO(month).toLocaleDateString('en-US', { month: 'long' })
  const label = going ? `Watch ${name} So Far` : `Watch ${name}`
  return (
    <Press onPress={() => router.push({ pathname: '/story', params: { month } })} accessibilityLabel={label}
      style={{ height: 44, borderRadius: 22, overflow: 'hidden', alignItems: 'center', justifyContent: 'center' }}>
      <View style={StyleSheet.absoluteFill}>
        <Svg width="100%" height="100%">
          <Defs>
            <LinearGradient id={`w${a}${b}`.replace(/#/g, '')} x1="0" y1="0" x2="1" y2="0">
              <Stop offset="0" stopColor={a} />
              <Stop offset="1" stopColor={b} />
            </LinearGradient>
          </Defs>
          <Rect width="100%" height="100%" fill={`url(#${`w${a}${b}`.replace(/#/g, '')})`} />
        </Svg>
        <View style={[StyleSheet.absoluteFill, { backgroundColor: 'rgba(0,0,0,0.12)' }]} />
      </View>
      <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
        <SF name="play.fill" size={14} color="#FFFFFF" />
        <Txt v="headline" color="#FFFFFF">{label}</Txt>
      </View>
    </Press>
  )
}
