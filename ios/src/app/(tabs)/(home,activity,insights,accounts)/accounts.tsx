// Accounts: net worth over time (drag across the line to read any month), your cards and bank accounts stacked like
// Wallet (tap one and it zooms open into its page; hold one and drag it to put the stack in your own order), then
// investments and loans with their banks' logos. A hidden account that still holds money (or owes it) stays here, in
// its own section, since net worth counts it. The ticker of every balance is in the top every tab shares (TopBar).
import { useMemo, useState } from 'react'
import { Pressable, RefreshControl, useWindowDimensions, View } from 'react-native'
import { Link, router } from 'expo-router'
import Animated from 'react-native-reanimated'
import type { Account, Kind } from '@/lib/api'
import { useBank } from '@/lib/bank'
import { formatCents } from '@/lib/money'
import { useRefresh } from '@/design/feed'
import { tick } from '@/design/haptics'
import { pastMonths, useLedger } from '@/design/ledger'
import { bankName, KIND_LOOK } from '@/design/look'
import { moved, usePrefs } from '@/design/prefs'
import { deckOf } from '@/design/wallet'
import { space, usePalette } from '@/design/theme'
import { Empty, Row, Section, Tile } from '@/design/ui/List'
import { NetWorth } from '@/design/ui/NetWorth'
import { loadGate } from '@/design/ui/LoadState'
import { Logo } from '@/design/ui/Logo'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Sortable } from '@/design/ui/Sortable'
import { TAB_TOOLBAR, TickerBar, useTabScroll } from '@/design/ui/TopBar'
import { Txt } from '@/design/ui/Txt'
import { CARD_RATIO, useCardFaces, WalletCard } from '@/design/ui/WalletCard'

const LISTED: Kind[] = ['investment', 'loan']
const PEEK = 64
const whole = (c: number) => formatCents(c, { cents: false })
const openAccount = (id: number) => router.push({ pathname: '/account/[id]', params: { id: String(id) } })

