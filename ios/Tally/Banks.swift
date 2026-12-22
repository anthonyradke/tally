import LinkKit
import SwiftUI

struct Ticket: Decodable, Identifiable {
  let link_token: String
  var multi: Bool?
  var id: String { link_token }
}
struct BanksView: View {
  @SwiftUI.Environment(Store.self) var store
  @State private var connection = BankLink()
  @State private var available: Bool?
  @State private var failure: String?
  var body: some View {
    Form {
      if let failure {
        Text(failure)
        Button("Retry") { Task { await load() } }
      } else if available == true {
        Section {
          ActionButton(
            title: "Add Bank", symbol: "plus",
            disabled: connection.busy
          ) { try await connection.begin(nil, store: store, reload: load) }
          if !store.banks.items.isEmpty {
            Button("Sync Now", systemImage: "arrow.clockwise") {
              Task { await store.refreshWithStatus() }
            }.disabled(store.syncing)
          }
        } footer: {
          Text("Connect securely through Plaid. You choose which accounts to track.")
        }
      } else if available == false {
        Text("Bank connections aren’t configured on this server.")
      } else {
        ProgressView("Checking bank connections")
      }
      ForEach(store.banks.items) { item in
        Section(item.institution ?? "Bank") {
          if let issue = item.error {
            Label(issue, systemImage: "exclamationmark.triangle").font(.subheadline)
          }
          if let stamp = item.synced_at, let date = ISO8601DateFormatter().date(from: stamp) {
            LabeledContent("Last successful sync", value: date.formatted())
          } else {
            Text("No successful sync recorded").foregroundStyle(Color.muted)
          }
          ForEach(item.accounts) { a in Mapper(account: a, institution: item.institution) }
          Button("Relink") {
            store.attempt { try await connection.begin(item.id, store: store, reload: load) }
          }
          Text("Disconnecting keeps existing transactions in Tally.").font(.footnote)
            .foregroundStyle(Color.muted)
          HoldToDelete(title: "Disconnect") {
            store.attempt {
              try await store.client.write("bank/items/\(item.id)", "DELETE")
              await store.refresh()
              await load()
            }
          }
        }
      }
    }.disabled(connection.busy)
      .overlay(alignment: .top) { SyncPill() }.navigationTitle("Connected Banks")
      .toolbar { if store.panel?.id == "banks" { Close() } }
      .task { await load() }
      .fullScreenCover(item: $connection.link) { session in
        session.sheet().interactiveDismissDisabled()
      }
  }
  func load() async {
    failure = nil
    do {
      available = try await store.client.get("setup", Banks.self).linking != false
    } catch let e as Failure where e.status == 404 { available = false } catch {
      failure = error.localizedDescription
    }
  }
}
@MainActor @Observable final class BankLink {
  var link: PlaidLinkSession?
  var repairing: Int?
  var busy = false
  private var reload: (() async -> Void)?
  private weak var store: Store?
  func begin(_ item: Int?, store: Store, reload: @escaping () async -> Void) async throws {
    guard !busy else { return }
    busy = true
    defer { if link == nil { busy = false } }
    self.store = store
    repairing = item
    let body: [String: Any] = item.map { ["item_id": $0] } ?? [:]
    let ticket = try await store.client.decode(
      store.client.request("bank/link-token", "POST", body: body), Ticket.self)
    let config = LinkTokenConfiguration(
      token: ticket.link_token,
      onSuccess: { [weak self] success in
        let token = success.publicToken
        Task { @MainActor in self?.complete(ticket, token: token, failed: false) }
      },
      onExit: { [weak self] exit in
        let failed = exit.error != nil
        Task { @MainActor in self?.complete(ticket, token: nil, failed: failed) }
      }, onEvent: nil, onLoad: nil)
    link = try Plaid.createPlaidLinkSession(configuration: config)
    self.reload = reload
  }
  func complete(_ ticket: Ticket, token: String?, failed: Bool) {
    guard link != nil, let store else { return }
    link = nil
    store.attempt { [self] in
      defer {
        busy = false
        reload = nil
      }
      do {
        try await exchange(ticket, token: token, failed: failed, store: store)
      } catch {
        await store.refresh()
        await reload?()
        throw error
      }
      await store.refresh()
      await reload?()
    }
  }

  private func exchange(_ ticket: Ticket, token: String?, failed: Bool, store: Store) async throws {
    if let repairing, token != nil {
      try await store.client.write("bank/sync", query: ["repaired": String(repairing)])
    } else if ticket.multi == true {
      try await store.client.write("bank/connect", "POST", ["link_token": ticket.link_token])
    } else if let token {
      try await store.client.write("bank/connect", "POST", ["public_token": token])
    } else if failed {
      throw Failure("Plaid couldn’t finish this connection.")
    }
  }
}

