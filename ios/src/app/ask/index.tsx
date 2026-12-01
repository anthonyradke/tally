// Ask: the conversations, newest first, and a way to start one. A row swipes left to delete it, with Undo. Without a
// connection, or on a server where Ask isn't set up, it says so instead (questions are never queued offline).
import { useState } from 'react'
import { ActivityIndicator, RefreshControl, ScrollView, View } from 'react-native'
import { router } from 'expo-router'
import { useQuery } from '@tanstack/react-query'
import Animated, { FadeOut } from 'react-native-reanimated'
import ReanimatedSwipeable from 'react-native-gesture-handler/ReanimatedSwipeable'
import { api, ApiError, unreachable, type AskSummary } from '@/lib/api'
import { queryClient } from '@/lib/data'
import { forgetConversation } from '@/design/askCite'
import { ASK_LIST as LIST_KEY, ASK_STATUS as STATUS_KEY, STARTERS, whenLabel } from '@/design/ask'
import { failure, thump, warning } from '@/design/haptics'
import { SETTLE } from '@/design/motion'
import { space, usePalette } from '@/design/theme'
import { Button } from '@/design/ui/Button'
import { Empty, Row, Section } from '@/design/ui/List'
import { notify } from '@/design/ui/Notice'
import { Press } from '@/design/ui/Press'
import { Txt } from '@/design/ui/Txt'

function Conversation({ c }: { c: AskSummary }) {
  const p = usePalette()
  const remove = async () => {
    warning()
    const before = queryClient.getQueryData<AskSummary[]>(LIST_KEY)
    queryClient.setQueryData<AskSummary[]>(LIST_KEY, (xs) => xs?.filter((x) => x.id !== c.id))
    try {
      await api.assistant.remove(c.id)
      forgetConversation(c.id)
      notify({ text: 'Deleted', symbol: 'trash.fill', hue: 'red',
        action: { label: 'Undo', run: async () => { await api.assistant.restore(c.id); await queryClient.invalidateQueries({ queryKey: LIST_KEY }) } } })
    } catch {
      failure()
      queryClient.setQueryData(LIST_KEY, before)
      notify({ text: 'Couldn’t Delete', symbol: 'exclamationmark.triangle.fill', hue: 'orange' })
    }
  }
  return (
    <Animated.View exiting={FadeOut.duration(180)} layout={SETTLE}>
      <ReanimatedSwipeable friction={1.6} rightThreshold={80} overshootRight={false} onSwipeableWillOpen={() => thump()}
        renderRightActions={() => (
          <Press feel="none" onPress={remove} accessibilityLabel={`Delete ${c.title}`}
            style={{ width: 96, backgroundColor: p.red, alignItems: 'center', justifyContent: 'center' }}>
            <Txt v="subhead" weight="600" color="#FFFFFF">Delete</Txt>
          </Press>
        )}>
        <Press feel="highlight" haptic={false} onPress={() => router.push(`/ask/${c.id}`)} style={{ backgroundColor: p.card }}
          accessibilityActions={[{ name: 'delete', label: 'Delete' }]} onAccessibilityAction={(e) => { if (e.nativeEvent.actionName === 'delete') remove() }}>
          <View style={{ paddingHorizontal: space.l, paddingVertical: 10, gap: 2, minHeight: 64 }}>
            <View style={{ flexDirection: 'row', alignItems: 'baseline', gap: space.s }}>
              <Txt v="headline" numberOfLines={1} style={{ flex: 1 }}>{c.title || 'Question'}</Txt>
              <Txt v="subhead" tone="label2">{whenLabel(c.updated_at)}</Txt>
            </View>
            <Txt v="subhead" tone="label2" numberOfLines={2}>{c.preview.replace(/[*_`#]/g, '')}</Txt>
          </View>
        </Press>
      </ReanimatedSwipeable>
    </Animated.View>
  )
}

export default function AskList() {
  const p = usePalette()
  const status = useQuery({ queryKey: STATUS_KEY, queryFn: api.assistant.status, staleTime: 30_000, retry: false })
  const list = useQuery({ queryKey: LIST_KEY, queryFn: api.assistant.conversations, enabled: !!status.data?.ready, retry: false })
  const [refreshing, setRefreshing] = useState(false)
  const refresh = async () => { setRefreshing(true); try { await Promise.all([status.refetch(), list.refetch()]) } finally { setRefreshing(false) } }
  const ask = (q?: string) => router.push(q ? { pathname: '/ask/[id]', params: { id: 'new', q } } : '/ask/new')

  let body
  const err = status.error ?? list.error
  if (!status.data && !err) body = <ActivityIndicator style={{ marginTop: 80 }} color={p.label2} />
  else if (err && !status.data?.ready) {
    const old = err instanceof ApiError && err.status === 404
    body = (
      <Empty symbol={old ? 'arrow.down.circle' : 'icloud.slash'} title={old ? 'Update Tally' : 'Can’t Reach Tally'}
        body={old ? 'Tally on the server needs updating for Ask.' : unreachable(err) ? 'Ask needs a connection to Tally. Check that Tailscale is on.' : 'Try again in a moment.'}>
        {!old && <Button label="Try Again" kind="tinted" onPress={refresh} style={{ marginTop: space.l, alignSelf: 'stretch' }} />}
      </Empty>
    )
  } else if (status.data && !status.data.ready) {
    body = <Empty symbol="bubble.left.and.text.bubble.right" title="Ask Isn’t Set Up" body={status.data.reason ?? 'Ask isn’t set up on this server.'} />
  } else {
    const convs = list.data ?? []
    body = (
      <>
        <Button label="New Question" symbol="square.and.pencil" onPress={() => ask()} />
        {list.data && !convs.length ? (
          <Section compact title="Try Asking" footer="Answers come from your ledger. Changes it suggests wait for your Apply.">
            {STARTERS.map((q) => <Row key={q} title={q} tint onPress={() => ask(q)} />)}
          </Section>
        ) : convs.length ? (
          <Section compact title="Conversations" footer="Swipe left to delete one.">
            {convs.map((c) => <Conversation key={c.id} c={c} />)}
          </Section>
        ) : list.isError ? <Txt v="subhead" tone="label2" center>Couldn’t load your conversations. Pull to try again.</Txt>
          : <ActivityIndicator color={p.label2} />}
      </>
    )
  }
  return (
    <ScrollView contentInsetAdjustmentBehavior="automatic" style={{ backgroundColor: p.bg }}
      contentContainerStyle={{ padding: space.l, gap: space.xxl, paddingBottom: 60 }}
      refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh} />}>
      {body}
    </ScrollView>
  )
}
