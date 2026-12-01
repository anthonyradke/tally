// Themes, back from 3.x on the 4.x design: Classic is Apple's own look (system grays, Tally's emerald); the rest each
// bring one vivid accent (buttons, links, the tab bar, chart lines, large titles), a background washed in that hue,
// cards to match in dark mode, and a glow of two colors behind the top of each tab. Pure data, so tests can read it.

/** What a theme changes on top of the system palette (theme.ts). */
export interface ThemeColors {
  tint: string
  bg?: string
  card?: string
  card2?: string
  label2?: string
  label3?: string
  separator?: string
  /** Money coming in: Classic's is its emerald tint; a theme whose accent isn't green keeps a green. */
  pos?: string
  /** The two colors of the glow behind the top of each tab, or none. */
  glow?: readonly [string, string]
}

export interface ThemeSpec { id: string; name: string; light: ThemeColors; dark: ThemeColors }

const POS = { light: '#1F8A3B', dark: '#30D158' }

const theme = (id: string, name: string, light: ThemeColors, dark: ThemeColors): ThemeSpec =>
  ({ id, name, light: { pos: POS.light, ...light }, dark: { pos: POS.dark, ...dark } })

export const THEMES: ThemeSpec[] = [
  { id: 'classic', name: 'Classic', light: { tint: '#00875F' }, dark: { tint: '#30D398' } },
  theme('aurora', 'Aurora',
    { tint: '#6A4DF4', bg: '#F5F3FF', label2: '#6B6880', glow: ['#8B6CFF', '#3D9BFF'] },
    { tint: '#A992FF', bg: '#08071A', card: '#15132B', card2: '#201D3B', label2: '#A29FBE', label3: '#625E80', separator: 'rgba(130,120,200,0.30)', glow: ['#7B5CFF', '#2F8BFF'] }),
  theme('sunset', 'Sunset',
    { tint: '#E5482A', bg: '#FFF5F0', label2: '#7A6660', glow: ['#FF8A4C', '#FF4F9A'] },
    { tint: '#FF7A52', bg: '#110806', card: '#221412', card2: '#2E1C18', label2: '#B8A09A', label3: '#6E5650', separator: 'rgba(200,140,120,0.28)', glow: ['#FF6A3D', '#FF2D87'] }),
  theme('ocean', 'Ocean',
    { tint: '#0080C2', bg: '#EFF6FA', label2: '#5E6E78', glow: ['#35D0EA', '#4D7CFF'] },
    { tint: '#38C8F0', bg: '#03090E', card: '#0E1A22', card2: '#16252F', label2: '#93A7B3', label3: '#546773', separator: 'rgba(110,160,190,0.28)', glow: ['#00C2E0', '#2F6BFF'] }),
  theme('citrus', 'Citrus',
    { tint: '#C76800', bg: '#FFF9EC', label2: '#76705F', glow: ['#FFD04D', '#FF8A3D'] },
    { tint: '#FFC53D', bg: '#0B0903', card: '#1C1910', card2: '#28241A', label2: '#B3AC96', label3: '#6D6755', separator: 'rgba(190,170,110,0.28)', glow: ['#FFC53D', '#FF7A1A'] }),
  theme('blossom', 'Blossom',
    { tint: '#D42879', bg: '#FFF3F8', label2: '#7A6470', glow: ['#FF6FB5', '#A77BFF'] },
    { tint: '#FF6BAE', bg: '#0F050A', card: '#21121A', card2: '#2D1924', label2: '#BA9DAC', label3: '#70566A', separator: 'rgba(200,120,160,0.28)', glow: ['#FF4FA0', '#9D5CFF'] }),
  theme('forest', 'Forest',
    { tint: '#1F7A4D', bg: '#F2F7F3', label2: '#5F6E64', glow: ['#4CD98A', '#1FA3A0'] },
    { tint: '#4BD38A', bg: '#030A06', card: '#0F1A13', card2: '#17261C', label2: '#93A89A', label3: '#546A5B', separator: 'rgba(110,180,140,0.28)', glow: ['#2FD47A', '#13A6A0'] }),
  theme('midnight', 'Midnight',
    { tint: '#8F6418', bg: '#F7F5F0', label2: '#6E6758', glow: ['#E8C26A', '#7C6CF0'] },
    { tint: '#E8C26A', bg: '#05060D', card: '#11131F', card2: '#1A1D2C', label2: '#A3A3B5', label3: '#5E6072', separator: 'rgba(140,140,180,0.28)', glow: ['#3B3F8F', '#C9A24A'] }),
]

export const DEFAULT_THEME = 'classic'
export const themeById = (id: string | null | undefined): ThemeSpec => THEMES.find((t) => t.id === id) ?? THEMES[0]