private struct Mapper: View {
  @SwiftUI.Environment(Store.self) var store
  let account: BankAccount
  var institution: String?
  @State private var choosing = false

  var body: some View {
    let full = store.banks.items.flatMap(\.accounts).first { $0.id == account.id } ?? account
    let label = [institution ?? account.institution, full.name, full.mask.map { "•• " + $0 }]
      .compactMap { $0 }.joined(separator: " · ")
    Button {
      choosing = true
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 5) {
          Text(label).font(.headline).foregroundStyle(.primary)
          Text(store.ledger.account(full.tally_account_id)?.name ?? "Choose account")
            .font(.subheadline)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }
    .sheet(isPresented: $choosing) {
      NavigationStack { MappingForm(account: full, label: label) }.feedback()
    }
  }
}

private struct MappingForm: View {
  struct Preview: Decodable {
    let since: String?
    let affected, linked: Int
    let version: String
  }
  @SwiftUI.Environment(Store.self) var store
  @SwiftUI.Environment(\.dismiss) private var dismiss
  let account: BankAccount
  let label: String
  @State private var name = ""
  @State private var preview: Preview?
  @State private var destination = ""
  @State private var busy = false
  @State private var changes: [String: Any] = [:]

  private var choices: [Account] {
    let claimed = Set(store.banks.items.flatMap(\.accounts).compactMap(\.tally_account_id))
    return store.ledger.accounts.filter {
      $0.active && !claimed.contains($0.id) && account.kinds?.contains($0.kind) == true
    }
  }

  var body: some View {
    Form {
      Section {
        Text(label).font(.headline)
        if let current = store.ledger.account(account.tally_account_id) {
          LabeledContent("Linked to", value: current.name)
          LabeledContent("History", value: account.since ?? "All available")
        }
      }
      if let preview {
        Section("Review changes") {
          LabeledContent("New setting", value: destination)
          LabeledContent("History", value: preview.since ?? "All available")
          LabeledContent("Affected bank rows", value: String(preview.affected))
          if preview.linked > 0 {
            Text("\(preview.linked) bank rows are already linked. This account can’t be reassigned.")
          } else {
            Button("Confirm change") { apply(preview) }
          }
          Button("Go back") { self.preview = nil }
        }
      } else {
        if !choices.isEmpty {
          Section("Link to an existing account") {
            ForEach(choices) { a in
              Button(a.name) { check(["tally_account_id": a.id], a.name) }
            }
          }
        }
        if account.tally_account_id == nil, let kind = account.kinds?.first {
          Section("New \(kind) account") {
            TextField("Account name", text: $name)
            Button("Create and link") {
              check(["create": true, "name": name.trimmed], "Create " + name.trimmed)
            }.disabled(name.trimmed.isEmpty)
          }
        }
        Button("Don’t track") { check(["tally_account_id": NSNull()], "Don’t track") }
      }
    }
    .disabled(busy).interactiveDismissDisabled(busy)
    .navigationTitle("Link account").navigationBarTitleDisplayMode(.inline)
    .toolbar { if !busy { Close() } }
    .onAppear {
      if name.isEmpty { name = account.suggested ?? account.name }
    }
  }

  func check(_ fields: [String: Any], _ target: String) {
    guard !busy else { return }
    busy = true
    store.attempt {
      defer { busy = false }
      var body = fields
      body["preview"] = true
      let result = try await store.client.decode(
        store.client.request("bank/accounts/\(account.id)", "PUT", body: body), Preview.self)
      destination = target
      changes = fields
      preview = result
    }
  }

  func apply(_ plan: Preview) {
    guard !busy, plan.linked == 0 else { return }
    busy = true
    store.attempt {
      defer { busy = false }
      changes["version"] = plan.version
      do {
        try await store.client.write("bank/accounts/\(account.id)", "PUT", changes)
      } catch {
        preview = nil
        await store.refresh()
        throw error
      }
      await store.refresh()
      dismiss()
    }
  }
}

struct ReviewGroup: Identifiable, Decodable {
  let group_key: String
  let rows: [BankRow]
  let total_cents: Int
  var suggested_what: String?
  var suggested_category_id: Int?
  var id: String { group_key }
  init(single: BankRow) {
    group_key = "row:\(single.id)"
    rows = [single]
    total_cents = abs(single.amount)
  }
}

