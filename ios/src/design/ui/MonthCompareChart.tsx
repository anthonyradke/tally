// Cumulative spending for the selected month and the one before it. Hold and slide or adjust with VoiceOver.
import { useEffect, useId, useMemo, useState } from 'react'
import { View } from 'react-native'
import { Gesture, GestureDetector } from 'react-native-gesture-handler'
import Animated, { interpolate, useAnimatedStyle, useReducedMotion, useSharedValue, withTiming } from 'react-native-reanimated'
import { scheduleOnRN } from 'react-native-worklets'
import Svg, { Defs, LinearGradient, Path, Stop } from 'react-native-svg'
import { formatCents } from '@/lib/money'
import { fromISO, lastOfMonth } from '@/lib/dates'
import { tick } from '../haptics'
import { EASE } from '../motion'
import { alpha, space, usePalette } from '../theme'
import { compareOn, ordinal, type MonthCompare } from '../trends'
import { curve, lineScale } from './curve'
import { ink, muted, paper } from './Statement'
import { Txt } from './Txt'

const H = 125 // the plot
const SCALE_W = 44 // the scale's labels on the right
const PAD = 7 // keeps the end dot inside the plot
const HOLD = 160 // ms before a touch on the plot starts reading days
const DOT = 13 // with its ring in the card's color
const TICKS = [1, 8, 15, 22]

const monthLong = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { month: 'long' })
const monthShort = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { month: 'short' })

