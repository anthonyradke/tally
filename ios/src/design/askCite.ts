// "Ask about this": entries attached to a question, like quoting a message in a chat app. Picked from a row's menu
// (one) or from select mode (up to CITE_MAX), they ride to Ask's composer as chips and go to the server as ids only;
// the server stores them with the question as the ledger has them, and the model reads them itself. Also select
// mode's state (which page is selecting, and what), and the conversation looked at last, which a new citation
// offers to continue. Apart from the views so it can be tested.
import { create } from 'zustand'
import type { AskEntry, CatType, Txn } from '@/lib/api'
import { fromISO } from '@/lib/dates'
import { formatCents } from '@/lib/money'
import { amountLook } from './look'

/** At most this many entries per question (the server refuses more). */
export const CITE_MAX = 20

/** An entry as a chip shows it: `amount` in dollars as the entry carries it (a refund is negative), like a card's. */
export type Cite = Pick<AskEntry, 'date' | 'what' | 'amount'> & { id: number; type?: CatType; category?: string }

/** A ledger row as a citation. */
export function citeOf(t: Pick<Txn, 'id' | 'date' | 'what' | 'amount'>, type?: CatType, category?: string): Cite {
  return { id: t.id, date: t.date, what: t.what, amount: t.amount / 100, type, category }
}

/** A stored citation (the server's entry) as a chip. */
export const citeFrom = (e: AskEntry): Cite | null =>
  e.id === null ? null : { id: e.id, date: e.date, what: e.what, amount: e.amount, type: e.type, category: e.category }

const day = (iso: string, long = false) =>
  fromISO(iso).toLocaleDateString('en-US', { month: long ? 'long' : 'short', day: 'numeric' })

/** The chip's second line: "Nov 12 · $84.10", money in and refunds with a +. */
export function citeDetail(c: Cite): string {
  const a = amountLook(c.type, Math.round(c.amount * 100))
  return `${day(c.date)} · ${a.plus ? '+' : ''}${formatCents(a.cents, { sign: 'never' })}`
}

/** What VoiceOver reads for a chip: "Costco, November 12, $84.10". */
export function citeSpoken(c: Cite): string {
  const a = amountLook(c.type, Math.round(c.amount * 100))
  return `${c.what || c.category || 'Entry'}, ${day(c.date, true)}, ${a.plus ? 'plus ' : ''}${formatCents(a.cents, { sign: 'never' })}`
}

/** `more` added to `have`: repeats dropped, order kept, at most CITE_MAX (`dropped`: how many didn't fit). */
export function addCites(have: readonly Cite[], more: readonly Cite[]): { cites: Cite[]; dropped: number } {
  const seen = new Set(have.map((c) => c.id))
  const fresh = more.filter((c) => !seen.has(c.id) && (seen.add(c.id), true))
  const room = Math.max(0, CITE_MAX - have.length)
  return { cites: [...have, ...fresh.slice(0, room)], dropped: Math.max(0, fresh.length - room) }
}

/** The composer's placeholder with entries attached. */
export const citePlaceholder = (n: number) => (n === 0 ? 'Ask about your money' : n === 1 ? 'Ask about this entry' : `Ask about these ${n} entries`)

/** Questions to start from with entries attached: tapping one sends it with them. */
export function citeStarters(n: number): string[] {
  return n === 1
    ? ['What is this charge?', 'Is this in the right category?', 'How often do I buy from here?']
    : ['What are these?', 'What do these add up to?', 'Are these in the right category?']
}

// ---------- the hand-off to Ask ----------

/** Citations on their way to Ask's composer: set by `askAbout` just before Ask opens, taken once by the chat. */
export const useCiteHandoff = create<{ cites: Cite[] | null }>(() => ({ cites: null }))
export function handOff(cites: Cite[]) { useCiteHandoff.setState({ cites: addCites([], cites).cites }) }
export function takeHandoff(): Cite[] {
  const c = useCiteHandoff.getState().cites
  useCiteHandoff.setState({ cites: null })
  return c ?? []
}

/** The conversation looked at last, which a new citation offers to continue for RECENT_MS after leaving it. */
export const RECENT_MS = 30 * 60_000
export const useRecentAsk = create<{ id: string | null; title: string; at: number }>(() => ({ id: null, title: '', at: 0 }))
export function sawConversation(id: string, title: string, at = Date.now()) { useRecentAsk.setState({ id, title, at }) }
export function forgetConversation(id: string) { if (useRecentAsk.getState().id === id) useRecentAsk.setState({ id: null, title: '', at: 0 }) }
export function recentConversation(now = Date.now()): { id: string; title: string } | null {
  const r = useRecentAsk.getState()
  return r.id && now - r.at < RECENT_MS ? { id: r.id, title: r.title } : null
}

// ---------- select mode ----------

/** Select mode on one page (`scope`, that page's route key): the entries chosen, in the order they were. */
export const useSelect = create<{ scope: string | null; rows: Txn[] }>(() => ({ scope: null, rows: [] }))

/** `t` chosen or let go. 'full' when CITE_MAX are already chosen (nothing changes). */
export function toggled(rows: readonly Txn[], t: Txn): { rows: Txn[]; result: 'added' | 'removed' | 'full' } {
  if (rows.some((x) => x.id === t.id)) return { rows: rows.filter((x) => x.id !== t.id), result: 'removed' }
  if (rows.length >= CITE_MAX) return { rows: [...rows], result: 'full' }
  return { rows: [...rows, t], result: 'added' }
}

export function startSelect(scope: string, first?: Txn) { useSelect.setState({ scope, rows: first ? [first] : [] }) }
export function toggleSelect(scope: string, t: Txn): 'added' | 'removed' | 'full' {
  const s = useSelect.getState()
  if (s.scope !== scope) return 'full'
  const r = toggled(s.rows, t)
  if (r.result !== 'full') useSelect.setState({ rows: r.rows })
  return r.result
}
/** Ends select mode, only on `scope`'s page when given (a page leaving never ends another's). */
export function endSelect(scope?: string) {
  if (scope === undefined || useSelect.getState().scope === scope) useSelect.setState({ scope: null, rows: [] })
}
