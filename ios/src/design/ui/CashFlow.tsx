import { useEffect, useState } from 'react'
import { View } from 'react-native'
import Animated, { useAnimatedStyle, useReducedMotion, useSharedValue, withSpring } from 'react-native-reanimated'
import Svg, { Path } from 'react-native-svg'
import { space, springs, usePalette } from '../theme'
import { Card } from './List'
import { Money } from './Money'
import { SF } from './SF'
import { Txt } from './Txt'
import { WatchButton } from './WatchButton'

// Five marks per division, ten divisions for all income. The mask follows new totals from
// its current position if the period changes again while it is moving.
const ticks = Array.from({ length: 50 }, (_, i) => {
  const inset = i % 5 === 0 ? 2 : 6
  return `M${3 + i * 6},${inset} V${30 - inset}`
}).join(' ')

function Gauge({ fraction }: { fraction: number }) {
  const p = usePalette()
  const [width, setWidth] = useState(0)
  const target = Math.min(fraction, 1)
  const reduce = useReducedMotion()
  const value = useSharedValue(reduce ? target : 0)
  useEffect(() => { value.set(reduce ? target : withSpring(target, springs.smooth)) }, [value, target, reduce])
  const clip = useAnimatedStyle(() => ({ width: value.value * width }))
  const color = fraction > 1 ? p.orange : p.tint
  const marks = (ink: string) => (
    <Svg width={width} height={30} viewBox="0 0 300 30" preserveAspectRatio="none">
      <Path d={ticks} stroke={ink} strokeWidth={3.1} strokeLinecap="round" />
    </Svg>
  )
  return (
    <View style={{ height: 30 }} onLayout={(e) => setWidth(e.nativeEvent.layout.width)} pointerEvents="none">
      {width > 0 && <>
        {marks(p.fill)}
        <Animated.View style={[{ position: 'absolute', top: 0, left: 0, overflow: 'hidden' }, clip]}>
          {marks(color)}
        </Animated.View>
      </>}
    </View>
  )
}

export function CashFlow({ flow, month, going }: {
  flow: { spent: number; income: number; left: number }; month?: string; going: boolean
}) {
  const p = usePalette()
  return (
    <View style={{ gap: space.s }}>
      <View style={{ flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingHorizontal: space.xs, gap: 4 }}>
        <Txt v="title3" weight="700">Cash Flow</Txt>
        {month && flow.spent > 0 && <WatchButton month={month} going={going} />}
      </View>
      <Card pad style={{ gap: space.m }}>
        <View style={{ flexDirection: 'row', gap: space.l }}>
          {(['Income', 'Left over'] as const).map((label, i) => (
            <View key={label} style={{ flex: 1, gap: space.xs }}>
              <View style={{ flexDirection: 'row', gap: 5, alignItems: 'center' }}>
                <SF name={i === 0 ? 'arrow.down.left' : 'equal.circle'} color={i === 0 ? p.pos : p.label2} size={15} weight="semibold" />
                <Txt v="footnote" tone="label2" weight="500">{label}</Txt>
              </View>
              <Money v="title3" weight="600" cents={i === 0 ? flow.income : flow.left} />
            </View>
          ))}
        </View>
        {flow.income > 0 && flow.spent >= 0 && (
          <View style={{ gap: space.s }}>
            <Gauge fraction={flow.spent / flow.income} />
            <View style={{ flexDirection: 'row', justifyContent: 'space-between', gap: space.s }}>
              <Txt v="footnote" tone="label2" weight="500" num>{Math.round(flow.spent / flow.income * 100)}% spent</Txt>
              <Txt v="footnote" tone={flow.left < 0 ? 'orange' : 'tint'} weight="600" num>
                {Math.abs(100 - Math.round(flow.spent / flow.income * 100))}% {flow.left < 0 ? 'over income' : 'left'}
              </Txt>
            </View>
          </View>
        )}
      </Card>
    </View>
  )
}
