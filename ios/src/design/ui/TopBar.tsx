// A title alongside the native toolbar. The balance strip scrolls with the page so the chart gets the full width.
import { useCallback, useEffect, useMemo } from 'react'
import { View } from 'react-native'
import { router, Stack } from 'expo-router'
import { useAnimatedScrollHandler, useSharedValue } from 'react-native-reanimated'
import type { Account } from '@/lib/api'
import { pastMonths, useLedger } from '../ledger'
import { TICKER_SPEEDS, usePrefs } from '../prefs'
import { space, usePalette } from '../theme'
import { customTicker, tickerItems } from '../ticker'
import { deckOf } from '../wallet'
import { Press } from './Press'
import { SF } from './SF'
import { Ticker, TICKER_HEIGHT, TICKER_RATE } from './Ticker'
import { Txt } from './Txt'

/** The buttons every tab has. Buttons sit directly in the toolbar: anything wrapped is dropped in Release builds. */
export const TAB_TOOLBAR = (
  <Stack.Toolbar placement="right">
    <Stack.Toolbar.Button icon="gearshape" accessibilityLabel="Settings" onPress={() => router.push('/settings')} />
    <Stack.Toolbar.Button icon="bubble.left.and.text.bubble.right" accessibilityLabel="Ask" onPress={() => router.push('/ask')} />
    <Stack.Toolbar.Button icon="plus" accessibilityLabel="Add a transaction" onPress={() => router.push('/add')} />
  </Stack.Toolbar>
)

const LISTED = ['investment', 'loan'] as const
const openAccount = (id: number) => router.push({ pathname: '/account/[id]', params: { id: String(id) } })

/** Every item the ticker can show: net worth, then the accounts in the order Accounts shows them. */
export function useTickerBase() {
  const L = useLedger()
  const saved = usePrefs((s) => s.wallet)
  return useMemo(() => {
    const months = pastMonths(L.b, L.today)
    const now = months[months.length - 1]
    const before = L.month && months.length > 1 ? months[months.length - 2] : undefined
    const list = L.b?.accounts ?? []
    const at = (a: Account) => now?.balances[a.id] ?? 0
    const shown = list.filter((a) => a.active)
    const hidden = list.filter((a) => !a.active && at(a) !== 0)
    const order = [...deckOf(list, at, saved), ...LISTED.flatMap((k) => shown.filter((a) => a.kind === k)), ...hidden]
    return tickerItems(order, list, now, before)
  }, [L.b, L.today, L.month, saved])
}

/** The ticker as you've set it up: your order, your symbols, without what you left out (Edit Ticker). */
export function useTickerItems() {
  const base = useTickerBase()
  const order = usePrefs((s) => s.tickerOrder)
  const names = usePrefs((s) => s.tickerNames)
  const hidden = usePrefs((s) => s.tickerHidden)
  return useMemo(() => customTicker(base, order, names, hidden), [base, order, names, hidden])
}

const editTicker = () => router.push('/ticker')

function Heading({ title }: { title: string }) {
  return <Txt accessibilityRole="header" v="title1" numberOfLines={1} adjustsFontSizeToFit maxFontSizeMultiplier={1.25} style={{ letterSpacing: -0.7 }}>{title}</Txt>
}

function Actions() {
  const p = usePalette()
  return (
    <View style={{ flexDirection: 'row', gap: 5, marginRight: space.l }}>
      {([['gearshape', 'Settings', '/settings'], ['bubble.left.and.text.bubble.right', 'Ask', '/ask'], ['plus', 'Add a transaction', '/add']] as const).map(([symbol, label, href]) => (
        <Press key={href} accessibilityLabel={label} onPress={() => router.push(href)}
          style={{ height: 39, width: 39, borderRadius: 20, alignItems: 'center', justifyContent: 'center', backgroundColor: href === '/add' ? p.tintFill : p.card }}>
          <SF name={symbol} color={href === '/add' ? p.onTint : p.label} size={20} weight="medium" />
        </Press>
      ))}
    </View>
  )
}

export function useTabScroll(title: string) {
  const y = useSharedValue(0)
  const top = useSharedValue(0)
  const onScroll = useAnimatedScrollHandler((e) => {
    if (process.env.EXPO_OS === 'ios') {
      const inset = e.contentInset.top || (top.get() === 0 ? Math.max(0, -e.contentOffset.y) : top.get())
      top.set(inset)
    }
    y.set(e.contentOffset.y + top.get())
  })
  const rest = useCallback(() => -top.get(), [top])
  const header = process.env.EXPO_OS === 'ios' ? (
    <Stack.Toolbar placement="left">
      <Stack.Toolbar.View hidesSharedBackground><Heading title={title} /></Stack.Toolbar.View>
    </Stack.Toolbar>
  ) : (
    <Stack.Screen options={{ title: '', headerLeft: () => <View style={{ marginLeft: space.xl }}><Heading title={title} /></View>, headerRight: () => <Actions /> }} />
  )
  const visible = usePrefs((s) => s.tickerVisible)
  return { onScroll, header, rest, y, visible }
}

export function TickerBar({ scroll }: { scroll: { visible: boolean } }) {
  const items = useTickerItems()
  const speed = usePrefs((s) => s.tickerSpeed)
  useEffect(() => { TICKER_RATE.set(TICKER_SPEEDS[speed] ?? 1) }, [speed])
  if (!items.length || !scroll.visible) return null
  return (
    <Ticker items={items} onOpen={openAccount} onEdit={editTicker}
      style={{ borderRadius: 11, borderTopWidth: 0, borderBottomWidth: 0, overflow: 'hidden', height: TICKER_HEIGHT }} />
  )
}
