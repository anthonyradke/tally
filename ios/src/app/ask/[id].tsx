// One conversation with Ask (`new` until the first question is sent), laid out like T3 Code's chat: questions in
// bubbles on the right, answers as plain text under their work log. A question starts an answer on the server; the
// app can't read a streamed reply, so it polls every quarter second for what changed (`after` the last poll): each
// tool call appears as a row that shimmers while it runs and turns to a check, the text comes in as it's written,
// and "Working for 12s" counts underneath. A finished answer folds its log into one line. Proposed changes come as
// cards with Apply. Leaving stops the polling, and the server stops an answer nobody polls; coming back to a chat
// whose answer is still running picks it up again.
//
// Opened with entries attached ("Ask about this" on a row, "Ask about these" in select mode), they sit as chips in
// the input until the question goes; the question keeps them over its bubble, and a chip opens its entry. A new
// question with entries offers the conversation looked at last instead, for a follow-up.
import { useEffect, useMemo, useRef, useState } from 'react'
import { ScrollView, View } from 'react-native'
import { router, Stack, useLocalSearchParams } from 'expo-router'
import { useQuery } from '@tanstack/react-query'
import Animated from 'react-native-reanimated'
import { api, ApiError, type AskMessage } from '@/lib/api'
import { queryClient } from '@/lib/data'
import { askFailure, ASK_LIST, ASK_STATUS, landed, STARTER_SYMBOLS, STARTERS, thread, type Item } from '@/design/ask'
import { citeFrom, citePlaceholder, citeStarters, handOff, recentConversation, sawConversation, takeHandoff, type Cite } from '@/design/askCite'
import { absorb, liveWork, waiting, type LiveJob } from '@/design/askWork'
import { useBusy } from '@/design/busy'
import { failure, tap } from '@/design/haptics'
import { fadeIn, onPhone, rise } from '@/design/motion'
import { alpha, usePalette } from '@/design/theme'
import { AskCard } from '@/design/ui/AskCard'
import { AskComposer } from '@/design/ui/AskComposer'
import { openCited, QuotedEntries } from '@/design/ui/CiteChip'
import { Answer, PROSE, Question } from '@/design/ui/AskText'
import { LiveWork, WorkFold, Working } from '@/design/ui/AskWork'
import { Empty } from '@/design/ui/List'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Txt } from '@/design/ui/Txt'

const POLL_MS = 250
const FOLLOW_PX = 80 // within this of the end, the thread follows new text; scrolled further up, it stays put

function Problem({ text }: { text: string }) {
  const p = usePalette()
  return (
    <View style={{ flexDirection: 'row', gap: 8, alignItems: 'flex-start' }} accessibilityLiveRegion="polite">
      <SF name="exclamationmark.triangle.fill" size={14} color={p.orange} />
      <Txt v="subhead" tone="label2" style={{ flex: 1 }}>{text}</Txt>
    </View>
  )
}

function Turn({ item, conversationId }: { item: Item; conversationId: string | null }) {
  const { message: m, live } = item
  if (m.role === 'user') {
    const cited = (m.cited ?? []).map(citeFrom).filter((c): c is Cite => c !== null)
    return (
      <Animated.View entering={m.id < 0 ? onPhone(rise(0, 8)) : undefined} style={{ gap: 6 }}>
        <QuotedEntries cites={cited} onOpen={openCited} />
        <Question text={m.text} faded={m.id < 0} />
      </Animated.View>
    )
  }
  const running = live?.status === 'running'
  return (
    <Animated.View entering={live ? onPhone(fadeIn()) : undefined} style={{ gap: 8 }}>
      {running ? <LiveWork events={live.events} thinking={waiting(live)} />
        : <WorkFold work={m.work ?? (live ? liveWork(live) : null)} />}
      {m.text ? <Answer text={m.text} live={!!live} /> : null}
      {m.error ? <Problem text={m.error} /> : null}
      {m.proposals.length ? (
        <View style={{ gap: 8, marginTop: 4 }}>
          {m.proposals.map((c) => <AskCard key={c.id} card={c} conversationId={conversationId} waiting={running} />)}
        </View>
      ) : null}
      {running ? <Working startedAt={live.startedAt} /> : null}
    </Animated.View>
  )
}

/** The new-question page: what Ask does and four questions to start from, in the middle of the space. With entries
 *  attached: questions about them, and the conversation looked at last to continue instead. */
