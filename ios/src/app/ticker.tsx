// Edit Ticker, opened by holding the ticker or from Settings: whether each item shows the month's change and its
// percent, how fast it runs, and its items: their order (hold a row and drag it), their symbols (tap one) and which
// ones show. Kept on this phone (prefs.ts).
import { useMemo, useState } from 'react'
import { Alert, ScrollView, View } from 'react-native'
import { router, Stack } from 'expo-router'
import { success, tick } from '@/design/haptics'
import { accountLook } from '@/design/look'
import { arrange, symbolOf, TICKER_DEFAULTS, usePrefs, type TickerSpeed } from '@/design/prefs'
import { radius, space, usePalette } from '@/design/theme'
import { Logo } from '@/design/ui/Logo'
import { Segmented } from '@/design/ui/native/Segmented'
import { Toggle } from '@/design/ui/native/Toggle'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Sortable } from '@/design/ui/Sortable'
import { useTickerBase } from '@/design/ui/TopBar'
import { Txt } from '@/design/ui/Txt'
import { useLedger } from '@/design/ledger'

const ROW = 54
const STEP = ROW + 6
const SPEEDS: [TickerSpeed, string][] = [['slow', 'Slow'], ['normal', 'Normal'], ['fast', 'Fast']]

function rename(current: string, original: string, save: (symbol: string) => void) {
  Alert.prompt('Ticker Symbol', `Up to six letters or digits. Leave it empty to use “${original}”.`, [
    { text: 'Cancel', style: 'cancel' },
    { text: 'Save', onPress: (v?: string) => { const sym = symbolOf(v ?? ''); save(sym === original ? '' : sym); success() } },
  ], 'plain-text', current)
}

export default function EditTicker() {
  const p = usePalette()
  const L = useLedger()
  const prefs = usePrefs()
  const set = prefs.set
  const [dragging, setDragging] = useState(false)
  const base = useTickerBase()
  const items = useMemo(() => arrange(base, prefs.tickerOrder, (t) => t.key), [base, prefs.tickerOrder])
  const card = { borderRadius: radius.field + 4, borderCurve: 'continuous' as const, backgroundColor: p.card }
  const row = { ...card, height: ROW, flexDirection: 'row' as const, alignItems: 'center' as const, paddingHorizontal: space.m, gap: space.m }
  return (
    <>
      {/* iOS draws Done as the system's prominent glass button; headerRight is the web preview's. */}
      <Stack.Screen options={{ title: 'Edit Ticker',
        unstable_headerRightItems: () => [{ type: 'button', label: 'Done', variant: 'done', accessibilityLabel: 'Done', onPress: () => router.back() }],
        headerRight: () => (
          <Press feel="none" haptic={false} onPress={() => router.back()} hitSlop={10} accessibilityLabel="Done"><Txt v="headline" color={p.tint}>Done</Txt></Press>
        ) }} />
      <ScrollView scrollEnabled={!dragging} contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: p.bg }}
        contentContainerStyle={{ padding: space.l, gap: space.s, paddingBottom: 60 }}>
        <Heading>Show</Heading>
        <View style={[card, { paddingHorizontal: space.m }]}>
          <View style={{ height: ROW, flexDirection: 'row', alignItems: 'center' }}>
            <Txt v="body" style={{ flex: 1 }}>Balance Ticker</Txt>
            <Toggle value={prefs.tickerVisible} label="Show the balance ticker" onChange={(v) => { tick(); set({ tickerVisible: v }) }} />
          </View>
          <View style={{ height: 0.5, backgroundColor: p.separator }} />
          <View style={{ height: ROW, flexDirection: 'row', alignItems: 'center' }}>
            <Txt v="body" style={{ flex: 1 }}>Change This Month</Txt>
            <Toggle value={prefs.tickerMove} label="Show the change this month" onChange={(v) => { tick(); set({ tickerMove: v }) }} />
          </View>
          <View style={{ height: 0.5, backgroundColor: p.separator }} />
          <View style={{ height: ROW, flexDirection: 'row', alignItems: 'center' }}>
            <Txt v="body" style={{ flex: 1 }}>Percent</Txt>
            <Toggle value={prefs.tickerPct} label="Show the percent change" onChange={(v) => { tick(); set({ tickerPct: v }) }} />
          </View>
          <View style={{ height: 0.5, backgroundColor: p.separator }} />
          <View style={{ paddingVertical: space.m, gap: space.s }}>
            <Txt v="body">Speed</Txt>
            <Segmented options={SPEEDS} value={prefs.tickerSpeed} onChange={(v) => set({ tickerSpeed: v })} />
          </View>
        </View>

        <Heading>Items</Heading>
        <Txt v="footnote" tone="label2" style={{ paddingHorizontal: space.s }}>Hold a row and drag it to move it. Tap a symbol to change it.</Txt>
        <Sortable items={items} keyOf={(t) => t.key} step={STEP} height={items.length * STEP} onDrag={setDragging}
          onMove={(keys) => set({ tickerOrder: keys })}
          render={(t) => {
            const a = t.id !== null ? L.acct.get(t.id) : undefined
            const look = accountLook(a)
            const shown = !prefs.tickerHidden.includes(t.key)
            const symbol = prefs.tickerNames[t.key]?.trim() || t.symbol
            return (
              <View style={row}>
                {a ? <Logo account={a.id} size={30} symbol={look.symbol} color={p[look.hue]} />
                  : <View style={{ width: 30, height: 30, borderRadius: 15, backgroundColor: p.tintFill, alignItems: 'center', justifyContent: 'center' }}>
                    <SF name="chart.line.uptrend.xyaxis" size={15} color="#FFFFFF" weight="semibold" />
                  </View>}
                <Press feel="none" haptic={false} style={{ flex: 1 }} accessibilityLabel={`${t.name}, symbol ${symbol}`}
                  onPress={() => rename(symbol, t.symbol, (n) => set({ tickerNames: { ...usePrefs.getState().tickerNames, [t.key]: n } }))}>
                  <Txt v="headline" numberOfLines={1} tone={shown ? 'label' : 'label3'}>{symbol}</Txt>
                  <Txt v="footnote" tone="label2" numberOfLines={1}>{t.name}</Txt>
                </Press>
                <Toggle value={shown} label={`Show ${t.name}`} onChange={(v) => {
                  tick()
                  const hidden = usePrefs.getState().tickerHidden
                  set({ tickerHidden: v ? hidden.filter((x) => x !== t.key) : [...hidden, t.key] })
                }} />
                <SF name="line.3.horizontal" size={17} color={p.label3} />
              </View>
            )
          }} />
        <Press feel="none" style={{ alignSelf: 'center', padding: space.m }} onPress={() => { tick(); set(TICKER_DEFAULTS) }}>
          <Txt v="body" tone="tint">Reset to Original</Txt>
        </Press>
      </ScrollView>
    </>
  )
}

function Heading({ children }: { children: string }) {
  return <Txt v="footnote" tone="label2" style={{ paddingHorizontal: space.s, paddingTop: space.m, textTransform: 'uppercase', letterSpacing: 0.2 }}>{children}</Txt>
}
