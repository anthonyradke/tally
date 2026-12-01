// Ask's words on screen: an answer's simple markdown as native text, the question bubble, and the typing dots with
// what it's looking up.
import { useEffect } from 'react'
import { View } from 'react-native'
import Animated, { useAnimatedStyle, useReducedMotion, useSharedValue, withDelay, withRepeat, withSequence, withTiming } from 'react-native-reanimated'
import { blocks, plain, type Span } from '../ask'
import { EASE } from '../motion'
import { space, usePalette } from '../theme'
import { Txt } from './Txt'

function Runs({ spans }: { spans: Span[] }) {
  const p = usePalette()
  return spans.map((s, i) => (
    <Txt key={i} v="body" weight={s.bold ? '600' : undefined}
      style={[s.italic ? { fontStyle: 'italic' } : null, s.code ? { fontFamily: 'Menlo', fontSize: 15, backgroundColor: p.fill3 } : null]}>
      {s.text}
    </Txt>
  ))
}

/** An answer: paragraphs and lists, selectable like Messages' text. */
export function Answer({ text }: { text: string }) {
  const p = usePalette()
  return (
    <View style={{ gap: space.s }} accessible accessibilityLabel={plain(text)}>
      {blocks(text).map((b, i) => b.kind === 'p' ? (
        <Txt key={i} v="body" selectable><Runs spans={b.spans} /></Txt>
      ) : (
        <View key={i} style={{ flexDirection: 'row', gap: space.s, paddingLeft: space.xs }}>
          <Txt v="body" tone="label2" num style={{ minWidth: 14 }}>{b.bullet ? '•' : `${b.number}.`}</Txt>
          <Txt v="body" selectable style={{ flex: 1, color: p.label }}><Runs spans={b.spans} /></Txt>
        </View>
      ))}
    </View>
  )
}

/** The question, in a tint bubble on the right. */
export function Question({ text, faded }: { text: string; faded?: boolean }) {
  const p = usePalette()
  return (
    <View style={{ alignSelf: 'flex-end', maxWidth: '84%', backgroundColor: p.tintFill, borderRadius: 20, borderCurve: 'continuous', paddingHorizontal: 14, paddingVertical: 9, opacity: faded ? 0.6 : 1 }}>
      <Txt v="body" color="#FFFFFF" selectable>{text}</Txt>
    </View>
  )
}

function Dot({ i }: { i: number }) {
  const p = usePalette()
  const reduce = useReducedMotion()
  const v = useSharedValue(0.35)
  useEffect(() => {
    if (reduce) return
    v.set(withDelay(i * 160, withRepeat(withSequence(withTiming(1, { duration: 380, easing: EASE }), withTiming(0.35, { duration: 380, easing: EASE })), -1)))
  }, [reduce, i, v])
  const style = useAnimatedStyle(() => ({ opacity: v.value }))
  return <Animated.View style={[{ width: 7, height: 7, borderRadius: 3.5, backgroundColor: p.label2 }, style]} />
}

/** Three dots that pulse in turn (still under Reduce Motion), and what it's doing in words. */
export function Typing({ label }: { label: string }) {
  return (
    <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s }} accessible accessibilityLabel={label} accessibilityLiveRegion="polite">
      <View style={{ flexDirection: 'row', gap: 4 }}>{[0, 1, 2].map((i) => <Dot key={i} i={i} />)}</View>
      <Txt v="subhead" tone="label2">{label}</Txt>
    </View>
  )
}
