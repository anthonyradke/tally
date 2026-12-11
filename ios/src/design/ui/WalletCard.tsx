// An account as a card, the way Wallet shows them: the real card's picture when one was added (Account, Card Image),
// otherwise a face made for it in its bank's colors, with the bank's logo, the account's name and last four digits,
// and its balance. Card proportions, continuous corners and a soft shadow, as Wallet draws them. The balance sits top
// right, in the strip that still shows when the card is stacked behind others.
import { View, type StyleProp, type ViewStyle } from 'react-native'
import { BlurView } from 'expo-blur'
import { Image } from 'expo-image'
import { useQuery } from '@tanstack/react-query'
import { api, type Account, type CardFace } from '@/lib/api'
import { formatCents } from '@/lib/money'
import { authHeaders, useServer } from '@/lib/server'
import { bankName, KIND_LOOK } from '../look'
import { DARK_INK, inkFor, rgbOf, shade } from '../color'
import { space } from '../theme'
import { Logo } from './Logo'
import { Txt } from './Txt'
import { WalletPrint } from './WalletPrint'

export const CARD_RATIO = 1.586 // ISO/IEC 7810 ID-1, every bank card's shape

/** Faces for cards people know by sight, when no picture was added: a nod to the real design in the same colors. */
const KNOWN: [RegExp, [string, string]][] = [
  [/freedom|ultimate rewards/i, ['#2F6FD0', '#0D2F6E']],
  [/sapphire/i, ['#1C4A78', '#0A1D33']],
  [/blue cash/i, ['#7EC3F0', '#2E78C4']],
  [/platinum/i, ['#E3E5E8', '#A9ADB3']],
  [/gold card|amex gold/i, ['#E4C27A', '#B48A3C']],
  [/x money/i, ['#2A2A2C', '#050505']],
  [/apple card/i, ['#FFFFFF', '#E9E9EC']],
]

export function useCardFaces() {
  const server = useServer((s) => s.url)
  return useQuery({ queryKey: ['cards', server], queryFn: api.cards, staleTime: 5 * 60_000 })
}

/** Prefer a saved account color, then the bank's own color, then its logo. */
function useCardColor(a: Account, face: CardFace | undefined) {
  const server = useServer((s) => s.url)
  const custom = a.color && /^#(?:[\da-f]{3}|[\da-f]{6})$/i.test(a.color) ? a.color : null
  const q = useQuery({ queryKey: ['logo-color', server, 'account', a.id], queryFn: () => api.logoColor({ account: a.id }),
    enabled: !custom && !face?.color && !face?.art, staleTime: Infinity, retry: false })
  const c = custom ?? face?.color ?? q.data?.color ?? null
  return c && rgbOf(c) ? c : null
}

// A stable finish when there's no artwork, bank color or recognizable product.
const FINISHES = ['#252947', '#075453', '#C1D3D6', '#44306E', '#D2BAA3', '#26496C', '#58293E']

function cardFace(a: Account, color: string | null) {
  const known = KNOWN.find(([re]) => re.test(a.name))?.[1]
  const from = color ?? known?.[0] ?? FINISHES[a.id % FINISHES.length]
  const ink = inkFor(from)
  const light = ink === DARK_INK
  const to = !color && known && inkFor(known[1]) === ink ? known[1] : shade(from, light ? 0.93 : 0.58)
  return { from, to, ink, light }
}

export function WalletCard({ a, balance, width, style, compact }: {
  a: Account; balance: number; width: number; style?: StyleProp<ViewStyle>; compact?: boolean
}) {
  const faces = useCardFaces().data
  const face = faces?.[String(a.id)]
  const color = useCardColor(a, face)
  const height = width / CARD_RATIO
  const { from, to, ink, light } = cardFace(a, color)
  const issuer = face?.institution ?? bankName(a)
  const kind = a.kind === 'card' ? 'Credit' : face?.subtype || 'Cash'
  return (
    // The solid backing lets iOS draw the shadow from the outline.
    <View style={[{ width, height, borderRadius: 19, borderCurve: 'continuous', backgroundColor: from, shadowColor: '#030D1A',
      shadowOpacity: 0.25, shadowRadius: 9, shadowOffset: { width: 0, height: 3 } }, style]}>
      <View style={{ flex: 1, borderRadius: 19, borderCurve: 'continuous', overflow: 'hidden' }}>
        {face?.art ? (
          <Image source={{ uri: api.receiptUrl(face.art), headers: authHeaders() }} cachePolicy="disk" contentFit="cover"
            style={{ position: 'absolute', top: 0, left: 0, right: 0, bottom: 0 }} accessibilityLabel={`${a.name} card`} />
        ) : (
          <WalletPrint from={from} to={to} light={light} seed={a.id} credit={a.kind === 'card'} />
        )}
        {!face?.art && (
          <View style={{ flex: 1, padding: space.l, paddingBottom: space.xl, justifyContent: 'space-between' }}>
            <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s }}>
              <Logo account={a.id} symbol={KIND_LOOK[a.kind].symbol}
                color={light ? 'rgba(0,0,0,0.09)' : 'rgba(255,255,255,0.17)'} ink={ink} size={30} />
              <View style={{ flex: 1 }}>
                <Txt v="callout" weight="600" color={ink} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.8}
                  maxFontSizeMultiplier={face?.mask ? 1.1 : 1.25}>{a.name}</Txt>
                {face?.mask && <Txt v="caption" color={ink} num maxFontSizeMultiplier={1.1} style={{ letterSpacing: 1 }}>•• {face.mask}</Txt>}
              </View>
              {!compact && <Txt v="headline" color={ink} num numberOfLines={1} adjustsFontSizeToFit maxFontSizeMultiplier={1.25}
                style={{ maxWidth: '47%' }}>{formatCents(balance)}</Txt>}
            </View>
            <View style={{ gap: 3, width: '62%', paddingLeft: 4 }}>
              <Txt v="caption2" weight="600" color={ink} maxFontSizeMultiplier={1.2} numberOfLines={1}
                style={{ letterSpacing: 1.5, opacity: 0.86, textTransform: 'uppercase' }}>{kind}</Txt>
              {issuer && <Txt v="headline" numberOfLines={1} color={ink} adjustsFontSizeToFit maxFontSizeMultiplier={1.25}>{issuer}</Txt>}
            </View>
          </View>
        )}
        {/* On a picture of the real card the balance sits on frosted glass, top right like the others, so it shows
            in the strip of a card stacked behind. */}
        {face?.art && !compact && (
          <BlurView intensity={40} tint="dark" style={{ position: 'absolute', right: space.m, top: space.m, borderRadius: 12, overflow: 'hidden',
            paddingHorizontal: 10, paddingVertical: 5, backgroundColor: 'rgba(0,0,0,0.25)' }}>
            <Txt v="subhead" weight="600" color="#FFFFFF" num>{formatCents(balance)}</Txt>
          </BlurView>
        )}
        <View pointerEvents="none" style={{ position: 'absolute', top: 0, left: 0, right: 0, bottom: 0, borderRadius: 19, borderCurve: 'continuous',
          borderWidth: 0.8, borderColor: 'rgba(255,255,255,0.16)', borderTopColor: 'rgba(255,255,255,0.46)', borderBottomColor: 'rgba(0,0,0,0.16)' }} />
      </View>
    </View>
  )
}
