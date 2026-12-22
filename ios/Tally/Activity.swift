import ImageIO
import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct LedgerAmount: View {
  let amount: Int
  let flow: Int?
  var accountValue: Int?
  var size: CGFloat = 16
  var body: some View {
    let transfer = accountValue == nil && flow == 2
    let value = accountValue ?? (flow == 1 || transfer ? amount : -amount)
    HStack(spacing: 4) {
      if transfer {
        Image(systemName: "arrow.left.arrow.right").font(.caption2)
          .accessibilityLabel("Transfer")
      }
      Amount(value: value, size: size, plus: !transfer)
    }.foregroundStyle(transfer ? Color.muted : value > 0 ? Color.gain : .primary)
      .layoutPriority(1)
  }
}

private func routeLabel(_ from: Int?, _ to: Int?, in ledger: Ledger) -> String {
  [ledger.account(from)?.name, ledger.account(to)?.name].compactMap { $0 }.joined(separator: " → ")
}

struct EntryRow: View {
  @Environment(Store.self) var store
  var entry: Entry
  var account: Account?
  var showDate = true
  var body: some View {
    let category = store.ledger.category(entry.category_id)
    let route = routeLabel(entry.from_id, entry.to_id, in: store.ledger)
    let title = entry.what.isEmpty ? category?.name ?? "Transaction" : entry.what
    let date = showDate ? entry.date.day.label("MMM d, yyyy") : ""
    let kind = category?.flow == 0 && entry.amount < 0 ? "Refund" : ""
    let subtitle = [date, kind, entry.what.isEmpty ? "" : category?.name ?? "", account == nil || category?.flow == 2 ? route : ""]
      .filter { !$0.isEmpty }.joined(separator: " · ")
    HStack(spacing: 12) {
      Logo(name: entry.what, category: category)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 5) {
          Text(title).font(.body.weight(.medium)).lineLimit(1)
          if entry.split_group != nil {
            Image(systemName: "person.2").font(.caption2).accessibilityLabel("Split purchase")
          }
        }
        if !subtitle.isEmpty {
          Text(subtitle).font(.subheadline).foregroundStyle(Color.muted)
            .lineLimit(showDate || category?.flow == 2 ? 2 : 1)
        }
      }
      Spacer(minLength: 4)
      LedgerAmount(amount: entry.amount, flow: category?.flow, accountValue: account.map { entry.signed(for: $0) })
    }.padding(.vertical, 11).contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}
struct EntryLink: View {
  @Environment(Store.self) var store
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize
  let entry: Entry
  var account: Account?
  var select: (() -> Void)?
  var selecting = false
  var selected = false
  var flights: Flights?
  var showDate = true
  @State private var deletingSplit = false
  @State private var bounds = CGRect.zero
  func remove() {
    if entry.split_group != nil {
      deletingSplit = true
      return
    }
    if let flights, bounds.width > 0, bounds.height > 0, !UIAccessibility.isReduceMotionEnabled {
      let renderer = ImageRenderer(content: EntryRow(entry: entry, account: account, showDate: showDate)
        .frame(width: bounds.width, height: bounds.height).background(Color.canvas)
        .environment(store).environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, typeSize))
      renderer.scale = 2
      flights.launch(bounds, store.ledger.category(entry.category_id)?.pigment.color ?? .ocean,
                     dust: true, row: renderer.uiImage)
    }
    store.delete(entry)
  }
  var body: some View {
    Button {
      if selecting { select?() } else { store.panel = .detail(entry) }
    } label: {
      HStack {
        if selecting {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
        }
        EntryRow(entry: entry, account: account, showDate: showDate)
      }
    }.buttonStyle(.plain)
      .accessibilityIdentifier("ledger-entry-\(entry.id)")
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: { frame in
        if abs(frame.minX) < 50 { bounds = frame }
      }
      .accessibilityAddTraits(selected ? .isSelected : [])
      .swipeActions(allowsFullSwipe: entry.split_group == nil && !selecting) {
        if !selecting {
          Button("Delete", systemImage: "trash", role: .destructive, action: remove).tint(.red)
        }
      }
      .contextMenu {
        Button("Edit", systemImage: "pencil") { store.panel = .edit(entry) }
        Button("Ask About This", systemImage: "bubble.left") { store.panel = .ask([entry], "") }
        if let select { Button("Select", systemImage: "checkmark.circle", action: select) }
        if !entry.what.isEmpty { Button("Hide Logo", systemImage: "eye.slash") { store.hide(entry.what) } }
        Button("Delete", systemImage: "trash", role: .destructive, action: remove)
      } preview: {
        VStack(spacing: 12) {
          Logo(name: entry.what, category: store.ledger.category(entry.category_id), size: 62)
          let category = store.ledger.category(entry.category_id)
          Text(entry.what.isEmpty ? category?.name ?? "Transaction" : entry.what).font(.headline)
          LedgerAmount(amount: entry.amount, flow: category?.flow, size: 36)
          Text(entry.date.day.label("MMMM d, yyyy")).foregroundStyle(Color.muted)
        }.padding(32).environment(store)
      }
      .modifier(SplitDeletion(entry: entry, presented: $deletingSplit))
  }
}

private extension BankRow {
  func activityFlow(_ ledger: Ledger) -> Int? {
    if let category = ledger.category(category_id) { return category.flow }
    switch type {
    case "Spending": return 0
    case "Money in": return 1
    case "Transfer", "Saving", "Loan": return 2
    default: return nil
    }
  }
}

