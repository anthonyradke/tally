// The web preview uses a bottom bar with the same destinations as NativeTabs.
import { Tabs } from 'expo-router'
import { usePalette } from '@/design/theme'
import { SF } from '@/design/ui/SF'

export default function PreviewTabs() {
  const p = usePalette()
  return (
    <Tabs screenOptions={{
      headerShown: false, tabBarActiveTintColor: p.tint, tabBarInactiveTintColor: p.label2,
      tabBarStyle: { backgroundColor: p.card, borderTopColor: p.separator, height: 64, paddingTop: 4, paddingBottom: 6 },
      tabBarLabelStyle: { fontSize: 12, fontWeight: '600' },
    }}>
      {([['home', 'Summary', 'square.grid.2x2'], ['activity', 'Activity', 'list.bullet'],
        ['insights', 'Insights', 'chart.bar'], ['accounts', 'Accounts', 'building.columns']] as const).map(([name, title, symbol]) => (
        <Tabs.Screen key={name} name={`(${name})`} options={{ title, tabBarIcon: ({ color }) => <SF name={symbol} size={22} color={String(color)} /> }} />
      ))}
    </Tabs>
  )
}
