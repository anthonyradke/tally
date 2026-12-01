// Ask's input, after T3 Code's composer (THIRD_PARTY_NOTICES.md): a rounded card with a hairline outline holding a
// growing text field and a round button. The arrow lights up in Tally's tint once there's something to send; while
// an answer is being written the button is a red stop. It rides on top of the keyboard (the sheet's bottom is the
// screen's, so the keyboard's height is the gap to keep). Entries attached to the question ("Ask about this") sit as
// chips across the top of the card, each removable.
import { useEffect, useState } from 'react'
import { TextInput, useColorScheme, View } from 'react-native'
import Animated, { interpolateColor, useAnimatedKeyboard, useAnimatedStyle, useSharedValue, withTiming, ZoomIn } from 'react-native-reanimated'
import { useSafeAreaInsets } from 'react-native-safe-area-context'
import Svg, { Path, Rect } from 'react-native-svg'
import type { Cite } from '../askCite'
import { EASE } from '../motion'
import { usePalette } from '../theme'
import { CiteStrip } from './CiteChip'
import { Press } from './Press'

const BUTTON = 32
const WEB = process.env.EXPO_OS === 'web'

/** T3's send arrow and stop square, drawn the same on the phone and the web preview. */
function Arrow({ color }: { color: string }) {
  return (
    <Svg width={15} height={15} viewBox="0 0 14 14" fill="none">
      <Path d="M7 11.5V2.5M7 2.5L3 6.5M7 2.5L11 6.5" stroke={color} strokeWidth={1.9} strokeLinecap="round" strokeLinejoin="round" />
    </Svg>
  )
}
function Square() {
  return <Svg width={12} height={12} viewBox="0 0 12 12"><Rect x={2} y={2} width={8} height={8} rx={1.5} fill="#FFFFFF" /></Svg>
}

export function AskComposer({ value, onChange, onSend, onStop, running, disabled, placeholder = 'Ask about your money', cites = [], onRemoveCite, onOpenCite }: {
  value: string; onChange: (s: string) => void; onSend: () => void; onStop: () => void; running: boolean; disabled?: boolean; placeholder?: string
  cites?: Cite[]; onRemoveCite?: (id: number) => void; onOpenCite?: (id: number) => void
}) {
  const p = usePalette()
  const dark = useColorScheme() === 'dark'
  const insets = useSafeAreaInsets()
  const kb = useAnimatedKeyboard()
  const lift = useAnimatedStyle(() => ({ paddingBottom: Math.max(kb.height.value, insets.bottom) + 8 }))
  const ready = !disabled && !!value.trim()
  const [grown, setGrown] = useState(BUTTON) // the web preview's field doesn't grow by itself
  const lit = useSharedValue(ready ? 1 : 0)
  useEffect(() => { lit.set(withTiming(ready ? 1 : 0, { duration: 160, easing: EASE })) }, [ready, lit])
  const off = dark ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.08)'
  const fill = useAnimatedStyle(() => ({ backgroundColor: interpolateColor(lit.value, [0, 1], [off, p.tintFill]) }))
  return (
    <Animated.View style={[{ paddingHorizontal: 12, paddingTop: 6, backgroundColor: p.bg }, lift]}>
      <View style={{ gap: 6, borderRadius: 22, borderCurve: 'continuous',
        backgroundColor: dark ? p.card : '#FFFFFF', borderWidth: 1, borderColor: dark ? 'rgba(255,255,255,0.07)' : 'rgba(0,0,0,0.08)',
        paddingLeft: cites.length ? 8 : 14, paddingRight: 6, paddingTop: cites.length ? 8 : 6, paddingBottom: 6, opacity: disabled ? 0.5 : 1,
        shadowColor: '#000', shadowOpacity: dark ? 0 : 0.06, shadowRadius: 12, shadowOffset: { width: 0, height: 4 } }}>
        <CiteStrip cites={cites} onRemove={(id) => onRemoveCite?.(id)} onOpen={(id) => onOpenCite?.(id)} />
        <View style={{ flexDirection: 'row', alignItems: 'flex-end', gap: 8, paddingLeft: cites.length ? 6 : 0 }}>
          <TextInput value={value} onChangeText={onChange} placeholder={placeholder} placeholderTextColor={p.label3}
            multiline editable={!disabled} maxLength={4000} accessibilityLabel="Question" {...(WEB ? { rows: 1 } : null)}
            onContentSizeChange={WEB ? (e) => setGrown(e.nativeEvent.contentSize.height) : undefined}
            onSubmitEditing={ready && !running ? onSend : undefined} submitBehavior="newline"
            style={{ flex: 1, minHeight: BUTTON, maxHeight: 140, ...(WEB ? { height: value ? Math.min(140, Math.max(BUTTON, grown)) : BUTTON } : null),
              paddingTop: 6, paddingBottom: 6, fontSize: 16, lineHeight: 21, color: p.label,
              outlineStyle: 'none' } as never} />
          {running ? (
            <Animated.View key="stop" entering={ZoomIn.duration(180)}>
              <Press onPress={onStop} hitSlop={8} accessibilityLabel="Stop answering"
                style={{ width: BUTTON, height: BUTTON, borderRadius: BUTTON / 2, alignItems: 'center', justifyContent: 'center', backgroundColor: p.red }}>
                <Square />
              </Press>
            </Animated.View>
          ) : (
            <Animated.View key="send" entering={ZoomIn.duration(180)}>
              <Press onPress={onSend} disabled={!ready} hitSlop={8} accessibilityLabel="Send"
                style={{ borderRadius: BUTTON / 2 }}>
                <Animated.View style={[{ width: BUTTON, height: BUTTON, borderRadius: BUTTON / 2, alignItems: 'center', justifyContent: 'center' }, fill]}>
                  <Arrow color={ready ? '#FFFFFF' : p.label3} />
                </Animated.View>
              </Press>
            </Animated.View>
          )}
        </View>
      </View>
    </Animated.View>
  )
}
