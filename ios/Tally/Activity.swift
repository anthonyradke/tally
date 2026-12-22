import SwiftUI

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

// Keep the tapped row in its section until the logo lands. An edit can change
// the date, sort position or even whether this entry matches the search.
@MainActor @Observable final class MerchantVisit: Identifiable {
  var entry: Entry
  var source: CGRect
  var header = CGRect.zero
  var moving = true
  let rows: [Entry]
  let pending: [BankRow]

  init(_ entry: Entry, source: CGRect, rows: [Entry], pending: [BankRow]) {
    self.entry = entry
    self.source = source
    self.rows = rows
    self.pending = pending
  }
}

private struct MerchantDetail: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  let visit: MerchantVisit
  @State private var expanded = false
  @State private var closing = false

  var body: some View {
    GeometryReader { proxy in
      let bounds = proxy.frame(in: .global)
      let target = expanded && !visit.header.isEmpty ? visit.header : visit.source
      NavigationStack {
        Detail(entry: visit.entry, visit: visit)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Close", systemImage: "xmark", action: close)
            }
          }
      }
      .opacity(expanded ? 1 : 0)
      .allowsHitTesting(expanded && !visit.moving)
      .accessibilityAction(.escape) { close() }
      Logo(name: visit.entry.what, category: store.ledger.category(visit.entry.category_id), size: 72)
        .opacity(visit.moving ? 1 : 0)
        .scaleEffect(target.width / 72)
        .position(x: target.midX - bounds.minX, y: target.midY - bounds.minY)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    .presentationBackground(.clear)
    .onChange(of: visit.header) { _, rect in
      guard !expanded, !closing, !rect.isEmpty else { return }
      withAnimation(reduce ? nil : .spring(duration: 0.43, bounce: 0.12)) {
        expanded = true
      } completion: {
        if !closing { visit.moving = false }
      }
    }
    .task {
      // A deleted entry has no header to measure.
      try? await Task.sleep(for: .milliseconds(450))
      guard !Task.isCancelled, !expanded, !closing else { return }
      visit.moving = false
      expanded = true
    }
  }

  private func close() {
    guard !closing else { return }
    closing = true
    visit.moving = !visit.header.isEmpty && visit.header.maxY > 0
    withAnimation(reduce ? nil : .smooth(duration: 0.32)) {
      expanded = false
    } completion: {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { dismiss() }
    }
  }
}

