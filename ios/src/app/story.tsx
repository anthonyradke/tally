// Watching a month, back from 3.x: full-screen pages, one fact each, like stories in a social app. Bars at the top
// fill as each page plays; tap the right side for the next, the left for the one before, hold anywhere to pause,
// swipe down or tap × to close. Opened from Summary's month card (WatchButton).
import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { StyleSheet, useWindowDimensions, View } from 'react-native'
import { router, useLocalSearchParams } from 'expo-router'
import { useSafeAreaInsets } from 'react-native-safe-area-context'
import { Gesture, GestureDetector } from 'react-native-gesture-handler'
import Animated, { cancelAnimation, Easing, FadeInDown, useAnimatedStyle, useReducedMotion, useSharedValue, withDelay, withSpring, withTiming, type SharedValue } from 'react-native-reanimated'
import { scheduleOnRN } from 'react-native-worklets'
import Svg, { Defs, LinearGradient, Path, RadialGradient, Rect, Stop } from 'react-native-svg'
import { StatusBar } from 'expo-status-bar'
import { useQuery } from '@tanstack/react-query'
import { api } from '@/lib/api'
import { fromISO, lastOfMonth } from '@/lib/dates'
import { formatCents } from '@/lib/money'
import { success, tick } from '@/design/haptics'
import { useLedger } from '@/design/ledger'
import { categoryLook } from '@/design/look'
import { EASE } from '@/design/motion'
import { buildStory, type Story } from '@/design/story'
import { space, usePalette } from '@/design/theme'
import { addMonths, ordinal } from '@/design/trends'
import { Logo } from '@/design/ui/Logo'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Txt } from '@/design/ui/Txt'
import { storyColors } from '@/design/ui/WatchButton'

const PAGE_MS = 6500
const WHITE = '#FFFFFF'
const SOFT = 'rgba(255,255,255,0.74)'
const monthName = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { month: 'long' })
const dollars = (c: number) => formatCents(c, { cents: false })
const dayName = (iso: string) => `${fromISO(iso).toLocaleDateString('en-US', { weekday: 'long' })} the ${ordinal(Number(iso.slice(8)))}`

interface Page { key: string; colors: readonly [string, string]; node: ReactNode; last?: boolean }

const close = () => (router.canGoBack() ? router.back() : router.replace('/'))

export default function StoryRoute() {
  const params = useLocalSearchParams<{ month?: string }>()
  const L = useLedger()
  const p = usePalette()
  const month = params.month ?? (L.today.slice(0, 7) + '-01')
  const end = lastOfMonth(month)
  const q = { start: addMonths(month, -1), end: end < L.today ? end : L.today, limit: 20000 }
  const rows = useQuery({ queryKey: ['transactions', q], queryFn: () => api.transactions(q) })
  const pages = useMemo(() => {
    if (!L.b || !rows.data) return null
    const s = buildStory(L.b.months, L.b.categories, month, rows.data.items, L.today)
    return s ? storyPages(s, storyColors(p)) : []
  }, [L.b, rows.data, month, L.today, p])
  return (
    <View style={{ flex: 1, backgroundColor: '#000000' }}>
      <StatusBar style="light" />
      {pages && pages.length > 0 ? <Player pages={pages} /> : (
        <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center', padding: space.xxl, gap: space.l }}>
          <Txt v="headline" color={WHITE}>{pages ? 'Nothing to tell about that month yet.' : ' '}</Txt>
          <CloseButton />
        </View>
      )}
    </View>
  )
}

