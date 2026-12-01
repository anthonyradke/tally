// Ask's work log, laid out like T3 Code's chat (THIRD_PARTY_NOTICES.md): one dense row per tool call, a muted symbol
// and its label; a running row shimmers with a small spinner at its end, then turns to a check. A finished answer
// folds its log into one line ("Used 3 tools · 4s") that opens on tap. Under a running answer, "Working for 12s".
import { useEffect, useState, type ReactNode } from 'react'
import { View } from 'react-native'
import Animated, { FadeIn, useAnimatedStyle, useSharedValue, withTiming } from 'react-native-reanimated'
import type { AskWork, AskEvent } from '@/lib/api'
import { elapsed, stepTime, THINKING, toolSymbol, workRows, workSummary, type WorkRow } from '../askWork'
import { EASE, onPhone, rise } from '../motion'
import { usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { Shimmer, Spinner } from './Shimmer'
import { Txt } from './Txt'

/** T3's work rows: text-sm, a 24 pt line, a 24 pt slot for a 16 pt symbol, 6 pt apart. */
export const ROW = { fontSize: 14, lineHeight: 20 } as const

function Line({ symbol, label, live, trailing, after }: { symbol: string; label: string; live?: boolean; trailing?: ReactNode; after?: ReactNode }) {
  const p = usePalette()
  return (
    <View style={{ minHeight: 24, flexDirection: 'row', alignItems: 'center', gap: 6 }}>
      <View style={{ width: 24, height: 24, alignItems: 'center', justifyContent: 'center' }}>
        <SF name={symbol as never} size={15} color={live ? p.label : p.label2} />
      </View>
      <View style={{ flex: 1, minWidth: 0, flexDirection: 'row' }}>
        {live ? <Shimmer text={label} color={p.label2} bright={p.label} style={ROW} />
          : <Txt numberOfLines={1} color={p.label2} style={[ROW, { flexShrink: 1 }]}>{label}</Txt>}
        {after}
      </View>
      {trailing}
    </View>
  )
}

function Mark({ row }: { row: WorkRow }) {
  const p = usePalette()
  if (row.status === 'running') return <Spinner size={12} color={p.label2} />
  const symbol = row.status === 'done' ? 'checkmark' : row.status === 'error' ? 'xmark' : 'stop.fill'
  return (
    <Animated.View entering={onPhone(FadeIn.duration(220).easing(EASE))} style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>
      {row.ms !== null ? <Txt v="caption" num color={p.label3}>{stepTime(row.ms)}</Txt> : null}
      <SF name={symbol} size={11} weight="semibold" color={row.status === 'error' ? p.red : p.label3} />
    </Animated.View>
  )
}

function Row({ row }: { row: WorkRow }) {
  return (
    <Animated.View entering={onPhone(rise(0, 6))} accessible
      accessibilityLabel={`${row.label}, ${row.status === 'running' ? 'running' : row.status === 'done' ? 'done' : row.status === 'error' ? 'failed' : 'stopped'}`}>
      <Line symbol={toolSymbol(row.name)} label={row.label} live={row.status === 'running'}
        trailing={row.name === THINKING && row.status === 'running' ? null : <Mark key={row.status} row={row} />} />
    </Animated.View>
  )
}

/** The log of an answer still being written: every tool call so far, or "Thinking" before the first. */
export function LiveWork({ events, thinking }: { events: AskEvent[]; thinking: boolean }) {
  const rows = workRows(events)
  if (!rows.length && !thinking) return null
  return (
    <View accessibilityLiveRegion="polite">
      {rows.map((r) => <Row key={r.id} row={r} />)}
      {thinking ? (
        <Animated.View entering={onPhone(FadeIn.duration(220))}><Line symbol="brain" label="Thinking" live /></Animated.View>
      ) : null}
    </View>
  )
}

/** A finished answer's log, folded into one line until tapped. */
export function WorkFold({ work, open: initial = false }: { work: AskWork | null | undefined; open?: boolean }) {
  const p = usePalette()
  const [open, setOpen] = useState(initial)
  const turn = useSharedValue(initial ? 90 : 0)
  const chevron = useAnimatedStyle(() => ({ transform: [{ rotate: `${turn.value}deg` }] }))
  const summary = workSummary(work)
  if (!summary || !work) return null
  const rows = workRows(work.tools)
  const toggle = () => { setOpen(!open); turn.set(withTiming(open ? 0 : 90, { duration: 220, easing: EASE })) }
  // The symbol of the tool it used most (thinking only when it used none).
  const kinds = rows.map((r) => r.name).filter((n) => n !== THINKING)
  const top = kinds.sort((a, b) => kinds.filter((k) => k === b).length - kinds.filter((k) => k === a).length)[0] ?? THINKING
  return (
    <View>
      <Press feel="none" haptic={false} onPress={toggle} accessibilityLabel={summary}
        accessibilityState={{ expanded: open }} accessibilityHint={open ? 'Hides the steps' : 'Shows the steps'}>
        <Line symbol={toolSymbol(top)} label={summary} after={
          <Animated.View style={[{ width: 18, height: 20, alignItems: 'center', justifyContent: 'center', marginLeft: 2 }, chevron]}>
            <SF name="chevron.right" size={10} weight="semibold" color={p.label3} />
          </Animated.View>
        } />
      </Press>
      {open ? (
        <Animated.View entering={onPhone(FadeIn.duration(200).easing(EASE))}>
          {rows.map((r) => <Row key={r.id} row={r} />)}
        </Animated.View>
      ) : null}
    </View>
  )
}

/** Seconds since `startedAt`, ticking once a second while shown. */
function useSince(startedAt: number): number {
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(t)
  }, [])
  return Math.max(0, now - startedAt)
}

/** T3's working row: "Working for 12s" under a running answer, over a hairline. */
export function Working({ startedAt }: { startedAt: number }) {
  const p = usePalette()
  const ms = useSince(startedAt)
  return (
    <Animated.View entering={onPhone(FadeIn.duration(220))} style={{ paddingTop: 4, paddingBottom: 8, borderBottomWidth: 0.5, borderColor: p.separator }}
      accessible accessibilityLabel={`Working for ${elapsed(ms)}`}>
      <Txt num color={p.label2} style={ROW}>Working for {elapsed(ms)}</Txt>
    </Animated.View>
  )
}