function Start({ onPick, cited = 0, recent, onContinue }: {
  onPick: (q: string) => void; cited?: number; recent?: { id: string; title: string } | null; onContinue?: () => void
}) {
  const p = usePalette()
  const starters = cited ? citeStarters(cited) : STARTERS
  const symbols = cited === 1 ? ['magnifyingglass', 'tag', 'repeat'] as const : cited ? ['magnifyingglass', 'sum', 'tag'] as const : STARTER_SYMBOLS
  return (
    <Animated.View entering={rise(60)} style={{ flex: 1, justifyContent: 'center', gap: 8, paddingVertical: 24 }}>
      <View style={{ width: 48, height: 48, borderRadius: 15, borderCurve: 'continuous', alignSelf: 'center', alignItems: 'center',
        justifyContent: 'center', backgroundColor: alpha(p.tint, 0.14), marginBottom: 8 }}>
        <SF name="sparkles" size={24} color={p.tint} weight="medium" />
      </View>
      <Txt v="title3" center>{cited === 1 ? 'Ask About This Entry' : cited ? `Ask About ${cited} Entries` : 'Ask About Your Money'}</Txt>
      <Txt tone="label2" center style={[PROSE, { paddingHorizontal: 16 }]}>
        {cited ? `Ask reads what the bank sent for ${cited === 1 ? 'it' : 'them'}, too. If something should change, Ask suggests it and you decide.`
          : 'Answers come from your ledger. If something should change, Ask suggests it and you decide.'}
      </Txt>
      <View style={{ gap: 8, marginTop: 20 }}>
        {starters.map((q, i) => (
          <Animated.View key={q} entering={rise(140 + i * 50, 8)}>
            <Press onPress={() => onPick(q)} accessibilityLabel={`Ask: ${q}`}
              style={{ flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 14, paddingVertical: 12, borderRadius: 14,
                borderCurve: 'continuous', backgroundColor: p.card }}>
              <SF name={symbols[i]} size={16} color={p.tint} />
              <Txt numberOfLines={1} style={[PROSE, { flex: 1 }]}>{q}</Txt>
              <SF name="arrow.up" size={13} color={p.label3} weight="semibold" />
            </Press>
          </Animated.View>
        ))}
        {recent && onContinue ? (
          <Animated.View entering={rise(140 + starters.length * 50, 8)}>
            <Press onPress={onContinue} accessibilityLabel={`Add to the conversation ${recent.title}`}
              style={{ flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 14, paddingVertical: 12, borderRadius: 14,
                borderCurve: 'continuous', borderWidth: 1, borderColor: p.separator }}>
              <SF name="arrow.uturn.backward" size={16} color={p.tint} />
              <View style={{ flex: 1 }}>
                <Txt v="footnote" tone="label2">Add to Conversation</Txt>
                <Txt numberOfLines={1} style={PROSE}>{recent.title || 'Question'}</Txt>
              </View>
              <SF name="chevron.right" size={13} color={p.label3} weight="semibold" />
            </Press>
          </Animated.View>
        ) : null}
      </View>
    </Animated.View>
  )
}

