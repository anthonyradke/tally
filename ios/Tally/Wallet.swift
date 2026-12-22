import CoreMotion
import PhotosUI
import SwiftUI

private struct CardTerms: Decodable, Sendable {
  let limit_cents, statement_cents, payment_account_id: Int?
  let paid: Bool
  let due_date: String?
  let version: Int

  var due: String? {
    guard !paid, let amount = statement_cents, amount > 0 else { return nil }
    return due_date
  }
}

private struct BankBalance: Decodable, Sendable {
  let id, ledger: Int
  let current, available, pending, count, total, included, projected, reversals: Int?
  let balance_at: String?
  let failed: Bool
  var timestamp: Date? { balance_at.flatMap { try? Date($0, strategy: .iso8601) } }
  var stale: Bool { failed || (timestamp.map { $0.timeIntervalSinceNow < -86400 } ?? true) }
}

private struct WalletData: Decodable, Sendable {
  struct Check: Decodable, Sendable {
    let date: String
    let actual, expected: Int
  }
  let cards: [String: CardTerms]
  let valuations: [String: [String: Int]]
  let opened: [String: String]
  let banks: [String: BankBalance]?
  let checks: [String: Check]
}

@MainActor @Observable private final class WalletState {
  var data: WalletData?
  var failed = false
  private var request = 0

  func load(_ client: Client) async {
    request += 1
    let key = request
    let latest = try? await client.get("wallet", WalletData.self)
    guard !Task.isCancelled, key == request else { return }
    data = latest
    failed = latest == nil
  }
}

struct Wallet: View {
  @Environment(Store.self) var store
  @Namespace private var zoom
  @State private var detail: Account?
  @State private var expanded = false
  @State private var index: Int?
  @State private var ordering = false
  @State private var wallet = WalletState()
  @AppStorage("walletSummary") private var summary = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.dynamicTypeSize) private var type
  @State private var tilt = WalletTilt()
  @Environment(\.scenePhase) var phase

  private var deck: [Account] {
    store.ledger.accounts.filter { $0.active && ["card", "cash"].contains($0.kind) }
  }
  private var nextDue: Account? {
    guard let cards = wallet.data?.cards else { return nil }
    return deck.filter { cards[String($0.id)]?.due != nil }.min {
      (cards[String($0.id)]?.due ?? "") < (cards[String($1.id)]?.due ?? "")
    }
  }

  var body: some View {
    let ledger = store.ledger
    ScrollView {
      VStack(alignment: .leading, spacing: 13) {
        HStack {
          Text("Wallet").font(.title3.bold())
          Spacer()
          Button(summary ? "Hide summary" : "Show summary", systemImage: summary ? "eye.slash" : "eye") {
            summary.toggle()
            index = nil
          }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
          if deck.count > 1 {
            Button("Reorder", systemImage: "arrow.up.arrow.down") { ordering = true }
              .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            if !type.isAccessibilitySize {
              Button(expanded ? "Stack" : "Expand") { expanded.toggle() }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
          }
        }
        if summary { BalanceHistory(data: wallet.data, index: $index) }
        if wallet.failed {
          Button("Wallet details unavailable. Retry") { Task { await wallet.load(store.client) } }
        } else if let card = nextDue, let due = wallet.data?.cards[String(card.id)]?.due {
          Button {
            detail = card
          } label: {
            HStack {
              Image(systemName: "calendar")
              Text(card.name).lineLimit(1)
              Spacer()
              Text("\(due < ledger.today ? "Past due" : "Due") \(due.day.label("MMM d, yyyy")) · Manual")
              Image(systemName: "chevron.right")
            }.font(.footnote.weight(.medium))
          }
        }
        if !deck.isEmpty { stack }
        group("Investments", ledger.accounts.filter { $0.active && $0.kind == "investment" })
        group("Loans", ledger.accounts.filter { $0.active && $0.kind == "loan" })
        group(
          "Hidden accounts",
          ledger.accounts.filter { !$0.active && (ledger.current?.balance($0.id) ?? 0) != 0 })
        Button {
          store.panel = .banks
        } label: {
          HStack {
            Label("Connected Banks", systemImage: "building.columns")
            Spacer()
            Text("\(store.banks.items.count)")
            Image(systemName: "chevron.right").font(.caption)
          }
          .surface()
        }.buttonStyle(Press())
      }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 112).wave(
        String(store.syncPulse))
    }.refreshable { await store.refreshWithStatus() }
      .task(id: store.revision) { await wallet.load(store.client) }
      .sheet(isPresented: $ordering) { WalletOrder(cards: deck).privacyCover() }
      .navigationDestination(item: $detail) { a in
        if reduced {
          AccountDetail(account: a, wallet: wallet)
        } else {
          AccountDetail(account: a, wallet: wallet).navigationTransition(.zoom(sourceID: a.id, in: zoom))
        }
      }
      .overlay {
        if detail != nil && !reduced {
          Color.black.opacity(0.25).ignoresSafeArea().allowsHitTesting(false)
        }
      }
      .background { Contours().ignoresSafeArea() }
      .page("Accounts").overlay(alignment: .top) { SyncPill() }
      .onChange(of: !reduced && phase == .active, initial: true) { _, on in tilt.enable(on) }
      .onAppear { tilt.enable(!reduced && phase == .active) }
      .onDisappear { tilt.enable(false) }
  }

  private var stack: some View {
    let open = expanded || type.isAccessibilitySize
    let step: CGFloat = open ? 208 : type > .large ? 92 : 78
    return ZStack(alignment: .top) {
      ForEach(Array(deck.enumerated()), id: \.element.id) { i, a in
        Button { detail = a } label: {
          Card(account: a, tilt: tilt, compact: !open)
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: a.id, in: zoom)
        .accessibilityIdentifier("wallet-\(a.id)")
        .offset(y: CGFloat(i) * step)
        .zIndex(Double(i))
      }
    }.frame(height: (open ? 192 : 150) + CGFloat(deck.count - 1) * step, alignment: .top)
      .animation(reduced ? nil : .spring(duration: 0.46, bounce: 0.18), value: open)
      .animation(reduced ? nil : .snappy, value: deck.map(\.id))
  }
  @ViewBuilder func group(_ title: String, _ accounts: [Account]) -> some View {
    if !accounts.isEmpty {
      Text(title).font(.headline).padding(.top, 24)
      ForEach(accounts) { a in
        NavigationLink {
          AccountDetail(account: a, wallet: wallet)
        } label: {
          HStack {
            Image(systemName: a.glyph).foregroundStyle(Color.ocean).frame(width: 36, height: 36)
            Text(a.name).lineLimit(1)
            Spacer()
            if let value = store.ledger.current?.balances[String(a.id)] {
              VStack(alignment: .trailing) {
                Amount(value: value, size: 17)
                if a.valued, let month = store.ledger.current?.month,
                  wallet.data?.valuations[String(a.id)]?[month] == nil {
                  Text("Estimate").font(.caption).foregroundStyle(.secondary)
                }
              }
            } else { Text("—") }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
          }
        }.buttonStyle(.plain)
      }
    }
  }
}