struct EntryRow: View {
  @AppStorage("activitySpacing") private var spacing = 11.0
  @Environment(Store.self) var store
  var entry: Entry
  var account: Account?
  var showDate = true
  var hideLogo = false
  var measureLogo: ((CGRect) -> Void)?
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
        .opacity(hideLogo ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measureLogo?($0) }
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
    }.padding(.vertical, spacing).contentShape(Rectangle()).accessibilityElement(children: .combine)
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
  var visit: MerchantVisit?
  var inspect: ((CGRect) -> Void)?
  @State private var deletingSplit = false
  @State private var bounds = CGRect.zero
  @State private var logo = CGRect.zero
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
      if selecting { select?() }
      else if let inspect, !logo.isEmpty { inspect(logo) }
      else { store.panel = .detail(entry) }
    } label: {
      HStack {
        if selecting {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
        }
        EntryRow(entry: entry, account: account, showDate: showDate, hideLogo: visit != nil) { rect in
          guard inspect != nil else { return }
          logo = rect
          if !rect.isEmpty { visit?.source = rect }
        }
      }
    }.buttonStyle(Press())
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
  private(set) var terms: [String] = []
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
    let original = query.split(whereSeparator: \.isWhitespace).map(String.init)
    let tokens = original.map { $0.lowercased() }
    let calendar = Date.gregorian
    var index = 0
    while index < tokens.count {
      let start = index
      // The chip and matcher consume the same range, including "last week" and "Jun 2026".
      defer { terms.append(original[start..<index].joined(separator: " ")) }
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

private struct ErasableFilter: View {
  let label: String
  let height: CGFloat
  let clear: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce
  @GestureState private var distance: CGFloat = 0
  @State private var width: CGFloat = 144
  private var threshold: CGFloat { max(32, width * 0.48) }

  var body: some View {
    let armed = abs(distance) >= threshold
    HStack(spacing: 0) {
      Text(label).lineLimit(1).padding(.leading, 12).frame(maxWidth: .infinity, alignment: .leading)
      Button(action: clear) {
        Image(systemName: "xmark.circle.fill").frame(width: height, height: height).contentShape(Rectangle())
      }.buttonStyle(Press())
    }
    .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
    .background(.tint.opacity(0.12), in: Capsule())
    .mask(alignment: distance >= 0 ? .trailing : .leading) {
      Rectangle().frame(width: reduce ? width : max(0, width - abs(distance)))
    }
    .overlay {
      if distance != 0 && !reduce {
        Image(systemName: "eraser.fill").foregroundStyle(.tint)
          .rotationEffect(.degrees(armed ? -18 : 8))
          .position(x: distance > 0 ? min(width, distance) : max(0, width + distance), y: height / 2)
          .allowsHitTesting(false)
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .contentShape(Capsule())
    .simultaneousGesture(DragGesture(minimumDistance: 10)
      .updating($distance) { value, distance, _ in
        if abs(value.translation.width) > abs(value.translation.height) {
          distance = value.translation.width
        }
      }
      .onEnded { value in
        if abs(value.translation.width) >= threshold && abs(value.translation.width) > abs(value.translation.height) {
          clear()
        }
      })
    .sensoryFeedback(.selection, trigger: armed) { _, crossed in crossed }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Remove filter, \(label)")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { clear() }
    .transition(reduce ? .identity : .opacity.combined(with: .scale(scale: 0.86)))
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
  @State private var visit: MerchantVisit?
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.dynamicTypeSize) private var typeSize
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
    let all = visit?.rows ?? page?.items ?? local(search)
    let pending = visit?.pending ?? pendingRows(search)
    VStack(spacing: 0) {
      controls(search.terms)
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
    .toolbar { ToolbarItem(placement: .topBarTrailing) { ReceiptGalleryLink() } }
    .sheet(isPresented: $showingFilter) { filterSheet.privacyCover() }
    .fullScreenCover(item: $visit) { visit in
      MerchantDetail(visit: visit).feedback().privacyCover()
    }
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
      showDate: dated, visit: visit?.entry.id == e.id ? visit : nil,
      inspect: reduce ? nil : { frame in
        let search = ActivitySearch(query, today: today.day)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          visit = MerchantVisit(e, source: frame, rows: page?.items ?? local(search), pending: pendingRows(search))
        }
      })
  }
  private func controls(_ terms: [String]) -> some View {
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
      chips(terms)
    }.padding(.horizontal, 12).padding(.vertical, 6).background(Color.canvas)
      .animation(reduce ? nil : .snappy, value: searching)
  }
  @ViewBuilder private func chips(_ terms: [String]) -> some View {
    let count = terms.count + accounts.count + (filter == 0 ? 0 : 1) + (order == 0 ? 0 : 1)
    if count > 0 {
      let columns = typeSize.isAccessibilitySize ? 1 : 2
      let height: CGFloat = typeSize.isAccessibilitySize ? 64 : 44
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns), spacing: 4) {
          ForEach(Array(terms.enumerated()), id: \.offset) { index, term in
            ErasableFilter(label: term, height: height) {
              var kept = terms
              kept.remove(at: index)
              query = kept.joined(separator: " ")
            }
          }
          if filter != 0 { ErasableFilter(label: filters[filter], height: height) { filter = 0 } }
          ForEach(accounts.sorted(), id: \.self) { id in
            ErasableFilter(label: store.ledger.account(id)?.name ?? "Account", height: height) { accounts.remove(id) }
          }
          if order != 0 { ErasableFilter(label: orders[order], height: height) { order = 0 } }
        }
      }.scrollBounceBehavior(.basedOnSize).frame(height: count > columns ? 2 * height + 4 : height)
        .animation(reduce ? nil : .snappy, value: count)
    }
  }
  var filterSheet: some View {
    NavigationStack {
      Form {
        Button("Reset Filters") { order = 0; accounts = []; filter = 0; query = "" }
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
  var visit: MerchantVisit?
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
            .background { MerchantHalo(color: category?.pigment.color ?? .ocean) }
            .opacity(visit?.moving == true ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { visit?.header = $0 }
            .onChange(of: e, initial: true) { _, latest in visit?.entry = latest }
            .padding(.vertical, 12)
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
      if let category {
        LabeledContent("Category") {
          HStack(spacing: 7) {
            Badge(category: category, size: 25)
            Text(category.name)
          }
        }
      }
      if let a = store.ledger.account(e.from_id) {
        LabeledContent(refund ? "Refund to" : "From", value: a.name)
      }
      if let a = store.ledger.account(e.to_id) { LabeledContent("To", value: a.name) }
      if !e.note.isEmpty { LabeledContent("Note", value: e.note) }
      if !e.tags.isEmpty { Text(e.tags.map { "#" + $0 }.joined(separator: " ")) }
      Divider()
      Button(e.receipt == nil ? "Add Receipt" : "Show Receipt", systemImage: "doc") { receipt = e }
        .frame(minHeight: 44)
    }.modifier(EntryPaper(tint: category?.pigment.color ?? .ocean))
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
          }.buttonStyle(Press())
        }
      }
    }
  }
}
