import SwiftUI

struct Ask: View {
  @Environment(Store.self) var store
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var recorder
  @State private var voice = VoiceInput()
  @State private var entries: [Entry]
  @State private var draft: String
  @State private var threads: [ThreadInfo] = []
  @State private var cid: String?
  @State private var messages: [Message] = []
  @State private var job: Job?
  @State private var pending = false
  @State private var history = false
  @State private var ready = false
  @State private var checking = false
  @State private var reason: String?
  @State private var loadingHistory = true
  @State private var historyRequest = 0
  @State private var historyError: String?
  @State private var failedThread: String?
  @State private var threadError: String?
  @State private var refreshError: String?
  @State private var updating = false
  @State private var followTail = true
  @State private var scrolling = false
  private var busy: Bool { pending || updating || voice.active }
  private var running: Bool { job?.status == "running" && refreshError == nil }
  private var canSend: Bool {
    ready && !busy && job == nil && refreshError == nil && !draft.trimmed.isEmpty
      && draft.trimmed.unicodeScalars.count <= 4000 && entries.count <= 20
  }
  @State private var inspect: Entry?
  @State private var task: Task<Void, Never>?
  @State private var flights = Flights()
  @FocusState private var focused: Bool
  init(entries: [Entry], prompt: String) {
    _entries = State(initialValue: entries)
    _draft = State(initialValue: prompt)
  }
  var body: some View {
    Group {
      if history {
        conversationList
      } else if cid == nil {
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
          Button(history ? "Back to chat" : "History", systemImage: "clock.arrow.circlepath") {
            history.toggle()
            focused = false
            if history { Task { await loadThreads() } }
          }.disabled(busy)
          Button("New chat", systemImage: "square.and.pencil") { reset() }
            .disabled(busy || running)
        }
      }.safeAreaInset(edge: .bottom) { if !history { composer } }
      .sheet(item: $inspect) { e in
        NavigationStack { Detail(entry: e).toolbar { Close() } }.feedback().privacyCover()
      }
      .task { await checkStatus() }
      .task { await loadThreads() }
      .onChange(of: draft) { voice.clearIssue() }
      .onChange(of: scenePhase) { _, phase in
        // Permission prompts also make the scene inactive.
        if phase == .background { voice.cancel() }
        if phase == .inactive && voice.listening { voice.interrupted() }
      }
      .onChange(of: inspect != nil) { _, showing in
        if showing { voice.cancel() }
      }
      .onDisappear {
        voice.cancel()
        task?.cancel()
      }
  }
  var historyStatus: some View {
    VStack(alignment: .leading, spacing: 8) {
      if updating {
        ProgressView("Opening conversation…")
      } else if loadingHistory {
        ProgressView("Loading conversations…")
      }
      if let historyError {
        Text(historyError).foregroundStyle(Color.muted)
        Button("Retry history") { Task { await loadThreads() } }
      }
      if let threadError, let failedThread {
        Text(threadError).foregroundStyle(Color.muted)
        Button("Retry opening conversation") { open(failedThread) }.disabled(busy)
      }
    }.font(.subheadline)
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
        historyStatus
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
    }.buttonStyle(Press()).disabled(!ready || busy || !draft.trimmed.isEmpty)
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
                WorkLog(tools: work.tools, durationMS: work.duration_ms)
              }
              answer(m.text, m.error, m.proposals, messageID: m.id)
            }
          }
          if let job {
            WorkLog(
              tools: (job.events ?? []).filter { $0.kind == "tool" || $0.kind == "thinking" }
                .sorted { ($0.start_ms ?? 0) < ($1.start_ms ?? 0) },
              running: running,
              interrupted: job.status == "running" && refreshError != nil)
            answer(job.text, job.error, job.proposals)
          }
          Color.clear.frame(height: 1).id("end")
        }.padding(20)
      }.scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, phase, context in
          scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
          if scrolling { followTail = Self.nearEnd(context.geometry) }
        }
        .onScrollGeometryChange(for: Bool.self) { Self.nearEnd($0) } action: { _, near in
          if scrolling { followTail = near }
        }
        .onChange(of: messages.count, initial: true) { _, _ in
          if followTail && !scrolling { proxy.scrollTo("end", anchor: .bottom) }
        }
        .onChange(of: job?.seq) { _, _ in
          if followTail && !scrolling { proxy.scrollTo("end", anchor: .bottom) }
        }
        .overlay(alignment: .bottomTrailing) {
          if !followTail {
            Button("Latest", systemImage: "arrow.down") {
              followTail = true
              proxy.scrollTo("end", anchor: .bottom)
            }.buttonStyle(.glass).padding(12)
          }
        }
    }.id(cid)
  }
  nonisolated private static func nearEnd(_ geometry: ScrollGeometry) -> Bool {
    geometry.contentSize.height - geometry.visibleRect.maxY <= 80
  }
  @ViewBuilder func answer(_ text: String, _ error: String?, _ proposals: [Proposal], messageID: Int? = nil) -> some View {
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
        let attached = messages.last { $0.role == "user" && $0.id < (messageID ?? Int.max) }?.cited ?? []
        ProposalView(card: card, attached: attached, flights: flights,
                     disabled: busy || job != nil || refreshError != nil) {
          try await submit(card, in: cid)
        }
      }
    }
  }
  @ViewBuilder func citations(_ items: [Citation]) -> some View {
    ForEach(Array(items.enumerated()), id: \.offset) { _, c in
      Button((c.what.isEmpty ? c.route : c.what) + "  " + money(c.cents)) {
        guard let id = c.id else { return }
        store.attempt { inspect = try await store.client.get("transactions/\(id)", Entry.self) }
      }.font(.caption).buttonStyle(.bordered)
    }
  }
  var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if checking {
        ProgressView("Checking Ask…")
      } else if let reason {
        retryLine(reason, action: { Task { await checkStatus() } })
      }
      if let refreshError, let cid {
        retryLine(refreshError, action: { open(cid) })
      }
      if draft.trimmed.unicodeScalars.count > 4000 || entries.count > 20 {
        Text("Send up to 4,000 characters and 20 entries at a time.").font(.footnote)
      }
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
        }.disabled(pending || voice.active)
      }
      if ready || !draft.isEmpty || job != nil || voice.active {
        if let issue = voice.issue {
          Text(issue).font(.footnote).foregroundStyle(Color.muted)
        }
        GlassEffectContainer(spacing: 5) {
          VStack(spacing: 8) {
            if voice.active {
              VoiceControls(voice: voice, recorder: recorder)
                .transition(reduce ? .identity : .opacity.combined(with: .offset(y: 8)))
            }
            input
          }
        }.animation(reduce ? nil : .snappy(duration: 0.36), value: voice.active)
      }
    }.padding(.leading, 18).padding(.trailing, 9).padding(.vertical, 8)
      .background(Color.surface, in: RoundedRectangle(cornerRadius: 28))
      .shadow(color: .black.opacity(0.09), radius: 10, y: 3)
      .modifier(AgentRimModifier(active: scenePhase == .active && (running || pending))).padding(14)
  }
  func retryLine(_ text: String, action: @escaping () -> Void) -> some View {
    HStack {
      Text(text).font(.footnote).foregroundStyle(Color.muted)
      Spacer()
      Button("Retry", action: action).buttonStyle(.bordered).disabled(busy)
    }
  }
  var input: some View {
    HStack(alignment: .bottom) {
      TextField(
        "Ask about your money", text: $draft,
        prompt: Text("Ask about your money").foregroundStyle(Color.muted), axis: .vertical
      ).lineLimit(1...5).focused($focused).padding(.vertical, 11).disabled(!ready || pending)
      if let job, job.status == "running" {
        Button("Stop", systemImage: "stop.fill") {
          store.attempt { try await store.client.write("assistant/jobs/\(job.id)/stop") }
        }.buttonStyle(.glassProminent).tint(.red).labelStyle(.iconOnly)
      } else if pending {
        AskWaitingWave().frame(width: 44, height: 44)
          .accessibilityElement().accessibilityLabel("Sending question")
      } else {
        if voice.active {
          Image(systemName: "lock.fill").foregroundStyle(Color.muted)
            .frame(width: 44, height: 44).accessibilityLabel("On-device dictation")
        } else {
          Button {
            voice.start { [draft = $draft] words in
              let prefix = draft.wrappedValue
              let space = prefix.last.map { $0.isWhitespace ? "" : " " } ?? ""
              draft.wrappedValue = prefix + space + words
            }
          } label: {
            Image(systemName: "mic.fill").font(.title3).frame(width: 44, height: 44)
          }
          .glassEffect(.regular.interactive(), in: .circle)
          .glassEffectID("recorder", in: recorder)
          .accessibilityLabel("Dictate question")
          .accessibilityHint("Adds speech to your draft on this iPhone. Review before sending.")
          .disabled(!ready || busy || job != nil || refreshError != nil)
        }
        Button("Send", systemImage: "arrow.up", action: send)
          .labelStyle(.iconOnly).font(.headline).buttonStyle(.glassProminent).disabled(!canSend)
      }
    }
  }
  var conversationList: some View {
    List {
      if updating || loadingHistory || historyError != nil || threadError != nil { historyStatus }
      ForEach(threads) { t in
        threadButton(t).swipeActions(allowsFullSwipe: false) {
          Button("Delete", role: .destructive) {
            let index = threads.firstIndex { $0.id == t.id } ?? 0
            store.commit("Conversation deleted") { forward in
              if forward {
                threads.removeAll { $0.id == t.id }
                if cid == t.id { reset() }
              } else {
                if !threads.contains(where: { $0.id == t.id }) {
                  threads.insert(t, at: min(index, threads.count))
                }
              }
            } save: {
              try await store.client.write("assistant/conversations/" + t.id, "DELETE")
            } reverse: {
              try await store.client.write("assistant/conversations/" + t.id + "/restore")
            }
          }.disabled(busy || loadingHistory || (cid == t.id && running))
        }
      }
    }.overlay {
      if !updating && !loadingHistory && historyError == nil && threadError == nil && threads.isEmpty {
        ContentUnavailableView("No conversations", systemImage: "bubble.left")
      }
    }
  }
  func threadButton(_ t: ThreadInfo) -> some View {
    Button {
      open(t.id)
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(t.title).font(.headline).lineLimit(2)
          Text(t.preview).font(.footnote).foregroundStyle(Color.muted).lineLimit(2)
        }
        Spacer()
        if t.id == cid {
          Label(running ? "Answering" : "Current", systemImage: "checkmark.circle.fill")
            .font(.caption.bold()).foregroundStyle(.tint)
        }
      }.contentShape(Rectangle())
    }.buttonStyle(Press()).disabled(busy || (running && cid != t.id))
  }
  func reset() {
    task?.cancel()
    cid = nil
    messages = []
    job = nil
    history = false
    refreshError = nil
    threadError = nil
    followTail = true
    scrolling = false
  }
  func checkStatus() async {
    guard !checking else { return }
    checking = true
    defer { checking = false }
    do {
      let status = try await store.client.get("assistant/status", AssistantStatus.self)
      ready = status.ready
      reason = ready ? nil : status.reason ?? "Ask isn’t configured on this server."
    } catch {
      ready = false
      reason = "Couldn’t check Ask. " + error.localizedDescription
    }
  }
  func loadThreads() async {
    historyRequest += 1
    let request = historyRequest
    loadingHistory = true
    defer { if historyRequest == request { loadingHistory = false } }
    do {
      let result = try await store.client.get("assistant/conversations", [ThreadInfo].self)
      guard request == historyRequest else { return }
      threads = result
      historyError = nil
    } catch {
      if request == historyRequest && !Task.isCancelled {
        historyError = "Couldn’t refresh conversations. " + error.localizedDescription
      }
    }
  }
  func open(_ id: String) {
    guard !busy else { return }
    if running && id == cid { history = false; return }
    guard !running else { return }
    updating = true
    threadError = nil
    Task {
      defer { updating = false }
      do {
        let conversation = try await fetch(id)
        task?.cancel()
        cid = id
        history = false
        followTail = true
        scrolling = false
        display(conversation)
      } catch {
        if id == cid && !history {
          refreshError = error.localizedDescription
        } else {
          failedThread = id
          threadError = "Couldn’t open conversation. " + error.localizedDescription
        }
      }
    }
  }
  func fetch(_ id: String) async throws -> Conversation {
    try await store.client.get("assistant/conversations/" + id, Conversation.self)
  }
  func display(_ conversation: Conversation) {
    refreshError = nil
    messages = conversation.messages
    job = nil
    if let active = conversation.job { follow(active) }
  }
  func refreshConversation(_ id: String) async {
    do {
      let conversation = try await fetch(id)
      guard id == cid, !Task.isCancelled else { return }
      display(conversation)
    } catch {
      guard id == cid, !Task.isCancelled else { return }
      refreshError = "Couldn’t refresh this chat. " + error.localizedDescription
    }
  }
  func send() {
    guard canSend else { return }
    followTail = true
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
      } catch {
        guard !Task.isCancelled else { return }
        store.notice(error.localizedDescription)
        if (error as? Failure)?.status == 501 { await checkStatus() }
      }
    }
  }
  func follow(_ running: Job) {
    guard let id = cid else { return }
    job = running
    task = Task {
      do {
        try await store.client.follow(running) { update in
          if !Task.isCancelled && id == cid { job = update }
        }
        try Task.checkCancellation()
        await refreshConversation(id)
        await loadThreads()
      } catch {
        guard !Task.isCancelled, id == cid else { return }
        refreshError = "Answer interrupted. " + error.localizedDescription
      }
    }
  }
  func submit(_ card: Proposal, in id: String) async throws -> Int {
    guard !busy, job == nil, id == cid else { throw Failure("Wait for this chat to update.") }
    updating = true
    defer { updating = false }
    let apply = card.state != "applied"
    let body = ["conversation_id": id, "proposal_id": card.id]
    let result: ProposalResult
    do {
      let data = try await store.client.write(apply ? "assistant/apply" : "assistant/undo", "POST", body)
      result = try JSONDecoder().decode(ProposalResult.self, from: data)
    } catch {
      await refreshConversation(id)
      await store.refresh()
      throw error
    }
    // Keep the returned receipt visible even if the follow-up read fails.
    for i in messages.indices {
      if let j = messages[i].proposals.firstIndex(where: { $0.id == card.id }) {
        messages[i].proposals[j] = result.proposal
      }
    }
    let skipped = result.proposal.skipped ?? 0
    let action = apply ? "Applied" : "Undid"
    store.notice("\(action) \(result.count)" + (skipped > 0 ? " · \(skipped) skipped" : ""))
    await refreshConversation(id)
    await store.refresh()
    return result.count
  }
}
struct ProposalView: View {
  let card: Proposal
  let attached: [Citation]
  @Environment(\.accessibilityReduceMotion) private var reduce
  let flights: Flights
  let disabled: Bool
  let submit: @MainActor () async throws -> Int
  @State private var frame = CGRect.zero
  @State private var expanded = false
  @Environment(\.dynamicTypeSize) private var size
  private var applied: Bool { card.state == "applied" }
  private var rows: [Citation] { card.entries ?? [] }
  private var complete: Bool { !rows.isEmpty && rows.count == card.proposed }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if applied {
        receiptHeader
        if expanded {
          receiptDetails
            .transition(reduce ? .identity : .opacity.combined(with: .offset(y: -8)))
        }
      } else {
        if card.state == "undone" {
          Label("Undone", systemImage: "arrow.uturn.backward").font(.subheadline.bold())
        }
        Text(card.title).font(.headline)
        details
        ForEach(0..<(expanded ? rows.count : min(3, rows.count)), id: \.self) { index in
          Divider()
          row(rows[index], at: index)
        }
        if rows.count > 3 {
          Button(expanded ? "Show fewer" : "View all \(rows.count) entries",
                 systemImage: expanded ? "chevron.up" : "chevron.down") {
            withAnimation(reduce ? nil : .snappy) { expanded.toggle() }
          }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }
      }
      if !applied && !complete {
        Text("This preview is incomplete. Ask for a new one before applying.")
          .font(.footnote).foregroundStyle(Color.muted)
      } else if !applied || card.count != 0 {
        LiftConfirmButton(
          title: applied ? "Undo" : "Apply", symbol: applied ? "arrow.uturn.backward" : "checkmark",
          dim: disabled
        ) {
          let applying = !applied
          let count = try await submit()
          if applying && count > 0 { flights.launch(frame, .gain) }
        }.disabled(disabled).onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: { frame = $0 }
      }
    }.surface()
      .onChange(of: card.state) { _, _ in expanded = false }
      .animation(reduce ? nil : .snappy, value: card.state)
  }

  private var receiptHeader: some View {
    let skipped = card.skipped ?? card.skipped_ids?.count ?? 0
    let changed = card.count.map { "\($0) changed" } ?? "Applied"
    let result = skipped > 0 ? "\(changed) · \(skipped) skipped" : changed
    let tint: Color = skipped > 0 ? .orange : .gain
    return Button {
      withAnimation(reduce ? nil : .snappy) { expanded.toggle() }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: skipped > 0 ? "exclamationmark.circle" : "checkmark.seal.fill")
          .font(.title3).foregroundStyle(tint).frame(width: 40, height: 40)
          .glassEffect(.regular.tint(tint.opacity(0.12)), in: .circle)
        VStack(alignment: .leading, spacing: 3) {
          Text(result).font(.subheadline.bold()).foregroundStyle(tint).monospacedDigit()
          Text(card.title).font(.footnote).lineLimit(expanded ? nil : 2)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(Color.muted)
          .rotationEffect(.degrees(expanded ? 180 : 0))
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(Press()).accessibilityValue(expanded ? "Expanded" : "Collapsed")
      .accessibilityHint("Show or hide receipt details")
  }

  @ViewBuilder private var details: some View {
    if !card.summary.isEmpty { Text(card.summary).font(.subheadline) }
    if card.kind == "answer", rows.count > 1, let target = rows.first {
      Text("Name and category for \(rows.count - 1) past \(rows.count == 2 ? "entry" : "entries") · \(target.what) · \(target.category ?? "Unknown category")")
        .font(.footnote).foregroundStyle(Color.muted)
    } else if let detail = card.detail, !detail.isEmpty, (card.skipped ?? 0) == 0 {
      Text(detail).font(.footnote).foregroundStyle(Color.muted)
    }
  }

  private var receiptDetails: some View {
    let receipt = card.receipt
    let untouched = card.untouched(in: attached)
    return VStack(alignment: .leading, spacing: 10) {
      details
      group("Changed", "checkmark.circle", .gain, receipt.changed)
      group("Skipped", "minus.circle", .orange, receipt.skipped)
      if !untouched.isEmpty {
        Label("Untouched by this change · \(untouched.count)", systemImage: "paperclip")
          .font(.subheadline.bold()).foregroundStyle(Color.muted)
        ForEach(untouched.indices, id: \.self) { i in
          Divider()
          row(untouched[i], at: nil)
        }
      }
      if !complete || !receipt.unverified.isEmpty {
        Text("Individual results weren’t confirmed. Showing the available preview.")
          .font(.footnote).foregroundStyle(Color.muted)
        group("Preview", "doc.text", .muted, receipt.unverified)
      }
    }
  }

  @ViewBuilder private func group(_ name: String, _ symbol: String, _ tint: Color, _ indices: [Int]) -> some View {
    if !indices.isEmpty {
      Label("\(name) · \(indices.count)", systemImage: symbol).font(.subheadline.bold()).foregroundStyle(tint)
      ForEach(indices, id: \.self) { index in
        Divider()
        row(rows[index], at: index)
      }
    }
  }

  func row(_ entry: Citation, at index: Int?) -> some View {
    let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return VStack(alignment: .leading, spacing: 4) {
      if let index, card.kind == "answer" && rows.count > 1 {
        Text(index == 0 ? "Bank entry" : "Past entry").foregroundStyle(Color.muted)
      }
      layout {
        Text(entry.what.isEmpty ? entry.category ?? "Transfer" : entry.what)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(money(entry.cents)).monospacedDigit().fixedSize(horizontal: true, vertical: false)
      }.font(.subheadline.weight(.semibold))
      Text([entry.date.map { $0.day.label("MMM d, yyyy") }, entry.category,
            entry.scheduled == true ? "Scheduled" : nil].compactMap { $0 }.joined(separator: " · "))
        .foregroundStyle(Color.muted)
      if !entry.route.isEmpty { Text(entry.route).foregroundStyle(Color.muted) }
    }.font(.footnote).accessibilityElement(children: .combine)
  }
}
