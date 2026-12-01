// Which accounts are cards in Accounts' wallet, back to front: bank accounts at the back and cards in front, like
// Wallet's payment cards, the biggest balance nearest the front, unless you've put them in your own order (held on
// the phone, prefs.ts). The ticker runs through them in the same order.
import type { Account } from '@/lib/api'
import { arrange } from './prefs'

export const inWallet = (a: Pick<Account, 'kind' | 'active'>) => a.active && (a.kind === 'card' || a.kind === 'cash')

export function deckOf(accounts: readonly Account[], balance: (a: Account) => number, saved: readonly number[]): Account[] {
  const deck = accounts.filter(inWallet)
    .sort((x, y) => (x.kind === y.kind ? Math.abs(balance(x)) - Math.abs(balance(y)) : x.kind === 'card' ? 1 : -1))
  return arrange(deck, saved, (a) => a.id)
}