struct Pending: View {
  @Environment(Store.self) var store
  let row: BankRow
  var account: Account?
  @State private var expanded = false
  var body: some View {
    let flow = row.activityFlow(store.ledger)
    let route = routeLabel(row.from_id, row.to_id, in: store.ledger)
    DisclosureGroup(isExpanded: $expanded) {
      Text("Your bank can change or release this hold. It isn’t included in your totals.")
        .font(.footnote).foregroundStyle(Color.muted)
    } label: {
      HStack(spacing: 12) {
        Logo(name: row.name, category: store.ledger.category(row.category_id))
        VStack(alignment: .leading, spacing: 4) {
          Text(row.name).font(.body.weight(.medium)).lineLimit(1)
          let refund = flow == 0 && row.amount < 0 ? "Refund" : ""
          Text([row.date.day.label("MMM d"), refund, route].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.subheadline).foregroundStyle(Color.muted).lineLimit(2)
        }
        Spacer(minLength: 4)
        LedgerAmount(amount: row.amount, flow: flow, accountValue: account.map { a in
          (row.from_id == a.id ? -row.amount : row.amount) * (a.debt ? -1 : 1)
        })
      }
    }.padding(.vertical, 8)
  }
}

// The bank's full descriptions and fuzzy matches are available only on the server.
// Keep the advertised shortcuts identical for cached entries and pending holds.
struct ActivitySearch {
  private var minimum = 0
  private var maximum = Int.max
  private var range: ClosedRange<String>?
  private var tags = Set<String>()
  private var words: [String] = []
  private static let months = [
    "jan january", "feb february", "mar march", "apr april", "may", "jun june",
    "jul july", "aug august", "sep sept september", "oct october", "nov november", "dec december",
  ]
  init(_ query: String, today: Date) {
    let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    let calendar = Date.gregorian
    var index = 0
    while index < tokens.count {
      let word = tokens[index]
      index += 1
      let next = index < tokens.count ? tokens[index] : ""
      if let m = word.wholeMatch(of: /(>=|<=|>|<)\$?([0-9][0-9,]{0,15}(?:\.[0-9]{1,2})?)/),
        let cents = parseCents(String(m.2)) {
        switch m.1 {
        case ">": minimum = cents + 1
        case ">=": minimum = cents
        case "<": maximum = cents - 1
        default: maximum = cents
        }
      } else if word.hasPrefix("#") && word.count > 1 {
        tags.insert(String(word.dropFirst()))
      } else if word == "today" || word == "yesterday" {
        let day = today.adding(.day, word == "today" ? 0 : -1).key
        range = day...day
      } else if ["this", "last"].contains(word) && ["week", "month"].contains(next) {
        index += 1
        if next == "month" {
          month(today.adding(.month, word == "last" ? -1 : 0))
        } else {
          let weekday = calendar.component(.weekday, from: today)
          let offset = word == "last" ? 7 : weekday == 1 ? 6 : 0
          let first = today.adding(.day, 1 - weekday - offset)
          range = first.key...first.adding(.day, 6).key
        }
      } else if let i = Self.months.firstIndex(where: { $0.split(separator: " ").contains(Substring(word)) }) {
        var year = calendar.component(.year, from: today)
        if let n = Int(next), (1900...2099).contains(n) {
          year = n
          index += 1
        } else if i + 1 > calendar.component(.month, from: today) {
          year -= 1
        }
        if let first = calendar.date(from: DateComponents(year: year, month: i + 1, day: 1)) { month(first) }
      } else {
        words.append(word)
      }
    }
  }

  private mutating func month(_ date: Date) {
    let first = Period.month.start(date)
    range = first.key...first.adding(.month, 1).adding(.day, -1).key
  }

  func matches(_ e: Entry, in ledger: Ledger) -> Bool {
    matches(date: e.date, amount: e.amount, tags: e.tags, fields: [e.what, e.note],
      category: ledger.category(e.category_id), accounts: [e.from_id, e.to_id], in: ledger)
  }

  func matches(_ row: BankRow, in ledger: Ledger) -> Bool {
    matches(date: row.date, amount: row.amount, tags: [], fields: [row.name, row.raw, row.merchant ?? ""],
      category: ledger.category(row.category_id), type: row.type,
      accounts: [row.from_id, row.to_id, row.account_id], in: ledger)
  }

  private func matches(date: String, amount: Int, tags values: [String], fields: [String],
    category: Category?, type: String? = nil, accounts: [Int?], in ledger: Ledger) -> Bool {
    guard abs(amount) >= minimum, abs(amount) <= maximum, range?.contains(date) != false,
      tags.isEmpty || tags.isSubset(of: values.map { $0.lowercased() })
    else { return false }
    guard !words.isEmpty else { return true }
    var names = fields + values + [category?.name ?? ""]
    switch category?.type ?? type {
    case "Spending": names.append("spending spent purchase expense" + (amount < 0 ? " refund return credit" : ""))
    case "Money in": names.append("income money in deposit received earned")
    case "Saving": names.append("transfer saving savings invest investing")
    case "Loan": names.append("transfer loan payment")
    case "Transfer": names.append("transfer move between accounts")
    default: break
    }
    for id in accounts {
      guard let a = ledger.account(id) else { continue }
      names += [a.name, a.bank ?? "", a.kind, a.kind == "card" ? "credit card" : ""]
    }
    let raw = names.joined(separator: " ").lowercased()
    let plain = raw.filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
    return words.allSatisfy { word in
      if raw.contains(word) { return true }
      if let n = word.wholeMatch(of: /(-?)\$?([0-9][0-9,]{0,15}(?:\.[0-9]{0,2})?|\.[0-9]{1,2})/),
        let cents = parseCents(String(n.2)) {
        guard n.1.isEmpty || amount < 0 else { return false }
        if n.2.contains(".") && !n.2.hasSuffix(".") { return abs(amount) == cents }
        return String(abs(amount) / 100).hasPrefix(String(cents / 100))
      }
      let clean = word.filter { $0.isLetter || $0.isNumber }
      return !clean.isEmpty && plain.contains(clean)
    }
  }
}

