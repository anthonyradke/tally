// The New design's foundation: Apple's own system colors and text styles, light and dark, so the app reads like the
// ones that ship on the phone. Everything visual in src/next and src/app/next comes from here.
import { useColorScheme, type TextStyle } from 'react-native'
import AsyncStorage from '@react-native-async-storage/async-storage'
import { create } from 'zustand'
import { deepen } from './color'
import { DEFAULT_THEME, themeById, type ThemeColors } from './themes'

/** Tally's own color, the way Notes is yellow and Health is pink: a deep emerald for everything you can tap and for
 *  money coming in. The system colors stay for categories and states. */
export const TINT: { light: string; dark: string } = { light: '#00875F', dark: '#30D398' }
/** The tint as a fill under white text (filled buttons, chosen capsules). Dark mode's bright emerald is for text and
 *  symbols on black; under white text it was 1.9:1, so fills keep the deep one (4.5:1). */
export const TINT_FILL = '#00875F'

const light = {
  label: '#000000', label2: 'rgba(60,60,67,0.6)', label3: 'rgba(60,60,67,0.3)', label4: 'rgba(60,60,67,0.18)',
  separator: 'rgba(60,60,67,0.29)', bg: '#F2F2F7', card: '#FFFFFF', card2: '#F2F2F7',
  fill: 'rgba(120,120,128,0.2)', fill2: 'rgba(120,120,128,0.16)', fill3: 'rgba(118,118,128,0.12)',
  blue: '#007AFF', green: '#34C759', red: '#FF3B30', orange: '#FF9500', yellow: '#FFCC00', pink: '#FF2D55',
  purple: '#AF52DE', indigo: '#5856D6', teal: '#30B0C7', mint: '#00C7BE', cyan: '#32ADE6', brown: '#A2845E',
  gray: '#8E8E93', monogram: ['#A6ABB5', '#858993'] as [string, string], onTint: '#FFFFFF', scrim: 'rgba(0,0,0,0.4)',
  tint: TINT.light, tintFill: TINT_FILL,
  /** Money coming in (Money's `pos` tone). */
  pos: TINT.light,
  /** Large titles: the label in Classic, the accent in the other themes. */
  title: '#000000',
  /** The theme's glow behind the top of each tab (Glow.tsx), or null. */
  glow: null as readonly [string, string] | null,
}
const dark: typeof light = {
  label: '#FFFFFF', label2: 'rgba(235,235,245,0.6)', label3: 'rgba(235,235,245,0.3)', label4: 'rgba(235,235,245,0.16)',
  separator: 'rgba(84,84,88,0.6)', bg: '#000000', card: '#1C1C1E', card2: '#2C2C2E',
  fill: 'rgba(120,120,128,0.36)', fill2: 'rgba(120,120,128,0.32)', fill3: 'rgba(118,118,128,0.24)',
  blue: '#0A84FF', green: '#30D158', red: '#FF453A', orange: '#FF9F0A', yellow: '#FFD60A', pink: '#FF375F',
  purple: '#BF5AF2', indigo: '#5E5CE6', teal: '#40C8E0', mint: '#63E6E2', cyan: '#64D2FF', brown: '#AC8E68',
  gray: '#8E8E93', monogram: ['#6C7079', '#4E525A'] as [string, string], onTint: '#FFFFFF', scrim: 'rgba(0,0,0,0.6)',
  tint: TINT.dark, tintFill: TINT_FILL,
  pos: TINT.dark,
  title: '#FFFFFF',
  glow: null,
}
export type Palette = typeof light
export type Hue = 'tint' | 'blue' | 'green' | 'red' | 'orange' | 'yellow' | 'pink' | 'purple' | 'indigo' | 'teal' | 'mint' | 'cyan' | 'brown' | 'gray'

