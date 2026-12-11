import { memo, useEffect, useId, type ReactNode } from 'react'
import { StyleSheet, View } from 'react-native'
import Animated, { useAnimatedStyle, useReducedMotion, useSharedValue, withSpring, type SharedValue } from 'react-native-reanimated'
import Svg, { Defs, LinearGradient, Path, RadialGradient, Rect, Stop } from 'react-native-svg'
import { alpha, space, springs, type as styles, usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'

export const paper = '#F7FCFB'
export const muted = '#B3C5C8'
export const ink = '#08151C'

// A single engraved line repeated across the shoulder of the statement, like a banknote.
// Its curves stop above the plot so they can never be mistaken for a second data series.
const thread = Array.from({ length: 42 }, (_, i) =>
  `M${102 + i * 3},-10 C${203 + i},${100 - i * 2.3} ${287 + 0.9 * i},${-63 + i * 5.4} 388,${28 + 2.3 * i}`).join(' ')

const Engraving = memo(function Engraving() {
  const p = usePalette()
  const id = 'wash' + useId().replace(/[^a-z0-9]/gi, '')
  return (
    <View pointerEvents="none" style={StyleSheet.absoluteFill}>
      <Svg width="100%" height="100%">
        <Defs>
          <RadialGradient id={id} cx="96%" cy="2%" rx="88%" ry="71%">
            <Stop offset="0" stopColor={p.plot} stopOpacity={0.36} />
            <Stop offset="0.6" stopColor={p.tintFill} stopOpacity={0.2} />
            <Stop offset="1" stopColor={p.tintFill} stopOpacity={0} />
          </RadialGradient>
        </Defs>
        <Rect width="100%" height="100%" fill={`url(#${id})`} />
      </Svg>
      <Svg width="100%" height={138} viewBox="0 0 370 138" preserveAspectRatio="none" style={{ position: 'absolute' }}>
        <Defs>
          <LinearGradient id={id + 'lines'} x1="30%" y1="0%" x2="100%" y2="0%">
            <Stop offset="0" stopColor={p.plot} stopOpacity={0} />
            <Stop offset="0.62" stopColor={p.plot} stopOpacity={0.18} />
            <Stop offset="1" stopColor={p.plot} stopOpacity={0.5} />
          </LinearGradient>
        </Defs>
        <Path d={thread} stroke={`url(#${id}lines)`} strokeWidth={0.65} fill="none" />
      </Svg>
    </View>
  )
})

export function Statement({ children }: { children: ReactNode }) {
  return (
    <View style={{ backgroundColor: ink, borderRadius: 29, borderCurve: 'continuous', overflow: 'hidden', padding: space.xl,
      gap: space.m, borderWidth: StyleSheet.hairlineWidth, borderColor: 'rgba(195,247,238,0.2)' }}>
      <Engraving />
      {children}
    </View>
  )
}

export function PeriodArrows({ older, newer, step, dark }: {
  older: boolean; newer: boolean; step: (by: -1 | 1) => void; dark?: boolean
}) {
  const p = usePalette()
  return (
    <View style={{ flexDirection: 'row', gap: 10, alignItems: 'center' }}>
      {([-1, 1] as const).map((by) => {
        const disabled = by < 0 ? !older : !newer
        return (
          <Press key={by} onPress={() => step(by)} disabled={disabled} hitSlop={5}
            accessibilityLabel={by < 0 ? 'Earlier' : 'Later'}
            style={{ backgroundColor: dark ? alpha(ink, 0.48) : p.fill3, borderWidth: dark ? StyleSheet.hairlineWidth : 0, borderColor: alpha(paper, 0.24), width: 35, height: 35, borderRadius: 18, alignItems: 'center', justifyContent: 'center', opacity: disabled ? 0.38 : 1 }}>
            <SF name={by < 0 ? 'chevron.left' : 'chevron.right'} size={15} weight="semibold" color={dark ? paper : p.label} />
          </Press>
        )
      })}
    </View>
  )
}

// The ink changes as the highlight actually crosses a label, even if another tap reverses it.
function RangeLabel({ label, position, index, dark }: { label: string; position: SharedValue<number>; index: number; dark?: boolean }) {
  const p = usePalette()
  const look = useAnimatedStyle(() => {
    const covered = Math.abs(position.value - index) < 0.5
    return { color: dark ? (covered ? ink : muted) : (covered ? p.label : p.label2) }
  })
  return (
    <Animated.Text numberOfLines={1} adjustsFontSizeToFit style={[styles.footnote, { fontWeight: '600' }, look]}>
      {label}
    </Animated.Text>
  )
}

export function RangePicker<T extends string>({ options, value, onChange, dark }: {
  options: [T, string][]; value: T; onChange: (v: T) => void; dark?: boolean
}) {
  const p = usePalette()
  const index = Math.max(0, options.findIndex(([key]) => key === value))
  const position = useSharedValue(index)
  const reduce = useReducedMotion()
  useEffect(() => { position.set(reduce ? index : withSpring(index, springs.snappy)) }, [position, index, reduce])
  const count = options.length
  const slide = useAnimatedStyle(() => ({ left: `${position.value * 100 / count}%` }))
  return (
    <View style={{ backgroundColor: dark ? alpha(paper, 0.07) : p.fill3, borderRadius: 24, padding: 3 }}>
      <View style={{ flexDirection: 'row', alignItems: 'center' }}>
        <Animated.View pointerEvents="none" style={[{ position: 'absolute', top: 0, bottom: 0, width: `${100 / count}%`,
          borderRadius: 22, backgroundColor: dark ? p.plot : p.card }, slide]} />
        {options.map(([key, label], i) => {
          const on = value === key
          return (
            <Press key={key} accessibilityState={{ selected: on }} hitSlop={{ top: 4, bottom: 4 }} onPress={() => onChange(key)}
              style={{ flex: 1, minHeight: 36, paddingVertical: 6, alignItems: 'center', justifyContent: 'center' }}>
              <RangeLabel label={label} position={position} index={i} dark={dark} />
            </Press>
          )
        })}
      </View>
    </View>
  )
}
