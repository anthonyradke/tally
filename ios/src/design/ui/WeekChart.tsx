// A week of spending as bars, one per day, each split by category color, like Apple Card's weekly activity. The
// bars rise in one after another on a soft ease-out; touching a day picks it out and dims the rest.
import { useEffect } from 'react'
import { Pressable, View } from 'react-native'
import Animated, { useAnimatedStyle, useSharedValue, withDelay, withTiming } from 'react-native-reanimated'
import { fromISO } from '@/lib/dates'
import { formatCents } from '@/lib/money'
import { tick } from '../haptics'
import { EASE } from '../motion'
import { usePalette } from '../theme'
import { ink, muted, paper } from './Statement'
import { Txt } from './Txt'

/** `future`: a day still to come, which can't be picked; `a11y`: what VoiceOver reads for it ("Tuesday, $12.00"). */
export interface Day { date: string; letter: string; total: number; parts: { color: string; cents: number }[]; today?: boolean; future?: boolean; a11y?: string }

function Bar({ d, factor, zero, i, dim, selected, onPress, H }: { d: Day; factor: number; zero: number; i: number; dim: boolean; selected: boolean; onPress: () => void; H: number }) {
  const p = usePalette()
  const h = useSharedValue(0)
  const target = d.total ? Math.max(3, Math.abs(d.total) * factor) : 2 // a nub on a quiet day keeps the week's rhythm
  useEffect(() => { h.set(withDelay(i * 18, withTiming(target, { duration: 380, easing: EASE }))) }, [target, i, h])
  const op = useSharedValue(1)
  useEffect(() => { op.set(withTiming(dim ? 0.52 : 1, { duration: 160, easing: EASE })) }, [dim, op])
  const anim = useAnimatedStyle(() => ({ height: h.value, opacity: d.future ? 0.25 : op.value }))
  const day = fromISO(d.date).toLocaleDateString('en-US', { weekday: 'long', month: 'short', day: 'numeric' })
  return (
    <Pressable onPress={onPress} disabled={d.future} style={{ flex: 1, alignItems: 'center', gap: 8 }} accessibilityRole="button"
      accessibilityLabel={d.a11y ?? `${day}${d.today ? ', today' : ''}, ${formatCents(d.total)}`} accessibilityState={{ selected, disabled: !!d.future }}>
      <View style={{ height: H, width: 23 }}>
        <View style={{ position: 'absolute', top: 0, bottom: 0, left: 0, right: 0, backgroundColor: 'rgba(255,255,255,0.055)', borderRadius: 12 }} />
        <Animated.View style={[{ position: 'absolute', width: 23, ...(d.total < 0 ? { top: zero } : { bottom: H - zero }),
          borderRadius: 11, overflow: 'hidden', backgroundColor: d.total < 0 ? p.plot : 'rgba(255,255,255,0.28)', flexDirection: 'column-reverse' }, anim]}>
          {d.total > 0 && d.parts.map((x, k) => <View key={k} style={{ flex: x.cents, backgroundColor: x.color }} />)}
        </Animated.View>
      </View>
      <View style={{ alignItems: 'center', gap: 4 }}>
        <Txt v="caption2" color={d.today || selected ? paper : muted} maxFontSizeMultiplier={1.1}>{d.letter}</Txt>
        <View style={{ width: 26, height: 26, alignItems: 'center', justifyContent: 'center', borderRadius: 13,
          backgroundColor: selected ? p.plot : d.today ? 'rgba(255,255,255,0.14)' : 'transparent' }}>
          <Txt v="footnote" weight="600" color={selected ? ink : paper} num maxFontSizeMultiplier={1.1}>{Number(d.date.slice(8))}</Txt>
        </View>
      </View>
    </Pressable>
  )
}

/** `height`: the tallest bar's (132 by default). */
export function WeekChart({ days, picked, onPick, height = 132 }: { days: Day[]; picked: number | null; onPick: (i: number | null) => void; height?: number }) {
  const max = Math.max(...days.map((d) => d.total), 0)
  const min = Math.min(...days.map((d) => d.total), 0)
  const factor = (height - 6) / (max - min || 1)
  const zero = height - 3 + min * factor
  return (
    <View style={{ flexDirection: 'row' }}>
      {min < 0 && <View style={{ position: 'absolute', top: zero, left: 0, right: 0, height: 1, backgroundColor: 'rgba(255,255,255,0.3)' }} />}
      {days.map((d, i) => (
        <Bar key={d.date} d={d} factor={factor} zero={zero} i={i} H={height} dim={picked !== null && picked !== i} selected={picked === i}
          onPress={() => { tick(); onPick(picked === i ? null : i) }} />
      ))}
    </View>
  )
}
