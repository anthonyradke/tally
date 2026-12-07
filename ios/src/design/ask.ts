// Ask, the assistant: what its screens show, apart from the views so it can be tested. The simple markdown its
// answers use, the thread with an answer still being written in it, what a card says, and how a failure reads.
import { ApiError, unreachable, type AskCard, type AskJob, type AskMessage } from '@/lib/api'
import type { LiveJob } from './askWork'
import { formatCents } from '@/lib/money'

/** Query keys: the conversation list and whether Ask is set up. Never kept on the phone (lib/data keepOnPhone). */
export const ASK_LIST = ['ask', 'list'] as const
export const ASK_STATUS = ['ask', 'status'] as const

export interface Span { text: string; bold?: boolean; italic?: boolean; code?: boolean }
/** A paragraph, or a list item (`bullet` for "-", `number` for "1."). */
export interface Block { kind: 'p' | 'li'; spans: Span[]; number?: number; bullet?: boolean }

// A backslash before a markdown character means the character itself ("SQ \*TAQUERIA" from bank text): held aside
// as a private-use character while the line is matched, then put back without the backslash.
const ESCAPED = '*_`\\#[]'
const hide = (line: string) => line.replace(/\\([*_`\\#[\]])/g, (_, c: string) => String.fromCharCode(0xe000 + ESCAPED.indexOf(c)))
const unhide = (s: string) => s.replace(/[\ue000-\ue007]/g, (c) => ESCAPED[c.charCodeAt(0) - 0xe000])

/** Bold, italic and code inside a line. Anything unmatched stays as typed; `\*` is a plain star. */
export function spans(raw: string): Span[] {
  const out: Span[] = []
  const line = hide(raw)
  const re = /\*\*(.+?)\*\*|__(.+?)__|`([^`]+)`|\*(?!\s)(.+?)\*|(?<![\w])_(?!\s)(.+?)_(?![\w])/g
  let at = 0
  for (const m of line.matchAll(re)) {
    if (m.index > at) out.push({ text: line.slice(at, m.index) })
    if (m[1] ?? m[2]) out.push({ text: (m[1] ?? m[2])!, bold: true })
    else if (m[3]) out.push({ text: m[3], code: true })
    else out.push({ text: (m[4] ?? m[5])!, italic: true })
    at = m.index + m[0].length
  }
  if (at < line.length) out.push({ text: line.slice(at) })
  for (const s of out) s.text = unhide(s.text)
  // Neighbours with the same look join up, so a line isn't split into many Text runs for nothing.
  return out.reduce<Span[]>((acc, s) => {
    const last = acc[acc.length - 1]
    if (last && !!last.bold === !!s.bold && !!last.italic === !!s.italic && !!last.code === !!s.code) last.text += s.text
    else acc.push({ ...s })
    return acc
  }, [])
}

/** The markdown an answer uses: paragraphs, "-"/"*"/"1." lists, headings (shown bold), **bold**, *italic*, `code`.
 *  Lines of a paragraph join with a line break, as typed. */
export function blocks(text: string): Block[] {
  const out: Block[] = []
  let para: string[] = []
  const flush = () => { if (para.length) out.push({ kind: 'p', spans: spans(para.join('\n')) }); para = [] }
  for (const raw of text.replace(/\r\n?/g, '\n').split('\n')) {
    const line = raw.trimEnd()
    const bullet = /^\s*[-*•]\s+(.*)$/.exec(line)
    const num = /^\s*(\d{1,3})[.)]\s+(.*)$/.exec(line)
    const head = /^\s*#{1,6}\s+(.*)$/.exec(line)
    if (!line.trim() || /^\s*([-*_])\1{2,}\s*$/.test(line)) flush()
    else if (bullet) { flush(); out.push({ kind: 'li', bullet: true, spans: spans(bullet[1]) }) }
    else if (num) { flush(); out.push({ kind: 'li', number: Number(num[1]), spans: spans(num[2]) }) }
    else if (head) { flush(); out.push({ kind: 'p', spans: spans(head[1]).map((s) => ({ ...s, bold: true })) }) }
    else para.push(line.trim())
  }
  flush()
  return out
}

/** Plain text of an answer, for VoiceOver and previews. */
export const plain = (text: string) => blocks(text).map((b) => b.spans.map((s) => s.text).join('')).join('\n')

/** A message in the thread, or the answer being written (`live`). */
export type Item = { key: string; message: AskMessage; live?: LiveJob }

/** The thread to draw: the stored messages, then the question just sent until the server has it, then the answer
 *  being written until the stored one arrives. */
export function thread(messages: AskMessage[], sent: AskMessage | null, job: LiveJob | null): Item[] {
  const items: Item[] = messages.map((m) => ({ key: `m${m.id}`, message: m }))
  if (sent && !messages.some((m) => m.id === sent.id)) items.push({ key: `m${sent.id}`, message: sent })
  if (job && !(job.message_id !== null && messages.some((m) => m.id === job.message_id))) {
    items.push({ key: `j${job.id}`, live: job, message: { id: -1, role: 'assistant', text: job.text, error: job.status === 'error' ? job.error : null, created_at: '', proposals: job.proposals } })
  }
  return items
}

/** Whether a finished job's message is in the conversation yet (then the live bubble can go). */
export const landed = (job: AskJob, messages: AskMessage[]) =>
  job.status !== 'running' && (job.message_id === null || messages.some((m) => m.id === job.message_id))

/** An entry on a card: "Nov 12 · Costco · $84.10". */
export function entryLine(e: { date: string; what: string; amount: number }): string {
  const [y, m, d] = e.date.split('-').map(Number)
  const day = new Date(y, m - 1, d).toLocaleDateString('en-US', { month: 'short', day: 'numeric' })
  return `${day} · ${e.what || 'No name'} · ${formatCents(Math.round(e.amount * 100))}`
}

const DONE: Partial<Record<AskCard['kind'], string>> = { add: 'Added', answer: 'Filed', accept: 'Added' }

/** The card's button, and the line that says what happened. */
export function cardAction(c: AskCard): { label: string; done: string | null } {
  if (c.state === 'applied') return { label: 'Undo', done: DONE[c.kind] ?? 'Applied' }
  if (c.state === 'undone') return { label: 'Apply Again', done: 'Undone' }
  return { label: 'Apply', done: null }
}

/** The notice after Apply: "Renamed 9", "Moved 3", "Changed 2", "Added Coffee", "Filed Coffee", "Added 4". */
export function appliedText(c: AskCard, count: number): string {
  if (c.kind === 'add') return `Added ${c.entries[0]?.what || 'Entry'}`
  if (c.kind === 'answer') return `Filed ${c.entries[0]?.what || 'Entry'}`
  if (c.kind === 'accept') return `Added ${count}`
  const t = c.title.toLowerCase()
  const verb = t.startsWith('rename') && t.includes('move') ? 'Changed' : t.startsWith('rename') ? 'Renamed' : 'Moved'
  return `${verb} ${count}`
}

/** Why a question couldn't be asked, in words to show. Offline is never queued: an answer about the ledger is
 *  only worth anything now. */
export function askFailure(e: unknown): { text: string; offline: boolean } {
  if (unreachable(e)) return { text: 'Ask needs a connection to Tally. Check that Tailscale is on.', offline: true }
  if (e instanceof ApiError && e.status === 404) return { text: 'Tally on the server needs updating for Ask.', offline: false }
  if (e instanceof ApiError && e.errors.length) return { text: e.errors.join(' '), offline: false }
  return { text: 'Ask couldn’t answer. Try again.', offline: false }
}

/** Why Apply or Undo didn't happen: the server's reason when it refused (the entries are gone, they no longer fit
 *  the category), else a short fallback. */
export function cardFailure(e: unknown, undoing = false): string {
  if (unreachable(e)) return 'Can’t reach Tally'
  if (e instanceof ApiError && e.status < 500 && e.errors.length) return e.errors.join(' ')
  return undoing ? 'Couldn’t undo it' : 'Couldn’t apply it'
}

/** "9:41 AM" today, "Yesterday", a weekday this week, else "Nov 12" (or "Nov 12, 2025"). */
export function whenLabel(iso: string, now: Date = new Date()): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  const day = (x: Date) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime()
  const diff = Math.round((day(now) - day(d)) / 864e5)
  if (diff <= 0) return d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' })
  if (diff === 1) return 'Yesterday'
  if (diff < 7) return d.toLocaleDateString('en-US', { weekday: 'long' })
  return d.toLocaleDateString('en-US', { month: 'short', day: 'numeric', ...(d.getFullYear() === now.getFullYear() ? {} : { year: 'numeric' }) })
}

/** Questions to start from when there are no conversations yet, and the symbols the new-question page gives them. */
export const STARTER_SYMBOLS = ['fork.knife', 'chart.line.uptrend.xyaxis', 'cart', 'repeat'] as const
export const STARTERS = [
  'What did I spend on dining this month?',
  'Why is this month higher than last?',
  'What were my biggest purchases this month?',
  'Find my subscriptions',
]
