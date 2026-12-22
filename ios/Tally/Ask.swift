import SwiftUI

struct Ask: View {
  @Environment(Store.self) var store
  @State private var entries: [Entry]
  @State private var draft: String
  @State private var threads: [ThreadInfo] = []
  @State private var cid: String?
  @State private var messages: [Message] = []
  @State private var job: Job?
  @State private var pending = false
  @State private var history = false
  @State private var reason: String?
  @State private var inspect: Entry?
  @State private var task: Task<Void, Never>?
  @State private var flights = Flights()
  @FocusState private var focused: Bool
  private struct Status: Decodable {
    let ready: Bool
    let reason: String?
  }
  init(entries: [Entry], prompt: String) {
    _entries = State(initialValue: entries)
    _draft = State(initialValue: prompt)
  }
  var body: some View {
    Group {
      if history {
        conversationList
      } else if messages.isEmpty && job == nil {
        starters
      } else {
        discussion
      }
    }.screen()
      .safeAreaInset(edge: .top) {
        if !history
          && (messages.contains { !$0.proposals.isEmpty } || job?.proposals.isEmpty == false)
        {
          HStack {
            Text("Spending this month").font(.caption.weight(.medium))
            Spacer()
            Amount(value: store.ledger.current?.spent ?? 0, size: 18)
              .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
              } action: { frame in
                flights.target = CGPoint(x: frame.midX, y: frame.midY)
              }
          }.padding(.horizontal, 20).padding(.vertical, 9).background(Color.canvas)
        }
      }
      .overlay { MetricTrailOverlay(flights: flights) }
      .navigationTitle(history ? "Conversations" : "Ask").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        Close()
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("History", systemImage: "clock.arrow.circlepath") {
            history.toggle()
            focused = false
          }
          Button("New chat", systemImage: "square.and.pencil") { reset() }
        }
      }.safeAreaInset(edge: .bottom) { if !history { composer } }
      .sheet(item: $inspect) { e in
        NavigationStack { Detail(entry: e).toolbar { Close() } }.feedback()
      }
      .task {
        await loadThreads()
        reason = (try? await store.client.get("assistant/status", Status.self))?.reason
      }.onDisappear { task?.cancel() }
  }
  var starters: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 38))
          .foregroundStyle(.tint)
        Text("What would you\nlike to know?").font(
          .system(.largeTitle, design: .rounded, weight: .bold))
        VStack(spacing: 0) {
          starter("Where did my money go this month?", "chart.pie")
          Divider()
          starter("Which bills are coming up?", "calendar")
          Divider()
          starter("What changed since last month?", "chart.line.uptrend.xyaxis")
        }.surface()
        if let reason { Text(reason).font(.footnote).foregroundStyle(Color.muted) }
        if !threads.isEmpty {
          Text("Recent conversations").font(.headline)
          ForEach(threads.prefix(3)) { t in threadButton(t) }
        }
      }.padding(.horizontal, 22).padding(.top, 38)
    }
  }
  func starter(_ s: String, _ symbol: String) -> some View {
    Button {
      draft = s
      focused = true
    } label: {
      HStack(spacing: 12) {
        Image(systemName: symbol).foregroundStyle(.tint).frame(width: 23)
        Text(s).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
        Spacer()
        Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(Color.muted)
      }.padding(.vertical, 17)
    }.buttonStyle(Press())
  }
  var discussion: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 24) {
          ForEach(messages) { m in
            if m.role == "user" {
              VStack(alignment: .trailing, spacing: 7) {
                citations(m.cited ?? [])
                Text(m.text).padding(14).background(
                  Color.elevated, in: RoundedRectangle(cornerRadius: 21))
              }.frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 44)
            } else {
              if let work = m.work, !work.tools.isEmpty {
                WorkLog(tools: work.tools, seconds: work.duration_ms / 1000)
              }
              answer(m.text, m.error, m.proposals)
            }
          }
          if let job {
            WorkLog(
              tools: (job.events ?? []).filter { $0.kind == "tool" || $0.kind == "thinking" },
              seconds: (job.elapsed_ms ?? 0) / 1000, running: job.status == "running")
            answer(job.text, job.error, job.proposals)
          }
          Color.clear.frame(height: 1).id("end")
        }.padding(20)
      }.scrollDismissesKeyboard(.interactively)
        .onChange(of: messages.count, initial: true) { _, _ in proxy.scrollTo("end") }
        .onChange(of: job?.text) { _, _ in proxy.scrollTo("end") }
    }
  }
  @ViewBuilder func answer(_ text: String, _ error: String?, _ proposals: [Proposal]) -> some View {
    if !text.isEmpty {
      Text(
        (try? AttributedString(
          markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
          ?? AttributedString(text)
      ).textSelection(.enabled)
    }
    if let error { Text(error).foregroundStyle(.red) }
    if let cid {
      ForEach(proposals) { card in
        ProposalView(card: card, cid: cid, flights: flights).disabled(job != nil)
      }
    }
  }
  @ViewBuilder func citations(_ items: [Citation]) -> some View {
    ForEach(Array(items.enumerated()), id: \.offset) { _, c in
      Button(c.what + "  " + money(c.cents)) {
        guard let id = c.id else { return }
        store.attempt { inspect = try await store.client.get("transactions/\(id)", Entry.self) }
      }.font(.caption).buttonStyle(.bordered)
    }
  }
  var composer: some View {
    VStack(spacing: 8) {
      if !entries.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(entries) { e in
              HStack {
                Button(e.what + " " + money(e.amount)) { inspect = e }
                Button("Remove", systemImage: "xmark") { entries.removeAll { $0.id == e.id } }
                  .labelStyle(.iconOnly)
              }.font(.caption.bold()).padding(9).background(Color.elevated, in: Capsule())
            }
          }
        }
      }
      HStack(alignment: .bottom) {
        TextField(
          "Ask about your money", text: $draft,
          prompt: Text("Ask about your money").foregroundStyle(Color.muted), axis: .vertical
        ).lineLimit(1...5).focused(
          $focused
        ).padding(.vertical, 11)
        if let job {
          Button("Stop", systemImage: "stop.fill") {
            store.attempt { try await store.client.write("assistant/jobs/\(job.id)/stop") }
          }.buttonStyle(.glassProminent).tint(.red).labelStyle(.iconOnly)
        } else {
          Button("Send", systemImage: "arrow.up", action: send).labelStyle(.iconOnly).font(
            .headline
          ).buttonStyle(.glassProminent)
            .disabled(draft.trimmed.isEmpty || pending || reason != nil)
        }
      }
    }.padding(.leading, 18).padding(.trailing, 9).padding(.vertical, 8)
      .background(Color.surface, in: RoundedRectangle(cornerRadius: 28))
      .shadow(color: .black.opacity(0.09), radius: 10, y: 3)
      .modifier(AgentRimModifier(active: job?.status == "running" || pending)).padding(14)
  }
  var conversationList: some View {
    List {
      ForEach(threads) { t in
        threadButton(t).swipeActions {
          Button("Delete", role: .destructive) {
            let index = threads.firstIndex { $0.id == t.id } ?? 0
            store.commit("Conversation deleted") { forward in
              if forward {
                threads.removeAll { $0.id == t.id }
                if cid == t.id { reset() }
              } else {
                threads.insert(t, at: min(index, threads.count))
              }
            } save: {
              try await store.client.write("assistant/conversations/" + t.id, "DELETE")
            } reverse: {
              try await store.client.write("assistant/conversations/" + t.id + "/restore")
            }
          }
        }
      }
    }.overlay {
      if threads.isEmpty { ContentUnavailableView("No conversations", systemImage: "bubble.left") }
    }
  }
  func threadButton(_ t: ThreadInfo) -> some View {
    Button {
      reset()
      cid = t.id
      store.attempt { try await load(t.id) }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(t.title).font(.headline).lineLimit(1)
        Text(t.preview).font(.footnote).foregroundStyle(Color.muted).lineLimit(2)
      }
    }.buttonStyle(.plain)
  }
  func reset() {
    task?.cancel()
    cid = nil
    messages = []
    job = nil
    entries = []
    draft = ""
    history = false
    pending = false
  }
  func loadThreads() async {
    threads = (try? await store.client.get("assistant/conversations", [ThreadInfo].self)) ?? []
  }
  func load(_ id: String) async throws {
    let conversation = try await store.client.get(
      "assistant/conversations/" + id, Conversation.self)
    guard id == cid else { return }
    messages = conversation.messages
    job = nil
    if let active = conversation.job { follow(active) }
  }
  func send() {
    guard !pending, job == nil, !draft.trimmed.isEmpty else { return }
    let text = draft.trimmed
    pending = true
    focused = false
    task = Task {
      defer { pending = false }
      do {
        var body: [String: Any] = ["message": text, "cited": entries.map(\.id)]
        body["conversation_id"] = cid
        let result = try await store.client.decode(
          store.client.request("assistant/chat", "POST", body: body), Started.self)
        try Task.checkCancellation()
        entries = []
        draft = ""
        cid = result.conversation_id
        messages.append(result.message)
        follow(result.job)
      } catch { if !Task.isCancelled { store.notice(error.localizedDescription) } }
    }
  }
  func follow(_ running: Job) {
    guard let id = cid else { return }
    job = running
    task = Task {
      do {
        try await store.client.follow(running) { update in if id == cid { job = update } }
        try Task.checkCancellation()
        try await load(id)
        await loadThreads()
      } catch {
        if !Task.isCancelled {
          job = nil
          store.notice(error.localizedDescription)
        }
      }
    }
  }
}
struct WorkLog: View {
  let tools: [Step]
  let seconds: Int
  var running = false
  @Environment(\.accessibilityReduceMotion) var reduced
  var body: some View {
    DisclosureGroup {
      ForEach(Array(tools.enumerated()), id: \.offset) { _, t in
        Label(t.label ?? "Thinking", systemImage: t.status == "running" ? "clock" : "checkmark")
          .font(.footnote)
      }
    } label: {
      let n = tools.filter { $0.kind != "thinking" }.count
      Text(running ? tools.last?.label ?? "Working…" : "Used \(n) tools in \(seconds)s").font(
        .subheadline.weight(.medium))
    }.padding(12).overlay {
      if running {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduced)) { time in
          let angle = Angle.degrees(
            time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) * 180)
          RoundedRectangle(cornerRadius: 17).strokeBorder(
            AngularGradient(
              colors: [.ocean, .purple, .clear, .clear, .ocean], center: .center, angle: angle),
            lineWidth: 1.5)
        }.allowsHitTesting(false)
      }
    }
  }
}
struct ProposalView: View {
  @Environment(Store.self) var store
  var card: Proposal
  let cid: String
  let flights: Flights
  @State private var frame = CGRect.zero
  @State private var override: Bool?
  var applied: Bool { override ?? (card.state == "applied") }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(card.title).font(.headline)
      Text(card.summary).font(.subheadline)
      if let detail = card.detail, !detail.isEmpty {
        Text(detail).font(.footnote).foregroundStyle(Color.muted)
      }
      ForEach(Array((card.entries ?? []).prefix(4).enumerated()), id: \.offset) { _, e in
        LabeledContent(e.what, value: money(e.cents)).font(.footnote)
      }
      LiftConfirmButton(
        title: applied ? "Undo" : "Apply", symbol: applied ? "arrow.uturn.backward" : "checkmark"
      ) {
        let next = !applied
        let body = ["conversation_id": cid, "proposal_id": card.id]
        try await store.client.write(next ? "assistant/apply" : "assistant/undo", "POST", body)
        override = next
        if next { flights.launch(frame, .gain) }
        Task { await store.refresh() }
      }.onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        frame = $0
      }
    }.surface()
  }
}
