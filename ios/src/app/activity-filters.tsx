// Edit Filters, from the end of Activity's account chips: put the type switcher and the chips in your own order (hold
// a row and drag it), give any of them a shorter name (tap the name), and choose which accounts get a chip. Kept on
// this phone (prefs.ts).
import { useMemo, useState } from 'react'
import { Alert, ScrollView, View } from 'react-native'
import { router, Stack } from 'expo-router'
import { success, tick } from '@/design/haptics'
import { useLedger } from '@/design/ledger'
import { accountLook } from '@/design/look'
import { arrange, named, usePrefs } from '@/design/prefs'
import { radius, space, usePalette } from '@/design/theme'
import { Logo } from '@/design/ui/Logo'
import { Toggle } from '@/design/ui/native/Toggle'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Sortable } from '@/design/ui/Sortable'
import { Txt } from '@/design/ui/Txt'
import type { SFSymbol } from 'expo-symbols'

const ROW = 54
const STEP = ROW + 6
/** Activity's type filters as they come (activity.tsx keeps the same keys). */
const TYPES: { key: string; label: string; symbol: SFSymbol }[] = [
  { key: 'all', label: 'All', symbol: 'tray.fill' },
  { key: 'Spending', label: 'Spending', symbol: 'bag.fill' },
  { key: 'Money in', label: 'Income', symbol: 'arrow.down.circle.fill' },
  { key: 'Transfer', label: 'Transfers', symbol: 'arrow.left.arrow.right' },
]

/** Asks for a name, with the current one filled in; an empty name goes back to the original. */
function rename(current: string, original: string, save: (name: string) => void) {
  Alert.prompt('Rename Filter', `Leave it empty to use “${original}”.`, [
    { text: 'Cancel', style: 'cancel' },
    { text: 'Save', onPress: (v?: string) => { save((v ?? '').trim() === original ? '' : (v ?? '').trim()); success() } },
  ], 'plain-text', current)
}

export default function ActivityFilters() {
  const p = usePalette()
  const L = useLedger()
  const prefs = usePrefs()
  const set = prefs.set
  const [dragging, setDragging] = useState(false)
  const types = useMemo(() => arrange(TYPES, prefs.types, (t) => t.key), [prefs.types])
  const accounts = useMemo(() => arrange((L.b?.accounts ?? []).filter((a) => a.active), prefs.chips, (a) => a.id), [L.b, prefs.chips])
  const row = { height: ROW, borderRadius: radius.field + 4, borderCurve: 'continuous' as const, backgroundColor: p.card, flexDirection: 'row' as const,
    alignItems: 'center' as const, paddingHorizontal: space.m, gap: space.m }
  return (
    <>
      {/* iOS draws Done as the system's prominent glass button, as on every Settings page; headerRight is the web
          preview's. */}
      <Stack.Screen options={{ title: 'Edit Filters',
        unstable_headerRightItems: () => [{ type: 'button', label: 'Done', variant: 'done', accessibilityLabel: 'Done', onPress: () => router.back() }],
        headerRight: () => (
          <Press feel="none" haptic={false} onPress={() => router.back()} hitSlop={10} accessibilityLabel="Done"><Txt v="headline" color={p.tint}>Done</Txt></Press>
        ) }} />
      <ScrollView scrollEnabled={!dragging} contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: p.bg }}
        contentContainerStyle={{ padding: space.l, gap: space.s, paddingBottom: 60 }}>
        <Txt v="footnote" tone="label2" style={{ paddingHorizontal: space.s }}>Hold a row and drag it to move it. Tap a name to rename it.</Txt>
        <Heading>Types</Heading>
        <Sortable items={types} keyOf={(t) => t.key} step={STEP} height={types.length * STEP} onDrag={setDragging}
          onMove={(keys) => set({ types: keys })}
          render={(t) => (
            <View style={row}>
              <SF name={t.symbol} size={18} color={p.tint} />
              <Press feel="none" haptic={false} style={{ flex: 1 }} onPress={() => rename(named(prefs.typeNames, t.key, t.label), t.label, (n) => set({ typeNames: { ...usePrefs.getState().typeNames, [t.key]: n } }))}>
                <Txt v="body" numberOfLines={1}>{named(prefs.typeNames, t.key, t.label)}</Txt>
              </Press>
              <SF name="line.3.horizontal" size={17} color={p.label3} />
            </View>
          )} />
        <Heading>Accounts</Heading>
        <Sortable items={accounts} keyOf={(a) => String(a.id)} step={STEP} height={accounts.length * STEP} onDrag={setDragging}
          onMove={(keys) => set({ chips: keys.map(Number) })}
          render={(a) => {
            const look = accountLook(a)
            const shown = !prefs.chipsHidden.includes(a.id)
            return (
              <View style={row}>
                <Logo account={a.id} size={30} symbol={look.symbol} color={p[look.hue]} />
                <Press feel="none" haptic={false} style={{ flex: 1 }} onPress={() => rename(named(prefs.chipNames, a.id, a.name), a.name, (n) => set({ chipNames: { ...usePrefs.getState().chipNames, [String(a.id)]: n } }))}>
                  <Txt v="body" numberOfLines={1} tone={shown ? 'label' : 'label3'}>{named(prefs.chipNames, a.id, a.name)}</Txt>
                </Press>
                <Toggle value={shown} label={`Show ${a.name}`} onChange={(v) => {
                  tick()
                  const hidden = usePrefs.getState().chipsHidden
                  set({ chipsHidden: v ? hidden.filter((x) => x !== a.id) : [...hidden, a.id] })
                }} />
                <SF name="line.3.horizontal" size={17} color={p.label3} />
              </View>
            )
          }} />
        <Press feel="none" style={{ alignSelf: 'center', padding: space.m }} onPress={() => { tick(); set({ types: [], typeNames: {}, chips: [], chipNames: {}, chipsHidden: [] }) }}>
          <Txt v="body" tone="tint">Reset to Original</Txt>
        </Press>
      </ScrollView>
    </>
  )
}

function Heading({ children }: { children: string }) {
  return <Txt v="footnote" tone="label2" style={{ paddingHorizontal: space.s, paddingTop: space.m, textTransform: 'uppercase', letterSpacing: 0.2 }}>{children}</Txt>
}
