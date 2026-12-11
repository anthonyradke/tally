// A light pull unfolds search without the keyboard. A longer pull belongs to the list's refresh control.
// The list keeps the gesture throughout, including while the button is opening.
import { useCallback, useRef, useState, type ReactNode } from 'react'
import { TextInput, View } from 'react-native'
import Animated, { interpolate, useAnimatedReaction, useAnimatedStyle, useReducedMotion, useSharedValue, withTiming, type SharedValue } from 'react-native-reanimated'
import { tick } from '../haptics'
import { EASE } from '../motion'
import { alpha, type as styles, usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { ink, muted, paper } from './Statement'
import { Txt } from './Txt'

const SIZE = 46
const GAP = 10
const CANCEL = 70
const REVEAL = 40
const REFRESH = 68

export function useActivitySearch(y: SharedValue<number>) {
  const [state, setState] = useState<'closed' | 'peek' | 'focus'>('closed')
  const progress = useSharedValue(0)
  const dragging = useSharedValue(false)
  const deep = useSharedValue(false)
  const reduce = useReducedMotion()
  const move = useCallback((to: typeof state) => {
    dragging.set(false)
    setState(to)
    progress.set(reduce ? Number(to !== 'closed') : withTiming(Number(to !== 'closed'), { duration: 310, easing: EASE }))
  }, [dragging, progress, reduce])

  useAnimatedReaction(() => dragging.get() ? -y.get() : 0, (distance) => {
    if (!dragging.get() || deep.get()) return
    if (distance >= REFRESH) {
      deep.set(true)
      progress.set(withTiming(0, { duration: 180, easing: EASE }))
    } else if (!reduce) {
      progress.set(interpolate(distance, [12, REVEAL], [0, 1], 'clamp'))
    }
  })
  const startPull = useCallback(() => {
    if (process.env.EXPO_OS !== 'ios' || state !== 'closed') return
    deep.set(false)
    dragging.set(true)
  }, [state, dragging, deep])
  const endPull = useCallback(() => {
    if (!dragging.get()) return
    const distance = -y.get()
    const show = !deep.get() && distance >= REVEAL && distance < REFRESH
    if (show) tick()
    move(show ? 'peek' : 'closed')
  }, [dragging, y, deep, move])
  return { state, move, progress, startPull, endPull }
}

export function SearchField({ search, value, onChange, children }: {
  search: ReturnType<typeof useActivitySearch>; value: string; onChange: (s: string) => void; children: ReactNode
}) {
  const p = usePalette()
  const input = useRef<TextInput>(null)
  const { state, progress, move } = search
  const [width, setWidth] = useState(0)
  const open = state !== 'closed'
  const cancel = () => { input.current?.blur(); onChange(''); move('closed') }
  const track = useAnimatedStyle(() => ({
    paddingTop: (SIZE + GAP) * progress.get(),
    paddingRight: (SIZE + GAP) * (1 - progress.get()),
  }))
  const field = useAnimatedStyle(() => ({
    width: SIZE + Math.max(0, width - SIZE - CANCEL) * progress.get(),
    right: CANCEL * progress.get(),
    borderRadius: SIZE / 2 - 6 * progress.get(),
  }))
  const reveal = useAnimatedStyle(() => ({ opacity: interpolate(progress.get(), [0.5, 1], [0, 1], 'clamp') }))
  const dismiss = useAnimatedStyle(() => ({
    opacity: interpolate(progress.get(), [0.6, 1], [0, 1], 'clamp'),
    transform: [{ translateX: (1 - progress.get()) * 14 }],
  }))

  return (
    <View onLayout={(e) => setWidth(e.nativeEvent.layout.width)}>
      <Animated.View style={track}>{children}</Animated.View>
      <Animated.View style={[{ position: 'absolute', top: 0, height: SIZE, backgroundColor: ink, overflow: 'hidden',
        flexDirection: 'row', alignItems: 'center', borderWidth: 1, borderColor: alpha(p.plot, open ? 0.75 : 0.32) }, field]}>
        <Press onPress={() => open ? input.current?.focus() : move('focus')} accessibilityLabel={open ? undefined : 'Search activity'}
          accessible={!open} accessibilityRole="button" style={{ width: SIZE - 2, height: SIZE, justifyContent: 'center', alignItems: 'center' }}>
          <SF name="magnifyingglass" size={21} color={p.plot} weight="semibold" />
        </Press>
        <Animated.View style={[{ flex: 1, minWidth: 0, overflow: 'hidden', flexDirection: 'row', alignItems: 'center' }, reveal]}>
          {open ? (
            <TextInput ref={input} autoFocus={state === 'focus'} value={value} onChangeText={onChange}
              placeholder="Search activity" placeholderTextColor={muted} selectionColor={p.plot} keyboardAppearance="dark"
              accessibilityLabel="Search activity" accessibilityHint="Search by merchant, amount, date or note"
              returnKeyType="search" autoCapitalize="none" autoCorrect={false} clearButtonMode="never"
              onAccessibilityEscape={cancel} onKeyPress={(e) => { if (e.nativeEvent.key === 'Escape') cancel() }}
              style={[styles.callout, { flex: 1, minWidth: 0, height: SIZE - 2, color: paper, paddingVertical: 0, paddingRight: 6 },
                process.env.EXPO_OS === 'web' && { outlineStyle: 'none' as never }]} />
          ) : <Txt accessible={false} aria-hidden numberOfLines={1} v="callout" color={muted}>Search activity</Txt>}
          {value.length > 0 && (
            <Press feel="none" onPress={() => { onChange(''); input.current?.focus() }} accessibilityLabel="Clear search"
              style={{ width: 42, height: 44, alignItems: 'center', justifyContent: 'center' }}>
              <SF name="xmark.circle.fill" size={19} color={muted} />
            </Press>
          )}
        </Animated.View>
      </Animated.View>
      {open && (
        <Animated.View style={[{ position: 'absolute', right: 0, top: 0 }, dismiss]}>
          <Press onPress={cancel} accessibilityLabel="Cancel search" style={{ height: SIZE, width: CANCEL - 5, justifyContent: 'center', alignItems: 'center' }}>
            <Txt v="subhead" weight="600" tone="tint" numberOfLines={1} adjustsFontSizeToFit>Cancel</Txt>
          </Press>
        </Animated.View>
      )}
    </View>
  )
}
