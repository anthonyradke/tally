// The top of every tab, the same on each so switching tabs moves nothing: Settings, Ask and Add in the title bar, and
// right under them the ticker of every balance, held in place while the page scrolls under it (and pulled down with
// the page, so the refresh spinner shows above it). The page's big title scrolls with the page; once it has gone
// under the ticker, the title bar shows it small, as iOS does with large titles.
//
// Where the title bar ends is measured from the page itself (where its big title lands at rest), not taken from
// React Navigation's header height: that differed from the inset iOS actually gives the page, by a different amount on
// each tab, so the ticker sat low over the title and then jumped once the page scrolled.
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { StyleSheet, View, type LayoutChangeEvent } from 'react-native'
import { router, Stack, useFocusEffect } from 'expo-router'
import Animated, { makeMutable, useAnimatedReaction, useAnimatedScrollHandler, useAnimatedStyle, useSharedValue, type SharedValue } from 'react-native-reanimated'
import { scheduleOnRN } from 'react-native-worklets'
import type { Account } from '@/lib/api'
import { pastMonths, useLedger } from '../ledger'
import { TICKER_SPEEDS, usePrefs } from '../prefs'
import { space, usePalette } from '../theme'
import { customTicker, tickerItems } from '../ticker'
import { deckOf } from '../wallet'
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

const GAP = 6
/** What a tab's content leaves free above itself for the ticker. */
export const TOP_SPACE = GAP + TICKER_HEIGHT + space.m
/** Where the title bar ends, in screen points (-1 until measured): the same on every tab, since they share one top,
 *  so whichever tab reads it first places every tab's ticker. */
const BAR = makeMutable(-1)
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

/** A tab's scrolling: hand `onScroll` to its scroll view (an Animated one), `title` to its PageTitle, and render
 *  `header`, which shows the title small in the bar once the big one has scrolled away. `y`: how far the page has
 *  scrolled from rest. `rest`: the scroll offset at rest. */
export function useTabScroll(title: string) {
  const y = useSharedValue(0)
  const pull = useSharedValue(0)
  const away = useSharedValue(false) // scrolled from rest, so the title isn't where the bar can be read from
  const [scrolled, setScrolled] = useState(false)
  const onScroll = useAnimatedScrollHandler((e) => {
    if (BAR.get() < 0) return
    const down = e.contentOffset.y + BAR.get() // at rest the offset is minus the inset iOS gives the page
    away.set(Math.abs(down) > 0.5)
    y.set(down)
    pull.set(Math.max(0, -down))
  })
  useAnimatedReaction(() => y.get() > 44, (now, was) => { if (now !== was) scheduleOnRN(setScrolled, now) })
  // Read where the title lands while the page is at rest. A tab iOS lays out before it's shown can't be read then, so
  // it's read again whenever the tab comes into view.
  const view = useRef<View | null>(null)
  const read = useCallback(() => {
    view.current?.measureInWindow((_x, wy) => {
      const b = wy - TOP_SPACE
      if (!away.get() && b >= 40) BAR.set(b)
    })
  }, [away])
  const measure = useCallback((e: LayoutChangeEvent) => {
    view.current = e.currentTarget as unknown as View
    requestAnimationFrame(() => requestAnimationFrame(read))
    setTimeout(read, 400) // iOS applies the page's inset a moment after the first layout
  }, [read])
  useFocusEffect(useCallback(() => {
    const id = setTimeout(read, 60)
    return () => clearTimeout(id)
  }, [read]))
  const header = useMemo(() => <Stack.Screen options={{ title: scrolled ? title : '' }} />, [scrolled, title])
  const rest = useCallback(() => -BAR.get(), [])
  return { onScroll, header, pull, y, rest, title: measure }
}

/** The ticker, held under the title bar. Place it after the scroll view, so the scroll view is the screen's first
 *  view (the title bar follows the first one) and the ticker is drawn over the page. */
export function TickerBar({ scroll }: { scroll: { pull: SharedValue<number> } }) {
  const p = usePalette()
  const items = useTickerItems()
  const { pull } = scroll
  const speed = usePrefs((s) => s.tickerSpeed)
  useEffect(() => { TICKER_RATE.set(TICKER_SPEEDS[speed] ?? 1) }, [speed])
  const place = useAnimatedStyle(() => ({ opacity: BAR.get() < 0 ? 0 : 1, transform: [{ translateY: Math.max(0, BAR.get()) + GAP + pull.get() }] }))
  if (!items.length) return null
  return (
    <Animated.View pointerEvents="box-none" style={[{ position: 'absolute', top: 0, left: space.l, right: space.l }, place]}>
      <Ticker items={items} onOpen={openAccount} onEdit={editTicker}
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
