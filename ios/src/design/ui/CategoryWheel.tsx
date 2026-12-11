import { memo, useId, useState } from 'react'
import { StyleSheet, View } from 'react-native'
import { Gesture, GestureDetector } from 'react-native-gesture-handler'
import Animated, { useAnimatedStyle, useReducedMotion, useSharedValue, withSpring, withTiming } from 'react-native-reanimated'
import { scheduleOnRN } from 'react-native-worklets'
import Svg, { Circle, Defs, LinearGradient, Path, Stop } from 'react-native-svg'
import type { Category } from '@/lib/api'
import { formatCents } from '@/lib/money'
import { inkFor } from '../color'
import { tick } from '../haptics'
import { categoryLook } from '../look'
import { usePalette } from '../theme'
import { SF } from './SF'
import { Txt } from './Txt'

const SIZE = 240, C = SIZE / 2, OUT = 104, IN = 68, MID = (OUT + IN) / 2
const TURN = 2 * Math.PI
const point = (r: number, a: number) => `${(C + r * Math.sin(a)).toFixed(3)} ${(C - r * Math.cos(a)).toFixed(3)}`

// Clockwise from noon. Narrow slices give up their corner radius and gutter before losing their share.
function sector(start: number, end: number) {
  const gap = Math.min(0.023, (end - start) / 8)
  const a = start + gap, b = end - gap
  const r = Math.min(9, (b - a) * IN * 0.48)
  const arc = (radius: number, reverse: boolean) => {
    const d = r / radius
    return `A${radius} ${radius} 0 ${b - a - 2 * d > Math.PI ? 1 : 0} ${reverse ? 0 : 1} ${point(radius, reverse ? a + d : b - d)}`
  }
  return [
    `M${point(OUT, a + r / OUT)}`, arc(OUT, false),
    `Q${point(OUT, b)} ${point(OUT - r, b)} L${point(IN + r, b)}`,
    `Q${point(IN, b)} ${point(IN, b - r / IN)}`, arc(IN, true),
    `Q${point(IN, a)} ${point(IN + r, a)} L${point(OUT - r, a)}`,
    `Q${point(OUT, a)} ${point(OUT, a + r / OUT)}Z`,
  ].join(' ')
}

const marks = Array.from({ length: 100 }, (_, i) => {
  const a = i * TURN / 100
  return `M${point(112, a)} L${point(i % 5 === 0 ? 118 : 114, a)}`
}).join(' ')

const Slice = memo(function Slice({ start, end, name, type, emphasis }: {
  start: number; end: number; name: string; type: Category['type']; emphasis: number
}) {
  const p = usePalette()
  const reduce = useReducedMotion()
  const id = 'bevel' + useId().replace(/[^a-z0-9]/gi, '')
  const { symbol, hue } = categoryLook({ name, type })
  const mid = (start + end) / 2
  const path = sector(start, end)
  const motion = useAnimatedStyle(() => {
    const scale = 1 + emphasis * 0.048
    const opacity = emphasis < 0 ? 0.42 : 1
    return {
      opacity: reduce ? opacity : withTiming(opacity, { duration: 155 }),
      transform: [{ scale: reduce ? scale : withSpring(scale, { stiffness: 385, damping: 38 }) }],
    }
  })
  return (
    <Animated.View style={[StyleSheet.absoluteFill, motion]}>
      <Svg width={SIZE} height={SIZE}>
        <Defs>
          <LinearGradient id={id} x1="0%" x2="35%" y1="0%" y2="100%">
            <Stop offset="0" stopColor="#FFFFFF" stopOpacity={0.25} />
            <Stop offset="0.54" stopColor="#FFFFFF" stopOpacity={0} />
            <Stop offset="1" stopColor="#241615" stopOpacity={0.14} />
          </LinearGradient>
        </Defs>
        <Path d={path} fill={p[hue]} />
        <Path d={path} fill={`url(#${id})`} stroke="#FFFFFF" strokeWidth={0.85} strokeOpacity={0.22} />
      </Svg>
      {(end - start) * MID > 31 && (
        <View style={{ position: 'absolute', left: C + MID * Math.sin(mid) - 9, top: C - MID * Math.cos(mid) - 9 }}>
          <SF name={symbol} size={18} color={inkFor(p[hue])} weight="semibold" />
        </View>
      )}
    </Animated.View>
  )
})

type Item = { c: Category; v: number }

