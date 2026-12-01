// How you've arranged things on this phone (kept here, like the theme, not on the server): the order of the cards in
// Accounts' wallet, and Activity's filters, the type switcher's order and names and the account chips' order, names
// and which ones show. `arrange` puts a list in a saved order; anything new keeps its own place at the end.
import AsyncStorage from '@react-native-async-storage/async-storage'
import { create } from 'zustand'

export interface Prefs {
  /** Wallet cards, back to front. */
  wallet: number[]
  /** The type switcher's filters, left to right, and names you gave them. */
  types: string[]
  typeNames: Record<string, string>
  /** Account chips, left to right, names you gave them, and the ones left out. */
  chips: number[]
  chipNames: Record<string, string>
  chipsHidden: number[]
}

const KEY = 'tally.prefs'
const EMPTY: Prefs = { wallet: [], types: [], typeNames: {}, chips: [], chipNames: {}, chipsHidden: [] }

export const usePrefs = create<Prefs & { set: (p: Partial<Prefs>) => void }>((set, get) => ({
  ...EMPTY,
  set: (p) => {
    set(p)
    const { set: _, ...all } = { ...get() }
    AsyncStorage.setItem(KEY, JSON.stringify(all)).catch(() => {})
  },
}))

export async function loadPrefs() {
  try {
    const raw = await AsyncStorage.getItem(KEY)
    if (raw) usePrefs.setState({ ...EMPTY, ...(JSON.parse(raw) as Partial<Prefs>) })
  } catch { /* a damaged value: start over */ }
}

/** `items` in the `saved` order; items it doesn't name keep their default order, after the ones it does. */
export function arrange<T, K extends string | number>(items: readonly T[], saved: readonly K[], key: (t: T) => K): T[] {
  const at = new Map(saved.map((k, i) => [k, i]))
  return items.map((t, i) => ({ t, i, s: at.get(key(t)) }))
    .sort((a, z) => (a.s ?? Infinity) - (z.s ?? Infinity) || a.i - z.i).map((x) => x.t)
}

/** A list with one item moved from `from` to `to`. */
export function moved<T>(list: readonly T[], from: number, to: number): T[] {
  const out = [...list]
  const [x] = out.splice(from, 1)
  out.splice(to, 0, x)
  return out
}

/** A name you gave, or the default; an empty name is no name. */
export const named = (names: Record<string, string>, key: string | number, fallback: string) => names[String(key)]?.trim() || fallback
