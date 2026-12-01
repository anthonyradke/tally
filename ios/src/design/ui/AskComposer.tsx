// Ask's input bar: a growing text field and a send button that turns into stop while an answer is being written.
// It rides on top of the keyboard (the sheet's bottom is the screen's, so the keyboard's height is the gap to keep).
import { TextInput, View } from 'react-native'
import Animated, { useAnimatedKeyboard, useAnimatedStyle } from 'react-native-reanimated'
import { useSafeAreaInsets } from 'react-native-safe-area-context'
import { space, usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'

export function AskComposer({ value, onChange, onSend, onStop, running, disabled, placeholder = 'Ask about your money' }: {
  value: string; onChange: (s: string) => void; onSend: () => void; onStop: () => void; running: boolean; disabled?: boolean; placeholder?: string
}) {
  const p = usePalette()
  const insets = useSafeAreaInsets()
  const kb = useAnimatedKeyboard()
  const lift = useAnimatedStyle(() => ({ paddingBottom: Math.max(kb.height.value, insets.bottom) + space.s }))
  const ready = !disabled && !!value.trim()
  return (
    <Animated.View style={[{ paddingHorizontal: space.l, paddingTop: space.s, backgroundColor: p.bg }, lift]}>
      <View style={{ flexDirection: 'row', alignItems: 'flex-end', gap: space.s }}>
        <TextInput value={value} onChangeText={onChange} placeholder={placeholder} placeholderTextColor={p.label3}
          multiline editable={!disabled} maxLength={4000} accessibilityLabel="Question"
          onSubmitEditing={ready && !running ? onSend : undefined} submitBehavior="newline"
          style={{ flex: 1, minHeight: 40, maxHeight: 140, borderRadius: 20, borderCurve: 'continuous', backgroundColor: p.fill3,
            paddingHorizontal: 14, paddingTop: 9, paddingBottom: 9, fontSize: 17, lineHeight: 22, color: p.label, opacity: disabled ? 0.5 : 1 }} />
        <Press onPress={running ? onStop : onSend} disabled={running ? false : !ready} hitSlop={6}
          accessibilityLabel={running ? 'Stop answering' : 'Send'} style={{ height: 40, justifyContent: 'center' }}>
          <SF name={running ? 'stop.circle.fill' : 'arrow.up.circle.fill'} size={34} color={running ? p.label2 : ready ? p.tint : p.label3} weight="semibold" />
        </Press>
      </View>
    </Animated.View>
  )
}
