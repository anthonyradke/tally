import { router } from 'expo-router'
import { fromISO } from '@/lib/dates'
import { alpha, usePalette } from '../theme'
import { Press } from './Press'
import { SF } from './SF'
import { Txt } from './Txt'

export function storyColors(p: ReturnType<typeof usePalette>): [string, string] {
  return p.glow ? [p.glow[0], p.glow[1]] : [p.tintFill, '#1E8FB8']
}

export function WatchButton({ month, going }: { month: string; going: boolean }) {
  const p = usePalette()
  const name = fromISO(month).toLocaleDateString('en-US', { month: 'long' })
  const label = going ? `Watch ${name} So Far` : `Watch ${name}`
  return (
    <Press onPress={() => router.push({ pathname: '/story', params: { month } })} accessibilityLabel={label}
      hitSlop={6} style={{ flexDirection: 'row', gap: 6, backgroundColor: alpha(p.tint, 0.1), paddingHorizontal: 12, height: 33,
        borderRadius: 17, alignItems: 'center' }}>
      <SF name="play.fill" size={11} color={p.tint} weight="bold" />
      <Txt v="footnote" tone="tint" weight="600">Watch {name}</Txt>
    </Press>
  )
}