function Player({ pages }: { pages: Page[] }) {
  const insets = useSafeAreaInsets()
  const { width, height } = useWindowDimensions()
  const reduce = useReducedMotion()
  const [i, setI] = useState(0)
  const [round, setRound] = useState(0) // a replay starts every page's animations again
  const t = useSharedValue(0) // the current page's progress, 0..1
  const paused = useSharedValue(0)
  const drag = useSharedValue(0)

  const go = (to: number, by: 'tap' | 'auto') => {
    if (to >= pages.length) { if (by === 'tap') close(); return } // the last page waits for Replay or Done
    if (by === 'tap') tick()
    if (to === pages.length - 1 && to !== i) success()
    setI(Math.max(0, to))
  }
  const run = (from: number) => {
    t.set(from)
    t.set(withTiming(1, { duration: PAGE_MS * (1 - from), easing: Easing.linear }, (ok) => { if (ok) scheduleOnRN(go, i + 1, 'auto') }))
  }
  useEffect(() => {
    run(0)
    return () => cancelAnimation(t)
  }, [i, round]) // eslint-disable-line react-hooks/exhaustive-deps
  const replay = () => { tick(); setI(0); setRound((r) => r + 1) }

  const pause = () => { paused.set(1); cancelAnimation(t) }
  const resume = () => { if (paused.get()) { paused.set(0); run(t.get()) } }

  // Taps on the bars and × up top, and anywhere on the last page (it has its own buttons), are the buttons' own.
  const top = insets.top + 60
  const lastPage = i === pages.length - 1
  const tap = Gesture.Tap().maxDuration(260).enabled(!lastPage)
    .onEnd((e, ok) => { if (ok && e.y > top) scheduleOnRN(go, e.x < width * 0.3 ? i - 1 : i + 1, 'tap') })
  const hold = Gesture.LongPress().minDuration(220).onStart(() => scheduleOnRN(pause)).onFinalize(() => scheduleOnRN(resume))
  const swipe = Gesture.Pan().activeOffsetY(14).failOffsetX([-30, 30])
    .onStart(() => scheduleOnRN(pause))
    .onUpdate((e) => drag.set(Math.max(0, e.translationY)))
    .onEnd((e) => {
      if (e.translationY > 120 || e.velocityY > 900) scheduleOnRN(close)
      else { drag.set(withSpring(0, { damping: 20, stiffness: 240 })); scheduleOnRN(resume) }
    })
  const gesture = Gesture.Race(swipe, Gesture.Exclusive(hold, tap))
  const sheet = useAnimatedStyle(() => ({
    transform: [{ translateY: drag.get() }, { scale: 1 - Math.min(drag.get() / height, 0.5) * 0.15 }],
    borderRadius: Math.min(drag.get() / 3, 32),
  }))
  const page = pages[i]
  return (
    <GestureDetector gesture={gesture}>
      <Animated.View style={[{ flex: 1, overflow: 'hidden', borderCurve: 'continuous' }, sheet]}>
        {pages.map((pg, k) => <Backdrop key={pg.key} colors={pg.colors} on={k === i} reduce={!!reduce} />)}
        <View style={{ paddingTop: insets.top + space.s, paddingHorizontal: space.m, gap: space.m }}>
          <View style={{ flexDirection: 'row', gap: 4 }}>
            {pages.map((pg, k) => <Segment key={pg.key} state={k < i ? 1 : k > i ? 0 : -1} t={t} />)}
          </View>
          <View style={{ flexDirection: 'row', justifyContent: 'flex-end' }}><CloseButton /></View>
        </View>
        <View key={`${page.key}${round}`} style={{ flex: 1, justifyContent: 'center', paddingHorizontal: space.xxl, paddingBottom: insets.bottom + 60 }}>
          {page.node}
          {page.last && (
            <Rise at={900}>
              <View style={{ flexDirection: 'row', gap: space.m, marginTop: space.xxl }}>
                <Press onPress={replay} haptic={false} style={{ flex: 1, height: 50, borderRadius: 25, backgroundColor: 'rgba(255,255,255,0.2)', alignItems: 'center', justifyContent: 'center', flexDirection: 'row', gap: 8 }}>
                  <SF name="arrow.counterclockwise" size={15} weight="semibold" color={WHITE} />
                  <Txt v="headline" color={WHITE}>Replay</Txt>
                </Press>
                <Press onPress={close} style={{ flex: 1, height: 50, borderRadius: 25, backgroundColor: WHITE, alignItems: 'center', justifyContent: 'center' }}>
                  <Txt v="headline" color="#000000">Done</Txt>
                </Press>
              </View>
            </Rise>
          )}
        </View>
      </Animated.View>
    </GestureDetector>
  )
}

/** One progress bar: full for pages seen, empty for pages ahead, and filling for this one. */
function Segment({ state, t }: { state: number; t: SharedValue<number> }) {
  const fill = useAnimatedStyle(() => ({ width: `${(state < 0 ? t.get() : state) * 100}%` }))
  return (
    <View style={{ flex: 1, height: 3, borderRadius: 1.5, backgroundColor: 'rgba(255,255,255,0.3)', overflow: 'hidden' }}>
      <Animated.View style={[{ height: 3, backgroundColor: WHITE }, fill]} />
    </View>
  )
}