private struct WalletOrder: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State var cards: [Account]
  var body: some View {
    NavigationStack {
      List {
        ForEach(cards) { a in Label(a.name, systemImage: a.glyph) }
          .onMove { cards.move(fromOffsets: $0, toOffset: $1) }
      }.environment(\.editMode, .constant(.active))
        .navigationTitle("Reorder Wallet").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) { Button("Done") { save() } }
        }
    }
  }

  private func save() {
    dismiss()
    let old = store.ledger.accounts
    let deck = old.filter { $0.active && ["card", "cash"].contains($0.kind) }
    guard Set(deck) == Set(cards), cards != deck else { return }
    var it = cards.makeIterator()
    let order = old.map { a in deck.contains(a) ? (it.next() ?? a) : a }
    store.commit("Wallet reordered") { forward in
      store.cache.ledger.accounts = forward ? order : old
    } save: {
      try await store.client.write("accounts/order", "PUT", ["ids": order.map(\.id)])
    } reverse: {
      try await store.client.write("accounts/order", "PUT", ["ids": old.map(\.id)])
    }
  }
}

private extension Account {
  var valued: Bool { kind == "investment" || kind == "loan" }
}

private struct BalanceHistory: View {
  @Environment(Store.self) var store
  var account: Account?
  let data: WalletData?
  @Binding var index: Int?

  private var tracked: [Account] {
    if let account { return account.valued ? [account] : [] }
    return store.ledger.accounts.filter(\.valued)
  }

