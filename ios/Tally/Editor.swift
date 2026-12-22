import SwiftUI

struct Editor: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  let entry: Entry?
  @State private var name = ""
  @State private var note = ""
  @State private var digits = DecimalPad()
  var amount: Int { digits.cents }
  @State private var flow = 0
  @State private var refund = false
  @State private var category = 0
  @State private var from = 0
  @State private var to = 0
  @State private var date = Date.now
  @State private var same: Similar?
  @State private var remember = false
  @State private var all = false
  @State private var shake = 0
  @State private var initialized = false
  @FocusState private var focused: Bool
  var chosen: Category? { store.ledger.category(category) }
  var matches: [Entry] {
    var seen = Set<String>()
    return store.posted.filter { e in
      !e.what.isEmpty && (name.isEmpty || e.what.localizedCaseInsensitiveContains(name))
        && seen.insert(e.what.lowercased()).inserted
        && store.ledger.category(e.category_id)?.flow == flow
    }.prefix(6).map { $0 }
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        Segments(
          ["Expense", "Income", "Transfer"],
          Binding(
            get: { flow },
            set: {
              flow = $0
              defaults()
            }))
        Amount(value: amount, size: 58).frame(height: 76)
          .modifier(Shake(count: CGFloat(shake))).animation(.linear(duration: 0.32), value: shake)
          .onTapGesture { focused = false }
        HStack {
          Image(systemName: "storefront").foregroundStyle(Color.muted)
          TextField(
            "Merchant or name", text: $name,
            prompt: Text("Merchant or name").foregroundStyle(Color.muted)
          ).focused($focused).submitLabel(.done)
          if flow == 0 {
            Button(refund ? "Refund ✓" : "Refund") { refund.toggle() }.font(
              .footnote.weight(.semibold)
            ).buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 7)
              .foregroundStyle(refund ? Color.ocean : Color.muted)
              .background(refund ? Color.ocean.opacity(0.14) : Color.elevated, in: Capsule())
          }
        }.surface(12, radius: 19)
        if focused && !matches.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack {
              ForEach(matches) { e in
                Button(e.what) {
                  name = e.what
                  category = e.category_id
                  from = e.from_id ?? 0
                  to = e.to_id ?? 0
                  focused = false
                }
                .buttonStyle(.bordered).lineLimit(1)
              }
            }
          }
        }
        VStack(spacing: 5) {
          HStack {
            CategoryPicker(category: $category, flow: flow)
            Spacer()
            DatePicker("Date", selection: $date, displayedComponents: .date).labelsHidden()
          }
          Divider()
          HStack {
            if flow != 1 { AccountPicker(title: "From", id: $from) }
            if flow == 2 {
              Spacer()
              Image(systemName: "arrow.right").foregroundStyle(Color.muted)
              Spacer()
            }
            if flow != 0 {
              AccountPicker(title: "To", id: $to, optional: flow == 2 && chosen?.type != "Transfer")
            }
            if flow != 2 {
              Spacer()
              TextField("Note", text: $note, prompt: Text("Note").foregroundStyle(Color.muted))
                .multilineTextAlignment(.trailing).focused($focused)
            }
          }.frame(minHeight: 36)
          if flow == 2 {
            TextField("Note", text: $note, prompt: Text("Note").foregroundStyle(Color.muted))
              .focused($focused)
          }
        }.surface(14, radius: 20)
        if let entry, category != entry.category_id || name != entry.what {
          VStack(spacing: 8) {
            if let same, same.count > 0 {
              Toggle("Also update \(same.count) other entries", isOn: $all)
            }
            if flow != 2 { Toggle("Remember for future", isOn: $remember) }
          }.font(.subheadline).surface(14, radius: 20)
        }
      }.padding(.horizontal, 18).padding(.top, 8)
    }.scrollDismissesKeyboard(.interactively)
      .safeAreaInset(edge: .bottom) {
        VStack(spacing: 10) {
          if !focused { Keypad(digits: $digits, shake: $shake) }
          // This bar follows the keyboard safe area, including interactive dismissal.
          HStack(spacing: 12) {
            LiftConfirmButton(
              title: entry == nil ? "Add Transaction" : "Save",
              symbol: entry == nil ? "plus" : "checkmark", dim: amount == 0,
              finished: { dismiss() },
              action: save)
            if focused {
              Button("Done") { focused = false }.buttonStyle(.glass).controlSize(.large)
                .accessibilityIdentifier("entryKeyboardDone")
            }
          }
        }.padding(.horizontal, 18).padding(.vertical, 8).background(Color.canvas)
      }.screen().navigationTitle(entry == nil ? "New Transaction" : "Edit Transaction")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Close() }
      .sensoryFeedback(.error, trigger: shake)
      .task {
        guard !initialized else { return }
        initialized = true
        if let entry {
          name = entry.what
          note = entry.note
          digits = DecimalPad(cents: abs(entry.amount))
          refund = entry.amount < 0
          category = entry.category_id
          flow = chosen?.flow ?? 0
          from = entry.from_id ?? 0
          to = entry.to_id ?? 0
          date = entry.date.day
          same = try? await store.client.get("names/same/\(entry.id)", Similar.self)
        } else {
          date = store.ledger.today.day
          defaults()
        }
      }
  }
  func defaults() {
    let active = store.ledger.accounts.filter(\.active)
    if !active.contains(where: { $0.id == from }) { from = active.first?.id ?? 0 }
    to = active.first { flow == 1 || $0.id != from }?.id ?? 0
    let cats = store.ledger.categories.filter { $0.active && $0.flow == flow }
    let recent = store.posted.first { e in cats.contains { $0.id == e.category_id } }
    category = recent?.category_id ?? cats.first?.id ?? 0
    refund = false
  }
  func save() async throws {
    guard amount > 0 else {
      shake += 1
      throw Failure("Enter an amount.")
    }
    guard let chosen, chosen.flow == flow else { throw Failure("Choose a category.") }
    let source = flow == 1 || from == 0 ? nil : from
    let target = flow == 0 || to == 0 ? nil : to
    guard flow == 1 || source != nil, !(flow == 1 || chosen.type == "Transfer") || target != nil,
      source != target
    else { throw Failure("Check the source and destination accounts.") }
    var e = entry ?? Entry(id: 0, date: date.key, what: "", category_id: category, amount: amount)
    e.what = name.trimmed
    e.note = note.trimmed
    e.date = date.key
    e.category_id = category
    e.amount = refund ? -amount : amount
    e.from_id = source
    e.to_id = target
    if let entry {
      store.edit(entry, to: e, others: all ? same?.ids ?? [] : [],
        remember: remember && flow != 2 && (entry.what != e.what || entry.category_id != e.category_id))
    } else {
      try store.enqueue(e)
    }
    focused = false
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
  var body: some View {
    Menu {
      if optional { Button("None") { id = 0 } }
      ForEach(store.ledger.accounts.filter { $0.active || $0.id == id }) { a in
        Button(a.name, systemImage: a.id == id ? "checkmark" : "creditcard") { id = a.id }
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "creditcard")
        Text(store.ledger.account(id)?.name ?? title).lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2)
      }.font(.subheadline.weight(.medium))
    }.accessibilityLabel(title + " account")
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