/** A page's color: a diagonal gradient with a soft light near the top. Pages cross-fade as you move through them. */
function Backdrop({ colors, on, reduce }: { colors: readonly [string, string]; on: boolean; reduce: boolean }) {
  const o = useSharedValue(on ? 1 : 0)
  useEffect(() => { o.set(reduce ? (on ? 1 : 0) : withTiming(on ? 1 : 0, { duration: 420 })) }, [on, reduce, o])
  const style = useAnimatedStyle(() => ({ opacity: o.get() }))
  const [a, b] = colors
  const id = `${a}${b}`.replace(/#/g, '')
  return (
    <Animated.View pointerEvents="none" style={[StyleSheet.absoluteFill, style]}>
      <Svg width="100%" height="100%">
        <Defs>
          <LinearGradient id={`bg${id}`} x1="0" y1="0" x2="1" y2="1">
            <Stop offset="0" stopColor={b} />
            <Stop offset="1" stopColor={a} />
          </LinearGradient>
          <RadialGradient id={`lt${id}`} cx="80%" cy="10%" r="70%">
            <Stop offset="0" stopColor={WHITE} stopOpacity={0.22} />
            <Stop offset="1" stopColor={WHITE} stopOpacity={0} />
          </RadialGradient>
        </Defs>
        <Rect width="100%" height="100%" fill={`url(#bg${id})`} />
        <Rect width="100%" height="100%" fill={`url(#lt${id})`} />
      </Svg>
    </Animated.View>
  )
}

function CloseButton() {
  return (
    <Press onPress={close} hitSlop={10} accessibilityLabel="Close"
      style={{ width: 34, height: 34, borderRadius: 17, backgroundColor: 'rgba(255,255,255,0.18)', alignItems: 'center', justifyContent: 'center' }}>
      <SF name="xmark" size={14} color={WHITE} weight="bold" />
    </Press>
  )
}

// ---------- the pages ----------

/** Rises into place `at` ms after the page appears. */
function Rise({ at = 0, children }: { at?: number; children: ReactNode }) {
  const reduce = useReducedMotion()
  return <Animated.View entering={reduce ? undefined : FadeInDown.delay(at).duration(520).easing(EASE)}>{children}</Animated.View>
}
const Kicker = ({ children }: { children: string }) => <Txt v="headline" color={SOFT} style={{ fontSize: 19 }}>{children}</Txt>
const Big = ({ cents, size = 64 }: { cents: number; size?: number }) => (
  <Txt num numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.5} color={WHITE}
    style={{ fontSize: size, lineHeight: size * 1.12, fontWeight: '800', letterSpacing: -2 }}>{dollars(cents)}</Txt>
)
const Line = ({ children, strong }: { children: ReactNode; strong?: boolean }) => (
  <Txt v="title2" color={strong ? WHITE : SOFT} style={{ fontWeight: strong ? '700' : '600', lineHeight: 30 }}>{children}</Txt>
)

/** A bar that grows to `k` (0..1) once the page is up. */
function Grow({ k, at, color = WHITE, h = 14 }: { k: number; at: number; color?: string; h?: number }) {
  const reduce = useReducedMotion()
  const w = useSharedValue(reduce ? k : 0)
  useEffect(() => { if (!reduce) w.set(withDelay(at, withTiming(k, { duration: 900, easing: EASE }))) }, [w, k, at, reduce])
  const style = useAnimatedStyle(() => ({ width: `${Math.max(0.02, Math.min(1, w.get())) * 100}%` }))
  return (
    <View style={{ height: h, borderRadius: h / 2, backgroundColor: 'rgba(255,255,255,0.18)', overflow: 'hidden' }}>
      <Animated.View style={[{ height: h, borderRadius: h / 2, backgroundColor: color }, style]} />
    </View>
  )
}