  // Do not draw today's opening value backwards through unobserved months.
  // After the first observation the engine can carry it or estimate the loan.
  private var history: [Month] {
    let past = store.ledger.past
    guard !tracked.isEmpty else { return past }
    guard let data, let latest = past.last else { return Array(past.suffix(1)) }
    let first = data.valuations.mapValues { $0.keys.min() ?? latest.month }
    let unknown = past.lastIndex { row in
      tracked.contains { a in
        let key = String(a.id)
        return row.month >= (data.opened[key] ?? "") && row.month < (first[key] ?? latest.month)
      }
    }
    return Array(past.dropFirst((unknown ?? -1) + 1))
  }

  private func source(_ m: Month) -> String? {
    guard !tracked.isEmpty else { return nil }
    guard let data else { return "Valuation history unavailable" }
    let active = tracked.filter { m.month >= (data.opened[String($0.id)] ?? "") }
    guard !active.isEmpty else { return account == nil ? nil : "Before opening" }
    let incomplete = active.filter { data.valuations[String($0.id)]?[m.month] == nil }
    if incomplete.isEmpty { return "Month-end values recorded" }
    if let a = account {
      let last = data.valuations[String(a.id)]?.keys.filter { $0 < m.month }.max()
      guard let last else { return "Estimate from opening balance · No earlier valuation" }
      let verb = a.kind == "loan" ? "Estimated from" : "Carried from"
      return "\(verb) \(last.day.label("MMM yyyy"))"
    }
    return "Estimate · \(incomplete.count) without a valuation this month"
  }

  var body: some View {
    let rows = history
    let i = index.flatMap { rows.indices.contains($0) ? $0 : nil } ?? rows.count - 1
    let heading = account == nil ? "Net Worth" : account?.debt == true ? "Balance owed" : "Balance"
    VStack(alignment: .leading, spacing: 6) {
      if rows.indices.contains(i) {
        let current = rows[i]
        let values = rows.map { m in account.map { m.balance($0.id) } ?? m.net_worth }
        let credit = account?.kind == "card" && values[i] < 0
        HStack {
          Text(credit ? "Card credit" : heading).font(.headline)
          Spacer()
          if index != nil {
            Button("Current") { index = nil }.buttonStyle(.borderless)
          }
          Text(current.month.day.label("MMM yyyy")).font(.subheadline).foregroundStyle(.secondary)
        }
        Amount(value: credit ? -values[i] : values[i], size: 38)
        if let note = source(current) {
          Text(note).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        if rows.count > 1 {
          Plot(
            values: values, labels: rows.enumerated().map { n, m in
              n % max(1, (rows.count + 2) / 3) == 0 || n == rows.count - 1 ? m.month.day.label("MMM yy") : ""
            }, minimumZero: false, selected: $index, metric: heading,
            pointLabels: rows.map { m in
              [m.month.day.label("MMMM yyyy"), source(m)].compactMap { $0 }.joined(separator: ", ")
            }
          ).frame(height: account == nil ? 85 : 120)
        }
        if rows.count < store.ledger.past.count {
          Text("Earlier months need valuations to show a trend.").font(.caption).foregroundStyle(.secondary)
        }
        if account == nil {
          let signed = store.ledger.accounts.map { a in current.balance(a.id) * (a.debt ? -1 : 1) }
          HStack {
            metric("Assets", signed.reduce(0) { $0 + max(0, $1) })
            Spacer()
            metric("Debt", signed.reduce(0) { $0 - min(0, $1) })
            Spacer()
            metric("Ledger cash", current.cash)
          }
        }
      } else { Text("No balance history yet") }
    }.surface(14)
      .onChange(of: rows.map(\.month)) { _, _ in index = nil }
  }

  private func metric(_ label: String, _ amount: Int) -> some View {
    VStack(alignment: .leading) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Amount(value: amount, size: 17)
    }.accessibilityElement(children: .combine)
  }
}

private struct Contours: View {
  var body: some View {
    Canvas { ctx, size in
      for i in 0..<39 {
        var line = Path()
        for x in stride(from: 0.0, through: size.width + 6, by: 6) {
          let wave = sin(x * 0.016 + Double(i) * 0.19) * 36 + cos(x * 0.008 - Double(i) * 0.1) * 46
          let point = CGPoint(x: x, y: wave + Double(i) * 27)
          if x == 0 { line.move(to: point) } else { line.addLine(to: point) }
        }
        ctx.stroke(line, with: .color(.primary.opacity(0.035)), lineWidth: 1)
      }
    }.allowsHitTesting(false)
  }
}

