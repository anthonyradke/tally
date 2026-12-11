import { useState } from 'react'
import { View } from 'react-native'
import type { MonthRow } from '@/lib/api'
import { fromISO } from '@/lib/dates'
import { formatCents } from '@/lib/money'
import { space, usePalette } from '../theme'
import { monthName } from '../trends'
import { LineChart } from './LineChart'
import { Rolling } from './Money'
import { muted, paper, Statement } from './Statement'
import { Txt } from './Txt'

const short = (iso: string) => fromISO(iso).toLocaleDateString('en-US', { month: 'short', year: 'numeric' })

export function NetWorth({ months }: { months: MonthRow[] }) {
  const p = usePalette()
  const [scrub, setScrub] = useState<number | null>(null)
  const i = scrub !== null && months[scrub] ? scrub : months.length - 1
  const shown = months[i]
  if (!shown) return null
  const previous = months[i - 1]
  const delta = previous ? shown.net_worth - previous.net_worth : null
  const assets = shown.cash + shown.invested
  const debt = shown.cards + shown.loans
  return (
    <Statement>
      <View style={{ gap: 3 }}>
        <Txt v="callout" color={paper} weight="600">Net Worth</Txt>
        <Rolling statement cents={shown.net_worth} instant={scrub !== null} color={paper} />
        <View style={{ flexDirection: 'row', flexWrap: 'wrap', gap: space.s }}>
          {delta !== null && (
            <Txt v="footnote" weight="600" num color={delta < 0 ? '#FFAE99' : delta > 0 ? '#57E7B2' : muted}>
              {delta === 0 ? 'No change' : formatCents(delta, { sign: 'always' })}
            </Txt>
          )}
          <Txt v="footnote" color={muted}>{monthName(shown.month)}</Txt>
        </View>
      </View>
      {months.length > 1 && (
        <View style={{ gap: space.xs }}>
          <LineChart points={months.map((m) => m.net_worth)} height={113} color={p.plot} onScrub={setScrub}
            label={(j) => months[j] ? `${monthName(months[j].month)}, ${formatCents(months[j].net_worth)}` : ''} />
          <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
            <Txt v="caption" color={muted}>{short(months[0].month)}</Txt>
            <Txt v="caption" color={muted}>{short(months[months.length - 1].month)}</Txt>
          </View>
        </View>
      )}
      <View style={{ flexDirection: 'row', gap: space.l, paddingTop: space.m, borderTopWidth: 1, borderColor: 'rgba(255,255,255,0.15)' }}>
        {([['Assets', assets], ['Debt', debt]] as const).map(([title, value]) => (
          <View key={title} style={{ flex: 1, gap: 2 }}>
            <Txt v="footnote" color={muted}>{title}</Txt>
            <Txt num color={paper} weight="600" numberOfLines={1} adjustsFontSizeToFit>{formatCents(value)}</Txt>
          </View>
        ))}
      </View>
    </Statement>
  )
}
