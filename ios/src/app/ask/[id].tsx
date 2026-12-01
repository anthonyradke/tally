// One conversation with Ask (`new` until the first question is sent). A question starts an answer on the server;
// the app can't read a streamed reply, so it polls the answer every half second and draws it as it's written, with
// what it's looking up meanwhile. Proposed changes come as cards with Apply. Leaving stops the polling, and the
// server stops an answer nobody polls; coming back to a chat whose answer is still running picks it up again.
import { useEffect, useRef, useState } from 'react'
import { ScrollView, View } from 'react-native'
import { router, Stack, useLocalSearchParams } from 'expo-router'
import { useQuery } from '@tanstack/react-query'
import Animated from 'react-native-reanimated'
import { api, ApiError, type AskJob, type AskMessage } from '@/lib/api'
import { queryClient } from '@/lib/data'
import { askFailure, ASK_LIST, ASK_STATUS, landed, STARTERS, thread, working, type Item } from '@/design/ask'
import { useBusy } from '@/design/busy'
import { failure, tap } from '@/design/haptics'
import { fadeIn } from '@/design/motion'
import { space, usePalette } from '@/design/theme'
import { AskCard } from '@/design/ui/AskCard'
import { AskComposer } from '@/design/ui/AskComposer'
import { Answer, Question, Typing } from '@/design/ui/AskText'
import { Empty } from '@/design/ui/List'
import { Press } from '@/design/ui/Press'
import { SF } from '@/design/ui/SF'
import { Txt } from '@/design/ui/Txt'

const POLL_MS = 500

function Bubble({ item, conversationId }: { item: Item; conversationId: string | null }) {
  const p = usePalette()
  const { message: m, live } = item
  if (m.role === 'user') return <Question text={m.text} faded={m.id < 0} />
  const running = live?.status === 'running'
  return (
    <Animated.View entering={live ? fadeIn() : undefined} style={{ gap: space.m }}>
      {m.text ? <Answer text={m.text} /> : null}
      {running && <Typing label={working(live)} />}
      {m.error ? (
        <View style={{ flexDirection: 'row', gap: space.s, alignItems: 'flex-start' }}>
          <SF name="exclamationmark.triangle.fill" size={15} color={p.orange} />
          <Txt v="subhead" tone="label2" style={{ flex: 1 }}>{m.error}</Txt>
        </View>
      ) : null}
      {m.proposals.map((c) => <AskCard key={c.id} card={c} conversationId={conversationId} waiting={!!live} />)}
    </Animated.View>
  )
}

export default function AskChat() {
  const p = usePalette()
  const params = useLocalSearchParams<{ id: string; q?: string }>()
  const [cid, setCid] = useState<string | null>(params.id && params.id !== 'new' ? params.id : null)
  const conv = useQuery({ queryKey: ['ask', 'conversation', cid], queryFn: () => api.assistant.conversation(cid!), enabled: !!cid, retry: false })
  const status = useQuery({ queryKey: ASK_STATUS, queryFn: api.assistant.status, staleTime: 30_000, retry: false })
  const [job, setJob] = useState<AskJob | null>(null)
  const [sent, setSent] = useState<AskMessage | null>(null)
  const [draft, setDraft] = useState('')
  const [problem, setProblem] = useState<string | null>(null)
  const busy = useBusy()
  const scroll = useRef<ScrollView>(null)
  const messages = conv.data?.messages ?? []

  // Reopened while its answer is still being written: carry on drawing it. Once its stored message is in the
  // conversation, the live one isn't drawn any more.
  const current = job ?? conv.data?.job ?? null
  const live = current && !landed(current, messages) ? current : null

  // Poll the answer while it runs. A failed poll (no signal for a moment) just tries again. When it finishes, the
  // stored answer is fetched before the live one is let go, so the thread never blinks.
  useEffect(() => {
    if (!current || current.status !== 'running') return
    let alive = true
    const t = setTimeout(async () => {
      try {
        const next = await api.assistant.job(current.id)
        if (next.status !== 'running') {
          await queryClient.refetchQueries({ queryKey: ['ask', 'conversation', next.conversation_id] })
          queryClient.invalidateQueries({ queryKey: ASK_LIST })
        }
        if (alive) setJob(next)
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
    setProblem(null)
    setDraft('')
    setSent({ id: -Date.now(), role: 'user', text: message, error: null, created_at: '', proposals: [] })
    try {
      const r = await api.assistant.chat(message, cid)
      setSent(r.message)
      if (!cid) {
        setCid(r.conversation_id)
        router.setParams({ id: r.conversation_id, q: undefined })
      }
      setJob(r.job)
      queryClient.invalidateQueries({ queryKey: ASK_LIST })
    } catch (e) {
      failure()
      setSent(null)
      setDraft(message)
      setProblem(askFailure(e).text)
    }
  })
  const stop = () => { if (live) api.assistant.stop(live.id).catch(() => {}) }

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
      <Stack.Screen options={{ title: title.length > 32 ? `${title.slice(0, 30).trimEnd()}…` : title }} />
      <ScrollView ref={scroll} contentInsetAdjustmentBehavior="automatic" keyboardDismissMode="interactive" keyboardShouldPersistTaps="handled"
        style={{ flex: 1 }} contentContainerStyle={{ padding: space.l, gap: space.xl, paddingBottom: space.xl, flexGrow: 1 }}
        onContentSizeChange={() => scroll.current?.scrollToEnd({ animated: true })}>
        {gone ? <Empty symbol="bubble.left.and.text.bubble.right" title="Conversation Deleted" />
          : notReady ? <Empty symbol="bubble.left.and.text.bubble.right" title="Ask Isn’t Set Up" body={status.data?.reason ?? undefined} />
          : !items.length && !cid ? (
            <View style={{ flex: 1, justifyContent: 'flex-end', gap: space.s, paddingBottom: space.l }}>
              <Txt v="title2">Ask About Your Money</Txt>
              <Txt v="body" tone="label2">Answers come from your ledger. If something should change, Ask suggests it and you decide.</Txt>
              <View style={{ gap: space.s, marginTop: space.m }}>
                {STARTERS.map((q) => (
                  <Press key={q} onPress={() => send(q)} accessibilityLabel={`Ask: ${q}`}
                    style={{ alignSelf: 'flex-start', paddingHorizontal: 14, paddingVertical: 9, borderRadius: 18, backgroundColor: p.card }}>
                    <Txt v="subhead" tone="tint">{q}</Txt>
                  </Press>
                ))}
              </View>
            </View>
          ) : items.map((i) => <Bubble key={i.key} item={i} conversationId={cid} />)}
        {problem ? (
          <View style={{ flexDirection: 'row', gap: space.s, alignItems: 'flex-start' }} accessibilityLiveRegion="polite">
            <SF name="exclamationmark.triangle.fill" size={15} color={p.orange} />
            <Txt v="subhead" tone="label2" style={{ flex: 1 }}>{problem}</Txt>
          </View>
        ) : null}
      </ScrollView>
      <AskComposer value={draft} onChange={setDraft} onSend={() => send(draft)} onStop={stop}
        running={live?.status === 'running'} disabled={!!notReady || gone} />
    </View>
  )
}