export function MonthCompareChart({ data, day, onDay }: { data: MonthCompare; day: number | null; onDay: (d: number | null) => void }) {
  const p = usePalette()
  const reduce = useReducedMotion()
  const fillId = `cmp${useId().replace(/[^a-zA-Z0-9]/g, '')}`
  const [w, setW] = useState(0)
  const plotW = Math.max(0, w - SCALE_W)
  const prevColor = muted
  const lineColor = p.plot

  const geo = useMemo(() => {
    if (!data || plotW <= 0) return null
    const scale = lineScale([...data.cur, ...(data.prev ?? [])], H - PAD * 2)
    const X = (i: number) => (data.days <= 1 ? plotW / 2 : PAD + (i / (data.days - 1)) * (plotW - PAD * 2))
    const Y = (v: number) => PAD + scale.y(v)
    const slots = Array.from({ length: data.days }, (_, i) => X(i))
    const curY = data.cur.map(Y)
    const prevY = (data.prev ?? []).map(Y)
    const line = curve(slots.slice(0, curY.length), curY)
    const base = Y(Math.max(scale.lo, 0) === 0 ? 0 : scale.lo)
    const area = curY.length > 1 ? `${line} L${slots[curY.length - 1].toFixed(1)},${base.toFixed(1)} L${slots[0].toFixed(1)},${base.toFixed(1)} Z` : ''
    return { scale, slots, curY, prevY, line, area, prev: curve(slots.slice(0, prevY.length), prevY), grid: scale.grid.map((g) => ({ ...g, y: PAD + g.y })) }
  }, [data, plotW])

  // The finger's day as a slot index (-1: at rest), read on the UI thread so the hairline and dots keep up with it.
  const at = useSharedValue(-1)
  const last = Math.max(data.cur.length, data.prev?.length ?? 0) - 1 // the furthest day with a line to read
  const report = (i: number) => {
    if (i >= 0) tick()
    onDay(i < 0 ? null : i + 1)
  }
  const slots = geo?.slots ?? []
  const move = (x: number, toggle = false) => {
    'worklet'
    if (last < 0 || slots.length === 0) return
    const span = Math.max(1, plotW - PAD * 2)
    const i = Math.max(0, Math.min(last, Math.round(((x - PAD) / span) * (slots.length - 1))))
    const next = toggle && i === at.value ? -1 : i
    if (next !== at.value) { at.value = next; scheduleOnRN(report, next) }
  }
  const end = () => {
    'worklet'
    if (at.value !== -1) { at.value = -1; scheduleOnRN(report, -1) }
  }
  // A tap pins one date for a closer read. A horizontal drag or a hold reads it until release.
  // Only the gesture which wins the race should clear the cursor.
  const hold = Gesture.Pan().activateAfterLongPress(HOLD).failOffsetY([-9, 9])
    .onStart((e) => { move(e.x) }).onUpdate((e) => { move(e.x) }).onEnd(() => { end() })
  const slide = Gesture.Pan().activeOffsetX([-7, 7]).failOffsetY([-9, 9])
    .onStart((e) => { move(e.x) }).onUpdate((e) => { move(e.x) }).onEnd(() => { end() })
  const tap = Gesture.Tap().maxDistance(8).onEnd((e, success) => { if (success) move(e.x, true) })
  const scrub = Gesture.Race(slide, hold, tap)

  // The lines draw in from the left once there's something to draw; the dot arrives as they finish.
  const drawn = useSharedValue(reduce ? 1 : 0)
  useEffect(() => {
    if (geo && drawn.value === 0) drawn.set(withTiming(1, { duration: 520, easing: EASE }))
  }, [geo, drawn])
  const reveal = useAnimatedStyle(() => ({ width: (plotW + 2) * drawn.value }), [plotW])

  const curY = geo?.curY ?? []
  const prevY = geo?.prevY ?? []
  const rule = useAnimatedStyle(() => {
    const i = at.value
    return { opacity: i < 0 ? 0 : 1, transform: [{ translateX: (slots[Math.max(0, i)] ?? 0) - 0.5 }] }
  }, [slots])
  const curDot = useAnimatedStyle(() => {
    const i = at.value
    const k = i < 0 ? curY.length - 1 : i
    const shown = k < curY.length && k >= 0 ? 1 : 0
    return { opacity: shown * interpolate(drawn.value, [0.7, 1], [0, 1], 'clamp'),
      transform: [{ translateX: (slots[Math.max(0, k)] ?? 0) - DOT / 2 }, { translateY: (curY[Math.min(Math.max(0, k), curY.length - 1)] ?? 0) - DOT / 2 }] }
  }, [slots, curY])
  const halo = useAnimatedStyle(() => {
    const k = at.value < 0 ? curY.length - 1 : at.value
    return { opacity: k < 0 || k >= curY.length ? 0 : interpolate(drawn.value, [0.7, 1], [0, 1], 'clamp'),
      transform: [{ translateX: (slots[k] ?? 0) - 13 }, { translateY: (curY[k] ?? 0) - 13 }, { scale: at.value < 0 ? 1 : 1.2 }] }
  }, [slots, curY])
  const prevDot = useAnimatedStyle(() => {
    const i = at.value
    const k = Math.min(Math.max(0, i), prevY.length - 1)
    return { opacity: i < 0 || !prevY.length ? 0 : 1, transform: [{ translateX: (slots[Math.max(0, i)] ?? 0) - DOT / 2 }, { translateY: (prevY[k] ?? 0) - DOT / 2 }] }
  }, [slots, prevY])

  const today = data.cur.length
  const voDay = day ?? today
  const read = compareOn(data, voDay)
  const wholeMonth = day === null && today === Number(lastOfMonth(data.month).slice(8))
  const previous = wholeMonth ? data.prev?.at(-1) ?? null : read.prev
  const marker = slots[voDay - 1]
  const prevName = monthLong(data.prevMonth)
  const voText = [
    read.cur === null ? '' : `${monthLong(data.month)} ${voDay}, ${formatCents(read.cur)}`,
    previous === null ? '' : `${prevName} by the ${ordinal(wholeMonth ? data.prev!.length : Math.min(voDay, data.prev!.length))}, ${formatCents(previous)}`,
  ].filter(Boolean).join('. ')
  const step = (dir: 1 | -1) => {
    if (!data || last < 0) return
    const next = Math.max(1, Math.min(last + 1, voDay + dir))
    tick()
    at.set(next === today ? -1 : next - 1)
    onDay(next === today ? null : next)
  }

  return (
    <View style={{ gap: space.s }}>
      <View onLayout={(e) => setW(e.nativeEvent.layout.width)} accessible accessibilityRole="adjustable"
        accessibilityLabel={[monthLong(data.month), data.prev && prevName].filter(Boolean).join(' and ')} accessibilityValue={{ text: voText }} accessibilityHint="Tap to pin a day, or slide to compare dates."
        accessibilityActions={[{ name: 'increment' }, { name: 'decrement' }]}
        onAccessibilityAction={(e) => step(e.nativeEvent.actionName === 'increment' ? 1 : -1)}>
        <View style={{ height: H }}>
          {/* A fine dotted scale keeps the two series legible where they run almost level. */}
          {geo && <Svg width={plotW} height={H} style={{ position: 'absolute' }}>
            {geo.grid.map((g) => (
              <Path key={g.value} d={`M0,${g.y} H${plotW}`} stroke={paper} strokeOpacity={0.24} strokeLinecap="round"
                strokeDasharray={g.value ? '1 5' : undefined} strokeWidth={0.7} />
            ))}
          </Svg>}
          {(geo?.grid ?? []).map((g) => (
            <Txt key={`l${g.value}`} v="caption2" color={muted} num numberOfLines={1}
              style={{ position: 'absolute', right: 0, width: SCALE_W, textAlign: 'right', top: g.y - 7 }}>{g.label}</Txt>
          ))}
          <GestureDetector gesture={scrub} touchAction="pan-y" userSelect="none">
            <View collapsable={false} style={{ position: 'absolute', left: 0, top: 0, width: plotW, height: H }}>
              {geo && (
                <Animated.View pointerEvents="none" style={[{ height: H, overflow: 'hidden' }, reveal]}>
                  <Svg width={plotW} height={H}>
                    <Defs>
                      <LinearGradient id={fillId} x1="0" y1="0" x2="0" y2="1">
                        <Stop offset="0" stopColor={lineColor} stopOpacity={0.48} />
                        <Stop offset="1" stopColor={lineColor} stopOpacity={0} />
                      </LinearGradient>
                    </Defs>
                    {geo.prev ? <Path d={geo.prev} stroke={prevColor} strokeOpacity={0.72} strokeWidth={1.8} strokeDasharray="4 5" fill="none" strokeLinecap="round" strokeLinejoin="round" /> : null}
                    {geo.area ? <Path d={geo.area} fill={`url(#${fillId})`} /> : null}
                    <Path d={geo.line} stroke={lineColor} strokeOpacity={0.14} strokeWidth={8} fill="none" strokeLinecap="round" strokeLinejoin="round" />
                    <Path d={geo.line} stroke={lineColor} strokeWidth={2.7} fill="none" strokeLinecap="round" strokeLinejoin="round" />
                  </Svg>
                </Animated.View>
              )}
              <Animated.View pointerEvents="none" style={[{ position: 'absolute', top: 0, height: H, left: 0, width: 1, backgroundColor: muted }, rule]} />
              <Animated.View pointerEvents="none" style={[{ position: 'absolute', top: 0, left: 0, width: 26, height: 26, borderRadius: 13,
                backgroundColor: alpha(lineColor, 0.18), borderWidth: 1, borderColor: alpha(lineColor, 0.32) }, halo]} />
              <Animated.View pointerEvents="none" style={[dotStyle(prevColor, ink), prevDot]} />
              <Animated.View pointerEvents="none" style={[dotStyle(lineColor, ink), curDot]} />
            </View>
          </GestureDetector>
        </View>
        <View style={{ height: 32, width: plotW }}>
          {geo && <Svg width={plotW} height={8}>
            <Path d={slots.map((x, i) => `M${x},1 v${i % 7 === 0 || i === slots.length - 1 ? 6 : 3}`).join(' ')} stroke={muted} strokeOpacity={0.55} strokeWidth={1} />
          </Svg>}
          {geo && [...TICKS, data.days].map((d) => (
            <Txt key={d} v="caption2" color={muted} num numberOfLines={1}
              style={{ position: 'absolute', top: 12, width: 32, left: geo.slots[d - 1] - 16, textAlign: 'center',
                opacity: Math.abs(geo.slots[d - 1] - marker) < 36 ? 0 : 1 }}>{d}</Txt>
          ))}
          {marker != null && (
            <View style={{ position: 'absolute', top: 8, left: Math.max(-7, Math.min(plotW - 40, marker - 24)),
              width: 48, paddingVertical: 3, borderRadius: 10, backgroundColor: day === null ? alpha(lineColor, 0.14) : paper }}>
              <Txt v="caption2" num center weight="600" color={day === null ? lineColor : ink} maxFontSizeMultiplier={1.08}>
                {monthShort(read.cur === null ? data.prevMonth : data.month)} {voDay}
              </Txt>
            </View>
          )}
        </View>
      </View>
      <View style={{ flexDirection: 'row', gap: space.m, justifyContent: 'space-between' }} accessible={false} importantForAccessibility="no-hide-descendants">
        <Key color={lineColor} label={monthShort(data.month)} value={read.cur} />
        {data.prev && <Key color={prevColor} faint label={monthShort(data.prevMonth)} value={previous} />}
      </View>
    </View>
  )
}

const dotStyle = (color: string, ring: string) => ({
  position: 'absolute' as const, left: 0, top: 0, width: DOT, height: DOT, borderRadius: DOT / 2,
  backgroundColor: color, borderWidth: 2.5, borderColor: ring,
})

function Key({ color, label, faint, value }: { color: string; label: string; faint?: boolean; value: number | null }) {
  return (
    <View style={{ flexDirection: 'row', alignItems: 'center', gap: 5, flexShrink: 1 }}>
      <View style={{ flexDirection: 'row', gap: 3 }}>
        {(faint ? [0, 1] : [0]).map((n) => <View key={n} style={{ width: faint ? 6 : 15, height: 3, borderRadius: 2, backgroundColor: color }} />)}
      </View>
      <Txt v="caption" color={muted}>{label}</Txt>
      <Txt v="footnote" num weight="600" color={paper} numberOfLines={1} adjustsFontSizeToFit style={{ flexShrink: 1 }}>
        {value === null ? '—' : formatCents(value)}
      </Txt>
    </View>
  )
}