export default function Accounts() {
  const p = usePalette()
  const L = useLedger()
  const gate = loadGate(L.q)
  const bank = useBank().data
  const faces = useCardFaces().data
  const { refreshing, refresh } = useRefresh()
  const scroll = useTabScroll('Accounts')
  const [dragging, setDragging] = useState(false)
  const [expanded, setExpanded] = useState(false)
  const saved = usePrefs((s) => s.wallet)
  const setPrefs = usePrefs((s) => s.set)
  // Balances carry over: the latest month up to today holds today's. "This month" only once its row is there.
  const months = useMemo(() => pastMonths(L.b, L.today), [L.b, L.today])
  const now = months[months.length - 1]
  const balance = (a: Account) => now?.balances[a.id] ?? 0
  const all = L.b?.accounts ?? []
  const { width } = useWindowDimensions()
  const cardW = width - space.l * 2
  const step = expanded ? cardW / CARD_RATIO + space.m : PEEK
  // The wallet's cards, back to front (wallet.ts). The front card shows everything; the ones behind show their name
  // and balance in the strip that peeks out.
  const { accounts, hidden, deck } = useMemo(() => {
    const list = L.b?.accounts ?? []
    const at = (a: Account) => now?.balances[a.id] ?? 0
    return { accounts: list.filter((a) => a.active), hidden: list.filter((a) => !a.active && at(a) !== 0), deck: deckOf(list, at, saved) }
  }, [L.b, now, saved])
  // The Wallet's totals add up the cards it shows (a hidden account's money is under Hidden, not here).
  const sum = (list: Account[], kind: Account['kind']) => list.filter((a) => a.kind === kind).reduce((n, a) => n + balance(a), 0)
  const move = (index: number, by: number) => {
    if (index + by < 0 || index + by >= deck.length) return
    setPrefs({ wallet: moved(deck.map((a) => a.id), index, index + by) })
    tick()
  }

  return (
    <>
      {TAB_TOOLBAR}
      {scroll.header}
      <Animated.ScrollView contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: 'transparent' }} onScroll={scroll.onScroll} scrollEventThrottle={16}
        scrollEnabled={!dragging} contentContainerStyle={{ padding: space.l, paddingTop: 6, gap: space.xl, paddingBottom: 120 }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh} />}>
        <TickerBar scroll={scroll} />
        {gate.block ?? (L.b && !all.length ? <Empty symbol="building.columns" title="No Accounts" body={bank ? 'Connect a bank in Settings.' : undefined} /> : (
          <>
            {gate.note}
            <NetWorth months={months} />

            {deck.length > 0 && (
              <View style={{ gap: space.m }}>
                <View style={{ flexDirection: 'row', alignItems: 'center', gap: space.s, paddingHorizontal: space.xs }}>
                  <View style={{ flex: 1, gap: 2 }}>
                    <Txt v="title3" weight="700" accessibilityRole="header">Wallet</Txt>
                    <Txt v="footnote" tone="label2" num>
                      {[deck.some((a) => a.kind === 'cash') ? `${whole(sum(deck, 'cash'))} cash` : '', deck.some((a) => a.kind === 'card') ? `${whole(sum(deck, 'card'))} on cards` : ''].filter(Boolean).join(' · ')}
                    </Txt>
                  </View>
                  {deck.length > 1 && (
                    <Press onPress={() => setExpanded((v) => !v)} disabled={dragging} hitSlop={6}
                      accessibilityLabel={expanded ? 'Stack cards' : 'Expand cards'} accessibilityState={{ expanded }}
                      style={{ flexDirection: 'row', alignItems: 'center', gap: 6, backgroundColor: p.card, minHeight: 34, borderRadius: 18, paddingHorizontal: space.m }}>
                      <Txt v="footnote" weight="600" tone="tint">{expanded ? 'Stack' : 'Expand'}</Txt>
                      <SF name={expanded ? 'chevron.up' : 'chevron.down'} size={11} weight="bold" color={p.tint} />
                    </Press>
                  )}
                </View>
                <Sortable items={deck} keyOf={(a) => String(a.id)} step={step} height={cardW / CARD_RATIO + (deck.length - 1) * step}
                  onDrag={setDragging} onMove={(keys) => setPrefs({ wallet: keys.map(Number) })}
                  render={(a) => {
                    const index = deck.indexOf(a)
                    const mask = faces?.[String(a.id)]?.mask
                    return (
                      <Link href={{ pathname: '/account/[id]', params: { id: String(a.id) } }} asChild>
                        <Link.Trigger withAppleZoom>
                          <Pressable accessibilityLabel={`${a.name}${mask ? `, ending in ${mask}` : ''}, ${formatCents(balance(a))}`}
                            accessibilityHint={deck.length > 1 ? 'Hold and drag to move the card' : undefined}
                            accessibilityActions={[
                              ...(index > 0 ? [{ name: 'up', label: 'Move up' }] : []),
                              ...(index < deck.length - 1 ? [{ name: 'down', label: 'Move down' }] : []),
                            ]}
                            onAccessibilityAction={({ nativeEvent }) => {
                              if (nativeEvent.actionName === 'up') move(index, -1)
                              if (nativeEvent.actionName === 'down') move(index, 1)
                            }}>
                            <WalletCard a={a} balance={balance(a)} width={cardW} />
                          </Pressable>
                        </Link.Trigger>
                      </Link>
                    )
                  }} />
              </View>
            )}

            {LISTED.map((k) => {
              const list = accounts.filter((a) => a.kind === k)
              if (!list.length) return null
              const look = KIND_LOOK[k]
              return (
                <Section key={k} title={look.title} aside={whole(list.reduce((n, a) => n + balance(a), 0))} inset={64}>
                  {list.map((a) => <AccountRow key={a.id} a={a} balance={balance(a)} subtitle={bankName(a) ?? look.one} />)}
                </Section>
              )
            })}

            {hidden.length > 0 && (
              <Section title="Hidden" inset={64} footer="Hidden in Settings, but still counted in net worth.">
                {hidden.map((a) => <AccountRow key={a.id} a={a} balance={balance(a)} subtitle={KIND_LOOK[a.kind].one} />)}
              </Section>
            )}

            {bank && (
              <Section>
                <Row leading={<Tile symbol="building.columns.fill" color={p.tint} size={30} />} title="Connected Banks"
                  value={String(bank.items.length)} chevron onPress={() => router.push('/settings/banks')} />
              </Section>
            )}
          </>
        ))}
      </Animated.ScrollView>
    </>
  )
}

function AccountRow({ a, balance, subtitle }: { a: Account; balance: number; subtitle: string }) {
  const p = usePalette()
  const look = KIND_LOOK[a.kind]
  return (
    <Row leading={<Logo account={a.id} symbol={look.symbol} color={p[look.hue]} size={36} />} title={a.name} subtitle={subtitle}
      value={formatCents(balance)} valueTone="label" chevron
      onPress={() => openAccount(a.id)} />
  )
}
