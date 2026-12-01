// A label with a soft highlight sweeping across it while something is running, after T3 Code's live tool rows
// (THIRD_PARTY_NOTICES.md): a 72 pt band crosses the text in 1.35 s, rests 1.45 s, and goes again. T3 shapes the
// band with a gradient mask; here it's eight thin windows on a brighter copy of the text, each a little more opaque
// toward the middle, so it needs no masked view and draws the same on the web preview. Still under Reduce Motion.
import { useEffect, useState } from 'react'
import { StyleSheet, View, type TextStyle } from 'react-native'
import Animated, { Easing, useAnimatedStyle, useReducedMotion, useSharedValue, withDelay, withRepeat, withSequence, withTiming } from 'react-native-reanimated'
import { Txt } from './Txt'

const BAND = 72
const SLICES = 8
const SLICE = BAND / SLICES
// T3's mask stops (0, .12, .55, 1, .55, .12, 0 across the band) read at each slice's middle.
const WEIGHTS = [0.05, 0.25, 0.5, 0.9, 0.9, 0.5, 0.25, 0.05]
const SWEEP_MS = 1350
const REST_MS = 1450

export function Shimmer({ text, color, bright, style, active = true }: {
  text: string; color: string; bright: string; style?: TextStyle; active?: boolean
}) {
  const reduce = useReducedMotion()
  const [w, setW] = useState(0)
  const x = useSharedValue(-BAND)
  const on = active && !reduce && w > 0
  useEffect(() => {
    if (!on) return
    x.set(-BAND)
    x.set(withRepeat(withSequence(
      withTiming(w, { duration: SWEEP_MS, easing: Easing.inOut(Easing.quad) }),
      withDelay(REST_MS, withTiming(-BAND, { duration: 0 }))), -1))
  }, [on, w, x])
  const band = useAnimatedStyle(() => ({ transform: [{ translateX: x.value }] }))
  const back = useAnimatedStyle(() => ({ transform: [{ translateX: -x.value }] }))
  return (
    <View style={{ flexShrink: 1, minWidth: 0, overflow: 'hidden' }}>
      <Txt numberOfLines={1} color={color} style={style} onLayout={(e) => setW(e.nativeEvent.layout.width)}>{text}</Txt>
      {on ? (
        <Animated.View pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
          style={[{ position: 'absolute', top: 0, bottom: 0, left: 0, width: BAND }, band]}>
          {WEIGHTS.map((o, i) => (
            <View key={i} style={{ position: 'absolute', top: 0, bottom: 0, left: i * SLICE, width: SLICE, overflow: 'hidden', opacity: o }}>
              <Animated.View style={[{ position: 'absolute', top: 0, left: -i * SLICE, width: w }, back]}>
                <Txt numberOfLines={1} color={bright} style={style}>{text}</Txt>
              </Animated.View>
            </View>
          ))}
        </Animated.View>
      ) : null}
    </View>
  )
}

/** A small ring turning, for a row still running (T3's spinner, drawn as a three-quarter arc). */
export function Spinner({ size = 12, color }: { size?: number; color: string }) {
  const reduce = useReducedMotion()
  const turn = useSharedValue(0)
  useEffect(() => {
    if (reduce) return
    turn.set(withRepeat(withTiming(360, { duration: 800, easing: Easing.linear }), -1, false))
  }, [reduce, turn])
  const spin = useAnimatedStyle(() => ({ transform: [{ rotate: `${turn.value}deg` }] }))
  const b = Math.max(1.5, size / 8)
  return (
    <Animated.View style={[{ width: size, height: size }, spin]}>
      <View style={[StyleSheet.absoluteFill, { borderRadius: size, borderWidth: b, borderColor: color, opacity: 0.25 }]} />
      <View style={[StyleSheet.absoluteFill, { borderRadius: size, borderWidth: b, borderColor: 'transparent', borderTopColor: color, borderRightColor: color }]} />
    </Animated.View>
  )
}
