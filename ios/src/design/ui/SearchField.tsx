// A search field drawn like the system's: a rounded gray field with a magnifying glass, a clear button once there's
// text, and Cancel beside it while it's in use. Activity keeps it in the page, under its title, so the title bar has
// the same buttons on every tab.
import { useRef, useState } from 'react'
import { TextInput, View } from 'react-native'
import Animated, { FadeIn, FadeOut, LinearTransition } from 'react-native-reanimated'
import { onPhone } from '../motion'
import { radius, space, type as styles, usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

export function SearchField({ value, onChange, placeholder = 'Search' }: { value: string; onChange: (text: string) => void; placeholder?: string }) {
  const p = usePalette()
  const input = useRef<TextInput>(null)
  const [focused, setFocused] = useState(false)
  const cancel = () => { onChange(''); input.current?.blur() }
  return (
    <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.m }}>
      <Animated.View layout={onPhone(LinearTransition.duration(220))}
        style={{ flex: 1, height: 38, borderRadius: radius.field, borderCurve: 'continuous', backgroundColor: p.fill3, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 10, gap: 6 }}>
        <SF name="magnifyingglass" size={16} color={p.label2} />
        <TextInput ref={input} value={value} onChangeText={onChange} placeholder={placeholder} placeholderTextColor={p.label2}
          onFocus={() => setFocused(true)} onBlur={() => setFocused(false)} returnKeyType="search" autoCapitalize="none" autoCorrect={false}
          clearButtonMode="never" accessibilityLabel={placeholder}
          style={[styles.body, { flex: 1, color: p.label, paddingVertical: 0 }]} />
        {value.length > 0 && (
          <Press feel="none" haptic={false} hitSlop={10} onPress={() => onChange('')} accessibilityLabel="Clear search">
            <SF name="xmark.circle.fill" size={17} color={p.label3} />
          </Press>
        )}
      </Animated.View>
      {(focused || value.length > 0) && (
        <Animated.View entering={onPhone(FadeIn.duration(180))} exiting={onPhone(FadeOut.duration(120))}>
          <Press feel="none" haptic={false} hitSlop={8} onPress={cancel} accessibilityLabel="Cancel search">
            <Txt v="body" tone="tint">Cancel</Txt>
          </Press>
        </Animated.View>
      )}
    </View>
  )
}
