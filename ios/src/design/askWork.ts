// Ask's work log, apart from the views so it can be tested: each poll's events merged into the answer being
// written, the rows they make, the one-line summary a finished answer folds into ("Used 3 tools · 4s"), and the
// clock under a running answer ("Working for 12s"). The look follows T3 Code's chat (THIRD_PARTY_NOTICES.md).
import type { AskEvent, AskJob, AskToolStatus, AskWork } from '@/lib/api'

/** The answer being written with its whole work log so far. `startedAt`: when it started by this phone's clock,
 *  worked out once from the server's `elapsed_ms`, so the timer never jumps with the phone's clock. */
export type LiveJob = AskJob & { events: AskEvent[]; seq: number; startedAt: number }

/** Takes a poll into the answer: events that changed come again with the same id, so they replace their old copy. */
export function absorb(prev: LiveJob | null, next: AskJob, now: number = Date.now()): LiveJob {
  const same = prev !== null && prev.id === next.id
  const byId = new Map<string, AskEvent>(same ? prev.events.map((e) => [e.id, e]) : [])
  for (const e of next.events ?? []) {
    const old = byId.get(e.id)
    if (!old || old.seq <= e.seq) byId.set(e.id, e)
  }
  const events = [...byId.values()].sort((a, b) => a.seq - b.seq)
  return {
    ...next, events,
    seq: Math.max(same ? prev.seq : 0, next.seq ?? 0, ...events.map((e) => e.seq)),
    startedAt: same ? prev.startedAt : now - (next.elapsed_ms ?? 0),
  }
}

export type WorkRow = { id: string; name: string; label: string; status: AskToolStatus; ms: number | null }
type Tool = AskWork['tools'][number] & { id?: string }

export const THINKING = 'thinking'

/** The steps as rows, in the order they started: tool calls, and thinking ("Thinking" while it runs, "Thought"). */
export function workRows(from: AskEvent[] | AskWork['tools']): WorkRow[] {
  const steps: Tool[] = (from as (AskEvent | Tool)[]).flatMap((e): Tool[] => {
    if (!('kind' in e)) return [e]
    if (e.kind === 'tool') return [e]
    if (e.kind === 'thinking') return [{ ...e, name: THINKING, label: '' }]
    return []
  })
  return [...steps].sort((a, b) => a.start_ms - b.start_ms).map((t, i) => ({
    id: t.id ?? `t${i}`, name: t.name, status: t.status,
    label: t.name === THINKING ? (t.status === 'running' ? 'Thinking' : 'Thought') : t.label,
    ms: t.end_ms === null ? null : Math.max(0, t.end_ms - t.start_ms),
  }))
}

/** What the answer is doing: looking something up, writing, or still thinking (nothing to show yet). */
export function phase(job: Pick<LiveJob, 'events' | 'text'>): 'tool' | 'writing' | 'thinking' {
  if (job.events.some((e) => e.kind === 'tool' && e.status === 'running')) return 'tool'
  return job.text.trim() ? 'writing' : 'thinking'
}

/** Whether to show a "Thinking" row of its own: nothing has happened yet that would show (no step, no text). */
export const waiting = (job: Pick<LiveJob, 'events' | 'text'>) => !job.text.trim() && !workRows(job.events).length

/** "12s", "1m 05s", "1h 02m", as T3's working timer counts. */
export function elapsed(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000))
  if (s < 60) return `${s}s`
  const m = Math.floor(s / 60)
  if (m < 60) return `${m}m ${String(s % 60).padStart(2, '0')}s`
  return `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, '0')}m`
}

/** A step's length on its row: "0.4s" under ten seconds, else as the timer. */
export function stepTime(ms: number | null): string {
  if (ms === null) return ''
  return ms < 10_000 ? `${(Math.max(ms, 100) / 1000).toFixed(1)}s` : elapsed(ms)
}

/** The line a finished answer's work log folds into: "Used 3 tools · 4s", "Used 2 tools, 1 failed · 1m 05s", or
 *  "Thought for 8s" when it only thought. Null when there were no steps (then there is no log to show). */
export function workSummary(work: AskWork | null | undefined): string | null {
  if (!work || !work.tools.length) return null
  const time = elapsed(Math.max(work.duration_ms, 1000))
  const tools = work.tools.filter((t) => t.name !== THINKING)
  if (!tools.length) return `Thought for ${time}`
  const n = tools.length
  const failed = tools.filter((t) => t.status === 'error').length
  return `Used ${n} ${n === 1 ? 'tool' : 'tools'}${failed ? `, ${failed} failed` : ''} · ${time}`
}

/** A finished live answer as the log it will be stored with, so the fold can show before the stored one arrives. */
export function liveWork(job: LiveJob, now: number = Date.now()): AskWork {
  return { tools: workRows(job.events).map((r) => ({ name: r.name, label: r.name === THINKING ? '' : r.label, status: r.status, start_ms: 0, end_ms: r.ms })),
    duration_ms: job.elapsed_ms ?? now - job.startedAt }
}

/** The symbol for a tool's row (SF Symbols; the web preview draws its own, design/ui/glyphs). */
export function toolSymbol(name: string): string {
  return ({ thinking: 'brain', search_entries: 'magnifyingglass', month_summary: 'calendar', list_categories: 'tag',
    list_accounts: 'building.columns', merchant_history: 'storefront', propose_change: 'square.and.pencil', get_entries: 'text.quote',
    checkin_list: 'tray.full' } as Record<string, string>)[name]
    ?? 'wrench.and.screwdriver'
}
