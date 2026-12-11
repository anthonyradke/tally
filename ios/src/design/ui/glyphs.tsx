// Stand-ins for SF Symbols where there are none (the web preview), so its buttons and rows show a shape instead of
// a dot. Simple line drawings on a 24 pt grid; the phone always draws the real symbol.
import Svg, { Path } from 'react-native-svg'

const RING = 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18Z'
const PATHS: Record<string, string> = {
  plus: 'M12 4v16 M4 12h16',
  'xmark.circle': `${RING} M9 9l6 6 M9 15l6-6`,
  'delete.left': 'M8 5h13v14H8l-6-7Z M11 9l6 6 M11 15l6-6',
  gearshape: 'M9 5 10 2h4l1 3 3 1 2-.3 2 3.4-2 2v2l2 2-2 3.4-2-.5-3 1-1 3h-4l-1-3-3-1-2 .5-2-3.4 2-2v-2l-2-2L4 5.7l2 .3Z M12 8.5a3.5 3.5 0 1 0 0 7 3.5 3.5 0 1 0 0-7Z',
  'square.grid.2x2': 'M4 4h6v6H4Z M14 4h6v6h-6Z M4 14h6v6H4Z M14 14h6v6h-6Z',
  'list.bullet': 'M4 6h.1 M4 12h.1 M4 18h.1 M9 6h12 M9 12h12 M9 18h12',
  'chart.pie': 'M10.5 2.5a9.2 9.2 0 1 0 11 11h-11z M14 2v8h8a9.2 9.2 0 0 0-8-8Z',
  'chart.bar': 'M5 20V12 M12 20V4 M19 20V8',
  'chevron.left': 'M15 5l-7 7 7 7',
  'chevron.up': 'M5 15l7-7 7 7',
  'chevron.up.chevron.down': 'M7 9l5-5 5 5 M7 15l5 5 5-5',
  'arrow.down.left': 'M19 5 5 19 M5 7v12h12',
  'arrow.down': 'M12 4v16 M6 14l6 6 6-6',
  'arrow.down.circle': `${RING} M12 7v10 M8 13l4 4 4-4`,
  'arrow.up.circle': `${RING} M12 7v10 M8 11l4-4 4 4`,
  'equal.circle': `${RING} M8 10h8 M8 14h8`,
  'arrow.left.arrow.right': 'M4 8h16l-4-4 M20 16H4l4 4',
  'arrow.uturn.left': 'M10 5 4 11l6 6 M4 11h11a5 5 0 0 1 5 5v4',
  'slider.horizontal.3': 'M3 5h5m5 0h8M3 12h11m5 0h2M3 19h3m5 0h10 M10 3v4 M16 10v4 M8 17v4',
  play: 'M6 3v18l14-9Z',
  banknote: 'M3 5h18v14H3Z M12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6Z M6 12h.1 M18 12h.1',
  creditcard: 'M3 5h18v14H3Z M3 10h18 M6 15h4',
  bag: 'M5 8h14l1 13H4L5 8Z M9 9V6a3 3 0 0 1 6 0v3',
  house: 'M3 11 12 3l9 8 M5 10v11h5v-7h4v7h5V10',
  dollarsign: 'M12 2v20 M17 7a5 3 0 0 0-10 1c0 5 10 3 10 8a5 3 0 0 1-10 1',
  fuelpump: 'M4 21V4h10v17 M3 21h12 M4 11h10 M14 13h2q1 0 1 2v2a2 2 0 0 0 4 0V9l-4-4',
  tray: 'M3 13l3-8h12l3 8v6H3Z M3 13h6l1 2h4l1-2h6',
  'tray.full': 'M3 13l3-8h12l3 8v6H3Z M3 13h6l1 2h4l1-2h6 M8 9h8',
  magnifyingglass: 'M10.5 4a6.5 6.5 0 1 0 0 13a6.5 6.5 0 1 0 0-13Z M15.5 15.5L20.5 20.5',
  calendar: 'M5.5 5h13A2.5 2.5 0 0 1 21 7.5v11a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 18.5v-11A2.5 2.5 0 0 1 5.5 5Z M3 10h18 M8 3v4 M16 3v4',
  tag: 'M3 12.2V4.5A1.5 1.5 0 0 1 4.5 3h7.7l8.4 8.4a1.5 1.5 0 0 1 0 2.1l-7.1 7.1a1.5 1.5 0 0 1-2.1 0L3 12.2Z M8 7.5h.01',
  'building.columns': 'M12 3l9 5H3l9-5Z M5 10v8 M9.7 10v8 M14.3 10v8 M19 10v8 M3 21h18',
  storefront: 'M4 10v10h16V10 M4.5 4h15L21 9.5H3L4.5 4Z M9.5 20v-5h5v5',
  'square.and.pencil': 'M11 4H6.5A2.5 2.5 0 0 0 4 6.5v11A2.5 2.5 0 0 0 6.5 20h11a2.5 2.5 0 0 0 2.5-2.5V13 M18.4 3.6a2 2 0 0 1 2.9 2.9L12.5 15.3 9 16l.7-3.5 8.7-8.9Z',
  brain: 'M12 5.5a3 3 0 0 0-5.7 1.2A3 3 0 0 0 4.5 12a3 3 0 0 0 2 5A3 3 0 0 0 12 18.5 M12 5.5a3 3 0 0 1 5.7 1.2A3 3 0 0 1 19.5 12a3 3 0 0 1-2 5 3 3 0 0 1-5.5 1.5 M12 5.5v13',
  sparkles: 'M11 3l1.8 5.2L18 10l-5.2 1.8L11 17l-1.8-5.2L4 10l5.2-1.8Z M18.5 14.5l.8 2.2 2.2.8-2.2.8-.8 2.2-.8-2.2-2.2-.8 2.2-.8Z',
  checkmark: 'M5 12.5l4.5 4.5L19 7',
  sum: 'M17 5H7l6 7-6 7h10',
  'text.quote': 'M4 6v12 M8 6h12 M8 10h12 M8 14h12 M8 18h8',
  xmark: 'M6 6l12 12 M18 6L6 18',
  'chevron.right': 'M9 5l7 7-7 7',
  'chevron.down': 'M5 9l7 7 7-7',
  'wrench.and.screwdriver': 'M14.7 6.3a4 4 0 0 0-5.4 5.2L4 16.8V20h3.2l5.3-5.3a4 4 0 0 0 5.2-5.4l-2.5 2.5-2.5-2.5Z',
  'exclamationmark.triangle': 'M12 4L2.5 20h19L12 4Z M12 10v4.5 M12 17.2v.01',
  'plus.circle': `${RING} M12 8v8 M8 12h8`,
  'pencil.circle': `${RING} M9 15l.5-2.5 4.8-4.8 2 2-4.8 4.8L9 15Z`,
  'checkmark.circle': `${RING} M8 12.5l2.7 2.7 5.3-5.7`,
  'stop.circle': `${RING} M9.5 9.5h5v5h-5Z`,
  'arrow.uturn.backward': 'M9 14L4 9l5-5 M4 9h10.5a5.5 5.5 0 0 1 0 11H11',
  'arrow.uturn.backward.circle': `${RING} M10.5 13.5L7.5 10.5l3-3 M7.5 10.5h5.5a2.5 2.5 0 0 1 0 5h-1.5`,
  trash: 'M4 7h16 M10 11v6 M14 11v6 M6 7l1 13h10l1-13 M9 7V4h6v3',
  'bubble.left.and.text.bubble.right': 'M4 5h11a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H9l-4 3v-3H4a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2Z M6 9h7 M6 12h4 M19 9h1a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-1v2.5L16 18h-4',
  'arrow.up': 'M12 19V5 M6 11l6-6 6 6',
  stop: 'M7.5 7.5h9v9h-9Z',
  'fork.knife': 'M7 3v18 M4 3v5a3 3 0 0 0 6 0V3 M17 21V3c-2.2 1.2-3.5 3.6-3.5 7v3H17',
  'chart.line.uptrend.xyaxis': 'M3 3v18h18 M7 15l4-4 3 3 6-6 M16 8h4v4',
  cart: 'M3 4h2l2.4 11.2a1.5 1.5 0 0 0 1.5 1.2h8.6a1.5 1.5 0 0 0 1.5-1.1L21 8H6.2 M9.5 20.5h.01 M17 20.5h.01',
  repeat: 'M17 2l3 3-3 3 M4 11V9a4 4 0 0 1 4-4h12 M7 22l-3-3 3-3 M20 13v2a4 4 0 0 1-4 4H4',
}

/** The stand-in for `name` (a ".fill" variant draws as its outline), or null when there is none. */
export function Glyph({ name, size, color }: { name: string; size: number; color: string }) {
  const d = PATHS[name] ?? PATHS[name.replace(/\.fill$/, '')]
  if (!d) return null
  return (
    <Svg width={size} height={size} viewBox="0 0 24 24" fill="none">
      <Path d={d} stroke={color} strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" />
    </Svg>
  )
}

export const hasGlyph = (name: string) => !!(PATHS[name] ?? PATHS[name.replace(/\.fill$/, '')])