private extension BankRow {
  func accountLabel(_ ledger: Ledger) -> String {
    [institution, ledger.account(account_id)?.name, mask.map { "•• " + $0 }]
      .compactMap { $0 }.joined(separator: " · ")
  }
  @MainActor func amountLabel(_ ledger: Ledger, size: CGFloat) -> some View {
    let transfer = ledger.category(guess?.category_id ?? category_id)?.flow == 2
    let income = ledger.category(category_id)?.flow == 1
    let value = transfer ? abs(amount) : (guess == nil && income ? amount : -amount)
    return HStack(spacing: 4) {
      if transfer {
        Image(systemName: "arrow.left.arrow.right").font(.caption2)
          .accessibilityLabel("Transfer")
      }
      Amount(value: value, size: size, plus: !transfer)
    }
  }
  var needsReview: Bool {
    eligible != true || guess?.unclear != nil || guess?.category_id == nil
  }
}

private struct ReviewReceipt: Codable, Identifiable {
  let id: String
  let title: String
  var date = Date.now
}

private enum Filing: String, CaseIterable {
  case once = "Just this selection"
  case suggest = "Suggest next time"
  case auto = "Automatically file future matches"
}

@MainActor @Observable private final class ReviewActions {
  private static let file = "checkin-undo.json"
  var history: [ReviewReceipt] = []
  var latest: ReviewReceipt?
  var result: String?

  func load(_ store: Store) {
    do {
      history = try store.disk.read(Self.file, as: [ReviewReceipt].self) ?? []
    } catch {
      store.notice("Can’t read your Check-In history.")
    }
  }

  private func persist(_ store: Store) {
    do { try store.disk.write(history, to: Self.file) }
    catch { store.notice("Couldn’t save your Undo history on this device.") }
  }

  func undo(_ receipt: ReviewReceipt, store: Store) {
    struct Reverted: Decodable { let count: Int }
    guard !store.reviewBusy else { return }
    store.reviewBusy = true
    store.attempt { [self] in
      defer { store.reviewBusy = false }
      let restored = try await store.client.decode(
        store.client.request("bank/inbox/undo", "POST", body: ["operation_id": receipt.id]),
        Reverted.self)
      history.removeAll { $0.id == receipt.id }
      persist(store)
      latest = nil
      result = "Undone · \(restored.count) back in Check-In"
      await store.refresh()
    }
  }

  // Keep the whole queue locked through refresh. One transfer can claim two waiting rows.
  private func submit(
    _ store: Store, rows: [BankRow], path: String, fields: [String: Any], skip: Bool = false,
    all: Bool = false
  ) {
    struct Applied: Decodable {
      let operation_id: String?
      let added, skipped, count, rule_id: Int?
    }
    guard !store.reviewBusy, !rows.isEmpty else { return }
    let current = Dictionary(store.inbox.map { ($0.id, $0.version ?? "") }, uniquingKeysWith: { _, _ in "" })
    var versions: [String: String] = [:]
    for row in rows {
      guard let version = row.version, !version.isEmpty, current[row.id] == version else {
        store.notice("Check-In changed. Refresh and review again.")
        return
      }
      versions[String(row.id)] = version
    }
    var body = fields
    var query: [String: String] = [:]
    if all || path == "batch" {
      body["ids"] = rows.map(\.id)
      body["versions"] = versions
    } else if skip {
      query["version"] = rows[0].version
    } else {
      body["version"] = rows[0].version
    }
    store.reviewBusy = true
    store.attempt { [self] in
      defer { store.reviewBusy = false }
      do {
        let applied = try await store.client.decode(
          store.client.request("bank/inbox/" + path, "POST", query: query, body: body), Applied.self)
        guard applied.operation_id != nil || (all && applied.added == 0) else {
          throw Failure("No Undo receipt returned. Check your ledger before trying again.")
        }
        let count = applied.count ?? 1
        var title = (skip ? "Skipped " : "Added ") + String(count)
        if all {
          title = "Added \(applied.added ?? 0) · Skipped \(applied.skipped ?? 0)"
        } else {
          title += " · " + ((fields["what"] as? String) ?? rows[0].name)
          if applied.rule_id != nil {
            title += fields["auto_file"] as? Bool == true ? " · Auto-file on" : " · Suggestion saved"
          }
          if let past = fields["past_ids"] as? [Int] { title += " · Updated \(past.count) past" }
        }
        latest = nil
        result = title
        if let id = applied.operation_id {
          let receipt = ReviewReceipt(id: id, title: title)
          history = [receipt] + Array(history.prefix(19))
          persist(store)
          latest = receipt
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      } catch {
        await store.refresh()
        throw error
      }
      await store.refresh()
    }
  }

  func decide(_ row: BankRow, store: Store, skip: Bool = false, fields: [String: Any] = [:]) {
    submit(store, rows: [row], path: "\(row.id)/" + (skip ? "ignore" : "accept"),
           fields: fields, skip: skip)
  }

  func addAll(_ rows: [BankRow], store: Store) {
    submit(store, rows: rows, path: "accept", fields: [:], all: true)
  }

  func batch(
    _ rows: [BankRow], store: Store, add: Bool, reviewed: Bool,
    name: String, category: Int, filing: Filing
  ) {
    guard reviewed || !rows.contains(where: \.needsReview) else { return }
    var fields: [String: Any] = ["action": add ? "add" : "skip", "reviewed": reviewed]
    if add {
      fields["what"] = name
      fields["category_id"] = category
      fields["save_rule"] = filing != .once
      fields["auto_file"] = filing == .auto
    }
    submit(store, rows: rows, path: "batch", fields: fields, skip: !add)
  }
}

struct CheckIn: View {
  @SwiftUI.Environment(Store.self) var store
  @SwiftUI.Environment(\.accessibilityReduceMotion) var reduce
  @SwiftUI.Environment(\.accessibilityVoiceOverEnabled) var voiceOver
  var accountID: Int?
  var rowIDs: Set<Int>?
  @State private var chat = false
  @State private var assistant: AssistantStatus?
  @State private var list = false
  @State private var editing: BankRow?
  @State private var actions = ReviewActions()
  @State private var showingHistory = false
  @State private var attemptedLoad = false

