// Ask's words on screen, sized like T3 Code's chat (THIRD_PARTY_NOTICES.md) rather than a document: an answer's
// simple markdown as native text at 15 pt, and the question in a quiet bubble on the right.
import { View, type TextStyle } from 'react-native'
import Animated, { FadeIn } from 'react-native-reanimated'
import { blocks, plain, type Span } from '../ask'
import { EASE, onPhone } from '../motion'
import { usePalette } from '../theme'
import { Txt } from './Txt'

/** Answer text: 15 pt on a 22 pt line, as dense as T3's prose on a phone. */
export const PROSE: TextStyle = { fontSize: 15, lineHeight: 22 }

function Runs({ spans }: { spans: Span[] }) {
  const p = usePalette()
  return spans.map((s, i) => (
    <Txt key={i} weight={s.bold ? '600' : undefined}
      style={[PROSE, s.italic ? { fontStyle: 'italic' } : null, s.code ? { fontFamily: 'Menlo', fontSize: 13, backgroundColor: p.fill3 } : null]}>
      {s.text}
    </Txt>
  ))
}

/** An answer: paragraphs and lists, selectable. While it's being written (`live`), each new paragraph fades in. */
export function Answer({ text, live }: { text: string; live?: boolean }) {
  const p = usePalette()
  return (
    <View accessible accessibilityLabel={plain(text)}>
      {blocks(text).map((b, i, all) => (
        // Paragraphs 10 pt apart; items of one list closer, so the list reads as one.
        <Animated.View key={i} entering={live ? onPhone(FadeIn.duration(320).easing(EASE)) : undefined}
          style={{ marginTop: i === 0 ? 0 : b.kind === 'li' && all[i - 1].kind === 'li' ? 4 : 10 }}>
          {b.kind === 'p' ? (
            <Txt selectable style={PROSE}><Runs spans={b.spans} /></Txt>
          ) : (
            <View style={{ flexDirection: 'row', gap: 8, paddingLeft: 2 }}>
              <Txt tone="label2" num style={[PROSE, { minWidth: 14 }]}>{b.bullet ? '•' : `${b.number}.`}</Txt>
              <Txt selectable style={[PROSE, { flex: 1, color: p.label }]}><Runs spans={b.spans} /></Txt>
            </View>
          )}
        </Animated.View>
      ))}
    </View>
  )
}

/** The question, in a gray bubble on the right (T3's user message: 80% wide at most, 20 pt corners). */
export function Question({ text, faded }: { text: string; faded?: boolean }) {
  const p = usePalette()
  return (
    <View style={{ alignSelf: 'flex-end', maxWidth: '80%', backgroundColor: p.card, borderRadius: 20, borderCurve: 'continuous',
      paddingHorizontal: 14, paddingVertical: 9, opacity: faded ? 0.6 : 1 }}>
      <Txt selectable style={PROSE}>{text}</Txt>
    </View>
  )
}
