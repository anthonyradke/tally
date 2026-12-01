// The top of every tab, the same on each so switching tabs moves nothing: Settings, Ask and Add in the title bar, and
// right under them the ticker of every balance, held in place while the page scrolls under it (and pulled down with
// the page, so the refresh spinner shows above it). The page's big title scrolls with the page; once it has gone
// under the ticker, the title bar shows it small, as iOS does with large titles.
//
// Where the title bar ends is measured from the page itself (where its big title lands at rest), not taken from
// React Navigation's header height: that differed from the inset iOS actually gives the page, by a different amount on
// each tab, so the ticker sat low over the title and then jumped once the page scrolled.
import { useCallback, useMemo, useState } from 'react'
import { StyleSheet, View, type LayoutChangeEvent } from 'react-native'
import { router, Stack } from 'expo-router'
import Animated, { makeMutable, useAnimatedReaction, useAnimatedScrollHandler, useAnimatedStyle, useSharedValue, type SharedValue } from 'react-native-reanimated'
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
export const TOP_SPACE = GAP + TICKER_HEIGHT + space.m
/** The last title bar bottom any tab measured, so a tab opened for the first time puts its ticker there at once. */
const LAST_BAR = makeMutable(-1)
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

/** A tab's scrolling: hand `onScroll` to its scroll view (an Animated one), `title` to its PageTitle, and render
 *  `header`, which shows the title small in the bar once the big one has scrolled away. `options`: the screen's other
 *  header options (Activity's search), kept steady. `y`: how far the page has scrolled from rest. */
export function useTabScroll(title: string, options?: object) {
  const bar = useSharedValue(LAST_BAR.get()) // where the title bar ends, in screen points; -1 until measured
  const y = useSharedValue(0)
  const pull = useSharedValue(0)
  const moved = useSharedValue(false)
  const [scrolled, setScrolled] = useState(false)
  const onScroll = useAnimatedScrollHandler((e) => {
    if (bar.get() < 0) return
    const down = e.contentOffset.y + bar.get() // at rest the offset is minus the inset iOS gives the page
    moved.set(true)
    y.set(down)
    pull.set(Math.max(0, -down))
  })
  useAnimatedReaction(() => y.get() > 44, (now, was) => { if (now !== was) scheduleOnRN(setScrolled, now) })
  // Measured at rest only: twice, since iOS applies the page's inset a moment after the first layout.
  const measure = useCallback((e: LayoutChangeEvent) => {
    const view = e.currentTarget as unknown as View
    const read = () => view.measureInWindow((_x, wy) => {
      const b = wy - TOP_SPACE
      if (moved.get() || b < 40) return
      bar.set(b)
      LAST_BAR.set(b)
    })
    requestAnimationFrame(() => requestAnimationFrame(read))
    setTimeout(read, 400)
  }, [bar, moved])
  const header = useMemo(() => <Stack.Screen options={{ ...options, title: scrolled ? title : '' }} />, [options, scrolled, title])
  return { onScroll, header, pull, y, bar, title: measure }
}

/** The ticker, held under the title bar. Place it after the scroll view, so the scroll view is the screen's first
 *  view (the title bar follows the first one) and the ticker is drawn over the page. */
export function TickerBar({ scroll }: { scroll: { bar: SharedValue<number>; pull: SharedValue<number> } }) {
  const p = usePalette()
  const items = useTickerItems()
  const { bar, pull } = scroll
  const place = useAnimatedStyle(() => ({ opacity: bar.get() < 0 ? 0 : 1, transform: [{ translateY: Math.max(0, bar.get()) + GAP + pull.get() }] }))
  if (!items.length) return null
  return (
    <Animated.View pointerEvents="box-none" style={[{ position: 'absolute', top: 0, left: space.l, right: space.l }, place]}>
      <Ticker items={items} onOpen={openAccount}
        style={{ borderRadius: TICKER_HEIGHT / 2, overflow: 'hidden', borderWidth: StyleSheet.hairlineWidth, borderTopWidth: StyleSheet.hairlineWidth,
          borderBottomWidth: StyleSheet.hairlineWidth, borderColor: p.separator, height: TICKER_HEIGHT }} />
    </Animated.View>
  )
}

/** The tab's big title, the first thing on the page, `TOP_SPACE` below where the page starts. `at`: from useTabScroll,
 *  which measures where it lands to place the ticker. */
export function PageTitle({ children, at }: { children: string; at: (e: LayoutChangeEvent) => void }) {
  const p = usePalette()
  return (
    <View onLayout={at} style={{ paddingHorizontal: space.xs }} accessibilityRole="header">
      <Txt v="largeTitle" color={p.title}>{children}</Txt>
    </View>
  )
}