  init(accountID: Int? = nil, rowIDs: Set<Int>? = nil) {
    self.accountID = accountID
    self.rowIDs = rowIDs
  }

  private var filtered: Bool { accountID != nil || rowIDs != nil }
  private var rows: [BankRow] {
    store.inbox.filter {
      (accountID == nil || $0.account_id == accountID) && (rowIDs?.contains($0.id) ?? true)
    }
  }
  private var ask: [BankAccount] { filtered ? [] : store.banks.ask ?? [] }
  private var issue: String? {
    if let error = store.reviewError { return error }
    if store.offline { return "Offline. Reconnect to check for waiting entries." }
    if attemptedLoad && !store.reviewLoaded { return "Bank activity couldn’t be loaded." }
    if store.reviewLoaded && (store.banks.waiting ?? 0) > store.inbox.count {
      return "Some waiting entries couldn’t be loaded."
    }
    return nil
  }
  private var ready: Bool { issue == nil && store.reviewLoaded && !store.reviewBusy }

  var body: some View {
    Group {
      if let issue {
        ContentUnavailableView {
          Label("Check-In unavailable", systemImage: "exclamationmark.triangle")
        } description: {
          Text(issue)
          if !rows.isEmpty || !ask.isEmpty { Text("Last known · " + counts) }
        } actions: {
          Button("Retry") { Task { await store.refresh() } }
        }
      } else if !store.reviewLoaded {
        ProgressView("Loading Check-In")
      } else if filtered || list {
        reviews
      } else if store.reviewCount == 0 {
        VStack(spacing: 24) {
          MilestoneBadgeStack(symbol: "checkmark", celebrate: !reduce)
          Text("All Caught Up!").font(.largeTitle.bold())
          Text("Spending this month").foregroundStyle(.secondary)
          Amount(value: store.ledger.current?.spent ?? 0, size: 50)
          if !store.recent.isEmpty { Button("Recently added") { list = true }.buttonStyle(.glass) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(MilestoneBadgeStack.backdrop).environment(\.colorScheme, .dark)
      } else {
        cards
      }
    }
    .disabled(store.reviewBusy)
    .safeAreaInset(edge: .bottom) { confirmation }
    .environment(actions)
    .navigationTitle(store.ledger.account(accountID)?.name ?? "Bank Check-In")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if store.panel?.id == "check" { Close() }
      ToolbarItemGroup(placement: .topBarTrailing) {
        if !actions.history.isEmpty {
          Button("Undo history", systemImage: "clock.arrow.circlepath") { showingHistory = true }
        }
        if !filtered {
          Button(list ? "Cards" : "List", systemImage: list ? "square.stack" : "list.bullet") {
            list.toggle()
          }
        }
      }
    }
    .sheet(item: $editing) { row in
      NavigationStack {
        Form { Review(row: row, open: true) }.disabled(!ready)
          .navigationTitle("Review").toolbar { Close() }
      }.environment(actions).feedback()
    }
    .onChange(of: store.inbox.map(\.version)) {
      if let editing, !store.inbox.contains(where: {
        $0.id == editing.id && $0.version == editing.version
      }) { self.editing = nil }
    }
    .sheet(isPresented: $showingHistory) {
      NavigationStack {
        List(actions.history) { receipt in
          VStack(alignment: .leading) {
            Text(receipt.title).font(.headline)
            Text(receipt.date.formatted()).font(.caption).foregroundStyle(Color.muted)
            Button("Undo") {
              showingHistory = false
              actions.undo(receipt, store: store)
            }.buttonStyle(.bordered).disabled(!ready)
          }
        }.navigationTitle("Check-In history").toolbar { Close() }
      }.feedback()
    }
    .sheet(isPresented: $chat) {
      NavigationStack { Ask(entries: [], prompt: "Help me catch up on my check-in.") }.feedback()
    }
    .refreshable { await refresh() }
    .onChange(of: voiceOver, initial: true) { if voiceOver { list = true } }
    .task {
      actions.load(store)
      if !store.reviewLoaded && !store.reviewBusy { await store.refresh() }
      attemptedLoad = true
      if !filtered { assistant = try? await store.client.get("assistant/status", AssistantStatus.self) }
    }
  }

  private func refresh() async {
    if !store.reviewBusy { await store.refreshWithStatus() }
  }

  private var counts: String {
    "\(rows.count) waiting · \(ask.count) new \(ask.count == 1 ? "account" : "accounts")"
  }

  @ViewBuilder private var confirmation: some View {
    if store.reviewBusy {
      ProgressView("Updating Check-In").padding().frame(maxWidth: .infinity).background(.bar)
    } else if let title = actions.result {
      HStack {
        Text(title).font(.subheadline.weight(.medium))
        Spacer()
        if let receipt = actions.latest {
          Button("Undo") { actions.undo(receipt, store: store) }.bold().disabled(!ready)
        }
        Button("Dismiss", systemImage: "xmark") {
          actions.result = nil
        }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
      }.padding(.horizontal).background(.bar)
    }
  }

  private var cards: some View {
    ScrollView {
      VStack(spacing: 22) {
        Text(counts).font(.subheadline.bold()).monospacedDigit()
        let deck = store.deck
        if let group = deck.first, !group.rows.isEmpty {
          SwipeReview(group: group) { editing = group.rows.first }
            .background {
              if deck.count > 1 {
                RoundedRectangle(cornerRadius: 30).fill(Color.surface)
                  .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(Color.hairline))
                  .scaleEffect(0.94, anchor: .bottom).offset(y: 10)
              }
            }
            .padding(.bottom, deck.count > 1 ? 10 : 0)
            .id(group.rows.map { $0.version ?? String($0.id) })
            .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
        }
        ForEach(ask) { Mapper(account: $0) }
        catchUp
        if !store.recent.isEmpty { Button("Recently added") { list = true } }
      }.padding(20)
        .animation(reduce ? nil : .snappy(duration: 0.28), value: store.inbox.map(\.id))
    }.screen()
  }