struct Activity: View {
  @Environment(Store.self) var store
  @State private var filter = 0
  @State private var accounts = Set<Int>()
  @State private var order = 0
  @State private var query = ""
  @State private var searching = false
  @FocusState private var focused: Bool
  @State private var showingFilter = false
  @State private var expanded = false
  @State private var selection: [Int] = []
  @State private var result: Page?
  @State private var loadedKey = ""
  @State private var failure: String?
  @State private var loading = false
  @State private var retry = 0
  @State private var flights = Flights()
  @Environment(\.accessibilityReduceMotion) var reduce
  private let filters = ["All", "Spending", "Income", "Transfers"]
  private let orders = ["Newest", "Oldest", "Largest amount"]
  private var today: String { store.offline || store.revision == 0 ? Date.now.key : store.ledger.today }
  private var parameters: [String: String] {
    [
      "q": query, "accounts": accounts.sorted().map(String.init).joined(separator: ","),
      "type": ["", "Spending", "Money in", "Transfer,Saving,Loan"][filter],
      "sort": order == 2 ? "amount" : "date", "dir": order == 1 ? "asc" : "desc",
      "exact_first": "0",
    ]
  }
  private var key: String { parameters.descriptionSorted }
  private var requestKey: String { "\(key)-\(store.revision)-\(retry)" }
  private var page: Page? { key == loadedKey ? result : nil }
  private var hasMore: Bool { (page?.items.count ?? 0) < (page?.total ?? 0) }

  private func local(_ search: ActivitySearch) -> [Entry] {
    let rows = store.entries.filter { e in
      (filter == 0 || store.ledger.category(e.category_id)?.flow == filter - 1)
        && (accounts.isEmpty || accounts.contains(e.from_id ?? -1) || accounts.contains(e.to_id ?? -1))
        && search.matches(e, in: store.ledger)
    }
    if order == 1 { return rows.reversed() }
    if order == 2 {
      return rows.sorted {
        (abs($0.amount), $0.date, $0.id) > (abs($1.amount), $1.date, $1.id)
      }
    }
    return rows
  }

  private func pendingRows(_ search: ActivitySearch) -> [BankRow] {
    let rows = store.pending.filter { row in
      (accounts.isEmpty || accounts.contains(row.account_id ?? -1))
        && (filter == 0 || row.activityFlow(store.ledger) == filter - 1)
        && search.matches(row, in: store.ledger)
    }
    if order == 1 { return rows.reversed() }
    return order == 2 ? rows.sorted { abs($0.amount) > abs($1.amount) } : rows
  }

