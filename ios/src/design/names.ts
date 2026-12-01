// One merchant, one name: what the editor and the check-in offer for a merchant's other entries ("Same for All 7
// from Pebble Store"), what an unclear bank row asks, and what its answer sends (app/names.py, app/bank_unclear.py).
import type { BankAccept, BankRow, SameEntries } from '@/lib/api'

/** The switch's words: every entry, or the past ones of a bank row still waiting. */
export function sameLabel(s: Pick<SameEntries, 'count' | 'label'>, past = false): string {
  if (past) return `Same for ${s.count === 1 ? 'the Past One' : `All ${s.count} Past Ones`} from ${s.label}`
  return `Same for ${s.count === 1 ? 'the Other One' : `All ${s.count}`} from ${s.label}`
}

/** What an edit would carry to the merchant's other entries: the name and/or category that changed, or null when
 *  neither did (nothing to offer). */
export function spreadOf(before: { what: string; category_id: number }, after: { what: string; category_id: number | null }): { what?: string; category_id?: number } | null {
  const out: { what?: string; category_id?: number } = {}
  const name = after.what.trim()
  if (name && name !== before.what) out.what = name
  if (after.category_id !== null && after.category_id !== before.category_id) out.category_id = after.category_id
  return Object.keys(out).length ? out : null
}

/** What the name field of an unclear row starts with: Tally's cleaner name, else its guess, except for a payment
 *  rail or text that names nobody, whose guess ("Venmo", "Apple Pay purchase") is how the money moved, not what it
 *  was for. */
export function prefill(r: Pick<BankRow, 'guess'>): string {
  const g = r.guess
  if (!g) return ''
  return g.suggest ?? (g.unclear?.kind === 'rail' || g.unclear?.kind === 'nameless' ? '' : g.what)
}

/** The answer to an unclear row: the picks' body plus a typed name and note. A name left as guessed isn't sent. */
export function answerBody(r: Pick<BankRow, 'guess'>, body: BankAccept, typed: { what: string; note: string }): BankAccept {
  const what = typed.what.trim()
  const note = typed.note.trim()
  return { ...body, ...(what && what !== r.guess?.what ? { what } : {}), ...(note ? { note } : {}) }
}

/** The entries an answered row's "Same for all past ones" changes, and to what: the new entry's name and category. */
export function pastBody(same: SameEntries, entry: { what: string; category_id: number }) {
  return { ids: same.ids, what: entry.what, category_id: entry.category_id }
}

export const KIND_TITLE: Record<'names' | 'weak' | 'split', string> = {
  names: 'Several Names', weak: 'Names From the Bank', split: 'Split Across Categories',
}
