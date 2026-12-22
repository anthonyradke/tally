import SwiftUI

struct EntryRow: View {
  @Environment(Store.self) var store
  var entry: Entry
  var account: Account?
  var body: some View {
    let category = store.ledger.category(entry.category_id)
    let income = category?.flow == 1
    let value = account.map { entry.signed(for: $0) } ?? (income ? entry.amount : -entry.amount)
    let transfer = account == nil && category?.flow == 2
    HStack(spacing: 13) {
      Logo(name: entry.what, category: category)
      VStack(alignment: .leading, spacing: 4) {
        Text(entry.what.isEmpty ? category?.name ?? "Transaction" : entry.what).font(
          .body.weight(.medium))
        Text(category?.name ?? entry.date).font(.subheadline).foregroundStyle(Color.muted)
      }.lineLimit(1)
      Spacer(minLength: 4)
      if transfer {
        Image(systemName: "arrow.left.arrow.right").font(.caption2).foregroundStyle(Color.muted)
      }
      Amount(value: transfer ? entry.amount : value, size: 16, plus: !transfer)
        .foregroundStyle(transfer ? Color.muted : value > 0 ? Color.gain : .primary)
        .layoutPriority(1)
    }.padding(.vertical, 11).contentShape(Rectangle())
  }
}
struct EntryLink: View {
  @Environment(Store.self) var store
  let entry: Entry
  var account: Account?
  var select: (() -> Void)?
  var selecting = false
  var selected = false
  var body: some View {
    Button {
      if selecting { select?() } else { store.panel = .detail(entry) }
    } label: {
      HStack {
        if selecting {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
        }
        EntryRow(entry: entry, account: account)
      }
    }.buttonStyle(.plain)
      .swipeActions {
        Button("Delete", systemImage: "trash", role: .destructive) { store.delete(entry) }
      }
      .contextMenu {
        Button("Edit", systemImage: "pencil") { store.panel = .edit(entry) }
        Button("Ask About This", systemImage: "bubble.left") { store.panel = .ask([entry], "") }
        if let select { Button("Select", systemImage: "checkmark.circle", action: select) }
        Button("Hide Logo", systemImage: "eye.slash") { store.hide(entry.what) }
        Button("Delete", systemImage: "trash", role: .destructive) { store.delete(entry) }
      } preview: {
        VStack(spacing: 12) {
          Logo(name: entry.what, category: store.ledger.category(entry.category_id), size: 62)
          Text(entry.what).font(.headline)
          Amount(value: entry.amount, size: 36)
          Text(entry.date.day.label("MMMM d, yyyy")).foregroundStyle(Color.muted)
        }.padding(32).environment(store)
      }
  }
}
struct Pending: View {
  @Environment(Store.self) var store
  let row: BankRow
  @State private var expanded = false
  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      Text("Your bank can still change this amount. It stays out of spending until it posts.").font(
        .footnote
      ).foregroundStyle(Color.muted)
    } label: {
      HStack {
        Logo(name: row.name, category: store.ledger.category(row.category_id))
        Text(row.name).lineLimit(1)
        Spacer()
        Amount(value: row.amount, size: 16)
      }.opacity(0.68)
    }.padding(.vertical, 8)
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
  @State private var selection: [Entry] = []
  @State private var result: [Entry]?
  @State private var pull = 0
  @Namespace private var field
  private var parameters: [String: String] {
    [
      "q": query, "accounts": accounts.sorted().map(String.init).joined(separator: ","),
      "type": ["", "Spending", "Money in", "Transfer,Saving,Loan"][filter],
      "sort": order == 2 ? "amount" : "date",
      "dir": order == 1 ? "asc" : "desc", "limit": "100000", "exact_first": "0",
    ]
  }
  private var local: [Entry] {
    let rows = store.entries.filter { e in
      let cat = store.ledger.category(e.category_id)
      return (filter == 0 || cat?.flow == filter - 1)
        && (accounts.isEmpty || accounts.contains(e.from_id ?? -1)
          || accounts.contains(e.to_id ?? -1))
        && (query.isEmpty
          || [e.what, e.note, cat?.name ?? "", e.tags.joined(separator: " ")].joined(separator: " ")
            .localizedCaseInsensitiveContains(query))
    }
    if order == 1 { return rows.reversed() }
    return order == 2 ? rows.sorted { abs($0.amount) > abs($1.amount) } : rows
  }
  var body: some View {
    let all = result ?? local
    let rows = all.filter { $0.date <= store.ledger.today }
    let future = all.filter { $0.date > store.ledger.today }
    let pending = store.pending.filter {
      (accounts.isEmpty || accounts.contains($0.account_id ?? -1))
        && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        && (filter == 0 || store.ledger.category($0.category_id)?.flow == filter - 1)
    }
    let groups = Dictionary(grouping: rows, by: \.date)
    VStack(spacing: 0) {
      controls
      List {
        if !pending.isEmpty {
          Section("Pending") { ForEach(pending) { Pending(row: $0).cleanRow() } }
        }
        if !future.isEmpty {
          DisclosureGroup(isExpanded: $expanded) {
            ForEach(future.reversed()) { e in
              VStack(alignment: .leading) {
                Text(e.date.day.label("MMM d")).font(.caption)
                row(e)
              }
            }
          } label: {
            Label("Scheduled (\(future.count))", systemImage: "calendar.badge.clock").font(
              .subheadline.weight(.semibold))
          }
          .padding(.vertical, 10).cleanRow()
        }
        if order == 2 {
          ForEach(rows) { row($0).cleanRow() }
        } else {
          ForEach(groups.keys.sorted(by: order == 1 ? (<) : (>)), id: \.self) { day in
            let dayRows = groups[day] ?? []
            Section {
              ForEach(dayRows) { row($0).cleanRow() }
            } header: {
              header(day, dayRows)
            }
          }
        }
        if all.isEmpty && pending.isEmpty { ContentUnavailableView.search(text: query).cleanRow() }
      }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Int.self) { g in
          Int(max(0, -g.contentOffset.y - g.contentInsets.top))
        } action: { _, n in
          pull = max(n, pull)
        }.onScrollPhaseChange { old, new in
          if old == .interacting && new != .interacting {
            if pull >= 104 {
              Task { await store.refresh(sync: true) }
            } else if pull > 38 {
              openSearch()
            }
            pull = 0
          }
        }
    }
    .safeAreaInset(edge: .bottom) {
      if !selection.isEmpty {
        HStack {
          Button("Cancel") { selection = [] }
          Spacer()
          Button("Ask About These (\(selection.count))") {
            store.panel = .ask(selection, "")
            selection = []
          }.bold()
        }.padding().glassEffect().padding(.horizontal)
      }
    }
    .page("Activity")
    .sheet(isPresented: $showingFilter) { filterSheet }
    .task(id: parameters.descriptionSorted + String(store.revision)) {
      result = nil
      do {
        try await Task.sleep(for: .milliseconds(150))
        let page = try await store.client.get("transactions", Page.self, query: parameters)
        if !Task.isCancelled { result = page.items }
      } catch {}
    }
    .onChange(of: store.entries) { _, _ in result = nil }
  }
  func header(_ date: String, _ rows: [Entry]) -> some View {
    let sum = rows.reduce(0) { s, e in
      let flow = store.ledger.category(e.category_id)?.flow
      return s + (flow == 0 ? -e.amount : flow == 1 ? e.amount : 0)
    }
    let today = store.ledger.today
    let title =
      date == today
      ? "Today"
      : date == today.day.adding(.day, -1).key
        ? "Yesterday"
        : date.day.label(date.prefix(4) == today.prefix(4) ? "EEEE, MMM d" : "MMM d, yyyy")
    return HStack {
      Text(title)
      Spacer()
      if sum != 0 { Text(money(sum, plus: true)).monospacedDigit() }
    }
    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted).textCase(nil)
  }
  func row(_ e: Entry) -> some View {
    EntryLink(
      entry: e,
      select: {
        if selection.contains(e) {
          selection.removeAll { $0.id == e.id }
        } else if selection.count < 20 {
          selection.append(e)
        } else {
          store.notice("Choose up to 20 transactions.")
        }
      }, selecting: !selection.isEmpty, selected: selection.contains(e))
  }
  func openSearch() {
    searching = true
    focused = true
  }
  var controls: some View {
    HStack(spacing: 8) {
      if searching {
        HStack {
          Image(systemName: "magnifyingglass").matchedGeometryEffect(id: "search", in: field)
          TextField("Search, #tag, last week, >50", text: $query).focused($focused)
            .autocorrectionDisabled()
          if !query.isEmpty {
            Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
          }
        }.padding(.horizontal, 12).frame(height: 42).background(Color.elevated, in: Capsule())
        Button("Cancel") {
          query = ""
          focused = false
          searching = false
        }
      } else {
        Segments(["All", "Spending", "Income", "Transfers"], $filter)
        Button {
          showingFilter = true
        } label: {
          Image(systemName: "line.3.horizontal.decrease").frame(width: 40, height: 40)
            .overlay(alignment: .topTrailing) {
              if !accounts.isEmpty {
                Text("\(accounts.count)").font(.caption2.bold()).padding(3).background(
                  Color.elevated, in: Circle())
              }
            }
        }.accessibilityLabel("Filter").buttonStyle(.plain).glassEffect(.regular.interactive())
        Button(action: openSearch) {
          Image(systemName: "magnifyingglass").matchedGeometryEffect(id: "search", in: field).frame(
            width: 40, height: 40)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive()).accessibilityLabel("Search")
      }
    }.padding(.horizontal, 12).padding(.vertical, 6).background(Color.canvas)
      .animation(.spring(duration: 0.34), value: searching)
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

struct Detail: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  var entry: Entry
  @State private var wash = Color.clear
  @State private var more: [Entry] = []
  @State private var split: [Entry] = []
  @State private var receipt = false
  @State private var edit = false
  @State private var asking = false
  struct Brand: Decodable {
    var color: String?
    var wash: Bool?
  }
  var body: some View {
    let e = store.entries.first { $0.id == entry.id } ?? entry
    let category = store.ledger.category(e.category_id)
    ScrollView {
      VStack(spacing: 18) {
        Logo(name: e.what, category: category, size: 72)
        Text(e.what).font(.title2.bold())
        Amount(value: e.amount)
        VStack(spacing: 14) {
          LabeledContent("Date", value: e.date.day.label("MMM d, yyyy"))
          if let category { LabeledContent("Category", value: category.name) }
          if let a = store.ledger.account(e.from_id) { LabeledContent("From", value: a.name) }
          if let a = store.ledger.account(e.to_id) { LabeledContent("To", value: a.name) }
          if !e.note.isEmpty { LabeledContent("Note", value: e.note) }
          if !e.tags.isEmpty { Text(e.tags.map { "#" + $0 }.joined(separator: " ")) }
          if e.receipt != nil { Button("Show Receipt", systemImage: "doc") { receipt = true } }
        }.surface()
        Button("Ask About This", systemImage: "bubble.left") { asking = true }.buttonStyle(.glass)
        group("Split purchase", split)
        group("More at " + e.what, more)
        if !store.hiddenLogos.contains(e.what) {
          Button("Hide Logo") {
            wash = .clear
            store.hide(e.what)
          }
        }
        Button("Delete Transaction", role: .destructive) {
          store.delete(e)
          dismiss()
        }
      }.padding()
    }.background(
      LinearGradient(
        colors: [wash.opacity(0.16), .canvas, .canvas], startPoint: .top, endPoint: .bottom
      ).ignoresSafeArea()
    )
    .navigationBarTitleDisplayMode(.inline).toolbar { Button("Edit") { edit = true } }
    .sheet(isPresented: $edit) { NavigationStack { Editor(entry: e) }.feedback() }
    .sheet(isPresented: $asking) { NavigationStack { Ask(entries: [e], prompt: "") }.feedback() }
    .sheet(isPresented: $receipt) { if let file = e.receipt { Receipt(file: file) } }
    .task(id: e) {
      wash = .clear
      split = []
      more =
        (try? await store.client.get(
          "transactions", Page.self, query: ["what": e.what, "limit": "6"]))?.items.filter {
          $0.id != e.id
        } ?? []
      if let id = e.split_group {
        split =
          (try? await store.client.get("transactions", Page.self, query: ["group": id]))?.items
          ?? []
      }
      if !store.hiddenLogos.contains(e.what),
        let brand = try? await store.client.get("logo/color", Brand.self, query: ["name": e.what]),
        brand.wash == true,
        let hex = brand.color, let rgb = Int(hex.replacingOccurrences(of: "#", with: ""), radix: 16)
      {
        wash = Color(rgb: rgb)
      }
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
struct Receipt: View {
  let file: String
  @State var zoom: CGFloat = 1
  @State var base: CGFloat = 1
  var body: some View {
    NavigationStack {
      GeometryReader { g in
        ScrollView([.horizontal, .vertical]) {
          RemoteImage(path: "receipts/" + file, fit: true) { ProgressView() }
            .frame(width: g.size.width * zoom, height: g.size.height * zoom).clipped()
        }.simultaneousGesture(
          MagnifyGesture().onChanged { zoom = min(5, max(1, base * $0.magnification)) }.onEnded {
            _ in base = zoom
          })
      }.navigationTitle("Receipt").toolbar { Close() }
    }
  }
}