  var body: some View {
    let search = ActivitySearch(query, today: today.day)
    let all = page?.items ?? local(search)
    let pending = pendingRows(search)
    VStack(spacing: 0) {
      controls
      List {
        if page == nil || failure != nil { status.cleanRow() }
        if let issue = store.reviewError, failure == nil {
          Label(issue, systemImage: "exclamationmark.circle")
            .font(.footnote).foregroundStyle(Color.muted).padding(.vertical, 8).cleanRow()
        }
        if !pending.isEmpty {
          Section("Pending") { ForEach(pending) { Pending(row: $0).cleanRow() } }
        }
        ledgerRows(all)
        if hasMore, let page {
          HStack {
            Text("\(page.items.count) of \(page.total)").foregroundStyle(Color.muted)
            Spacer()
            if loading { ProgressView() }
            else { Button("Load More") { Task { await load(more: true) } } }
          }.padding(.vertical, 12).cleanRow()
        }
        if all.isEmpty && pending.isEmpty && !loading {
          if !query.isEmpty { ContentUnavailableView.search(text: query).cleanRow() }
          else { ContentUnavailableView("No transactions", systemImage: "tray").cleanRow() }
        }
      }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshWithStatus() }
    }
    .safeAreaInset(edge: .bottom) {
      if !selection.isEmpty {
        HStack {
          Button("Cancel") { selection = [] }
          Spacer()
          Button("Ask About These (\(selection.count))") {
            let chosen = selection.compactMap { id in all.first { $0.id == id } }
            guard chosen.count == selection.count else {
              selection = chosen.map(\.id)
              store.notice("Some entries changed. Check your selection.")
              return
            }
            store.panel = .ask(chosen, "")
            selection = []
          }.bold().disabled(loading)
        }.padding().glassEffect().padding(.horizontal)
      }
    }
    .overlay { MetricTrailOverlay(flights: flights) }
    .page("Activity")
    .sheet(isPresented: $showingFilter) { filterSheet.privacyCover() }
    .task(id: requestKey) {
      if loadedKey != key {
        result = nil
        loadedKey = key
      }
      await load(more: false)
    }
    .onChange(of: store.entries) { old, new in
      // Honor immediate local deletes while the new page is in flight.
      let removed = Set(old.map(\.id)).subtracting(new.map(\.id))
      guard !removed.isEmpty else { return }
      selection.removeAll { removed.contains($0) }
      result?.items.removeAll { removed.contains($0.id) }
    }
  }

  @ViewBuilder private var status: some View {
    HStack(spacing: 12) {
      if let failure {
        VStack(alignment: .leading, spacing: 4) {
          Label(page == nil ? "Saved history only" : "Couldn’t load more", systemImage: "wifi.exclamationmark")
            .font(.subheadline.bold())
          if page == nil {
            Text("Searching \(store.entries.count) saved transactions. Older entries and bank descriptions may be missing.")
          }
          Text(failure).foregroundStyle(Color.muted)
        }
        Spacer()
        Button("Retry") { retry += 1 }.buttonStyle(.bordered)
      } else {
        ProgressView().controlSize(.small)
        Text("Checking full history…").foregroundStyle(Color.muted)
      }
    }.font(.footnote).padding(.vertical, 10)
  }

  @ViewBuilder private func ledgerRows(_ all: [Entry]) -> some View {
    let cutoff = today
    let rows = all.filter { $0.date <= cutoff }
    let future = all.filter { $0.date > cutoff }
    if !future.isEmpty {
      DisclosureGroup(isExpanded: $expanded) {
        ForEach(future) { row($0, dated: true) }
      } label: {
        Label("Scheduled (\(future.count))", systemImage: "calendar.badge.clock")
          .font(.subheadline.weight(.semibold))
      }.padding(.vertical, 10).cleanRow()
    }
    if order == 2 {
      ForEach(rows) { row($0, dated: true).cleanRow() }
    } else {
      let groups = Dictionary(grouping: rows, by: \.date)
      ForEach(groups.keys.sorted(by: order == 1 ? (<) : (>)), id: \.self) { day in
        let dayRows = groups[day] ?? []
        Section {
          ForEach(dayRows) { row($0, dated: false).cleanRow() }
        } header: {
          let incomplete = page == nil ? store.entries.last?.date : hasMore ? all.last?.date : nil
          header(day, dayRows, partial: day == incomplete)
        }
      }
    }
  }

  private func load(more: Bool) async {
    guard !more || !loading else { return }
    let id = requestKey
    let previous = page?.items ?? []
    let offset = more ? previous.count : 0
    var params = parameters
    params["offset"] = String(offset)
    params["limit"] = String(more ? 200 : max(200, previous.count))
    loading = true
    failure = nil
    defer { if id == requestKey { loading = false } }
    do {
      if !more && !query.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
      let response = try await store.client.get("transactions", Page.self, query: params)
      guard !Task.isCancelled, id == requestKey else { return }
      let rows = more ? previous + response.items : response.items
      if more && (page?.total != response.total || Set(rows.map(\.id)).count != rows.count || response.items.isEmpty) {
        result = nil
        retry += 1
        return
      }
      result = Page(items: rows, total: response.total)
      selection.removeAll { id in !rows.contains { $0.id == id } }
    } catch {
      guard !Task.isCancelled, id == requestKey else { return }
      failure = error.localizedDescription
      if !more {
        result = nil
        let rows = local(ActivitySearch(query, today: today.day))
        selection.removeAll { id in !rows.contains { $0.id == id } }
      }
    }
  }
  func header(_ date: String, _ rows: [Entry], partial: Bool) -> some View {
    let sum = rows.reduce(0) { s, e in
      let flow = store.ledger.category(e.category_id)?.flow
      return s + (flow == 0 ? -e.amount : flow == 1 ? e.amount : 0)
    }
    let title =
      date == today
      ? "Today"
      : date == today.day.adding(.day, -1).key
        ? "Yesterday"
        : date.day.label(date.prefix(4) == today.prefix(4) ? "EEEE, MMM d" : "MMM d, yyyy")
    return HStack {
      Text(title)
      Spacer()
      if !partial && sum != 0 { Text(money(sum, plus: true)).monospacedDigit() }
    }
    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted).textCase(nil)
  }
  func row(_ e: Entry, dated: Bool) -> some View {
    EntryLink(
      entry: e,
      select: {
        if selection.contains(e.id) {
          selection.removeAll { $0 == e.id }
        } else if selection.count < 20 {
          selection.append(e.id)
        } else {
          store.notice("Choose up to 20 transactions.")
        }
      }, selecting: !selection.isEmpty, selected: selection.contains(e.id), flights: flights,
      showDate: dated)
  }
  private var controls: some View {
    VStack(spacing: 6) {
      if searching {
        HStack {
          HStack {
            Image(systemName: "magnifyingglass")
            TextField("Search, #tag, last week, >50", text: $query).focused($focused)
              .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
            if !query.isEmpty {
              Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
            }
          }.padding(.horizontal, 12).frame(minHeight: 42).glassEffect()
          Button("Cancel") {
            query = ""
            focused = false
            searching = false
          }
        }
      }
      HStack(spacing: 8) {
        Segments(filters, $filter)
        Button {
          showingFilter = true
        } label: {
          Image(systemName: "line.3.horizontal.decrease").frame(width: 44, height: 44)
        }.accessibilityLabel("Filter").buttonStyle(.plain).glassEffect(.regular.interactive())
        if !searching {
          Button {
            searching = true
            focused = true
          } label: {
            Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
          }.buttonStyle(.plain).glassEffect(.regular.interactive()).accessibilityLabel("Search")
        }
      }
      if order != 0 || !accounts.isEmpty {
        HStack {
          let names = store.ledger.accounts.filter { accounts.contains($0.id) }.map(\.name)
          Button(([orders[order]] + names).joined(separator: " · ")) { showingFilter = true }
            .lineLimit(1).foregroundStyle(Color.muted)
          Spacer()
          Button("Reset") { order = 0; accounts = [] }
        }.font(.footnote).padding(.horizontal, 6)
      }
    }.padding(.horizontal, 12).padding(.vertical, 6).background(Color.canvas)
      .animation(reduce ? nil : .snappy, value: searching)
  }
  var filterSheet: some View {
    NavigationStack {
      Form {
        Picker("Order", selection: $order) {
          Text("Newest").tag(0)
          Text("Oldest").tag(1)
          Text("Largest amount").tag(2)
        }
        Section("Accounts") {
          Button("All accounts") { accounts = [] }
          ForEach(store.ledger.accounts) { a in
            Button {
              if accounts.contains(a.id) { accounts.remove(a.id) } else { accounts.insert(a.id) }
            } label: {
              HStack {
                Text(a.name)
                Spacer()
                if accounts.contains(a.id) { Image(systemName: "checkmark") }
              }
            }
          }
        }
      }.navigationTitle("Filter Activity").navigationBarTitleDisplayMode(.inline).toolbar {
        Close()
      }
    }.presentationDetents([.medium, .large])
  }
}
extension Dictionary where Key == String, Value == String {
  var descriptionSorted: String { sorted { $0.key < $1.key }.description }
}

private extension Store {
  func restoreEntries(_ entries: [Entry]) async throws {
    try await client.write("transactions/restore", "POST", ["rows": entries.map(\.body)])
    await refresh()
  }
}

