// Things you can put in your own order, the way Wallet lets you move a card: hold one, it lifts, drag it up or down
// and the others make room; let go and it settles into its place. Each item sits `step` points below the one
// before (less than its height for a wallet's overlapping cards); later ones are drawn over earlier ones. The move
// runs on the UI thread; the new order is handed back once the item lands.
import { useEffect, type ReactNode } from 'react'
import type { StyleProp, ViewStyle } from 'react-native'
import { Gesture, GestureDetector } from 'react-native-gesture-handler'
import Animated, { useAnimatedReaction, useAnimatedStyle, useReducedMotion, useSharedValue, withSpring, withTiming, type SharedValue } from 'react-native-reanimated'
import { scheduleOnRN } from 'react-native-worklets'
import { thump, tick } from '../haptics'

const SPRING = { damping: 22, stiffness: 260, mass: 0.9 }
const HOLD_MS = 280

/** `onMove`: the keys in their new order. `onDrag`: a drag started (true) or ended (false), to stop the page
 *  scrolling meanwhile. */
export function Sortable<T>({ items, keyOf, step, height, render, onMove, onDrag, style }: {
  items: readonly T[]; keyOf: (t: T) => string; step: number; height: number
  render: (t: T, lifted: boolean) => ReactNode; onMove: (keys: string[]) => void; onDrag?: (on: boolean) => void
  style?: StyleProp<ViewStyle>
}) {
  const keys = items.map(keyOf)
  const sig = keys.join('|')
  const slots = useSharedValue<Record<string, number>>(Object.fromEntries(keys.map((k, i) => [k, i])))
  const active = useSharedValue<string | null>(null)
  // One spring spaces out the cards and moves everything below them by exactly the same distance.
  const stride = useSharedValue(step)
  const reduce = useReducedMotion()
  const gaps = Math.max(0, keys.length - 1)
  const size = useAnimatedStyle(() => ({ height: height + gaps * (stride.get() - step) }))
  useEffect(() => {
    stride.set(reduce ? step : withSpring(step, { duration: 530, dampingRatio: 1, overshootClamping: true }))
  }, [reduce, step, stride])
  useEffect(() => {
    slots.set(Object.fromEntries(sig.split('|').map((k, i) => [k, i])))
  }, [sig, slots])
  return (
    <Animated.View style={[size, style]}>
      {items.map((t, i) => (
        <Item key={keys[i]} k={keys[i]} index={i} count={items.length} stride={stride} slots={slots} active={active}
          onMove={onMove} onDrag={onDrag}>
          {render(t, false)}
        </Item>
      ))}
    </Animated.View>
  )
}

function Item({ k, index, count, stride, slots, active, onMove, onDrag, children }: {
  k: string; index: number; count: number; stride: SharedValue<number>; slots: SharedValue<Record<string, number>>
  active: SharedValue<string | null>; onMove: (keys: string[]) => void; onDrag?: (on: boolean) => void; children: ReactNode
}) {
  // Positions are fractional slots so an interrupted expansion never changes the drag's target.
  const y = useSharedValue(index)
  const lift = useSharedValue(0)
  // Follow the slot it's given, unless it's the one in your hand.
  useAnimatedReaction(() => slots.get()[k], (slot, was) => {
    if (slot === undefined || slot === was || active.get() === k) return
    y.set(withSpring(slot, SPRING))
  })
  const order = () => {
    'worklet'
    const s = slots.get()
    return Object.keys(s).sort((a, z) => s[a] - s[z])
  }
  const pan = Gesture.Pan().activateAfterLongPress(HOLD_MS)
    .onStart(() => {
      active.set(k)
      lift.set(withTiming(1, { duration: 160 }))
      if (onDrag) scheduleOnRN(onDrag, true)
      scheduleOnRN(thump)
    })
    .onChange((e) => {
      y.set(y.get() + e.changeY / stride.get())
      const s = slots.get()
      const from = s[k]
      const to = Math.max(0, Math.min(count - 1, Math.round(y.get())))
      if (to === from) return
      const next: Record<string, number> = {}
      for (const key of Object.keys(s)) {
        const v = s[key]
        next[key] = key === k ? to : from < to && v > from && v <= to ? v - 1 : from > to && v < from && v >= to ? v + 1 : v
      }
      slots.set(next)
      scheduleOnRN(tick)
    })
    .onFinalize(() => {
      if (active.get() !== k) return
      y.set(withSpring(slots.get()[k] ?? index, SPRING))
      lift.set(withTiming(0, { duration: 220 }))
      active.set(null)
      if (onDrag) scheduleOnRN(onDrag, false)
      scheduleOnRN(onMove, order())
    })
  const style = useAnimatedStyle(() => ({
    transform: [{ translateY: y.get() * stride.get() }, { scale: 1 + lift.get() * 0.03 }],
    zIndex: active.get() === k ? 1000 : (slots.get()[k] ?? index),
    shadowOpacity: lift.get() * 0.3,
  }))
  return (
    <GestureDetector gesture={pan}>
      <Animated.View style={[{ position: 'absolute', top: 0, left: 0, right: 0, shadowColor: '#000', shadowRadius: 20, shadowOffset: { width: 0, height: 12 } }, style]}>
        {children}
      </Animated.View>
    </GestureDetector>
  )
}