@MainActor @Observable final class WalletTilt {
  private let motion = CMMotionManager()
  var point = CGPoint.zero
  func enable(_ on: Bool) {
    guard on, motion.isDeviceMotionAvailable else {
      motion.stopDeviceMotionUpdates()
      point = .zero
      return
    }
    guard !motion.isDeviceMotionActive else { return }
    motion.deviceMotionUpdateInterval = 1 / 40
    motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
      guard let g = sample?.gravity else { return }
      let p = CGPoint(x: g.x, y: g.y + 0.6)
      Task { @MainActor in self?.point = p }
    }
  }
}

extension Account {
  var savings: Bool { name.localizedCaseInsensitiveContains("sav") }
  var glyph: String {
    switch kind {
    case "loan": "house.fill"
    case "investment": "chart.line.uptrend.xyaxis"
    case "card": "creditcard.fill"
    default: savings ? "banknote.fill" : "building.columns.fill"
    }
  }
}

struct GlassFinish: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  let tilt: CGPoint

  var body: some View {
    let x = min(1, max(-1, tilt.x)) * 0.22
    let y = min(1, max(-1, tilt.y)) * 0.12
    ZStack {
      if !opaque { Rectangle().fill(.ultraThinMaterial) }
      LinearGradient(
        colors: [Color(rgb: 0x006957), Color(rgb: 0x065272), Color(rgb: 0x173987)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ).opacity(opaque ? 1 : 0.91)
      EllipticalGradient(
        colors: [Color(rgb: 0x53FFD3).opacity(0.34), .clear],
        center: UnitPoint(x: 0.17 + x, y: 0.50 + y), endRadiusFraction: 0.55)
      LinearGradient(
        stops: [
          .init(color: .clear, location: 0.27),
          .init(color: .white.opacity(0.16), location: 0.49),
          .init(color: Color(rgb: 0x549BFF).opacity(0.28), location: 0.51),
          .init(color: .clear, location: 0.82),
        ],
        startPoint: UnitPoint(x: 0.32 + x, y: y), endPoint: UnitPoint(x: 0.68 + x, y: 1 + y))
    }
  }
}

struct Card: View {
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) var reduce
  let account: Account
  var tilt: WalletTilt?
  var compact = false
  var body: some View {
    let face = store.cache.faces[String(account.id)]
    let value = store.ledger.current?.balances[String(account.id)]
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    let savings = face?.subtype == "savings" || account.savings
    let gold = account.kind == "loan" || account.kind == "investment"
    let tone = gold ? 0x8D663E : savings ? 0x075344 : account.kind == "card" ? 0x173C85 : 0x333A45
    let base = Color(rgb: account.color.flatMap { Int($0, radix: 16) } ?? tone)
    let sheen = tilt?.point ?? .zero
    ZStack {
      if face?.glass == true && face?.art == nil {
        GlassFinish(tilt: reduce ? .zero : sheen)
      } else {
        LinearGradient(
          colors: [base, base.mix(with: .black, by: 0.48), base],
          startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .brushed(0.86, tilt: reduce ? .zero : sheen)
      }
      if let art = face?.art {
        GeometryReader { g in
          RemoteImage(path: "receipts/" + art) { Color.clear }
            .frame(width: g.size.width, height: g.size.height)
        }
        LinearGradient(
          colors: [.black.opacity(0.82), .clear, .black.opacity(0.58)], startPoint: .top,
          endPoint: .bottom)
      }
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 11) {
          Image(systemName: savings ? "banknote.fill" : account.glyph)
            .font(.title3).frame(width: 39, height: 39)
            .background(.white.opacity(0.13), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.23)))
          VStack(alignment: .leading, spacing: 3) {
            Text(account.name).font(.headline).lineLimit(1).minimumScaleFactor(0.67)
            Text(face?.institution ?? account.bank ?? account.kind.capitalized)
              .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.83)).lineLimit(1)
          }
          Spacer(minLength: 0)
          Text(value.map { account.debt && $0 > 0 ? "\(money($0)) owed" : account.display($0) } ?? "—").font(
            .system(.subheadline, design: .rounded, weight: .semibold)
          )
          .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
          .padding(.vertical, 8).padding(.horizontal, 11)
          .background(.black.opacity(0.22), in: Capsule()).overlay(
            Capsule().strokeBorder(.white.opacity(0.15)))
        }
        Spacer()
        HStack {
          Text(face?.mask.map { "••••  " + $0 } ?? (face?.subtype ?? account.kind).capitalized)
            .font(.subheadline.monospacedDigit().weight(.medium))
          Spacer()
          if tilt != nil { Image(systemName: "chevron.right").font(.caption.bold()) }
        }.opacity(0.87)
      }.padding(18).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 1, y: 1)
    }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(height: compact ? 150 : 192).clipShape(shape)
      .overlay(
        shape.strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.67), .white.opacity(0.05), .black.opacity(0.55)],
            startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
      )
      .overlay(shape.inset(by: 2).strokeBorder(.black.opacity(0.19), lineWidth: 0.6))
      .shadow(color: .black.opacity(0.34), radius: 9, y: -2)
  }
}

