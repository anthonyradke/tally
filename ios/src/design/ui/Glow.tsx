// The theme's glow, back from 3.x: two soft pools of the theme's colors behind the top of a screen, under the glass
// title bar, fading into the background. It stays put while the page scrolls over it. Classic has none.
import { StyleSheet, useColorScheme, View } from 'react-native'
import Svg, { Defs, RadialGradient, Rect, Stop } from 'react-native-svg'
import { usePalette } from '../theme'

const H = 560

export function Glow({ height = H }: { height?: number }) {
  const p = usePalette()
  const dark = useColorScheme() === 'dark'
  if (!p.glow) return null
  const [a, b] = p.glow
  const o = dark ? 0.46 : 0.34
  const id = `${a}${b}`.replace(/#/g, '')
  return (
    // Full width from a wrapper: a percentage width on the Svg itself resolved against a padded parent.
    <View pointerEvents="none" style={[StyleSheet.absoluteFill, { bottom: undefined, height }]}>
      <Svg width="100%" height="100%">
        <Defs>
          <RadialGradient id={`ga${id}`} cx="10%" cy="8%" rx="85%" ry="62%">
            <Stop offset="0" stopColor={a} stopOpacity={o} />
            <Stop offset="1" stopColor={a} stopOpacity={0} />
          </RadialGradient>
          <RadialGradient id={`gb${id}`} cx="95%" cy="0%" rx="80%" ry="55%">
            <Stop offset="0" stopColor={b} stopOpacity={o * 0.9} />
            <Stop offset="1" stopColor={b} stopOpacity={0} />
          </RadialGradient>
        </Defs>
        <Rect width="100%" height="100%" fill={`url(#ga${id})`} />
        <Rect width="100%" height="100%" fill={`url(#gb${id})`} />
      </Svg>
    </View>
  )
}