export default function AskChat() {
  const p = usePalette()
  const params = useLocalSearchParams<{ id: string; q?: string; cite?: string }>()
  const [cid, setCid] = useState<string | null>(params.id && params.id !== 'new' ? params.id : null)
  // Entries handed over by "Ask about this", taken once; on a new question, the conversation to continue instead.
  const [cites, setCites] = useState<Cite[]>(() => (params.cite ? takeHandoff() : []))
  const [recent] = useState(() => (params.cite && !cid ? recentConversation() : null))
  const conv = useQuery({ queryKey: ['ask', 'conversation', cid], queryFn: () => api.assistant.conversation(cid!), enabled: !!cid, retry: false })
  const status = useQuery({ queryKey: ASK_STATUS, queryFn: api.assistant.status, staleTime: 30_000, retry: false })
  const [job, setJob] = useState<LiveJob | null>(null)
  const [sent, setSent] = useState<AskMessage | null>(null)
  const [draft, setDraft] = useState('')
  const [problem, setProblem] = useState<string | null>(null)
  const busy = useBusy()
  const scroll = useRef<ScrollView>(null)
  const follow = useRef(true)
  const messages = conv.data?.messages ?? []

  // Remembered as the conversation looked at last (a citation offers to continue it), as of leaving it.
  const seenTitle = conv.data?.title
  useEffect(() => {
    if (!cid || seenTitle === undefined) return
    sawConversation(cid, seenTitle)
    return () => sawConversation(cid, seenTitle)
  }, [cid, seenTitle])

  // Reopened while its answer is still being written: carry on drawing it, with the work log so far.
  const running = conv.data?.job
  const reopened = useMemo(() => (running ? absorb(null, running) : null), [running])
  const current = job ?? reopened
  const live = current && !landed(current, messages) ? current : null

  // Poll the answer while it runs, asking only for what changed since the last poll. A failed poll (no signal for a
  // moment) just tries again. When it finishes, the stored answer is fetched before the live one is let go, so the
  // thread never blinks.
  useEffect(() => {
    if (!current || current.status !== 'running') return
    let alive = true
    const t = setTimeout(async () => {
      try {
        const next = await api.assistant.job(current.id, current.seq)
        if (next.status !== 'running') {
          await queryClient.refetchQueries({ queryKey: ['ask', 'conversation', next.conversation_id] })
          queryClient.invalidateQueries({ queryKey: ASK_LIST })
        }
        if (alive) setJob(absorb(current, next))
      } catch (e) {
        if (!alive) return
        if (e instanceof ApiError && e.status === 404) setJob({ ...current, status: 'error', error: 'That answer is gone.' })
        else setJob({ ...current })
      }
    }, POLL_MS)
    return () => { alive = false; clearTimeout(t) }
  }, [current])

  const send = (text: string) => busy.run(async () => {
    const message = text.trim()
    if (!message || live?.status === 'running') return
    tap()
    const attached = cites
    setProblem(null)
    setDraft('')
    setCites([])
    follow.current = true
    setSent({ id: -Date.now(), role: 'user', text: message, error: null, created_at: '', proposals: [],
      cited: attached.map((c) => ({ id: c.id, date: c.date, what: c.what, amount: c.amount, type: c.type ?? 'Spending', category: c.category ?? '', from: null, to: null })) })
    try {
      const r = await api.assistant.chat(message, cid, attached.map((c) => c.id))
      setSent(r.message)
      if (!cid) {
        setCid(r.conversation_id)
        router.setParams({ id: r.conversation_id, q: undefined })
      }
      setJob(absorb(null, r.job))
      queryClient.invalidateQueries({ queryKey: ASK_LIST })
    } catch (e) {
      failure()
      setSent(null)
      setDraft(message)
      setCites(attached)
      setProblem(askFailure(e).text)
    }
  })
  const stop = () => { if (live) api.assistant.stop(live.id).catch(() => {}) }
  // Carries the entries over to the conversation looked at last, in place of this new question.
  const carryOn = () => {
    if (!recent) return
    tap()
    handOff(cites)
    router.replace({ pathname: '/ask/[id]', params: { id: recent.id, cite: '1' } })
  }

  // A question picked from the list's suggestions goes straight away.
  const asked = useRef(false)
  useEffect(() => {
    if (params.q && !cid && !asked.current) { asked.current = true; send(params.q) }
  }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const items = thread(messages, sent, live)
  const title = conv.data?.title ?? (items.length ? items[0].message.text : 'New Question')
  const notReady = status.data && !status.data.ready
  const gone = conv.error instanceof ApiError && conv.error.status === 404
  return (
    <View style={{ flex: 1, backgroundColor: p.bg }}>
      <Stack.Screen options={{ title: title.length > 26 ? `${title.slice(0, 24).trimEnd()}…` : title }} />
      <ScrollView ref={scroll} contentInsetAdjustmentBehavior="automatic" keyboardDismissMode="interactive" keyboardShouldPersistTaps="handled"
        style={{ flex: 1 }} contentContainerStyle={{ paddingHorizontal: 16, paddingTop: 12, gap: 20, paddingBottom: 16, flexGrow: 1 }}
        scrollEventThrottle={64}
        onScroll={(e) => {
          const { contentOffset, contentSize, layoutMeasurement } = e.nativeEvent
          follow.current = contentSize.height - contentOffset.y - layoutMeasurement.height < FOLLOW_PX
        }}
        onContentSizeChange={() => { if (follow.current) scroll.current?.scrollToEnd({ animated: true }) }}>
        {gone ? <Empty symbol="bubble.left.and.text.bubble.right" title="Conversation Deleted" />
          : notReady ? <Empty symbol="bubble.left.and.text.bubble.right" title="Ask Isn’t Set Up" body={status.data?.reason ?? undefined} />
          : !items.length && !cid ? <Start onPick={send} cited={cites.length} recent={cites.length ? recent : null} onContinue={carryOn} />
          : items.map((i) => <Turn key={i.key} item={i} conversationId={cid} />)}
        {problem ? <Problem text={problem} /> : null}
      </ScrollView>
      <AskComposer value={draft} onChange={setDraft} onSend={() => send(draft)} onStop={stop}
        running={live?.status === 'running'} disabled={!!notReady || gone} placeholder={citePlaceholder(cites.length)}
        cites={cites} onRemoveCite={(id) => setCites((cs) => cs.filter((c) => c.id !== id))} onOpenCite={openCited} />
    </View>
  )
}