private struct SplitDeletion: ViewModifier {
  @Environment(Store.self) private var store
  let entry: Entry
  @Binding var presented: Bool
  var removed: (() -> Void)?
  @State private var working = false

  func body(content: Content) -> some View {
    content.disabled(working)
      .confirmationDialog("Delete from this split purchase?", isPresented: $presented, titleVisibility: .visible) {
        Button("Delete This Share", role: .destructive) { delete(entire: false) }
        Button("Delete Entire Purchase", role: .destructive) { delete(entire: true) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Deleting the entire purchase removes every share. Bank-linked splits must be deleted together.")
      }
  }

  private func delete(entire: Bool) {
    guard let group = entry.split_group, !working else { return }
    working = true
    Task {
      defer { working = false }
      do {
        let page = try await store.client.get("transactions", Page.self, query: ["group": group, "limit": "5000"])
        guard page.items.count == page.total, let current = page.items.first(where: { $0.id == entry.id }),
          current.amount == entry.amount, entry.revision == nil || current.revision == entry.revision
        else { throw Failure("This purchase changed. Refresh and check its shares.") }
        let ids = entire ? page.items.map(\.id) : [entry.id]
        struct Deleted: Decodable { let deleted: [Entry] }
        let response = try await store.client.write("transactions/bulk", "POST", ["action": "delete", "ids": ids])
        let rows = try JSONDecoder().decode(Deleted.self, from: response).deleted
        guard !rows.isEmpty else { throw Failure("The selected shares are already gone.") }
        removed?()
        await store.refresh()
        store.notice(rows.count == 1 ? "Share deleted" : "\(rows.count) shares deleted") { [store] in
          store.attempt { try await store.restoreEntries(rows) }
        }
      } catch { store.notice(error.localizedDescription) }
    }
  }
}

struct RecentlyDeleted: View {
  @Environment(Store.self) private var store
  private struct DeletedRow: Decodable {
    let entry: Entry
    let deletedAt: String
    let batch: Int?
    enum CodingKeys: String, CodingKey { case deletedAt = "deleted_at", batch }
    init(from decoder: Decoder) throws {
      entry = try Entry(from: decoder)
      let container = try decoder.container(keyedBy: CodingKeys.self)
      deletedAt = try container.decode(String.self, forKey: .deletedAt)
      batch = try container.decodeIfPresent(Int.self, forKey: .batch)
    }
    var group: String { "\(deletedAt)/\(batch ?? entry.id)" }
  }
  private struct Batch: Identifiable {
    let id: String
    let date: String
    let entries: [Entry]
  }
  @State private var batches: [Batch] = []
  @State private var loading = true
  @State private var restoring: String?
  @State private var failure: String?

  var body: some View {
    List {
      Text("Deleted transactions stay here for 30 days. Entries deleted together are restored together.")
        .font(.footnote).foregroundStyle(Color.muted)
      if let failure {
        Text(failure).foregroundStyle(.red)
        Button("Retry") { Task { await load() } }
      }
      if loading { ProgressView() }
      else if batches.isEmpty && failure == nil {
        ContentUnavailableView("No deleted transactions", systemImage: "trash")
      }
      ForEach(batches) { batch in
        Section("Deleted \(batch.date)") {
          ForEach(batch.entries) { EntryRow(entry: $0) }
          Button {
            restoring = batch.id
            Task {
              defer { restoring = nil }
              do {
                try await store.restoreEntries(batch.entries)
                batches.removeAll { $0.id == batch.id }
                store.notice(batch.entries.count == 1 ? "Transaction restored" : "\(batch.entries.count) transactions restored")
              } catch { store.notice(error.localizedDescription) }
            }
          } label: {
            if restoring == batch.id { ProgressView() }
            else { Text(batch.entries.count == 1 ? "Restore" : "Restore all \(batch.entries.count)") }
          }.disabled(restoring != nil || loading)
        }
      }
    }.navigationTitle("Recently Deleted").navigationBarTitleDisplayMode(.inline)
      .task { await load() }.refreshable { await load() }
  }