// The chosen theme is a setting on this phone, not on the server (the same key 3.x used).
const KEY = 'tally.theme'
export const useThemeChoice = create<{ id: string; set: (id: string) => void }>((set) => ({
  id: DEFAULT_THEME,
  set: (id) => { set({ id: themeById(id).id }); AsyncStorage.setItem(KEY, id).catch(() => {}) },
}))
export async function loadTheme() {
  const saved = await AsyncStorage.getItem(KEY).catch(() => null)
  if (saved) useThemeChoice.setState({ id: themeById(saved).id })
}

/** A theme over the system palette. The fill under white text is the light accent, deepened until white reads on it
 *  (4.5:1), so a pale dark-mode accent never carries a white label. */
function themed(base: Palette, light: ThemeColors, t: ThemeColors, classic: boolean): Palette {
  return {
    ...base,
    ...Object.fromEntries(Object.entries(t).filter(([k]) => k !== 'glow' && k !== 'pos')),
    tint: t.tint,
    tintFill: classic ? TINT_FILL : deepen(light.tint, 4.5),
    pos: t.pos ?? t.tint,
    title: classic ? base.label : t.tint,
    glow: t.glow ?? null,
  }
}

const built = new Map<string, Palette>()
/** One palette object per theme and mode, so screens that depend on it don't redo work on every render. */
export function paletteFor(id: string, isDark: boolean): Palette {
  const spec = themeById(id)
  const key = `${spec.id}|${isDark}`
  let p = built.get(key)
  if (!p) {
    p = themed(isDark ? dark : light, spec.light, isDark ? spec.dark : spec.light, spec.id === DEFAULT_THEME)
    built.set(key, p)
  }
  return p
}

export function usePalette(): Palette {
  const isDark = useColorScheme() === 'dark'
  const id = useThemeChoice((s) => s.id)
  return paletteFor(id, isDark)
}

/** The accent in both modes, for the tab bar's dynamic color. */
export function useTintPair(): { light: string; dark: string } {
  const spec = themeById(useThemeChoice((s) => s.id))
  return { light: spec.light.tint, dark: spec.dark.tint }
}

// No letterSpacing on the system styles: iOS already tracks SF Pro by size (the font's own tracking table), and RN's
// letterSpacing adds kerning on top of it. Only the hero figure is set tighter than the system, on purpose.
const t = (fontSize: number, lineHeight: number, fontWeight: TextStyle['fontWeight'], letterSpacing?: number): TextStyle =>
  (letterSpacing === undefined ? { fontSize, lineHeight, fontWeight } : { fontSize, lineHeight, fontWeight, letterSpacing })

/** iOS text styles at the default size (Large). */
export const type = {
  hero: t(48, 56, '700', -0.6),
  largeTitle: t(34, 41, '700'),
  title1: t(28, 34, '700'),
  title2: t(22, 28, '700'),
  title3: t(20, 25, '600'),
  headline: t(17, 22, '600'),
  body: t(17, 22, '400'),
  callout: t(16, 21, '400'),
  subhead: t(15, 20, '400'),
  footnote: t(13, 18, '400'),
  caption: t(12, 16, '400'),
  caption2: t(11, 13, '400'),
} as const
export type TypeName = keyof typeof type

export const space = { xs: 4, s: 8, m: 12, l: 16, xl: 20, xxl: 32 } as const
/** Corner radii: cards and grouped lists as iOS 26 draws them, controls fully round. */
export const radius = { card: 26, control: 999, field: 12 } as const

/** Springs as SwiftUI's defaults: critically damped, so things arrive and settle without overshooting. */
export const springs = {
  snappy: { duration: 280, dampingRatio: 1 },
  smooth: { duration: 420, dampingRatio: 1 },
} as const

/** A color with alpha, for tints behind symbols. */
export function alpha(hex: string, a: number): string {
  const h = hex.replace('#', '')
  const n = parseInt(h.length === 3 ? h.split('').map((x) => x + x).join('') : h.slice(0, 6), 16)
  return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${a})`
}