/** A tap locks a category in place. A held finger travels around the dial, leaving the center free to open it. */
export function CategoryWheel({ list, open }: { list: Item[]; open: (id: number) => void }) {
  const p = usePalette()
  const [id, setId] = useState<number | null>(null)
  const total = list.reduce((sum, x) => sum + x.v, 0)
  const positive = list.filter((x) => x.v > 0)
  const sum = positive.reduce((sum, x) => sum + x.v, 0)
  const stops: number[] = []
  let running = 0
  for (const { v } of positive) { running += v; stops.push(running / sum * TURN) }
  const selected = positive.findIndex(({ c }) => c.id === id)
  const active = positive[selected]
  const amount = formatCents(active?.v ?? total)
  const label = active?.c.name ?? (total === sum ? 'Total' : 'Net total')
  const share = active ? (active.v / sum < 0.01 ? '<1%' : `${Math.round(active.v / sum * 100)}%`) : ''
  const choose = (i: number) => { tick(); setId(positive[i]?.c.id ?? null) }
  const center = () => { if (active) open(active.c.id) }
  const last = useSharedValue(-1)
  const locate = (x: number, y: number, tap: boolean) => {
    'worklet'
    const dx = x - C, dy = y - C
    const radius = Math.sqrt(dx * dx + dy * dy)
    if (radius < IN - 5) {
      if (tap) scheduleOnRN(center)
      return
    }
    if (radius > C + (tap ? 0 : 28)) return
    const angle = (Math.atan2(dx, -dy) + TURN) % TURN
    const i = stops.findIndex((end) => angle < end)
    if (i < 0 || (!tap && i === last.value)) return
    last.value = i
    scheduleOnRN(choose, tap && i === selected ? -1 : i)
  }
  const scrub = Gesture.Pan().enabled(!!sum).activateAfterLongPress(160)
    .onStart((e) => { last.value = selected; locate(e.x, e.y, false) })
    .onUpdate((e) => { locate(e.x, e.y, false) })
  const tap = Gesture.Tap().enabled(!!sum).onEnd((e, ok) => { if (ok) locate(e.x, e.y, true) })
  return (
    <GestureDetector gesture={Gesture.Race(scrub, tap)} touchAction="pan-y" userSelect="none">
      <View collapsable={false} style={{ width: SIZE, height: SIZE, alignSelf: 'center' }} accessible
        accessibilityRole={sum ? 'adjustable' : 'text'} accessibilityLabel="Categories"
        accessibilityValue={{ text: [label, amount, share].filter(Boolean).join(', ') }}
        accessibilityHint={active ? 'Double tap to see entries' : undefined}
        accessibilityActions={sum ? [{ name: 'increment' }, { name: 'decrement' }, ...(active ? [{ name: 'activate' }] : [])] : []}
        onAccessibilityAction={({ nativeEvent: { actionName } }) => {
          if (actionName === 'activate') center()
          else if (actionName === 'increment') choose(selected + 1)
          else if (actionName === 'decrement') choose(selected < 0 ? positive.length - 1 : selected - 1)
        }}>
        <View pointerEvents="none" style={[StyleSheet.absoluteFill, { alignItems: 'center', justifyContent: 'center' }]}>
          <Svg width={SIZE} height={SIZE} style={StyleSheet.absoluteFill}>
            <Path d={marks} stroke={p.label3} strokeLinecap="round" strokeWidth={1.2} />
            {!sum && <Circle cx={C} cy={C} r={MID} stroke={p.fill3} strokeWidth={OUT - IN} fill="none" />}
          </Svg>
          {positive.map(({ c }, i) => (
            <Slice key={c.id} start={stops[i - 1] ?? 0} end={stops[i]} name={c.name} type={c.type}
              emphasis={!active ? 0 : selected === i ? 1 : -1} />
          ))}
          <View style={{ width: 123, gap: 2, alignItems: 'center' }}>
            <Txt center v="footnote" tone="label2" weight="500" maxFontSizeMultiplier={1.15} numberOfLines={1}>{label}</Txt>
            <Txt center num v="title2" weight="700" numberOfLines={1} maxFontSizeMultiplier={1} adjustsFontSizeToFit
              style={{ fontSize: Math.min(25, 212 / amount.length), letterSpacing: -0.65 }}>{amount}</Txt>
            {active && (
              <View style={{ flexDirection: 'row', alignItems: 'center', gap: 3 }}>
                <Txt v="footnote" tone="tint" weight="600" maxFontSizeMultiplier={1.15}>{share}</Txt>
                <SF name="chevron.right" size={11} color={p.tint} weight="semibold" />
              </View>
            )}
          </View>
        </View>
      </View>
    </GestureDetector>
  )
}
