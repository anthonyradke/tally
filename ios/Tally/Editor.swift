import SwiftUI

// Keep a separate route per segment. An automatic transfer always comes from one
// posted transaction, never from the position of an account in the wallet.
struct EntryRoute {
  var category = 0
  var from = 0
  var to = 0
  var choseFrom = false
  var choseTo = false
  var choseCategory = false

  func canReverse(in ledger: Ledger) -> Bool {
    guard from != to, let src = ledger.account(from), let dst = ledger.account(to),
      src.active, dst.active, let c = ledger.category(category), c.active,
      !c.name.localizedCaseInsensitiveContains("card payment"),
      !src.name.localizedCaseInsensitiveContains("owes me"),
      !dst.name.localizedCaseInsensitiveContains("owes me")
    else { return false }
    if c.type == "Saving" { return src.kind == "cash" && dst.kind == "cash" }
    return c.type == "Transfer" && ["cash", "card"].contains(src.kind)
      && ["cash", "card"].contains(dst.kind)
  }

  static func defaults(
    flow: Int, ledger: Ledger, recent: [Entry], category: Int? = nil, source: Int? = nil
  ) -> EntryRoute {
    let accounts = ledger.accounts.filter(\.active)
    let cash = accounts.filter { $0.kind == "cash" && !$0.name.localizedCaseInsensitiveContains("owes me") }
    let categories = ledger.categories.filter { $0.active && $0.flow == flow }
    let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    let fallback = cash.first?.id ?? 0
    if flow == 2 {
      let kinds = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.kind) })
      if let match = recent.first(where: { e in
        guard let c = byID[e.category_id], category == nil || category == c.id,
          e.split_group == nil, e.amount > 0, let from = e.from_id,
          let kind = kinds[from], kind == "cash" || kind == "card", source == nil || source == from
        else { return false }
        if let to = e.to_id {
          guard from != to, let destination = kinds[to] else { return false }
          if c.name.localizedCaseInsensitiveContains("card payment") {
            return kind == "cash" && destination == "card"
          }
          if c.type == "Loan" { return destination == "loan" }
          if c.type == "Saving" { return destination == "cash" || destination == "investment" }
          return destination == "cash" || destination == "card"
        }
        return c.type != "Transfer"
      }) {
        return EntryRoute(category: match.category_id, from: match.from_id ?? 0, to: match.to_id ?? 0)
      }
      return EntryRoute(category: category ?? categories.first?.id ?? 0, from: source ?? fallback)
    }
    let match = recent.first { byID[$0.category_id] != nil }
    let account = flow == 1 ? match?.to_id : match?.from_id
    let id = cash.first { $0.id == account }?.id ?? fallback
    return EntryRoute(
      category: match?.category_id ?? categories.first?.id ?? 0,
      from: flow == 0 ? id : 0, to: flow == 1 ? id : 0)
  }
}