/** Net worth month by month, drawn as a white line. */
function Spark({ values }: { values: number[] }) {
  const { width } = useWindowDimensions()
  const w = width - space.xxl * 2, h = 90
  if (values.length < 2) return null
  const lo = Math.min(...values), hi = Math.max(...values)
  const y = (v: number) => (hi === lo ? h / 2 : h - 6 - ((v - lo) / (hi - lo)) * (h - 12))
  const d = values.map((v, k) => `${k ? 'L' : 'M'}${(k / (values.length - 1)) * w},${y(v)}`).join(' ')
  return <Svg width={w} height={h}><Path d={d} stroke={WHITE} strokeWidth={3.5} fill="none" strokeLinecap="round" strokeLinejoin="round" /></Svg>
}

function storyPages(s: Story, theme: [string, string]): Page[] {
  const month = monthName(s.month)
  const soFar = s.going ? ' so far' : ''
  const pages: Page[] = []

  pages.push({ key: 'intro', colors: [theme[0], theme[1]], node: (
    <View style={{ gap: space.l }}>
      <Rise><Kicker>Your month in Tally</Kicker></Rise>
      <Rise at={150}><Txt numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.6} color={WHITE} style={{ fontSize: 72, lineHeight: 80, fontWeight: '800', letterSpacing: -2.5 }}>{month}</Txt></Rise>
      <Rise at={350}><Line>{s.purchases} {s.purchases === 1 ? 'purchase' : 'purchases'}{soFar}. Tap through, or hold to pause.</Line></Rise>
    </View>
  ) })

  if (s.moneyIn || s.spent) {
    const max = Math.max(s.moneyIn, s.spent, 1)
    pages.push({ key: 'flow', colors: ['#063B2C', '#178A5B'], node: (
      <View style={{ gap: space.xl }}>
        <Rise><Kicker>{`In ${month}${soFar}`}</Kicker></Rise>
        <Rise at={150}><View style={{ gap: space.s }}><Big cents={s.moneyIn} /><Line>came in</Line><Grow k={s.moneyIn / max} at={400} /></View></Rise>
        <Rise at={700}><View style={{ gap: space.s }}><Big cents={s.spent} /><Line>went to spending</Line><Grow k={s.spent / max} at={950} color="rgba(255,255,255,0.75)" /></View></Rise>
      </View>
    ) })
  }

  if (s.top.length) {
    pages.push({ key: 'top', colors: ['#1B1464', '#5B4BE0'], node: (
      <View style={{ gap: space.xl }}>
        <Rise><Kicker>Most of it went to</Kicker></Rise>
        {s.top.map((x, k) => (
          <Rise key={x.c.id} at={200 + k * 220}>
            <View style={{ gap: space.s }}>
              <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.m }}>
                <View style={{ width: 40, height: 40, borderRadius: 20, backgroundColor: 'rgba(255,255,255,0.2)', alignItems: 'center', justifyContent: 'center' }}>
                  <SF name={categoryLook(x.c).symbol} size={19} color={WHITE} weight="semibold" />
                </View>
                <Txt v="title2" color={WHITE} numberOfLines={1} style={{ flex: 1 }}>{x.c.name}</Txt>
                <Txt v="title3" num color={SOFT}>{Math.round(x.share * 100)}%</Txt>
              </View>
              <Grow k={x.share} at={400 + k * 220} h={10} />
              <Txt v="headline" num color={SOFT}>{dollars(x.cents)}</Txt>
            </View>
          </Rise>
        ))}
      </View>
    ) })
  }

  if (s.biggestDay) {
    const d = s.biggestDay
    pages.push({ key: 'day', colors: ['#5B0F3A', '#E0457B'], node: (
      <View style={{ gap: space.l }}>
        <Rise><Kicker>Your biggest day, bills aside</Kicker></Rise>
        <Rise at={150}><Line strong>{dayName(d.date)}</Line></Rise>
        <Rise at={300}><Big cents={d.cents} /></Rise>
        <View style={{ gap: space.s }}>
          {d.rows.map((t, k) => (
            <Rise key={t.id} at={550 + k * 120}>
              <View style={{ flexDirection: 'row', justifyContent: 'space-between', gap: space.m }}>
                <Txt v="headline" numberOfLines={1} color={WHITE} style={{ flexShrink: 1 }}>{t.what || 'Entry'}</Txt>
                <Txt v="headline" num color={SOFT}>{formatCents(t.amount)}</Txt>
              </View>
            </Rise>
          ))}
        </View>
      </View>
    ) })
  }

  if (s.favorite) {
    const f = s.favorite
    pages.push({ key: 'regular', colors: ['#0B2A6B', '#2F7BF2'], node: (
      <View style={{ gap: space.l }}>
        <Rise><Kicker>Your regular</Kicker></Rise>
        <Rise at={150}><Logo name={f.what} size={96} letter /></Rise>
        <Rise at={300}><Txt color={WHITE} numberOfLines={2} style={{ fontSize: 44, lineHeight: 50, fontWeight: '800', letterSpacing: -1.2 }}>{f.what}</Txt></Rise>
        <Rise at={450}><Line strong>{f.visits} visits, {formatCents(f.cents)} in all.</Line></Rise>
      </View>
    ) })
  }

  if (s.quiet.of > 1 && s.quiet.days > 0) {
    pages.push({ key: 'quiet', colors: ['#14213D', '#3D5A80'], node: (
      <View style={{ gap: space.l }}>
        <Rise><Kicker>Days without spending</Kicker></Rise>
        <Rise at={150}><Txt num color={WHITE} style={{ fontSize: 88, lineHeight: 96, fontWeight: '800', letterSpacing: -3 }}>{s.quiet.days}</Txt></Rise>
        <Rise at={350}><Line strong>{`out of ${s.quiet.of}${s.going ? ' so far' : ''}.`}</Line></Rise>
        {s.quiet.streak > 1 && <Rise at={550}><Line>{`The longest run was ${s.quiet.streak} days in a row.`}</Line></Rise>}
      </View>
    ) })
  }

  if (s.vs && s.vs.before > 0) {
    const less = s.vs.now <= s.vs.before
    const diff = Math.abs(s.vs.now - s.vs.before)
    const prev = monthName(s.vs.prevMonth)
    const mover = less ? s.movers.down : s.movers.up
    pages.push({ key: 'compare', colors: less ? ['#1D3B0F', '#5A9E2F'] : ['#3D1E00', '#C77800'], node: (
      <View style={{ gap: space.l }}>
        <Rise><Kicker>{`Against ${prev}${s.going ? ` by the ${ordinal(Number(s.through.slice(8)))}` : ''}`}</Kicker></Rise>
        <Rise at={150}><Big cents={diff} /></Rise>
        <Rise at={350}><Line strong>{less ? 'less spent' : 'more spent'}</Line></Rise>
        {mover && <Rise at={550}><Line>{`${mover.c.name} moved most: ${dollars(Math.abs(mover.by))} ${mover.by < 0 ? 'less' : 'more'}.`}</Line></Rise>}
      </View>
    ) })
  }

  if (s.worth && s.worth.values.length > 1) {
    const up = s.worth.change >= 0
    pages.push({ key: 'worth', colors: up ? ['#00524A', '#12B5A1'] : ['#5A1F00', '#E5671F'], node: (
      <View style={{ gap: space.l }}>
        <Rise><Kicker>Net worth</Kicker></Rise>
        <Rise at={150}><Txt num numberOfLines={1} adjustsFontSizeToFit color={WHITE} style={{ fontSize: 64, lineHeight: 72, fontWeight: '800', letterSpacing: -2 }}>{`${up ? '+' : '−'}${dollars(Math.abs(s.worth.change))}`}</Txt></Rise>
        <Rise at={350}><Line strong>{`${up ? 'up' : 'down'} in ${month}${soFar}.`}</Line></Rise>
        <Rise at={550}><Spark values={s.worth.values} /></Rise>
      </View>
    ) })
  }

  pages.push({ key: 'end', last: true, colors: [theme[1], theme[0]], node: (
    <View style={{ gap: space.l }}>
      <Rise><Kicker>{s.going ? 'So far' : 'That was'}</Kicker></Rise>
      <Rise at={150}><Txt numberOfLines={1} adjustsFontSizeToFit color={WHITE} style={{ fontSize: 64, lineHeight: 72, fontWeight: '800', letterSpacing: -2 }}>{month}</Txt></Rise>
      <Rise at={350}><Line strong>{`${dollars(s.spent)} spent, ${dollars(s.moneyIn)} came in.`}</Line></Rise>
      {s.top[0] && <Rise at={550}><Line>{`Mostly ${s.top[0].c.name.toLowerCase()}.`}</Line></Rise>}
    </View>
  ) })
  return pages
}
