// One stack per tab. The four tab pages share one top (TopBar.tsx): their buttons, the ticker under them and a big
// title that scrolls with the page, so the title bar itself is small. An entry, an account, a category or a receipt
// opens inside the tab you're in.
//
// The theme's glow sits behind the whole stack and the tab pages are see-through over it: drawn inside a page, before
// its scroll view, it took the scroll view's place as the page's first view, and the title bar stopped following it.
import { View } from 'react-native'
import { Stack, useRoute } from 'expo-router'
import { usePalette } from '@/design/theme'
import { Glow } from '@/design/ui/Glow'

export const unstable_settings = {
  anchor: 'index',
  activity: { anchor: 'activity' },
  insights: { anchor: 'insights' },
  accounts: { anchor: 'accounts' },
}

export default function NextTabStack() {
  const p = usePalette()
  const group = useRoute().name.replace(/^\(|\)$/g, '') as keyof typeof unstable_settings
  const settings = unstable_settings[group]
  const anchor = typeof settings === 'object' ? settings.anchor : unstable_settings.anchor
  const tab = { title: '', headerLargeTitle: false, contentStyle: { backgroundColor: 'transparent' } }
  return (
    <View style={{ flex: 1, backgroundColor: p.bg }}>
      <Glow />
      <Stack initialRouteName={anchor} screenOptions={{
        contentStyle: { backgroundColor: p.bg },
        headerLargeTitle: true,
        headerTransparent: process.env.EXPO_OS === 'ios',
        headerShadowVisible: false,
        headerLargeTitleShadowVisible: false,
        headerLargeStyle: { backgroundColor: 'transparent' },
        headerStyle: process.env.EXPO_OS === 'ios' ? undefined : { backgroundColor: p.bg },
        headerTintColor: p.tint,
        headerTitleStyle: { color: p.label },
        headerLargeTitleStyle: { color: p.title },
        headerBackButtonDisplayMode: 'minimal',
      }}>
        <Stack.Screen name="index" options={tab} />
        <Stack.Screen name="activity" options={tab} />
        <Stack.Screen name="insights" options={tab} />
        <Stack.Screen name="accounts" options={tab} />
        <Stack.Screen name="category/[id]" options={{ title: '', headerLargeTitle: false }} />
        <Stack.Screen name="txn/[id]" options={{ title: '', headerLargeTitle: false }} />
        <Stack.Screen name="account/[id]" options={{ title: '', headerLargeTitle: false }} />
        <Stack.Screen name="receipt/[name]" options={{ title: 'Receipt', headerLargeTitle: false }} />
      </Stack>
    </View>
  )
}