  private func load() async {
    guard restoring == nil else { return }
    loading = true
    defer { loading = false }
    do {
      let rows = try await store.client.get("deleted", [DeletedRow].self)
      let groups = Dictionary(grouping: rows, by: \.group)
      let formatter = ISO8601DateFormatter()
      var seen = Set<String>()
      batches = rows.compactMap { row in
        guard seen.insert(row.group).inserted, let entries = groups[row.group] else { return nil }
        let date = formatter.date(from: row.deletedAt)?.label("MMM d, yyyy") ?? String(row.deletedAt.prefix(10))
        return Batch(id: row.group, date: date, entries: entries.map(\.entry))
      }
      failure = nil
    } catch { if !Task.isCancelled { failure = error.localizedDescription } }
  }
}

struct Detail: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  var entry: Entry
  @State private var current: Entry?
  @State private var generation = 0
  @State private var unavailable = false
  @State private var problem: String?
  @State private var wash = Color.clear
  @State private var more: [Entry] = []
  @State private var split: [Entry] = []
  @State private var receipt: Entry?
  @State private var edit: Entry?
  @State private var asking = false
  @State private var splitting: Entry?
  @State private var deletingSplit = false
  struct Brand: Decodable {
    var color: String?
    var wash: Bool?
  }
  var body: some View {
    let e = current ?? store.entries.first { $0.id == entry.id } ?? entry
    let category = store.ledger.category(e.category_id)
    ScrollView {
      if unavailable {
        ContentUnavailableView("Transaction no longer available", systemImage: "tray")
      } else {
        VStack(spacing: 18) {
          if let problem {
            Button { generation += 1 } label: {
              Label(problem, systemImage: "arrow.clockwise").font(.footnote)
            }
          }
          Logo(name: e.what, category: category, size: 72)
          Text(e.what.isEmpty ? category?.name ?? "Transaction" : e.what).font(.title2.bold())
          LedgerAmount(amount: e.amount, flow: category?.flow, size: 46)
          facts(e, category)
          HStack {
            Button("Ask About This", systemImage: "bubble.left") { asking = true }
            if category?.flow == 0 && e.amount > 1 && e.split_group == nil {
              Button("Split", systemImage: "person.2.fill") { splitting = e }
            }
          }.buttonStyle(.glass)
          group("Other shares", split.filter { $0.id != e.id })
          group("More at " + e.what, more)
          if !e.what.isEmpty && !store.hiddenLogos.contains(e.what) {
            Button("Hide Logo") {
              wash = .clear
              store.hide(e.what)
            }
          }
          Button(e.split_group == nil ? "Delete Transaction" : "Delete Options", role: .destructive) {
            if e.split_group != nil { deletingSplit = true }
            else {
              store.delete(e)
              dismiss()
            }
          }.modifier(SplitDeletion(entry: e, presented: $deletingSplit, removed: { dismiss() }))
        }.padding()
      }
    }.background(
      LinearGradient(
        colors: [wash.opacity(0.16), .canvas, .canvas], startPoint: .top, endPoint: .bottom
      ).ignoresSafeArea()
    )
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { if !unavailable { Button("Edit") { edit = e } } }
    .sheet(item: $edit) { original in
      NavigationStack { Editor(entry: original, saved: update) }.feedback().privacyCover()
    }
    .sheet(item: $splitting) { original in
      NavigationStack {
        SplitMergeView(entry: original, completed: { rows in
          split = rows
          if let share = rows.first(where: { $0.id == entry.id }) { update(share) }
        })
      }.feedback().privacyCover()
    }
    .sheet(isPresented: $asking) { NavigationStack { Ask(entries: [e], prompt: "") }.feedback().privacyCover() }
    .sheet(item: $receipt) { original in
      Receipt(entry: original, saved: update).feedback().privacyCover()
    }
    .task(id: "\(store.revision)/\(generation)") { await reload() }
    .task(id: e) { await related(e) }
  }

  private func facts(_ e: Entry, _ category: Category?) -> some View {
    let refund = category?.flow == 0 && e.amount < 0
    return VStack(spacing: 14) {
      LabeledContent("Date", value: e.date.day.label("MMM d, yyyy"))
      if let category { LabeledContent("Category", value: category.name) }
      if let a = store.ledger.account(e.from_id) {
        LabeledContent(refund ? "Refund to" : "From", value: a.name)
      }
      if let a = store.ledger.account(e.to_id) { LabeledContent("To", value: a.name) }
      if !e.note.isEmpty { LabeledContent("Note", value: e.note) }
      if !e.tags.isEmpty { Text(e.tags.map { "#" + $0 }.joined(separator: " ")) }
      Button(e.receipt == nil ? "Add Receipt" : "Show Receipt", systemImage: "doc") { receipt = e }
    }.surface()
  }

  private func update(_ e: Entry) {
    current = e
    generation += 1
  }

  private func reload() async {
    let request = generation
    do {
      let fresh = try await store.client.get("transactions/\(entry.id)", Entry.self)
      guard !Task.isCancelled, request == generation else { return }
      current = fresh
      unavailable = false
      problem = nil
      if let id = fresh.split_group {
        let page = try await store.client.get("transactions", Page.self, query: ["group": id, "limit": "5000"])
        guard !Task.isCancelled, request == generation else { return }
        split = page.items
      } else { split = [] }
    } catch {
      guard !Task.isCancelled, request == generation else { return }
      if (error as? Failure)?.status == 404 { unavailable = true }
      else { problem = "Couldn’t refresh this entry. Tap to retry." }
    }
  }

  private func related(_ e: Entry) async {
    wash = .clear
    more = []
    guard !e.what.isEmpty else { return }
    if let page = try? await store.client.get("transactions", Page.self,
      query: ["what": e.what, "limit": "6"]), !Task.isCancelled {
      more = page.items.filter { $0.id != e.id && (e.split_group == nil || $0.split_group != e.split_group) }
    }
    if !store.hiddenLogos.contains(e.what),
      let brand = try? await store.client.get("logo/color", Brand.self, query: ["name": e.what]),
      !Task.isCancelled, brand.wash == true, let hex = brand.color,
      let rgb = Int(hex.replacingOccurrences(of: "#", with: ""), radix: 16) {
      wash = Color(rgb: rgb)
    }
  }

  @ViewBuilder func group(_ title: String, _ entries: [Entry]) -> some View {
    if !entries.isEmpty {
      VStack(alignment: .leading) {
        Text(title).font(.headline)
        ForEach(entries) { e in
          NavigationLink {
            Detail(entry: e)
          } label: {
            EntryRow(entry: e)
          }.buttonStyle(.plain)
        }
      }
    }
  }
}

private struct ReceiptPreview: UIViewRepresentable {
  let document: PDFDocument
  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.document = document
    view.autoScales = true
    return view
  }
  func updateUIView(_ view: PDFView, context: Context) {
    if view.document !== document {
      view.document = document
      view.autoScales = true
    }
  }
}

