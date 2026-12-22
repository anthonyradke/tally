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
  @State private var available = true
  var body: some View {
    Form {
      if available {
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
      } else {
        Text("Bank connections aren’t configured on this server.")
      }
      ForEach(store.banks.items) { item in
        Section(item.institution ?? "Bank") {
          if let issue = item.error { Text(issue).foregroundStyle(Color.muted) }
          ForEach(item.accounts) { a in Mapper(account: a) }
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
    }.overlay(alignment: .top) { SyncPill() }.navigationTitle("Connected Banks")
      .toolbar { if store.panel?.id == "banks" { Close() } }
      .task { await load() }
      .fullScreenCover(item: $connection.link) { session in
        session.sheet().interactiveDismissDisabled()
      }
  }
  func load() async {
    do {
      available = try await store.client.get("setup", Banks.self).linking != false
    } catch let e as Failure where e.status == 404 { available = false } catch {
      store.notice(error.localizedDescription)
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
    busy = true
    store.attempt { [self] in
      defer {
        busy = false
        reload = nil
      }
      if let repairing, token != nil {
        try await store.client.write("bank/sync", query: ["repaired": String(repairing)])
      } else if ticket.multi == true {
        try await store.client.write("bank/connect", "POST", ["link_token": ticket.link_token])
      } else if let token {
        try await store.client.write("bank/connect", "POST", ["public_token": token])
      } else if failed {
        throw Failure("Plaid couldn’t finish this connection.")
      }
      await store.refresh()
      await reload?()
    }
  }
}
struct Mapper: View {
  @SwiftUI.Environment(Store.self) var store
  let account: BankAccount
  var body: some View {
    Menu {
      Button("Don’t track") { map(nil) }
      ForEach(store.ledger.accounts.filter(\.active)) { a in Button(a.name) { map(a.id) } }
    } label: {
      LabeledContent(
        account.name,
        value: store.ledger.account(account.tally_account_id)?.name ?? "Choose account")
    }
  }
  func map(_ id: Int?) {
    store.attempt {
      try await store.client.write(
        "bank/accounts/\(account.id)", "PUT", ["tally_account_id": id as Any])
      await store.refresh()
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

extension Store {
  func batch(_ group: ReviewGroup, add: Bool, name: String, category: Int, remember: Bool) {
    struct Applied: Decodable { let created_ids: [Int] }
    let ids = group.rows.map(\.id)
    var created: [Int] = []
    commit(
      add
        ? (remember ? "Added and saved rule" : "Added \(ids.count) entries")
        : "Skipped \(ids.count)"
    ) { [self] yes in
      if yes {
        inbox.removeAll { ids.contains($0.id) }
      } else {
        inbox.insert(contentsOf: group.rows, at: 0)
      }
    } save: { [client] in
      let body: [String: Any] = [
        "ids": ids, "action": add ? "add" : "skip", "what": name,
        "category_id": category, "save_rule": add && remember,
      ]
      created = try await client.decode(
        client.request("bank/inbox/batch", "POST", body: body), Applied.self
      ).created_ids
    } reverse: { [client] in
      for id in created { try await client.write("transactions/\(id)", "DELETE") }
      for id in ids { try await client.write("bank/txns/\(id)/reset") }
    }
  }

  func decide(_ rows: [BankRow], skip: Bool = false, fields: [String: Any] = [:], past: [Int] = [])
  {
    guard let first = rows.first else { return }
    let ids = Set(rows.map(\.id))
    var accepted: [Entry] = []
    var before: Data?
    commit(skip ? "Skipped" : "Added to Tally") { [self] yes in
      if yes {
        inbox.removeAll { ids.contains($0.id) }
      } else {
        inbox.insert(contentsOf: rows.filter { r in !inbox.contains { $0.id == r.id } }, at: 0)
      }
    } save: { [client] in
      if skip {
        try await client.write("bank/inbox/\(first.id)/ignore")
        return
      }
      if rows.count > 1 {
        accepted = try await client.decode(
          client.request("bank/inbox/accept", "POST", body: ["ids": Array(ids)]), [Entry].self)
      } else {
        let e = try await client.decode(
          client.request("bank/inbox/\(first.id)/accept", "POST", body: fields), Entry.self)
        accepted = [e]
        if !past.isEmpty {
          do {
            before = try await client.write(
              "names/apply", "POST", ["ids": past, "what": e.what, "category_id": e.category_id])
          } catch {
            try await client.write("transactions/\(e.id)", "DELETE")
            try await client.write("bank/txns/\(first.id)/reset")
            throw error
          }
        }
      }
    } reverse: { [client] in
      try await client.revertNames(before)
      for e in accepted { try await client.write("transactions/\(e.id)", "DELETE") }
      for id in skip ? ids : ids.union(rows.compactMap { $0.guess?.pair_id }) {
        try await client.write("bank/txns/\(id)/reset")
      }
    }
  }
}
struct CheckIn: View {
  @SwiftUI.Environment(Store.self) var store
  @State var chat = false
  @State private var list = false
  @State private var editing: BankRow?
  @State private var flights = Flights()
  @SwiftUI.Environment(\.accessibilityReduceMotion) var reduce
  @SwiftUI.Environment(\.accessibilityVoiceOverEnabled) var voiceOver
  var body: some View {
    Group {
      if list || voiceOver {
        reviews
      } else if store.reviewCount == 0 {
        VStack(spacing: 24) {
          MilestoneBadgeStack(symbol: "checkmark", celebrate: true)
          Text("All Caught Up!").font(.largeTitle.bold())
          Text("Spending this month").foregroundStyle(.secondary)
          Amount(value: store.ledger.current?.spent ?? 0, size: 50).shadow(
            color: .black, radius: 1, y: 3)
          if !store.recent.isEmpty { Button("Recently added") { list = true }.buttonStyle(.glass) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(MilestoneBadgeStack.backdrop).environment(\.colorScheme, .dark)
      } else {
        ScrollView {
          VStack(spacing: 22) {
            HStack {
              VStack(alignment: .leading, spacing: 6) {
                Text("Spending this month").font(.caption).foregroundStyle(Color.muted)
                Amount(value: store.ledger.current?.spent ?? 0, size: 32)
                  .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                  } action: { frame in
                    flights.target = CGPoint(x: frame.midX, y: frame.midY)
                  }
              }
              Spacer()
              Text("\(store.inbox.count) waiting").font(.subheadline.bold()).monospacedDigit()
                .contentTransition(.numericText()).animation(
                  reduce ? nil : .snappy, value: store.inbox.count)
            }
            if !store.inbox.isEmpty {
              ZStack {
                ForEach(Array(store.deck.prefix(3).enumerated()), id: \.element.id) {
                  index, group in
                  SwipeReview(group: group, flights: flights, front: index == 0) {
                    editing = group.rows.first
                  }
                  .scaleEffect(1 - Double(index) * 0.066, anchor: .bottom)
                  .rotationEffect(.degrees(reduce ? 0 : Double(index) * 2.3))
                  .offset(y: CGFloat(index) * 13)
                  .zIndex(Double(3 - index)).allowsHitTesting(index == 0).accessibilityHidden(
                    index != 0
                  )
                  .transition(.opacity)
                }
              }.padding(.bottom, 36)
                .animation(
                  reduce ? nil : .spring(duration: 0.4, bounce: 0.18), value: store.inbox.map(\.id))
            }
            if let ask = store.banks.ask { ForEach(ask) { Mapper(account: $0) } }
            catchUp
            if !store.recent.isEmpty { Button("Recently added") { list = true } }
          }.padding(20).padding(.bottom, 65)
        }.screen()
      }
    }
    .overlay { MetricTrailOverlay(flights: flights) }
    .navigationTitle("Bank Check-In").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if store.panel?.id == "check" { Close() }
      if !voiceOver {
        ToolbarItem(placement: .topBarTrailing) {
          Button(list ? "Cards" : "List", systemImage: list ? "square.stack" : "list.bullet") {
            list.toggle()
          }
        }
      }
    }
    .sheet(item: $editing) { row in
      NavigationStack {
        Form { Review(row: row, open: true) }.navigationTitle("Review").toolbar { Close() }
      }.feedback()
        .onChange(of: store.inbox.map(\.id)) { _, ids in if !ids.contains(row.id) { editing = nil }
        }
    }
    .sheet(isPresented: $chat) {
      NavigationStack { Ask(entries: [], prompt: "Help me catch up on my check-in.") }.feedback()
    }
    .refreshable { await store.refreshWithStatus() }
  }
  var catchUp: some View {
    Button {
      chat = true
    } label: {
      Label("Catch Up in Ask", systemImage: "bubble.left.and.text.bubble.right")
        .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
        .background(Color.surface, in: Capsule())
        .modifier(AgentRimModifier(active: !store.inbox.isEmpty, subtle: true))
    }.buttonStyle(Press())
  }
  var reviews: some View {
    let clear = Array(
      store.inbox.lazy.filter { $0.guess?.category_id != nil && $0.guess?.unclear == nil }.prefix(
        500))
    return List {
      Section {
        catchUp
        if !clear.isEmpty { Button("Add All \(clear.count)") { store.decide(clear) } }
      }
      if let ask = store.banks.ask, !ask.isEmpty {
        Section("New Accounts") { ForEach(ask) { Mapper(account: $0) } }
      }
      Section("Waiting") {
        if store.inbox.isEmpty { Text("You’re caught up").foregroundStyle(Color.muted) }
        ForEach(store.inbox) { Review(row: $0) }
      }
      if !store.recent.isEmpty {
        Section("Recently Added Automatically") {
          ForEach(store.recent) { row in
            HStack {
              Text(row.name)
              Spacer()
              Amount(value: row.amount, size: 16)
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

struct SwipeReview: View {
  @SwiftUI.Environment(Store.self) var store
  @SwiftUI.Environment(\.accessibilityReduceMotion) var reduce
  let group: ReviewGroup
  var row: BankRow { group.rows[0] }
  var multiple: Bool { group.rows.count > 1 }
  @State private var name = ""
  @State private var selected = 0
  @State private var remember = false
  let flights: Flights
  let front: Bool
  var edit: () -> Void
  @GestureState private var dx: CGFloat = 0
  @State private var frame = CGRect.zero
  var category: Category? { store.ledger.category(multiple ? selected : row.guess?.category_id) }
  func decide(_ add: Bool) {
    guard front else { return }
    if multiple {
      if add && (category == nil || name.trimmed.isEmpty) {
        store.notice("Choose a category and a name first.")
        return
      }
      flights.launch(frame, category?.pigment.color ?? .ocean, dust: !add)
      store.batch(group, add: add, name: name.trimmed, category: selected, remember: remember)
      return
    }
    if add && (category == nil || row.guess?.unclear != nil) {
      edit()
      return
    }
    flights.launch(frame, category?.pigment.color ?? .ocean, dust: !add)
    store.decide([row], skip: !add)
  }
  var body: some View {
    VStack(spacing: 14) {
      Logo(name: row.name, category: category, size: 66)
      if multiple {
        Label(
          "\(group.rows.count) " + (row.amount > 0 ? "charges" : "credits"),
          systemImage: "square.stack.3d.up.fill"
        )
        .font(.subheadline.bold()).padding(.horizontal, 13).padding(.vertical, 7)
        .foregroundStyle(Color.ocean).background(Color.ocean.opacity(0.13), in: Capsule())
        TextField("Merchant name", text: $name).font(.title.bold()).multilineTextAlignment(.center)
          .minimumScaleFactor(0.7).submitLabel(.done)
        let accounts = Set(group.rows.compactMap(\.account_id))
        Text(
          accounts.count > 1
            ? "Across \(accounts.count) accounts" : store.ledger.account(row.account_id)?.name ?? ""
        )
        .font(.subheadline).foregroundStyle(Color.muted)
        Amount(value: group.total_cents, size: 44)
        CategoryPicker(category: $selected, flow: row.amount > 0 ? 0 : nil)
          .padding(.vertical, 7).padding(.horizontal, 14).background(Color.elevated, in: Capsule())
        Toggle("Save rule for future", isOn: $remember).font(.subheadline.weight(.medium))
          .padding(.horizontal, 10).tint(.gain)
      } else {
        Text(row.name).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(2)
        Text(
          row.date.day.label("MMM d") + "   " + (store.ledger.account(row.account_id)?.name ?? "")
        )
        .font(.subheadline).foregroundStyle(Color.muted)
        Amount(value: row.guess?.amount ?? row.amount, size: 44)
        Button(action: edit) {
          Label(category?.name ?? "Choose category", systemImage: "pencil")
        }.buttonStyle(.bordered).font(.subheadline)
        if let issue = row.guess?.unclear {
          Text(issue.question).font(.footnote).foregroundStyle(Color.muted).multilineTextAlignment(
            .center)
        }
      }
      HStack(spacing: 12) {
        Button {
          decide(false)
        } label: {
          Label("Skip", systemImage: "forward.fill").frame(maxWidth: .infinity, minHeight: 45)
            .background(Color.elevated, in: Capsule())
        }
        Button {
          decide(true)
        } label: {
          Label(
            multiple
              ? "Add all \(group.rows.count)"
              : (category == nil || row.guess?.unclear != nil ? "Review" : "Add"),
            systemImage: "plus"
          )
          .frame(maxWidth: .infinity, minHeight: 45).foregroundStyle(
            Color.adaptive(0xffffff, 0x062A1E)
          )
          .background(Color.gain, in: Capsule())
        }
      }.font(.headline).buttonStyle(Press()).padding(.top, 8)
    }.opacity(front ? 1 : 0).padding(20).frame(maxWidth: .infinity, minHeight: 340)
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
        Text(dx > 0 ? "Add" : "Skip").font(.title2.bold())
          .padding(9).overlay(RoundedRectangle(cornerRadius: 8).stroke(lineWidth: 3))
          .foregroundStyle(dx > 0 ? Color.gain : .orange)
          .accessibilityHidden(true).rotationEffect(.degrees(reduce ? 0 : dx > 0 ? -13 : 13))
          .padding(20).opacity(min(1, abs(dx) / 70))
      }
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: { rect in
        if dx == 0 { frame = rect }
      }
      .rotation3DEffect(.degrees(reduce ? 0 : dx / 11), axis: (x: 0.16, y: 1, z: 0.7))
      .offset(x: reduce ? 0 : dx * 0.77)
      .sensoryFeedback(.impact(weight: .light), trigger: abs(dx) > 84)
      .simultaneousGesture(
        DragGesture(minimumDistance: 14).updating($dx) { v, s, tx in
          if abs(v.translation.width) > abs(v.translation.height) {
            tx.animation = .interactiveSpring
            s = v.translation.width
          }
        }.onEnded { v in
          let x = v.translation.width
          if abs(x) > abs(v.translation.height)
            && (abs(x) > 84 || (abs(x) > 34 && abs(v.predictedEndTranslation.width) > 155))
          {
            decide(x > 0)
          }
        }
      )
      .onAppear {
        name = group.suggested_what ?? row.name
        selected = group.suggested_category_id ?? 0
      }
      .accessibilityIdentifier("reviewCard")
  }
}
struct Review: View {
  @SwiftUI.Environment(Store.self) var store
  let row: BankRow
  @State var name: String
  @State var note = ""
  @State var category: Int
  @State var from: Int
  @State var to: Int
  @State var all = false
  @State var expanded: Bool
  init(row: BankRow, open: Bool = false) {
    self.row = row
    _name = State(initialValue: row.name)
    _category = State(initialValue: row.guess?.category_id ?? 0)
    _from = State(initialValue: row.guess?.from_id ?? 0)
    _to = State(initialValue: row.guess?.to_id ?? 0)
    _expanded = State(initialValue: open || row.guess?.unclear != nil)
  }
  var body: some View {
    let flow = store.ledger.category(category)?.flow
    DisclosureGroup(isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 12) {
        if let q = row.guess?.unclear {
          Text(q.question).font(.headline)
          Text(q.reason).font(.subheadline).foregroundStyle(Color.muted)
        }
        Text(row.raw).font(.caption)
        TextField("Name", text: $name)
        TextField("Note", text: $note)
        CategoryPicker(category: $category)
        if flow != 1 { AccountPicker(title: "From", id: $from) }
        if flow != 0 { AccountPicker(title: "To", id: $to, optional: true) }
        if let same = row.same, same.count > 0 { Toggle("Same for all past ones", isOn: $all) }
        HStack {
          Button("Skip") { store.decide([row], skip: true) }.buttonStyle(.bordered)
          Spacer()
          Button("Add", action: add).buttonStyle(.borderedProminent)
        }
      }.padding(.vertical, 8)
    } label: {
      HStack {
        Text(row.name).lineLimit(2)
        Spacer()
        Amount(value: row.guess?.amount ?? row.amount, size: 16)
      }
    }
    .swipeActions(edge: .leading) { Button("Add", systemImage: "plus", action: add).tint(.green) }
    .swipeActions {
      Button("Skip", systemImage: "forward") { store.decide([row], skip: true) }.tint(.orange)
    }
  }
  func add() {
    guard let cat = store.ledger.category(category), !name.trimmed.isEmpty else {
      expanded = true
      store.notice("Enter a name and category.")
      return
    }
    let source = cat.flow == 1 || from == 0 ? nil : from
    let target = cat.flow == 0 || to == 0 ? nil : to
    store.decide(
      [row],
      fields: [
        "what": name, "note": note, "category_id": category, "from_id": source as Any,
        "to_id": target as Any,
      ], past: all ? row.same?.ids ?? [] : [])
  }
}