struct Editor: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  var entry: Entry? = nil
  var queuedID: UUID?
  var saved: ((Entry) -> Void)?
  var initialCents: Int = 0
  var initialFlow: Int = 0
  @State private var original: Entry?
  @State private var name = ""
  @State private var note = ""
  @State private var digits = DecimalPad()
  @State private var flow = 0
  @State private var refund = false
  @State private var route = EntryRoute()
  @State private var routes: [Int: EntryRoute] = [:]
  @State private var date = Date.now
  @State private var same: Similar?
  @State private var remember = false
  @State private var all = false
  @State private var shake = 0
  @State private var initialized = false
  @State private var saving = false
  @State private var failure: String?
  private enum Field { case merchant, note }
  @FocusState private var focused: Field?

  private var chosen: Category? { store.ledger.category(route.category) }
  private var isRefund: Bool { flow == 0 && refund }
  private var today: Date {
    store.offline || store.revision == 0 ? .now : store.ledger.today.day
  }
  private var matches: [Entry] {
    var seen = Set<String>()
    var suggestions: [Entry] = []
    for e in store.posted {
      guard !e.what.isEmpty, name.isEmpty || e.what.localizedCaseInsensitiveContains(name),
        let c = store.ledger.category(e.category_id), c.flow == flow, c.active,
        seen.insert(e.what.lowercased()).inserted else { continue }
      suggestions.append(e)
      if suggestions.count == 6 { break }
    }
    return suggestions
  }
  private var filingChanged: Bool {
    guard let original, queuedID == nil else { return false }
    return route.category != original.category_id || name.trimmed != original.what
  }
  private var validation: String? {
    if digits.cents > 1_000_000_000_000 { return "The maximum amount is $10,000,000,000." }
    if name.trimmed.unicodeScalars.count > 200 { return "Use at most 200 characters for the name." }
    if note.trimmed.unicodeScalars.count > 2000 { return "Use at most 2,000 characters for the note." }
    let start = store.ledger.start
    if date.key < start && (queuedID != nil || date.key != original?.date) {
      return "Choose a date on or after \(start.day.label("MMM d, yyyy"))."
    }
    let future = today.adding(.year, 10)
    let last = future.adding(.day, min(0, 28 - Date.gregorian.component(.day, from: future)))
    if date.key > last.key { return "Choose a date by \(last.label("MMM d, yyyy"))." }
    guard let chosen, chosen.flow == flow else { return "Choose a category." }
    if flow != 1 && store.ledger.account(route.from) == nil { return "Choose a source account." }
    if flow == 1 || chosen.type == "Transfer" || (flow == 2 && route.to != 0) {
      if store.ledger.account(route.to) == nil { return "Choose a destination account." }
    }
    if flow == 2 && route.from == route.to { return "Choose two different accounts." }
    return nil
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        Segments(["Expense", "Income", "Transfer"], Binding(get: { flow }, set: { switchFlow($0) }))
        if flow == 2 {
          TransferDial(
            digits: $digits, from: source, to: destination, optional: chosen?.type != "Transfer",
            shake: shake, dismissKeyboard: { focused = nil },
            canSwap: route.canReverse(in: store.ledger), swapAccounts: {
              guard route.canReverse(in: store.ledger) else { return }
              let previous = route
              route.from = previous.to
              route.to = previous.from
              route.choseTo = true
              route.choseFrom = true
              focused = nil
            })
        } else {
          Text((isRefund ? "+" : "") + digits.display)
            .font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.42).frame(height: 68)
            .foregroundStyle(isRefund ? Color.gain : Color.primary)
            .modifier(Shake(count: reduce ? 0 : CGFloat(shake)))
            .animation(reduce ? nil : .linear(duration: 0.32), value: shake)
            .onTapGesture { focused = nil }
        }
        merchant
        details
        if flow == 2, chosen?.name.localizedCaseInsensitiveContains("card payment") == true,
          let destination = store.ledger.account(route.to), destination.kind != "card" {
          Label("This payment goes to \(destination.name). Choose a card to reduce its balance.",
            systemImage: "exclamationmark.triangle")
            .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        }
        if filingChanged { filing }
        if let message = validation ?? failure {
          Label(message, systemImage: "exclamationmark.circle")
            .font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
        }
      }.padding(.horizontal, 18).padding(.top, 8)
    }.scrollDismissesKeyboard(.interactively)
      .safeAreaInset(edge: .bottom) { controls }
      .screen().navigationTitle(entry == nil ? "New Transaction" : queuedID == nil ? "Edit Transaction" : "Edit Waiting Entry")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { if !saving { Close() } }
      .disabled(saving || !initialized)
      .interactiveDismissDisabled(saving)
      .sensoryFeedback(.error, trigger: shake)
      .onChange(of: filingChanged) { _, changed in
        if !changed { all = false; remember = false }
      }
      .task {
        if !initialized {
          if let entry {
            original = entry
            name = entry.what
            note = entry.note
            digits = DecimalPad(cents: abs(entry.amount))
            flow = store.ledger.category(entry.category_id)?.flow ?? 0
            refund = flow == 0 && entry.amount < 0
            route = EntryRoute(category: entry.category_id, from: entry.from_id ?? 0,
              to: entry.to_id ?? 0, choseFrom: entry.from_id != nil, choseTo: entry.to_id != nil,
              choseCategory: true)
            date = entry.date.day
          } else {
            flow = initialFlow
            digits = DecimalPad(cents: initialCents)
            date = today
            route = EntryRoute.defaults(flow: flow, ledger: store.ledger, recent: store.posted)
          }
          initialized = true
        }
        if let original, queuedID == nil, same == nil {
          same = try? await store.client.get("names/same/\(original.id)", Similar.self)
        }
      }
  }

  @ViewBuilder private var merchant: some View {
    HStack {
      Image(systemName: "storefront").foregroundStyle(Color.muted)
      TextField("Merchant or name", text: $name)
        .focused($focused, equals: .merchant).submitLabel(.done)
      if flow == 0 {
        Button {
          refund.toggle()
        } label: {
          Label("Refund", systemImage: refund ? "checkmark.circle.fill" : "arrow.uturn.backward")
            .font(.footnote.weight(.semibold)).padding(.horizontal, 10).frame(minHeight: 36)
            .foregroundStyle(refund ? Color.gain : Color.muted)
            .background(refund ? Color.gain.opacity(0.14) : Color.elevated, in: Capsule())
        }.buttonStyle(Press()).accessibilityAddTraits(refund ? .isSelected : [])
      }
    }.surface(10, radius: 19)
    if focused == .merchant {
      let suggestions = matches
      if !suggestions.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(suggestions) { e in
              Button(e.what) {
                name = e.what
                if !route.choseCategory && original == nil { chooseCategory(e.category_id) }
                focused = nil
              }.buttonStyle(.bordered).lineLimit(1)
            }
          }
        }
      }
    }
  }

  private var details: some View {
    VStack(spacing: 8) {
      HStack {
        CategoryPicker(category: Binding(get: { route.category }, set: { chooseCategory($0) }), flow: flow)
        Spacer()
        DatePicker("Date", selection: $date, displayedComponents: .date).labelsHidden()
      }
      Divider()
      if flow == 2 {
        noteField
      } else {
        HStack {
          if flow == 0 {
            AccountPicker(title: isRefund ? "Refund to" : "From", id: source)
          } else {
            AccountPicker(title: "To", id: destination)
          }
          Spacer()
          noteField.multilineTextAlignment(.trailing)
        }
      }
    }.surface(14, radius: 20)
  }

  private var noteField: some View {
    TextField("Note", text: $note).focused($focused, equals: .note).submitLabel(.done)
  }

  private var source: Binding<Int> {
    Binding(get: { route.from }, set: { id in
      route.from = id
      route.choseFrom = true
      if flow == 2 && route.to == id {
        route.to = 0
        route.choseTo = false
      }
    })
  }

  private var destination: Binding<Int> {
    Binding(get: { route.to }, set: { route.to = $0; route.choseTo = true })
  }

  private var filing: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let same, same.count > 0 {
        if same.count == same.ids.count && same.count <= 5000 {
          Toggle("Also update \(same.count) other entries", isOn: $all)
        } else {
          Text("Too many matches to update together. Only this entry will change.").font(.footnote)
        }
      }
      if flow != 2 {
        Toggle("Automatically file future matches", isOn: $remember)
        if remember {
          Text("This saves a rule for this merchant and can replace an existing match.")
            .font(.footnote).foregroundStyle(Color.muted)
        }
      }
    }.font(.subheadline).surface(14, radius: 20)
  }

  private var controls: some View {
    VStack(spacing: 10) {
      if focused == nil { Keypad(digits: $digits, shake: $shake) }
      HStack(spacing: 12) {
        LiftConfirmButton(
          title: entry == nil ? "Add Transaction" : queuedID == nil ? "Save" : "Save & Retry",
          symbol: entry == nil ? "plus" : "checkmark", dim: digits.cents == 0 || validation != nil,
          finished: { dismiss() }, action: save)
        if focused != nil {
          Button("Done") { focused = nil }.buttonStyle(.glass).controlSize(.large)
            .accessibilityIdentifier("entryKeyboardDone")
        }
      }
    }.padding(.horizontal, 18).padding(.vertical, 8).background(Color.canvas)
  }

  private func switchFlow(_ next: Int) {
    guard next != flow else { return }
    routes[flow] = route
    let source = routes[0].flatMap { $0.choseFrom ? $0.from : nil }
    route = routes[next] ?? EntryRoute.defaults(
      flow: next, ledger: store.ledger, recent: store.posted, source: next == 2 ? source : nil)
    if next == 2 && source != nil { route.choseFrom = true }
    flow = next
    remember = false
    all = false
  }

  private func chooseCategory(_ id: Int) {
    route.choseCategory = true
    guard route.category != id else { return }
    route.category = id
    if flow == 2 && !route.choseTo {
      let suggestion = EntryRoute.defaults(
        flow: flow, ledger: store.ledger, recent: store.posted, category: id,
        source: route.choseFrom ? route.from : nil)
      if !route.choseFrom { route.from = suggestion.from }
      route.to = suggestion.to
    }
  }

  private func save() async throws {
    guard digits.cents > 0 else {
      shake += 1
      throw Failure("Enter an amount.")
    }
    if let validation { throw Failure(validation) }
    var e = original ?? Entry(id: 0, date: date.key, what: "", category_id: route.category, amount: digits.cents)
    e.what = name.trimmed
    e.note = note.trimmed
    e.date = date.key
    e.category_id = route.category
    e.amount = isRefund ? -digits.cents : digits.cents
    e.from_id = flow == 1 ? nil : route.from
    e.to_id = flow == 0 || route.to == 0 ? nil : route.to
    saving = true
    failure = nil
    do {
      if let queuedID {
        var queue = store.waiting
        guard !store.flushing, let index = queue.firstIndex(where: { $0.id == queuedID }),
          queue[index].entry == original, queue[index].error != nil
        else { throw Failure("This entry is sending or has changed. Check Waiting to Send.") }
        queue[index].entry = e
        queue[index].error = nil
        try store.setQueue(queue)
        Task { await store.flush() }
      } else if let original {
        let others = all && filingChanged ? same?.ids ?? [] : []
        let confirmed = try await store.edit(original, to: e, others: others,
          remember: remember && flow != 2 && filingChanged)
        saved?(confirmed)
      } else {
        try store.enqueue(e)
      }
      focused = nil
    } catch {
      saving = false
      if let problem = error as? Failure {
        failure = problem.status == 409
          ? "This entry changed. Your draft is still here. Reopen the transaction to review the latest version."
          : problem.localizedDescription
      } else {
        failure = "Couldn’t confirm the save. Your draft is still here. Check your connection and retry."
      }
      throw error
    }
  }
}
struct CategoryPicker: View {
  @Environment(Store.self) var store
  @Binding var category: Int
  var flow: Int?
  var body: some View {
    let cat = store.ledger.category(category)
    Menu {
      ForEach(
        store.ledger.categories.filter {
          ($0.active || $0.id == category) && (flow == nil || $0.flow == flow)
        }
      ) { c in
        Button(c.name, systemImage: c.id == category ? "checkmark" : c.symbol) { category = c.id }
      }
    } label: {
      HStack {
        IconBloom(category: cat, size: 29, trigger: category)
        Text(cat?.name ?? "Category").lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2)
      }
      .font(.subheadline.weight(.medium))
    }
  }
}
struct AccountPicker: View {
  @Environment(Store.self) var store
  var title: String
  @Binding var id: Int
  var optional = false
  var transferTint: Color?
  var excluding: Int?
  var body: some View {
    Menu {
      if optional { Button("None") { id = 0 } }
      ForEach(store.ledger.accounts.filter { ($0.active || $0.id == id) && $0.id != excluding }) { a in
        Button(a.name, systemImage: a.id == id ? "checkmark" : "creditcard") { id = a.id }
      }
    } label: {
      let account = store.ledger.account(id)
      if let transferTint {
        HStack(spacing: 9) {
          let tint = account == nil ? Color.muted : transferTint
          Image(systemName: account?.glyph ?? "wallet.bifold")
            .font(.footnote.bold()).foregroundStyle(tint)
            .frame(width: 28, height: 28).background(tint.opacity(0.14), in: Circle())
          Text(title).foregroundStyle(Color.muted)
          Text(account?.name ?? (optional ? "None" : "Choose")).lineLimit(2)
            .foregroundStyle(Color.primary)
          Spacer(minLength: 0)
          Image(systemName: "chevron.down").font(.caption2).foregroundStyle(Color.muted)
        }.font(.subheadline.weight(.semibold)).frame(minHeight: 48).contentShape(Rectangle())
      } else {
        HStack(spacing: 5) {
          Image(systemName: "creditcard")
          Text(account?.name ?? title).lineLimit(1)
          Image(systemName: "chevron.down").font(.caption2)
        }
        .font(.subheadline.weight(.medium))
      }
    }.frame(minHeight: 36).accessibilityLabel(title + " account")
      .accessibilityValue(store.ledger.account(id)?.name ?? (optional ? "None" : "Choose"))
  }
}
struct Shake: GeometryEffect {
  var count: CGFloat
  var animatableData: CGFloat {
    get { count }
    set { count = newValue }
  }
  func effectValue(size: CGSize) -> ProjectionTransform {
    ProjectionTransform(CGAffineTransform(translationX: sin(count * .pi * 6) * 7, y: 0))
  }
}
struct DecimalPad {
  private(set) var text = ""
  var cents: Int { parseCents(text) ?? 0 }
  var display: String {
    let dollars = String(money(cents).dropLast(3))
    if let dot = text.firstIndex(of: ".") { return dollars + String(text[dot...]) }
    return text.isEmpty ? "$0.00" : dollars
  }
  init(cents: Int = 0) {
    if cents > 0 {
      text = String(cents / 100)
      if cents % 100 != 0 { text += String(format: ".%02d", cents % 100) }
    }
  }
  mutating func erase() { if !text.isEmpty { text.removeLast() } }
  mutating func enter(_ key: String) -> Bool {
    if key == "." {
      guard !text.contains(".") else { return false }
      text = text.isEmpty ? "0." : text + "."
      return true
    }
    guard key.count == 1, let digit = Int(key), (0...9).contains(digit) else { return false }
    if let dot = text.firstIndex(of: ".") {
      guard text[dot...].count < 3 else { return false }
    } else if text.count >= 9 {
      return false
    }
    text = text == "0" ? key : text + key
    return true
  }
}
struct Keypad: View {
  @Binding var digits: DecimalPad
  @Binding var shake: Int
  @State private var holding = false
  var body: some View {
    VStack(spacing: 6) {
      ForEach(0..<4, id: \.self) { r in
        HStack(spacing: 8) {
          ForEach(0..<3, id: \.self) { c in
            let key = ["1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "0", "delete"][r * 3 + c]
            if key == "delete" {
              Image(systemName: "delete.backward").font(.title2)
                .frame(maxWidth: .infinity, minHeight: 54).contentShape(Rectangle())
                .gesture(
                  DragGesture(minimumDistance: 0).onChanged { _ in
                    if !holding {
                      holding = true
                      digits.erase()
                    }
                  }.onEnded { _ in holding = false }
                )
                .task(id: holding) {
                  guard holding else { return }
                  do {
                    try await Task.sleep(for: .milliseconds(350))
                    var delay = 130
                    while !digits.text.isEmpty && holding {
                      digits.erase()
                      try await Task.sleep(for: .milliseconds(delay))
                      delay = max(45, delay - 18)
                    }
                  } catch {}
                }.accessibilityLabel("Delete digit").accessibilityAddTraits(.isButton)
                .accessibilityAction { digits.erase() }
            } else {
              Button {
                if !digits.enter(key) { shake += 1 }
              } label: {
                Text(key).font(.system(size: 27, weight: .medium, design: .rounded)).frame(
                  maxWidth: .infinity, minHeight: 54
                )
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 17))
              }.buttonStyle(Press(scale: 0.95))
            }
          }
        }
      }
    }.sensoryFeedback(.impact(weight: .light), trigger: digits.text)
  }
}