private struct WalletEditor<Fields: View>: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let title: String
  let wallet: WalletState
  let save: @MainActor () async throws -> Void
  @ViewBuilder let fields: () -> Fields
  @State private var saving = false
  @State private var problem: String?

  var body: some View {
    NavigationStack {
      Form {
        if let problem { Text(problem).foregroundStyle(.red) }
        fields()
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            guard !saving else { return }
            saving = true
            Task {
              defer { saving = false }
              do {
                try await save()
                await store.refresh()
                await wallet.load(store.client)
                dismiss()
              } catch {
                problem = error.localizedDescription
                if (error as? Failure)?.status == 409 { await wallet.load(store.client) }
              }
            }
          }
        }
      }.disabled(saving)
    }.interactiveDismissDisabled(saving).privacyCover()
  }
}

private func walletAmount(_ text: String) throws -> Decimal? {
  guard !text.trimmed.isEmpty else { return nil }
  guard let cents = parseCents(text) else { throw Failure("Check the amount and try again.") }
  return Decimal(cents) / 100
}

private struct CardEditor: View {
  @Environment(Store.self) private var store
  let account: Account
  let wallet: WalletState
  @State private var version: Int
  @State private var limit: String
  @State private var amount: String
  @State private var hasDate: Bool
  @State private var due: Date
  @State private var paid: Bool
  @State private var payer: Int?

  init(account: Account, wallet: WalletState, terms: CardTerms) {
    self.account = account
    self.wallet = wallet
    _version = State(initialValue: terms.version)
    _limit = State(initialValue: terms.limit_cents.map { money($0) } ?? "")
    _amount = State(initialValue: terms.statement_cents.map { money($0) } ?? "")
    _hasDate = State(initialValue: terms.due_date != nil)
    _due = State(initialValue: terms.due_date?.day ?? .now)
    _paid = State(initialValue: terms.paid)
    _payer = State(initialValue: terms.payment_account_id)
  }

  var body: some View {
    WalletEditor(title: account.name, wallet: wallet, save: save) {
      Section("Credit limit") {
        TextField("Unknown", text: $limit).keyboardType(.decimalPad)
      }
      Section {
        TextField("Amount still due", text: $amount).keyboardType(.decimalPad)
        if !amount.trimmed.isEmpty {
          Toggle("Due date", isOn: $hasDate)
          if hasDate { DatePicker("Due", selection: $due, displayedComponents: .date) }
          Picker("Pay from", selection: $payer) {
            Text("Unspecified").tag(Int?.none)
            ForEach(store.ledger.accounts.filter { $0.active && $0.kind == "cash" }) { a in
              Text(a.name).tag(Optional(a.id))
            }
          }
          Toggle("Paid", isOn: $paid)
        }
      } header: {
        Text("Manual statement")
      } footer: {
        Text("Update the remaining amount after each payment. Paid removes it from the plan without moving money. Clear the amount to remove this statement and its date.")
      }
      .onChange(of: amount) { _, _ in paid = false }
      .onChange(of: due) { _, _ in paid = false }
    }
  }

  private func save() async throws {
    let balance = try walletAmount(amount)
    let credit = try walletAmount(limit)
    let date: String? = balance != nil && hasDate ? due.key : nil
    let accountID: Int? = balance != nil ? payer : nil
    try await store.client.write("wallet/cards/\(account.id)", "PUT", [
      "limit": credit as Any, "statement": balance as Any, "paid": balance != nil && paid,
      "due_date": date as Any, "payment_account_id": accountID as Any, "version": version,
    ])
  }
}

private extension Month {
  var endDate: Date { month.day.adding(.month, 1).adding(.day, -1) }
}

private struct ValuationEditor: View {
  @Environment(Store.self) private var store
  let account: Account
  let wallet: WalletState
  let months: [Month]
  @State private var observed: [String: Int]
  @State private var month: String
  @State private var balance: String
  @State private var remove = false