private struct Receipt: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let entry: Entry
  let saved: (Entry) -> Void
  @State private var document: PDFDocument?
  @State private var failure: String?
  @State private var retry = 0
  @State private var photo: PhotosPickerItem?
  @State private var importing = false
  @State private var removing = false
  @State private var busy = false

  var body: some View {
    NavigationStack {
      VStack {
        if let document {
          ReceiptPreview(document: document)
        } else if let failure {
          ContentUnavailableView {
            Label("Receipt unavailable", systemImage: "doc.badge.ellipsis")
          } description: {
            Text(failure)
          } actions: {
            Button("Retry") { retry += 1 }
          }
        } else if entry.receipt != nil {
          ProgressView("Loading receipt…").frame(maxHeight: .infinity)
        } else {
          ContentUnavailableView("Add a receipt", systemImage: "doc.badge.plus",
            description: Text("Choose a photo or a PDF up to 12 MB."))
        }
        if busy { ProgressView("Updating receipt…") }
        else {
          if entry.receipt != nil {
            Text("Choose a new photo or file to replace this receipt.").font(.footnote)
              .foregroundStyle(Color.muted)
          }
          HStack {
            PhotosPicker(selection: $photo, matching: .images) {
              Label("Photos", systemImage: "photo")
            }
            Button("Files", systemImage: "folder") { importing = true }
          }.buttonStyle(.bordered).controlSize(.large)
          if entry.receipt != nil {
            Button("Remove Receipt", role: .destructive) { removing = true }
              .padding(.vertical, 8)
          }
        }
      }.padding(.bottom).navigationTitle("Receipt").navigationBarTitleDisplayMode(.inline)
        .toolbar { if !busy { Close() } }
        .confirmationDialog("Remove this receipt?", isPresented: $removing, titleVisibility: .visible) {
          Button("Remove Receipt", role: .destructive) { change { nil } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .pdf]) { result in
          change {
            let url = try result.get()
            return try await Task.detached(priority: .userInitiated) {
              let access = url.startAccessingSecurityScopedResource()
              defer { if access { url.stopAccessingSecurityScopedResource() } }
              let handle = try FileHandle(forReadingFrom: url)
              defer { try? handle.close() }
              guard let data = try handle.read(upToCount: 12 * 1024 * 1024 + 1) else {
                throw Failure("This file is empty.")
              }
              return data
            }.value
          }
        }
        .onChange(of: photo) { _, item in
          guard let item else { return }
          change {
            guard let data = try await item.loadTransferable(type: Data.self) else {
              throw Failure("Couldn’t open that photo.")
            }
            return data
          }
        }
        .task(id: retry) { await preview() }
    }.interactiveDismissDisabled(busy)
  }

  private func preview() async {
    guard let file = entry.receipt else { return }
    failure = nil
    do {
      let data = try await store.client.send(store.client.request("receipts/" + file))
      if let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 {
        document = pdf
      } else if let image = UIImage(data: data), let page = PDFPage(image: image) {
        let pdf = PDFDocument()
        pdf.insert(page, at: 0)
        document = pdf
      } else { throw Failure("This image or PDF can’t be displayed.") }
    } catch { failure = error.localizedDescription }
  }

  private func change(_ load: @escaping @MainActor () async throws -> Data?) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false; photo = nil }
      do {
        let data = try await load()
        let path = "transactions/\(entry.id)"
        var current = try await store.client.get(path, Entry.self)
        guard current.receipt == entry.receipt else {
          saved(current)
          dismiss()
          throw Failure("The receipt changed. Review it before replacing it.")
        }
        if let data {
          guard data.count <= 12 * 1024 * 1024 else { throw Failure("Choose a file up to 12 MB.") }
          current.receipt = try await upload(data, to: path + "/receipt")
        } else {
          try await store.client.write(path + "/receipt", "DELETE")
          current.receipt = nil
        }
        saved(current)
        dismiss()
        await store.refresh()
      } catch { store.notice(error.localizedDescription) }
    }
  }

  private func upload(_ data: Data, to path: String) async throws -> String {
    let file: Data
    let type: String
    let name: String
    if data.starts(with: "%PDF-".utf8) {
      guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else {
        throw Failure("Choose a readable, unlocked PDF.")
      }
      file = data
      type = "application/pdf"
      name = "receipt.pdf"
    } else {
      file = try await Task.detached(priority: .userInitiated) {
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 3000,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.88)
        else { throw Failure("Choose a readable photo or PDF.") }
        return jpeg
      }.value
      type = "image/jpeg"
      name = "receipt.jpg"
    }
    let boundary = UUID().uuidString
    var request = try store.client.request(path, "POST")
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(type)\r\n\r\n".utf8)
    body.append(file)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    request.httpBody = body
    struct Attachment: Decodable { let receipt: String }
    return try await store.client.decode(request, Attachment.self).receipt
  }
}

