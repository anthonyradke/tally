// Ask is a sheet with its own stack, like Settings: the conversations, and a chat pushed over them. Done closes the
// sheet from either.
import { Stack } from 'expo-router'
import { closeSettings as closeSheet } from '@/app/settings/_layout'
import { Press } from '@/design/ui/Press'
import { Txt } from '@/design/ui/Txt'
import { usePalette } from '@/design/theme'

export const unstable_settings = { initialRouteName: 'index' }

export default function AskStack() {
  const p = usePalette()
  return (
    <Stack screenOptions={({ navigation }) => ({
      contentStyle: { backgroundColor: p.bg },
      headerLargeTitle: true,
      headerTransparent: process.env.EXPO_OS === 'ios',
      headerShadowVisible: false,
      headerLargeTitleShadowVisible: false,
      headerLargeStyle: { backgroundColor: 'transparent' },
      headerStyle: process.env.EXPO_OS === 'ios' ? undefined : { backgroundColor: p.bg },
      headerTintColor: p.tint,
      headerTitleStyle: { color: p.label },
      headerLargeTitleStyle: { color: p.label },
      headerBackButtonDisplayMode: 'minimal',
      unstable_headerRightItems: () => [{ type: 'button', label: 'Done', variant: 'done', accessibilityLabel: 'Done', onPress: () => closeSheet(navigation) }],
      headerRight: () => (
        // The web preview's header puts this flush against the edge; the phone uses the item above instead.
        <Press feel="none" haptic={false} hitSlop={10} accessibilityLabel="Done" onPress={() => closeSheet(navigation)}
          style={process.env.EXPO_OS === 'web' ? { paddingHorizontal: 16 } : undefined}>
          <Txt v="headline" color={p.tint}>Done</Txt>
        </Press>
      ),
    })}>
      <Stack.Screen name="index" options={{ title: 'Ask' }} />
      <Stack.Screen name="[id]" options={{ title: '', headerLargeTitle: false }} />
      <Stack.Screen name="entry/[id]" options={{ title: '', headerLargeTitle: false }} />
    </Stack>
  )
}
