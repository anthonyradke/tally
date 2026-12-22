import LinkKit
import SwiftUI

struct Ticket: Decodable, Identifiable {
  let link_token: String
  var multi: Bool?
  var id: String { link_token }
}
struct BanksView: View {
  @SwiftUI.Environment(Store.self) var store
  @SwiftUI.Environment(\.dismiss) var dismiss
  @State private var link: PlaidLinkSession?
  @State private var repairing: Int?
  @State private var disconnect: BankItem?
  @State private var setup = Banks()
  @State private var selected = Set<Int>()
  @State private var names: [Int: String] = [:]
  @State private var history = "all"
  @State private var finished = false
  @State private var available = true
  @State private var busy = false
  @State private var draw = false
  var body: some View {
    Group {
      if finished {
        VStack(spacing: 20) {
          Image(systemName: "checkmark.circle").font(.system(size: 86)).foregroundStyle(Color.gain)
            .symbolEffect(.drawOn, isActive: !draw).onAppear { draw = true }
          Text("Your accounts are ready").font(.title.bold())
          Button("Done") { dismiss() }.buttonStyle(.glassProminent)
        }
      } else {
        Form {
          if available {
            Section {
              ActionButton(
                title: setup.needed == true ? "Connect a bank" : "Add Bank", symbol: "plus",
                disabled: busy
              ) { try await begin(nil) }
              if !store.banks.items.isEmpty {
                Button("Sync Now", systemImage: "arrow.clockwise") {
                  Task { await store.refresh(sync: true) }
                }.disabled(store.syncing)
              }
            } footer: {
              Text("Connect securely through Plaid. You choose which accounts to track.")
            }
          } else {
            Text("Bank connections aren’t configured on this server.")
          }
          if setup.needed == true {
            setupForm
          } else {
            ForEach(store.banks.items) { item in
              Section(item.institution ?? "Bank") {
                if let issue = item.error { Text(issue).foregroundStyle(Color.muted) }
                ForEach(item.accounts) { a in Mapper(account: a) }
                Button("Relink") { store.attempt { try await begin(item.id) } }
                Button("Disconnect", role: .destructive) { disconnect = item }
              }
            }
          }
        }
      }
    }.navigationTitle(setup.needed == true ? "Set Up Tally" : "Connected Banks")
      .toolbar { if store.panel?.id == "banks" { Close() } }
      .task { await load() }
      .confirmationDialog(
        "Disconnect this bank? Existing transactions will stay in Tally.",
        isPresented: Binding(get: { disconnect != nil }, set: { if !$0 { disconnect = nil } }),
        titleVisibility: .visible
      ) {
        if let item = disconnect {
          Button("Disconnect", role: .destructive) {
            store.attempt {
              try await store.client.write("bank/items/\(item.id)", "DELETE")
              await store.refresh()
              await load()
            }
          }
        }
      }
      .fullScreenCover(item: $link) { session in session.sheet().interactiveDismissDisabled() }
  }
  @ViewBuilder var setupForm: some View {
    ForEach(setup.items) { item in
      Section(item.brand ?? item.institution ?? "Accounts") {
        ForEach(item.accounts.filter { $0.kind != nil }) { a in
          Toggle(
            a.name + (a.mask.map { "  ••" + $0 } ?? ""),
            isOn: Binding(
              get: { selected.contains(a.id) },
              set: { if $0 { selected.insert(a.id) } else { selected.remove(a.id) } }))
          if selected.contains(a.id) {
            TextField(
              "Account name",
              text: Binding(
                get: { names[a.id] ?? a.suggested ?? a.name }, set: { names[a.id] = $0 }))
          }
        }
      }
    }
    if !setup.items.isEmpty {
      Picker("History", selection: $history) {
        Text("All available").tag("all")
        Text("This month").tag("month")
      }
      ActionButton(title: "Finish Setup", disabled: selected.isEmpty) {
        let rows: [[String: Any]] = setup.items.flatMap(\.accounts).map { a in
          [
            "id": a.id, "include": selected.contains(a.id),
            "name": names[a.id] ?? a.suggested ?? a.name,
          ]
        }
        try await store.client.write("setup", "POST", ["accounts": rows, "history": history])
        await store.refresh()
        finished = true
      }
    }
  }
  func load() async {
    do {
      setup = try await store.client.get("setup", Banks.self)
      selected = Set(setup.items.flatMap(\.accounts).filter { $0.include == true }.map(\.id))
    } catch let e as Failure where e.status == 404 { available = false } catch {
      store.notice(error.localizedDescription)
    }
  }
  func begin(_ item: Int?) async throws {
    repairing = item
    let body: [String: Any] = item.map { ["item_id": $0] } ?? [:]
    let ticket = try await store.client.decode(
      store.client.request("bank/link-token", "POST", body: body), Ticket.self)
    let config = LinkTokenConfiguration(
      token: ticket.link_token,
      onSuccess: { success in
        let token = success.publicToken
        Task { @MainActor in complete(ticket, token: token, failed: false) }
      },
      onExit: { exit in
        let failed = exit.error != nil
        Task { @MainActor in complete(ticket, token: nil, failed: failed) }
      }, onEvent: nil, onLoad: nil)
    link = try Plaid.createPlaidLinkSession(configuration: config)
  }
  func complete(_ ticket: Ticket, token: String?, failed: Bool) {
    guard link != nil else { return }
    link = nil
    busy = true
    store.attempt {
      defer { busy = false }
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
      await load()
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

extension Store {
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
  var body: some View {
    let clear = Array(
      store.inbox.lazy.filter { $0.guess?.category_id != nil && $0.guess?.unclear == nil }.prefix(
        500))
    List {
      Section {
        Button("Catch Up in Chat", systemImage: "bubble.left.and.text.bubble.right") { chat = true }
          .font(.headline)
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
    }.navigationTitle("Bank Check-In").toolbar { if store.panel?.id == "check" { Close() } }
      .sheet(isPresented: $chat) {
        NavigationStack { Ask(entries: [], prompt: "Help me catch up on my check-in.") }.feedback()
      }
      .refreshable { await store.refresh(sync: true) }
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
  init(row: BankRow) {
    self.row = row
    _name = State(initialValue: row.name)
    _category = State(initialValue: row.guess?.category_id ?? 0)
    _from = State(initialValue: row.guess?.from_id ?? 0)
    _to = State(initialValue: row.guess?.to_id ?? 0)
    _expanded = State(initialValue: row.guess?.unclear != nil)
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