struct SplitMergeView: View {
  let entry: Entry
  var initial: Int?
  var completed: (([Entry]) -> Void)?
  @State private var initialized = false
  @State private var saving = false
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @Environment(\.accessibilityReduceMotion) var reduce
  @State private var selected: [Int] = []
  @State private var transfer = 0
  @State private var adding = false
  @Namespace private var cluster
  var people: [Account] {
    store.ledger.accounts.filter {
      $0.active && $0.kind == "cash" && $0.id != entry.from_id
        && $0.name.localizedCaseInsensitiveContains("owes me")
    }
  }
  static func shares(_ cents: Int, count: Int) -> [Int] {
    guard count > 0 else { return [] }
    return (0..<count).map { cents / count + ($0 < cents % count ? 1 : 0) }
  }
  func name(_ id: Int) -> String {
    store.ledger.account(id)?.name.replacingOccurrences(
      of: "(owes me)", with: "", options: .caseInsensitive
    ).trimmed ?? "You"
  }
  func toggle(_ id: Int) {
    if selected.contains(id) { selected.removeAll { $0 == id } } else { selected.append(id) }
  }
  func chip(_ id: Int) -> some View {
    let joined = selected.contains(id)
    let person = name(id)
    let pigment = Pigment(hue: Double(id % 360) * 137.508)
    return Button {
      toggle(id)
    } label: {
      HStack(spacing: 6) {
        Text(String(person.prefix(1)).uppercased())
          .font(.system(.subheadline, design: .rounded, weight: .heavy))
          .foregroundStyle(pigment.ink).frame(width: 32, height: 32)
          .background(pigment.color.gradient, in: Circle())
          .overlay(Circle().strokeBorder(.white.opacity(0.45)))
          .shadow(color: pigment.color.opacity(joined ? 0.42 : 0), radius: 5)
          .accessibilityHidden(true)
        Text(person).lineLimit(1).font(.subheadline.bold())
      }.padding(.leading, 6).padding(.trailing, 12).frame(minHeight: 44)
        .background(joined ? pigment.color.opacity(0.19) : Color.elevated, in: Capsule())
        .matchedGeometryEffect(id: id, in: cluster)
    }.buttonStyle(.plain).draggable(String(id))
      .accessibilityAddTraits(selected.contains(id) ? .isSelected : [])
  }
  var body: some View {
    let shares = Self.shares(entry.amount, count: selected.count + 1)
    let transfers = store.ledger.categories.filter { $0.active && $0.type == "Transfer" }
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        Text(entry.what.isEmpty ? "Split purchase" : entry.what).font(.headline)
        Amount(value: entry.amount)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 0) {
            Text("You").bold().frame(height: 44).padding(.horizontal)
            ForEach(selected, id: \.self) { id in chip(id) }
          }.background(Color.ocean.opacity(0.17), in: Capsule())
        }.frame(minHeight: 52).contentShape(Rectangle())
          .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let id = Int(raw), people.contains(where: { $0.id == id })
            else { return false }
            if !selected.contains(id) { toggle(id) }
            return true
          }
        Text("Tap or drag people into the group.").font(.footnote).foregroundStyle(Color.muted)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(people.filter { !selected.contains($0.id) }) { person in chip(person.id) }
            Button("Add person", systemImage: "plus") { adding = true }.buttonStyle(.bordered)
          }
        }
        VStack(spacing: 14) {
          ForEach(Array(([0] + selected).enumerated()), id: \.element) { index, id in
            HStack {
              Text(name(id))
              Spacer()
              Amount(value: shares[index], size: 19)
            }.transition(reduce ? .identity : .scale(scale: 0.85, anchor: .leading).combined(with: .opacity))
          }
        }.surface()
        Picker("Transfer category", selection: $transfer) {
          Text("Choose a transfer category").tag(0)
          ForEach(transfers) { Text($0.name).tag($0.id) }
        }
        Text("Your share stays in spending. Everyone else’s share moves to their owes-me account.")
          .font(.footnote).foregroundStyle(Color.muted)
        if shares.last == 0 {
          Text("Allow at least one cent per person.").font(.footnote).foregroundStyle(.red)
        }
        if transfers.isEmpty {
          Text("Add a transfer category in Settings to save this split.").font(.footnote)
        }
        ActionButton(
          title: "Save Split", disabled: selected.isEmpty || transfer == 0 || shares.last == 0
        ) {
          saving = true
          defer { saving = false }
          var body: [String: Any] = [
            "people": selected, "expected_cents": entry.amount, "category_id": transfer,
          ]
          if let revision = entry.revision { body["expected_revision"] = revision }
          let data = try await store.client.write("transactions/\(entry.id)/split", "POST", body)
          let rows = try JSONDecoder().decode([Entry].self, from: data)
          guard rows.contains(where: { $0.id == entry.id && $0.split_group != nil }) else {
            throw Failure("Couldn’t confirm the split. Refresh this purchase.")
          }
          completed?(rows)
          for row in rows { store.put(row) }
          dismiss()
          await store.refresh()
        }
      }.padding().animation(reduce ? nil : .spring(duration: 0.41, bounce: 0.21), value: selected)
        .sensoryFeedback(.selection, trigger: selected)
    }.screen().navigationTitle("Split").toolbar { if !saving { Close() } }
      .disabled(saving).interactiveDismissDisabled(saving)
      .onAppear {
        guard !initialized else { return }
        initialized = true
        if let initial, people.contains(where: { $0.id == initial }) { selected = [initial] }
        let previous = store.posted.first { e in
          e.split_group != nil && people.contains { $0.id == e.to_id }
            && transfers.contains { $0.id == e.category_id }
        }
        transfer = previous?.category_id ?? transfers.first { $0.name.localizedCaseInsensitiveContains("between accounts") }?.id ?? (transfers.count == 1 ? transfers[0].id : 0)
      }
      .sheet(isPresented: $adding) {
        NavigationStack {
          AddSplitPerson { id in
            if !selected.contains(id) { selected.append(id) }
          }
        }.feedback().privacyCover()
      }
  }
}

private struct AddSplitPerson: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let created: (Int) -> Void
  @State private var name = ""
  @State private var saving = false
  @FocusState private var focused: Bool
  var body: some View {
    let accountName = name.trimmed + " (owes me)"
    Form {
      Section {
        TextField("Person’s name", text: $name).focused($focused)
          .textContentType(.name).textInputAutocapitalization(.words)
      } footer: {
        Text("Tally will create a cash account called \(name.trimmed.isEmpty ? "Name (owes me)" : accountName) with a zero starting balance.")
      }
      ActionButton(title: "Add Person", symbol: "person.badge.plus", disabled: name.trimmed.isEmpty) {
        guard accountName.unicodeScalars.count <= 200 else { throw Failure("Choose a shorter name.") }
        guard !name.localizedCaseInsensitiveContains("owes me") else { throw Failure("Enter just the person’s name.") }
        saving = true
        defer { saving = false }
        struct Created: Decodable { let id: Int }
        let response = try await store.client.write("accounts", "POST", [
          "name": accountName, "kind": "cash", "start_balance": 0, "active": true,
        ])
        let id = try JSONDecoder().decode(Created.self, from: response).id
        await store.refresh()
        if store.ledger.account(id) != nil { created(id) }
        else { store.notice("Person saved. Refresh to see the new account.") }
        dismiss()
      }
    }.navigationTitle("Add Person").navigationBarTitleDisplayMode(.inline)
      .toolbar { if !saving { Close() } }.interactiveDismissDisabled(saving)
      .disabled(saving).onAppear { focused = true }
  }
}
