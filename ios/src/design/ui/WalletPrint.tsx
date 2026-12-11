// Printed artwork for an account without a photo. The entire engraving is one vector path. Each turn
// traces a different section of the same twisted ring, like the fine lines on a banknote.
import { memo, useId } from 'react'
import { StyleSheet } from 'react-native'
import Svg, { Defs, G, LinearGradient, Path, RadialGradient, Rect, Stop } from 'react-native-svg'

function engraving(twists: number, phase: number) {
  const strokes: string[] = []
  for (let k = 0; k < 98; k++) {
    const t = 2 * Math.PI * k / 98
    const roll = twists * t + phase
    const r = 82 + 12 * Math.sin(roll)
    const x = r * Math.cos(t), y = r * Math.sin(t)
    const major = 51 + 5 * Math.cos(roll), minor = 18 + 10 * Math.sin(roll)
    const angle = t + 0.9 * Math.cos(roll)
    const ux = major * Math.cos(angle), uy = major * Math.sin(angle)
    const vx = -minor * Math.sin(angle), vy = minor * Math.cos(angle)
    const point = (u: number, v: number) => `${(x + u * ux + v * vx).toFixed(1)},${(y + u * uy + v * vy).toFixed(1)}`
    const c = 0.552285
    strokes.push(`M${point(1, 0)} C${point(1, c)} ${point(c, 1)} ${point(0, 1)} S${point(-1, c)} ${point(-1, 0)} S${point(-c, -1)} ${point(0, -1)} S${point(1, -c)} ${point(1, 0)}Z`)
  }
  return strokes.join('')
}

const patterns = [engraving(3, 0.3), engraving(4, 1.2), engraving(5, 0)]

export const WalletPrint = memo(function WalletPrint({ from, to, light, seed, credit }: {
  from: string; to: string; light: boolean; seed: number; credit: boolean
}) {
  const id = 'foil' + useId().replace(/[^a-z0-9]/gi, '')
  const foil = light ? '#172332' : '#FFFFFF'
  return (
    <Svg width="100%" height="100%" viewBox="0 0 360 227" style={StyleSheet.absoluteFill}>
      <Defs>
        <LinearGradient id={id} x1="0%" y1="85%" x2="95%" y2="5%">
          <Stop offset="0" stopColor={from} />
          <Stop offset="0.58" stopColor={to} />
          <Stop offset="1" stopColor={from} />
        </LinearGradient>
        <RadialGradient id={id + 'bloom'} cx="76%" cy="65%" rx="52%" ry="66%">
          <Stop offset="0" stopColor="#E8FFFF" stopOpacity={light ? 0.6 : 0.24} />
          <Stop offset="1" stopColor="#C7FBFF" stopOpacity={0} />
        </RadialGradient>
        <LinearGradient id={id + 'ink'} x1="0%" y1="0%" x2="18%" y2="100%">
          <Stop offset="0.25" stopColor={foil} stopOpacity={0} />
          <Stop offset="0.45" stopColor={foil} stopOpacity={0.26} />
          <Stop offset="0.67" stopColor={foil} stopOpacity={0.65} />
          <Stop offset="1" stopColor={foil} stopOpacity={0.12} />
        </LinearGradient>
        <LinearGradient id={id + 'metal'} x1="10%" y1="95%" x2="90%" y2="5%">
          <Stop offset="0" stopColor="#8D7762" />
          <Stop offset="0.3" stopColor="#E7CCA1" />
          <Stop offset="0.52" stopColor="#FFF5D6" />
          <Stop offset="0.78" stopColor="#C3AD8C" />
          <Stop offset="1" stopColor="#F0DEBB" />
        </LinearGradient>
        <LinearGradient id={id + 'satin'} x1="0%" y1="0%" x2="100%" y2="25%">
          <Stop offset="0" stopColor="#FFFFFF" stopOpacity={0.09} />
          <Stop offset="0.34" stopColor="#FFFFFF" stopOpacity={0} />
          <Stop offset="0.57" stopColor="#FFFFFF" stopOpacity={0.11} />
          <Stop offset="0.7" stopColor="#FFFFFF" stopOpacity={0} />
          <Stop offset="1" stopColor="#FFFFFF" stopOpacity={0.09} />
        </LinearGradient>
      </Defs>
      <Rect width={360} height={227} fill={`url(#${id})`} />
      <Rect width={360} height={227} fill={`url(#${id}bloom)`} />
      <G transform="translate(290 149) scale(1 0.86)">
        <Path d={patterns[seed % patterns.length]} fill="none" stroke={`url(#${id}ink)`} strokeWidth={0.7} />
        {/* The lowercase t of the app icon, stamped in the center of the engraving. */}
        <Path d="M-4 -14 V7 Q-4 14 2 14 Q6 14 9 9 M-10 -6 H5" fill="none" stroke={foil}
          strokeWidth={5.6} strokeLinecap="round" strokeOpacity={0.82} />
      </G>
      {credit && (
        <G transform="translate(22 94)">
          <Rect width={40} height={31} rx={6} fill={`url(#${id}metal)`} stroke="#493B30" strokeOpacity={0.6} strokeWidth={0.75} />
          <Path d="M12 0L16 5H24L28 0 M16 5Q12 5 12 10V21Q12 26 16 26H24Q28 26 28 21V10Q28 5 24 5
            M0 10H12M0 21H12 M28 10H40M28 21H40 M12 31L16 26M24 26L28 31"
            fill="none" stroke="#5F513E" strokeWidth={0.8} strokeOpacity={0.75} />
        </G>
      )}
      <Rect width={360} height={227} fill={`url(#${id}satin)`} />
    </Svg>
  )
})
