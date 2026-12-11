import { View } from 'react-native'
import type { SFSymbol } from 'expo-symbols'
import { formatCents } from '@/lib/money'
import { space, usePalette, type Hue } from '../theme'
import { Card, Row, Tile } from './List'
import { Txt } from './Txt'

type Item = { id: number; name: string; value: number; change: string | null; symbol: SFSymbol; hue: Hue }

/** The distribution uses positive categories only. Show credits separately and include them in the total. */
export function Breakdown({ items, open, footer, showDistribution }: { showDistribution: boolean; items: Item[]; open: (id: number) => void; footer?: string }) {
  const p = usePalette()
  const total = items.reduce((n, x) => n + x.value, 0)
  const positive = items.filter((x) => x.value > 0)
  const sum = positive.reduce((n, x) => n + x.value, 0)
  return (
    <View style={{ gap: space.m }}>
      <View style={{ flexDirection: 'row', alignItems: 'baseline', justifyContent: 'space-between', paddingHorizontal: space.xs }}>
        <Txt v="title3" weight="700">Categories</Txt>
        {showDistribution && <Txt num v="callout" weight="600" numberOfLines={1} adjustsFontSizeToFit style={{ flexShrink: 1 }}>{formatCents(total)}</Txt>}
      </View>
      <Card>
        {showDistribution && sum > 0 && (
          <View style={{ flexDirection: 'row', overflow: 'hidden', height: 12, borderRadius: 6, gap: 2,
            marginHorizontal: space.l, marginTop: space.l, marginBottom: space.s }}>
            {positive.map(({ id, hue, value }) => <View key={id} style={{ flex: value, backgroundColor: p[hue], borderRadius: 2 }} />)}
          </View>
        )}
        {items.map(({ id, name, symbol, hue, value, change }, i) => (
          <View key={id}>
            {i > 0 && <View style={{ height: 0.5, backgroundColor: p.separator, marginLeft: 64 }} />}
            <Row leading={<Tile symbol={symbol} color={p[hue]} />} title={name}
              subtitle={[value < 0 ? 'Net credit' : value / sum < 0.01 ? '<1%' : `${Math.round(value / sum * 100)}%`, change].filter(Boolean).join('  ·  ')}
              value={formatCents(value)} valueTone="label" chevron onPress={() => open(id)} />
          </View>
        ))}
      </Card>
      {footer ? <Txt v="footnote" tone="label2" style={{ paddingHorizontal: space.s }}>{footer}</Txt> : null}
    </View>
  )
}
