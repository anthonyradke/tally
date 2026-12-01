// The top of every tab, the same on each so switching tabs moves nothing: Settings, Ask and Add in the title bar, and
// right under them the ticker of every balance, held in place while the page scrolls under it (and pulled down with
// the page, so the refresh spinner shows above it). The page's big title scrolls with the page; once it has gone
// under the ticker, the title bar shows it small, as iOS does with large titles.
import { useMemo, useState } from 'react'
import { StyleSheet, View } from 'react-native'
import { router, Stack } from 'expo-router'
import { useHeaderHeight } from 'expo-router/react-navigation'
import Animated, { useAnimatedReaction, useAnimatedScrollHandler, useAnimatedStyle, useSharedValue, type SharedValue } from 'react-native-reanimated'
import { scheduleOnRN } from 'react-native-worklets'
import type { Account } from '@/lib/api'
import { pastMonths, useLedger } from '../ledger'
import { usePrefs } from '../prefs'
import { space, usePalette } from '../theme'
import { tickerItems } from '../ticker'
import { deckOf } from '../wallet'
import { Ticker, TICKER_HEIGHT } from './Ticker'
import { Txt } from './Txt'

/** The buttons every tab has. Buttons sit directly in the toolbar: anything wrapped is dropped in Release builds. */
export const TAB_TOOLBAR = (
  <Stack.Toolbar placement="right">
    <Stack.Toolbar.Button icon="gearshape" accessibilityLabel="Settings" onPress={() => router.push('/settings')} />
    <Stack.Toolbar.Button icon="bubble.left.and.text.bubble.right" accessibilityLabel="Ask" onPress={() => router.push('/ask')} />
    <Stack.Toolbar.Button icon="plus" accessibilityLabel="Add a transaction" onPress={() => router.push('/add')} />
  </Stack.Toolbar>
)

const GAP = 6
/** What a tab's content leaves free above itself for the ticker. */
export const TOP_SPACE = GAP + TICKER_HEIGHT + space.s
const LISTED = ['investment', 'loan'] as const
const openAccount = (id: number) => router.push({ pathname: '/account/[id]', params: { id: String(id) } })

/** The ticker's items: net worth, then the accounts in the order Accounts shows them. */
export function useTickerItems() {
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

/** A tab's scrolling: hand `onScroll` to its scroll view (an Animated one), and render `header`, which shows the title
 *  small in the bar once the big one has scrolled away. `options`: the screen's other header options (Activity's
 *  search), kept steady. `y`: how far the page has scrolled. */
export function useTabScroll(title: string, options?: object) {
  const top = useHeaderHeight()
  const y = useSharedValue(0)
  const pull = useSharedValue(0)
  const [scrolled, setScrolled] = useState(false)
  const onScroll = useAnimatedScrollHandler((e) => {
    const down = e.contentOffset.y + top // how far the page has scrolled, below zero while pulled down
    y.set(down)
    pull.set(Math.max(0, -down))
  })
  useAnimatedReaction(() => y.get() > 44, (now, was) => { if (now !== was) scheduleOnRN(setScrolled, now) })
  const header = useMemo(() => <Stack.Screen options={{ ...options, title: scrolled ? title : '' }} />, [options, scrolled, title])
  return { onScroll, header, pull, y, top }
}

/** The ticker, held under the title bar. Place it after the scroll view, so the scroll view is the screen's first
 *  view (the title bar follows the first one) and the ticker is drawn over the page. */
export function TickerBar({ pull }: { pull: SharedValue<number> }) {
  const p = usePalette()
  const top = useHeaderHeight()
  const items = useTickerItems()
  const follow = useAnimatedStyle(() => ({ transform: [{ translateY: pull.get() }] }))
  if (!items.length) return null
  return (
    <Animated.View pointerEvents="box-none" style={[{ position: 'absolute', top: top + GAP, left: space.l, right: space.l }, follow]}>
      <Ticker items={items} onOpen={openAccount}
        style={{ borderRadius: TICKER_HEIGHT / 2, overflow: 'hidden', borderWidth: StyleSheet.hairlineWidth, borderTopWidth: StyleSheet.hairlineWidth,
          borderBottomWidth: StyleSheet.hairlineWidth, borderColor: p.separator, height: TICKER_HEIGHT }} />
    </Animated.View>
  )
}

/** The tab's big title, the first thing on the page. */
export function PageTitle({ children }: { children: string }) {
  const p = usePalette()
  return (
    <View style={{ paddingHorizontal: space.xs }} accessibilityRole="header">
      <Txt v="largeTitle" color={p.title}>{children}</Txt>
    </View>
  )
}