  init(account: Account, wallet: WalletState, months: [Month], observed: [String: Int]) {
    self.account = account
    self.wallet = wallet
    self.months = months
    _observed = State(initialValue: observed)
    let latest = months.last?.month ?? ""
    _month = State(initialValue: latest)
    _balance = State(initialValue: observed[latest].map { money($0) } ?? "")
  }

  var body: some View {
    WalletEditor(title: "Month-end balance", wallet: wallet, save: save) {
      Section(account.name) {
        Picker("As of", selection: $month) {
          ForEach(months.reversed()) { m in
            Text(m.endDate.label("MMM d, yyyy")).tag(m.month)
          }
        }
        if !remove {
          TextField(account.debt ? "Amount owed" : "Closing value", text: $balance)
            .keyboardType(account.debt ? .decimalPad : .numbersAndPunctuation)
        }
        if let existing = observed[month] {
          LabeledContent("Recorded", value: money(existing))
          Toggle("Remove recorded value", isOn: $remove)
        }
      }.onChange(of: month) { _, next in
        balance = observed[next].map { money($0) } ?? ""
        remove = false
      }
      Text(account.debt
        ? "This replaces the calculated loan balance for that month. Later estimates use the new balance until the next recorded value."
        : "This value carries forward until the next recorded month. Removing it restores the previous balance.")
        .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private func save() async throws {
    let amount = try walletAmount(remove ? "" : balance)
    guard remove || amount != nil else { throw Failure("Enter the closing balance, including zero.") }
    try await store.client.write("wallet/valuations/\(account.id)/\(month.prefix(7))", "PUT", [
      "balance": amount as Any, "expected_cents": observed[month] as Any,
    ])
  }
}

private struct ReconciliationShelf: View {
  @Environment(Store.self) private var store
  let account: Account
  let bank: BankBalance
  let wallet: WalletState
  let entries: [Entry]
  @State private var recording = false

  var body: some View {
    Section {
      if bank.stale || store.offline {
        Label("Bank balance may be out of date", systemImage: "clock.badge.exclamationmark")
          .font(.footnote.weight(.medium))
      }
      if let actual = bank.current {
        LabeledContent("Bank", value: account.display(actual))
        LabeledContent("Tally", value: account.display(bank.ledger))
        if actual != bank.ledger {
          let gap = actual - bank.ledger
          LabeledContent(gap > 0 ? "Bank is higher by" : "Bank is lower by", value: money(abs(gap)))
        }
      } else { Text("Bank balance unavailable") }
      if let available = bank.available, !account.valued {
        LabeledContent(account.debt ? "Bank available credit" : "Bank available cash", value: money(available))
      }
      Text(bank.timestamp.map { "Balance received \($0.formatted(date: .abbreviated, time: .shortened))" }
        ?? "Balance time unknown").font(.footnote).foregroundStyle(.secondary)
      if let count = bank.count, let pending = bank.pending, let total = bank.total {
        LabeledContent("Pending change", value: money(pending, plus: true))
        if count > 0 {
          NavigationLink {
            CheckIn(accountID: account.id)
          } label: {
            LabeledContent("\(count) in Check-In", value: money(total, plus: true))
          }
          if let projected = bank.projected {
            LabeledContent("If all are filed", value: account.display(projected))
          }
          if let included = bank.included, included > 0 {
            Text("\(included) already in the opening balance. Filing records the activity and counts only any correction to the original amount.")
              .font(.footnote).foregroundStyle(.secondary)
          }
        } else { Text("No posted items in Check-In").font(.footnote).foregroundStyle(.secondary) }
        if let count = bank.reversals, count > 0 {
          Text("\(count) removed by the bank. Compare the original entries before adjusting Tally.")
            .font(.footnote.weight(.medium))
        }
        NavigationLink("Compare bank activity") {
          WalletAudit(account: account, bankID: bank.id, entries: entries)
        }
      }
      if let actual = bank.current {
        Button("Save balance comparison") {
          recording = true
          store.attempt {
            defer { recording = false }
            try await store.client.write("reconcile/\(account.id)", "POST", [
              "actual": Decimal(actual) / 100, "save": true,
            ])
            await wallet.load(store.client)
          }
        }.disabled(recording || bank.stale || store.offline)
      }
    } header: {
      Text("Bank vs Tally")
    } footer: {
      if bank.count != nil {
        Text("Pending activity can change and stays out of the projection. Review transfers and possible matches before filing.")
      }
    }
  }
}

private struct WalletAudit: View {
  private struct Audit: Decodable, Sendable {
    struct Row: Decodable, Identifiable, Sendable {
      let id, amount: Int
      let date: String
      let merchant, raw, what: String?
    }
    let account_id, matched: Int
    let first: String
    let missing, extra: [Row]
    let reversals: [Row]?
  }

  @Environment(Store.self) private var store
  let account: Account
  let bankID: Int
  let entries: [Entry]
  @State private var audit: Audit?
  @State private var failed = false
  @State private var retry = 0

  var body: some View {
    List {
      if let audit {
        Text("\(audit.matched) matched · Comparing from \(audit.first.day.label("MMM d, yyyy"))")
        Text("Bank history can reach further back than Check-In. These rows may be transfers, timing differences or entries awaiting a match.")
          .font(.footnote).foregroundStyle(.secondary)
        if let removed = audit.reversals, !removed.isEmpty {
          rows("Removed by bank · Check original entries", removed)
        }
        rows("Bank without a match", audit.missing)
        rows("Tally without a match", audit.extra, ledger: true)
      } else if failed {
        Button("Comparison unavailable. Retry") { retry += 1 }
      } else { ProgressView() }
    }.navigationTitle("Compare activity")
      .task(id: "\(retry)-\(store.revision)") {
        failed = false
        let response = try? await store.client.get("bank/audit/\(bankID)", Audit.self)
        guard !Task.isCancelled else { return }
        audit = response?.account_id == account.id ? response : nil
        failed = audit == nil
      }
  }

  private func rows(_ title: String, _ list: [Audit.Row], ledger: Bool = false) -> some View {
    var changes: [Int: Int] = [:]
    if ledger {
      for entry in entries { changes[entry.id] = entry.signed(for: account) }
    }
    return Section(title) {
      if list.isEmpty { Text("None").foregroundStyle(.secondary) }
      ForEach(list.reversed()) { row in
        LabeledContent {
          if ledger {
            Text(changes[row.id].map { money($0, plus: true) } ?? money(abs(row.amount))).monospacedDigit()
          } else {
            Text(money(account.debt ? row.amount : -row.amount, plus: true)).monospacedDigit()
          }
        } label: {
          Text(row.what ?? row.merchant ?? row.raw ?? "Entry")
          Text(row.date.day.label("MMM d, yyyy"))
        }
      }
    }
  }
}

private struct AccountDetail: View {
  @Environment(Store.self) var store
  let account: Account
  let wallet: WalletState
  @State private var index: Int?
  @State private var item: PhotosPickerItem?
  @State private var entries: [Entry]?
  @State private var partial = false
  @State private var editing = false
  private var key: String { String(account.id) }

  var body: some View {
    let pending = store.pending.filter { $0.account_id == account.id }
    let rows = entries ?? store.posted.filter { $0.from_id == account.id || $0.to_id == account.id }
    List {
      Card(account: account).padding(.vertical, 12).cleanRow().listRowSeparator(.hidden)
      if let data = wallet.data {
        if let terms = data.cards[key] { credit(terms, bank: data.banks?[key]) }
        if let observed = data.valuations[key] { valuations(observed, opened: data.opened[key]) }
        if let bank = data.banks?[key] {
          ReconciliationShelf(account: account, bank: bank, wallet: wallet, entries: rows)
        } else if data.banks == nil {
          Button("Bank details unavailable. Retry") { Task { await wallet.load(store.client) } }
        }
        if let check = data.checks[key] {
          DisclosureGroup("Last comparison · \(check.date.day.label("MMM d, yyyy"))") {
            LabeledContent("Actual", value: account.display(check.actual))
            LabeledContent("Tally at the time", value: account.display(check.expected))
          }
        }
      } else if wallet.failed {
        Button("Wallet details unavailable. Retry") { Task { await wallet.load(store.client) } }
      } else { ProgressView() }
      BalanceHistory(account: account, data: wallet.data, index: $index)
        .padding(.vertical, 8).cleanRow().listRowSeparator(.hidden)
      if !pending.isEmpty {
        Section("Pending") {
          if store.reviewError != nil {
            Text("Showing the last pending activity received.").font(.footnote).foregroundStyle(.secondary)
          }
          ForEach(pending) { row in Pending(row: row, account: account) }
        }
      }
      DisclosureGroup("Customize card") { appearance }
      Section("Transactions") {
        if partial {
          Button("Showing saved entries only. Retry") { Task { await loadEntries() } }
        }
        ForEach(rows) { e in EntryLink(entry: e, account: account).cleanRow() }
      }
    }.listStyle(.plain).screen().navigationTitle(account.name).navigationBarTitleDisplayMode(.inline)
      .task(id: store.revision) {
        await wallet.load(store.client)
        await loadEntries()
      }
      .onChange(of: store.entries) { _, _ in
        entries = nil
        partial = true
      }
      .refreshable { await store.refreshWithStatus() }
  }

  private func loadEntries() async {
    let page = try? await store.client.get("transactions", Page.self,
      query: ["account": key, "end": store.ledger.today, "limit": "100000"])
    guard !Task.isCancelled else { return }
    entries = page?.items
    partial = page == nil || page?.total != page?.items.count
  }

  private func credit(_ terms: CardTerms, bank: BankBalance?) -> some View {
    Section {
      LabeledContent("Credit limit", value: terms.limit_cents.map { money($0) } ?? "Unknown")
      if let limit = terms.limit_cents, bank?.available == nil,
        let balance = store.ledger.current?.balances[key] {
        let remaining = limit - max(0, balance)
        LabeledContent(remaining < 0 ? "Over limit · Estimate" : "Remaining · Estimate",
                       value: money(abs(remaining)))
        Text("Based on Tally’s balance before pending activity.").font(.footnote).foregroundStyle(.secondary)
      }
      if let amount = terms.statement_cents {
        LabeledContent(terms.paid ? "Statement · Paid" : "Statement remaining", value: money(amount))
        if let due = terms.due_date {
          LabeledContent(terms.due != nil && due < store.ledger.today ? "Past due" : "Due date",
                         value: due.day.label("MMM d, yyyy"))
        } else if terms.due == nil && !terms.paid && amount > 0 {
          LabeledContent("Due date", value: "Unknown")
        }
        if let payer = terms.payment_account_id {
          LabeledContent("Pay from", value: store.ledger.account(payer)?.name ?? "Choose account")
        }
      } else { Text("No statement recorded").foregroundStyle(.secondary) }
      Button("Edit limit and statement") { editing = true }
    } header: {
      Text("Card details · Manual")
    }
    .sheet(isPresented: $editing) { CardEditor(account: account, wallet: wallet, terms: terms) }
  }

  private func valuations(_ observed: [String: Int], opened: String?) -> some View {
    let months = store.ledger.past.filter {
      $0.month >= (opened ?? "") && $0.endDate.key <= store.ledger.today
    }
    return Section("Month-end balances") {
      if observed.isEmpty {
        Text("No balances recorded yet").foregroundStyle(.secondary)
      } else {
        DisclosureGroup("\(observed.count) recorded") {
          ForEach(observed.keys.sorted(by: >), id: \.self) { month in
            if let value = observed[month] {
              LabeledContent(month.day.label("MMMM yyyy"), value: money(value))
            }
          }
        }
      }
      if months.isEmpty {
        Text("Record a closing balance once the month ends.").font(.footnote)
      } else {
        Button("Record or correct a balance") { editing = true }
      }
    }.sheet(isPresented: $editing) {
      ValuationEditor(account: account, wallet: wallet, months: months, observed: observed)
    }
  }

  private var appearance: some View {
    let face = store.cache.faces[key]
    return Group {
      if let glass = face?.glass, face?.art == nil {
        Toggle("Liquid Glass", isOn: Binding(
          get: { glass },
          set: { enabled in
            store.commit("Card finish updated") { forward in
              store.cache.faces[String(account.id)]?.glass = forward ? enabled : glass
            } save: {
              try await store.client.write("accounts/\(account.id)/glass", "PUT", ["enabled": enabled])
            } reverse: {
              try await store.client.write("accounts/\(account.id)/glass", "PUT", ["enabled": glass])
            }
          }))
      }
      PhotosPicker(selection: $item, matching: .images) {
        Label("Card Picture", systemImage: "photo")
      }
      if face?.art != nil {
        Button("Remove Picture", role: .destructive) {
          store.attempt {
            try await store.client.write("accounts/\(account.id)/art", "DELETE")
            await store.refresh()
          }
        }
      }
    }
    .onChange(of: item) { _, photo in
      guard let photo else { return }
      store.attempt {
        guard let data = try await photo.loadTransferable(type: Data.self),
          let image = UIImage(data: data),
          let jpeg = image.jpegData(compressionQuality: 0.84)
        else { throw Failure("Choose a photo that can be opened.") }
        try await store.client.upload("accounts/\(account.id)/art", jpeg: jpeg)
        await store.refresh()
      }
    }
  }
}
