// Where Tally's backend lives and the token it wants. The address defaults to EXPO_PUBLIC_TALLY_URL (set in
// .env.local, never committed); the token is typed once in Settings and kept in the keychain (SecureStore). Web
// builds served next to the API use '' (same origin, the preview adds the token).
import AsyncStorage from '@react-native-async-storage/async-storage'
import * as SecureStore from 'expo-secure-store'
import { create } from 'zustand'
import { buildHeaders } from './build'

const KEY = 'tally.server'
const TOKEN_KEY = 'tally.token'
const WEB = process.env.EXPO_OS === 'web'
const DEFAULT = WEB ? '' : (process.env.EXPO_PUBLIC_TALLY_URL ?? '').replace(/\/+$/, '')

interface ServerState {
  url: string
  token: string
  set: (url: string) => void
  setToken: (token: string) => void
  /** Back to the address the app was built with (EXPO_PUBLIC_TALLY_URL); the saved one is forgotten. */
  reset: () => void
  /** Forgets the token (removed from the keychain). */
  clearToken: () => void
}

export const useServer = create<ServerState>((set) => ({
  url: DEFAULT,
  token: '',
  set: (url) => {
    const clean = cleanServer(url)
    set({ url: clean })
    AsyncStorage.setItem(KEY, clean).catch(() => {})
  },
  setToken: (token) => {
    const clean = token.trim()
    set({ token: clean })
    if (!WEB) (clean ? SecureStore.setItemAsync(TOKEN_KEY, clean) : SecureStore.deleteItemAsync(TOKEN_KEY)).catch(() => {})
  },
  reset: () => {
    set({ url: DEFAULT })
    AsyncStorage.removeItem(KEY).catch(() => {})
  },
  clearToken: () => {
    set({ token: '' })
    if (!WEB) SecureStore.deleteItemAsync(TOKEN_KEY).catch(() => {})
  },
}))

/** Whether the address in use is the one the app was built with. */
export const isDefaultServer = (url = useServer.getState().url) => url === DEFAULT

/** An address as typed, tidied: https:// added when there's no scheme, and no trailing slash or /api (requests add
 *  /api themselves, so "…:8443/api" went to /api/api/…). */
export function cleanServer(url: string): string {
  let u = url.trim().replace(/\/+$/, '').replace(/\/api$/i, '').replace(/\/+$/, '')
  if (u && !/^https?:\/\//i.test(u)) u = `https://${u}`
  return u
}

export const getServer = () => useServer.getState().url
export const defaultServer = () => DEFAULT

/** The Authorization header for a request (none before a token is saved), with the build's version and id. */
export const authHeaders = (): Record<string, string> => {
  const t = useServer.getState().token
  return t ? { ...buildHeaders(), Authorization: `Bearer ${t}` } : buildHeaders()
}

/** Load the address and token before the first request. Tally Lab, a second server while bank sync was tried
 *  out, is gone: a phone left on it moves back to Tally's own address and token. */
export async function loadServer() {
  if (WEB) return
  const [saved, token] = await Promise.all([
    AsyncStorage.getItem(KEY).catch(() => null),
    SecureStore.getItemAsync(TOKEN_KEY).catch(() => null),
  ])
  useServer.setState({ url: saved ?? DEFAULT, token: token ?? '' })
  AsyncStorage.multiRemove(['tally.profile', `${KEY}@lab`, 'tally.cache@lab', 'tally.outbox@lab', 'tally.bankSeen@lab', 'tally.design']).catch(() => {})
  SecureStore.deleteItemAsync(`${TOKEN_KEY}.lab`).catch(() => {})
}