  @ViewBuilder private var catchUp: some View {
    if !filtered && assistant?.ready == true && !store.inbox.isEmpty {
      Button { chat = true } label: {
        Label("Catch Up in Ask", systemImage: "bubble.left.and.text.bubble.right")
          .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
          .background(Color.surface, in: Capsule())
      }.buttonStyle(Press())
    }
  }

  private var reviews: some View {
    let clear = Array(rows.lazy.filter { !$0.needsReview && $0.version != nil }.prefix(500))
    return List {
      if !filtered {
        Section {
          Text(counts).font(.subheadline.bold())
          catchUp
        }
      }
      if !clear.isEmpty {
        Button("Add all \(clear.count) ready rows") { actions.addAll(clear, store: store) }
      }
      if !ask.isEmpty {
        Section("New Accounts") { ForEach(ask) { Mapper(account: $0) } }
      }
      Section("Waiting") {
        if rows.isEmpty { Text("No waiting entries").foregroundStyle(Color.muted) }
        ForEach(rows) { row in Review(row: row).id(row.version ?? String(row.id)) }
      }
      if !filtered && !store.recent.isEmpty {
        Section("Recently Added Automatically") {
          ForEach(store.recent) { row in
            HStack {
              Text(row.name)
              Spacer()
              row.amountLabel(store.ledger, size: 16)
            }
            .swipeActions {
              Button("Remove", role: .destructive) {
                store.attempt {
                  if let id = row.txn_id {
                    let e = try await store.client.get("transactions/\(id)", Entry.self)
                    store.delete(e, auto: row)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

private struct SwipeReview: View {
  @SwiftUI.Environment(Store.self) var store
  @SwiftUI.Environment(ReviewActions.self) var actions
  @SwiftUI.Environment(\.accessibilityReduceMotion) var reduce
  let group: ReviewGroup
  var edit: () -> Void
  @State private var name = ""
  @State private var selected = 0
  @State private var filing = Filing.once
  @State private var excluded: Set<Int> = []
  @State private var inspecting = false
  @State private var reviewed = false
  @State private var confirmingRule = false
  @State private var initialized = false
  @GestureState private var dx: CGFloat = 0

  var row: BankRow { group.rows[0] }
  var multiple: Bool { group.rows.count > 1 }
  var included: [BankRow] { group.rows.filter { !excluded.contains($0.id) } }
  var uncertain: Bool { included.contains(where: \.needsReview) }
  var category: Category? { store.ledger.category(multiple ? selected : row.guess?.category_id) }
  var needsReview: Bool { multiple ? uncertain && !reviewed : row.needsReview }
  var addLabel: String {
    if needsReview { return "Review" }
    return multiple ? "Add \(included.count)" : "Add"
  }
  var skipLabel: String {
    if multiple && needsReview { return "Review" }
    return multiple ? "Skip \(included.count)" : "Skip"
  }

  func decide(_ add: Bool) {
    if multiple {
      if included.isEmpty || needsReview {
        inspecting = true
        return
      }
      if add && (category == nil || name.trimmed.isEmpty) {
        store.notice("Choose a category and a name first.")
        return
      }
      if add && filing != .once { confirmingRule = true } else { submitGroup(add) }
    } else if add && needsReview {
      edit()
    } else {
      actions.decide(row, store: store, skip: !add)
    }
  }

  private func submitGroup(_ add: Bool) {
    actions.batch(included, store: store, add: add, reviewed: reviewed,
                  name: name.trimmed, category: selected, filing: filing)
  }

  var body: some View {
    VStack(spacing: 14) {
      VStack(spacing: 10) {
        Logo(name: row.name, category: category, size: 60)
        if multiple {
          Text(row.amount > 0 ? "Charges" : "Credits").font(.subheadline.bold())
          Amount(value: included.reduce(0) { $0 - $1.amount }, size: 40, plus: true)
        } else {
          Text(row.name).font(.title2.bold()).multilineTextAlignment(.center)
          Text(row.date.day.label("MMM d, yyyy") + " · " + row.accountLabel(store.ledger))
            .font(.subheadline).foregroundStyle(Color.muted).multilineTextAlignment(.center)
          row.amountLabel(store.ledger, size: 44)
          if category?.flow == 2 {
            let from = store.ledger.account(row.guess?.from_id)?.name ?? "Choose source"
            let to = store.ledger.account(row.guess?.to_id)?.name ?? "Choose destination"
            Text(from + " → " + to).font(.subheadline)
          }
          if row.opening == true { Text("Included in the opening balance").font(.footnote) }
          if let issue = row.guess?.unclear {
            Text(issue.question).font(.subheadline).multilineTextAlignment(.center)
          }
        }
      }.frame(maxWidth: .infinity).contentShape(Rectangle()).simultaneousGesture(swipe)
      if multiple {
        controls
      } else {
        Button(action: edit) {
          Label(category?.name ?? "Choose category", systemImage: "pencil")
        }.buttonStyle(.bordered).controlSize(.large)
      }
      if multiple && needsReview {
        Button("Review \(included.count) before adding or skipping") { inspecting = true }
          .buttonStyle(.borderedProminent).controlSize(.large)
      } else {
        HStack(spacing: 12) {
          Button { decide(false) } label: {
            Text(skipLabel).frame(maxWidth: .infinity, minHeight: 48)
              .background(Color.elevated, in: Capsule())
          }
          Button { decide(true) } label: {
            Text(addLabel).frame(maxWidth: .infinity, minHeight: 48)
              .foregroundStyle(Color.adaptive(0xffffff, 0x062A1E))
              .background(Color.gain, in: Capsule())
          }
        }.font(.headline).buttonStyle(Press()).disabled(included.isEmpty)
      }
    }.padding(20).frame(maxWidth: .infinity, minHeight: 340)
      .background {
        RoundedRectangle(cornerRadius: 30).fill(Color.surface)
          .overlay(
            LinearGradient(
              colors: [(category?.pigment.color ?? .ocean).opacity(0.18), .clear],
              startPoint: .topLeading, endPoint: .center
            ).clipShape(RoundedRectangle(cornerRadius: 30))
          )
          .brushed(0.18).shadow(color: .black.opacity(0.19), radius: 14, y: 9)
      }
      .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(Color.hairline))
      .overlay(alignment: dx > 0 ? .topLeading : .topTrailing) {
        Text(dx > 0 ? addLabel : skipLabel).font(.title2.bold())
          .padding(9).background(Color.surface, in: RoundedRectangle(cornerRadius: 8))
          .accessibilityHidden(true).padding(20).opacity(min(1, abs(dx) / 70))
          .allowsHitTesting(false)
      }
      .rotation3DEffect(.degrees(reduce ? 0 : dx / 11), axis: (x: 0.16, y: 1, z: 0.7))
      .offset(x: reduce ? 0 : dx * 0.77)
      .onAppear {
        guard !initialized else { return }
        initialized = true
        name = group.suggested_what ?? row.name
        if let cat = store.ledger.category(group.suggested_category_id), cat.active,
          cat.flow == 0 || (cat.flow == 1 && row.amount < 0)
        { selected = cat.id }
      }
      .sheet(isPresented: $inspecting) { details }
      .confirmationDialog(filing.rawValue + "?", isPresented: $confirmingRule, titleVisibility: .visible) {
        Button("Add \(included.count) and save rule") { submitGroup(true) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("This applies to \(row.merchant ?? row.raw) on every account and replaces any existing rule for the same merchant and scope.")
      }
      .accessibilityIdentifier("reviewCard")
  }

  @ViewBuilder private var controls: some View {
    Button { inspecting = true } label: {
      Label("\(included.count) of \(group.rows.count) selected", systemImage: "list.bullet")
        .font(.subheadline.bold()).frame(minHeight: 44).padding(.horizontal, 14)
        .background(Color.elevated, in: Capsule())
    }
    TextField("Merchant name", text: $name).font(.title2.bold())
      .multilineTextAlignment(.center).submitLabel(.done)
    let accounts = Set(included.compactMap(\.account_id))
    if let first = included.first {
      Text(accounts.count > 1 ? "Across \(accounts.count) accounts" : first.accountLabel(store.ledger))
        .font(.subheadline).foregroundStyle(Color.muted)
    }
    ReviewCategory(selection: $selected, charge: row.amount > 0, grouped: true)
    Picker("Future matches", selection: $filing) {
      ForEach(Filing.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
    }.pickerStyle(.menu)
    if filing != .once {
      let merchant = row.merchant ?? row.raw
      let effect = filing == .auto ? "Auto-file" : "Suggest"
      Text("\(effect) “\(name.trimmed)” in \(category?.name ?? "choose category") for \(merchant) on any account.")
        .font(.footnote).multilineTextAlignment(.center)
    }
  }

  private var details: some View {
    NavigationStack {
      List(group.rows) { item in
        Toggle(isOn: Binding(
          get: { !excluded.contains(item.id) },
          set: { on in
            if on { excluded.remove(item.id) } else { excluded.insert(item.id) }
            reviewed = false
          })
        ) {
          VStack(alignment: .leading, spacing: 6) {
            Text(item.date.day.label("MMM d, yyyy") + " · " + money(-item.amount, plus: true))
              .font(.headline.monospacedDigit())
            Text(item.accountLabel(store.ledger)).font(.subheadline)
            Text(item.raw).font(.footnote).foregroundStyle(Color.muted)
            if item.opening == true { Text("Included in the opening balance").font(.footnote) }
            if let issue = item.guess?.unclear {
              Text(issue.question).font(.subheadline.bold())
              Text(issue.reason).font(.footnote)
            }
          }.padding(.vertical, 6)
        }
      }
      .navigationTitle("Review \(group.rows.count) rows").navigationBarTitleDisplayMode(.inline)
      .toolbar { Close() }
      .safeAreaInset(edge: .bottom) {
        Button(uncertain ? "I reviewed \(included.count) selected rows" : "Keep \(included.count) selected") {
          reviewed = true
          inspecting = false
        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(included.isEmpty)
          .padding().frame(maxWidth: .infinity).background(.bar)
      }
    }
  }

  private var swipe: some Gesture {
    DragGesture(minimumDistance: 18).updating($dx) { v, s, tx in
      if abs(v.translation.width) > abs(v.translation.height) {
        tx.animation = .interactiveSpring
        s = v.translation.width
      }
    }.onEnded { v in
      let x = v.translation.width
      if abs(x) > abs(v.translation.height)
        && (abs(x) > 84 || (abs(x) > 34 && abs(v.predictedEndTranslation.width) > 155))
      { decide(x > 0) }
    }
  }
}

private struct ReviewCategory: View {
  @SwiftUI.Environment(Store.self) var store
  @Binding var selection: Int
  let charge: Bool
  var grouped = false
  var body: some View {
    let category = store.ledger.category(selection)
    Menu {
      ForEach(store.ledger.categories.filter {
        $0.active && ($0.flow == 0 || ($0.flow == 1 && !charge) || ($0.flow == 2 && !grouped))
      }) { c in
        let label = !charge && c.flow == 0 ? c.name + " · Refund" : c.name
        Button(label, systemImage: selection == c.id ? "checkmark" : c.symbol) { selection = c.id }
      }
    } label: {
      HStack {
        Badge(category: category, size: 28)
        Text(category?.name ?? "Choose category")
        Image(systemName: "chevron.down").font(.caption)
      }.frame(minHeight: 44).padding(.horizontal, 12).background(Color.elevated, in: Capsule())
    }
  }
}

private struct Review: View {
  @SwiftUI.Environment(Store.self) var store
  @SwiftUI.Environment(ReviewActions.self) var actions
  let row: BankRow
  @State var name: String
  @State var note = ""
  @State var category: Int
  @State var other: Int
  @State var all = false
  @State var expanded: Bool
  init(row: BankRow, open: Bool = false) {
    self.row = row
    _name = State(initialValue: row.name)
    _category = State(initialValue: row.guess?.category_id ?? 0)
    let opposite = row.amount > 0 ? row.guess?.to_id : row.guess?.from_id
    _other = State(initialValue: opposite == row.account_id ? 0 : opposite ?? 0)
    _expanded = State(initialValue: open || row.needsReview)
  }

  private var changed: [String] {
    var fields: [String] = []
    if name.trimmed != row.guess?.what { fields.append("name") }
    if category != row.guess?.category_id { fields.append("category") }
    return fields
  }

  var body: some View {
    let cat = store.ledger.category(category)
    DisclosureGroup(isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 12) {
        if let q = row.guess?.unclear {
          Text(q.question).font(.headline)
          Text(q.reason).font(.subheadline).foregroundStyle(Color.muted)
        }
        Text(row.raw).font(.caption)
        if row.opening == true {
          Text("Already in the opening balance. Adding this adjusts the opening amount to avoid counting it twice.")
            .font(.footnote).foregroundStyle(Color.muted)
        }
        TextField("Name", text: $name)
        TextField("Note", text: $note)
        ReviewCategory(selection: $category, charge: row.amount > 0)
        if cat?.flow == 2 {
          LabeledContent(row.amount > 0 ? "From" : "To", value: row.accountLabel(store.ledger))
          Picker(row.amount > 0 ? "To" : "From", selection: $other) {
            Text("Choose account").tag(0)
            ForEach(store.ledger.accounts.filter { $0.active && $0.id != row.account_id }) { a in
              Text(a.name).tag(a.id)
            }
          }
          if row.guess?.pair_id != nil {
            Text("A matching bank row may also be filed.").font(.footnote)
          }
        } else if cat?.flow == 0 && row.amount < 0 {
          Text("Refund to " + row.accountLabel(store.ledger)).font(.footnote)
        }
        if let same = row.same, same.count > 0, !changed.isEmpty {
          Toggle("Update \(changed.joined(separator: " and ")) on \(same.count) past entries", isOn: $all)
        }
        HStack {
          Button("Skip") { actions.decide(row, store: store, skip: true) }.buttonStyle(.bordered)
          Spacer()
          Button("Add", action: add).buttonStyle(.borderedProminent)
        }.controlSize(.large)
      }.padding(.vertical, 8)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(row.name).lineLimit(2)
          Spacer()
          row.amountLabel(store.ledger, size: 16)
        }
        Text(row.date.day.label("MMM d, yyyy") + " · " + row.accountLabel(store.ledger))
          .font(.caption).foregroundStyle(Color.muted)
      }
    }
    .onChange(of: changed) { all = false }
    .swipeActions(edge: .leading, allowsFullSwipe: false) {
      Button("Review", systemImage: "pencil") { expanded = true }
    }
    .swipeActions {
      Button("Skip", systemImage: "forward") {
        actions.decide(row, store: store, skip: true)
      }.tint(.orange)
    }
  }

  func add() {
    guard let cat = store.ledger.category(category), cat.active, !name.trimmed.isEmpty,
      let account = row.account_id, !(cat.flow == 1 && row.amount > 0)
    else {
      store.notice("Enter a name and choose a valid category.")
      return
    }
    var fields: [String: Any] = [:]
    if name.trimmed != row.guess?.what { fields["what"] = name.trimmed }
    if category != row.guess?.category_id { fields["category_id"] = category }
    if !note.trimmed.isEmpty { fields["note"] = note.trimmed }
    if cat.flow == 2 {
      let outgoing = row.amount > 0
      if other == account || (other == 0 && (!outgoing || cat.type == "Transfer")) {
        store.notice("Choose the other account for this transfer.")
        return
      }
      let opposite = other == 0 ? nil : other
      fields["from_id"] = (outgoing ? Optional(account) : opposite) as Any
      fields["to_id"] = (outgoing ? opposite : Optional(account)) as Any
    }
    if all, !changed.isEmpty, let same = row.same { fields["past_ids"] = same.ids }
    actions.decide(row, store: store, fields: fields)
  }
}
