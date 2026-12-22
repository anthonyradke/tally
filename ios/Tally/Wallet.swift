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

// Record the source geometry without invalidating the deck on every scroll frame.
@MainActor private final class WalletFrames {
  var cards: [Int: CGRect] = [:]
}

struct Wallet: View {
  @Environment(Store.self) var store
  @Namespace private var zoom
  @State private var detail: Account?
  @AppStorage("stackGap") private var gap = 78.0
  @AppStorage("walletExpanded") private var expanded = false
  @State private var index: Int?
  @State private var ordering = false
  @State private var wallet = WalletState()
  @AppStorage("walletSummary") private var summary = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.dynamicTypeSize) private var type
  @State private var selected: Int?
  @State private var frames = WalletFrames()
  @State private var origins: [Int: CGRect] = [:]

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
            open(card)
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
          AccountDetail(initial: a, wallet: wallet, deck: deck, origins: origins, selected: $selected)
        } else {
          AccountDetail(initial: a, wallet: wallet, deck: deck, origins: origins, selected: $selected)
            .navigationTransition(.zoom(sourceID: selected ?? a.id, in: zoom))
        }
      }
      .overlay {
        if detail != nil && !reduced {
          Color.black.opacity(0.25).ignoresSafeArea().allowsHitTesting(false)
        }
      }
      .background { Contours().ignoresSafeArea() }
      .page("Accounts").overlay(alignment: .top) { SyncPill() }
  }

  private func open(_ account: Account) {
    origins = reduced ? [:] : frames.cards
    selected = account.id
    detail = account
  }

  private var stack: some View {
    let open = expanded || type.isAccessibilitySize
    let step: CGFloat = open ? 208 : max(gap, type > .large ? 92 : 78)
    return ZStack(alignment: .top) {
      ForEach(Array(deck.enumerated()), id: \.element.id) { i, a in
        Button { self.open(a) } label: {
          Card(account: a, compact: !open, inDeck: true)
            .overlay {
              if selected == a.id {
                RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.78), lineWidth: 2)
              }
            }
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: a.id, in: zoom)
        .accessibilityIdentifier("wallet-\(a.id)")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
          frames.cards[a.id] = frame
        }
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
          AccountDetail(initial: a, wallet: wallet, deck: [], origins: [:], selected: .constant(a.id))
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
      WalletSlots(cards: $cards)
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
            .accessibilityIdentifier("wallet-month-\(account?.id ?? 0)")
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
            .accessibilityIdentifier("wallet-plot-\(account?.id ?? 0)")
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
      Task { @MainActor in
        guard let self, self.motion.isDeviceMotionActive else { return }
        self.point = p
      }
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
  let account: Account
  var compact = false
  var inDeck = false
  var focused = false
  var canFlip = false
  var preview: CardLook?
  var body: some View {
    let face = store.cache.faces[String(account.id)]
    let value = store.ledger.current?.balances[String(account.id)]
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    let savings = face?.subtype == "savings" || account.savings
    let custom = preview ?? store.cards.looks[account.id]
    let mark = custom?.glyph ?? ""
    let icon = mark.isEmpty ? (savings ? "banknote.fill" : account.glyph) : mark
    let finish: WalletFinish = face?.art == nil ? WalletFinish(face) : .brushed
    let base = finish.tint(for: account, face: face)
    ZStack {
      if let custom {
        LivePrint(look: custom, focused: focused, preview: preview != nil)
        if custom.watermark {
          Image(systemName: icon).font(.system(size: 129, weight: .black))
            .foregroundStyle(.white.opacity(0.26)).rotationEffect(.degrees(-16))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 35).accessibilityHidden(true)
        }
        LinearGradient(colors: [.black.opacity(0.68), .black.opacity(0.04), .black.opacity(0.60)],
                       startPoint: .top, endPoint: .bottom)
      } else {
        switch finish {
        case .foil, .glass:
          if focused {
            WalletLight(finish: finish)
          } else if finish == .foil {
            FoilFinish(tilt: .zero)
          } else {
            GlassFinish(tilt: .zero)
          }
        case .gold:
          GoldFinish(focused: focused)
        case .brushed:
          LinearGradient(
            colors: [base, base.mix(with: .black, by: 0.48), base],
            startPoint: .topLeading, endPoint: .bottomTrailing
          )
          .brushed(0.86)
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
      }
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 11) {
          Image(systemName: icon)
            .font(.title3).frame(width: 39, height: 39)
            .background(.white.opacity(0.13), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.23)))
          VStack(alignment: .leading, spacing: 3) {
            Text(account.name).font(.headline).lineLimit(1).minimumScaleFactor(0.67)
            if custom?.institution != false {
              Text(face?.institution ?? account.bank ?? account.kind.capitalized)
                .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.83)).lineLimit(1)
            }
          }
          Spacer(minLength: 0)
          if custom?.balance != false {
            Text(value.map { account.debt && $0 > 0 ? "\(money($0)) owed" : account.display($0) } ?? "—").font(
              .system(.subheadline, design: custom?.ink.design ?? .rounded, weight: .semibold)
            )
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
            .padding(.vertical, 8).padding(.horizontal, 11)
            .background(.black.opacity(0.22), in: Capsule()).overlay(
              Capsule().strokeBorder(.white.opacity(0.15)))
          }
        }
        Spacer()
        HStack {
          if custom?.mask != false {
            Text(face?.mask.map { "••••  " + $0 } ?? (face?.subtype ?? account.kind).capitalized)
              .font(.subheadline.monospacedDigit().weight(.medium))
          }
          Spacer()
          if inDeck { Image(systemName: "chevron.right").font(.caption.bold()) }
          if canFlip {
            Label("Statement", systemImage: "arrow.triangle.2.circlepath")
              .font(.caption.bold()).padding(8).background(.black.opacity(0.4), in: Capsule())
          }
        }.opacity(0.87)
      }.fontDesign(custom?.ink.design).padding(18).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 1, y: 1)
    }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(height: compact ? 150 : 192).clipShape(shape)
      .overlay(
        shape.strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.67), .white.opacity(0.05), .black.opacity(0.55)],
            startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
      )
      .overlay(shape.inset(by: 2).strokeBorder(.black.opacity(0.19), lineWidth: 0.6))
      .overlay {
        if let custom, custom.rim {
          shape.strokeBorder(AngularGradient(colors: [custom.first, .white, custom.last, .mint, .pink, custom.first],
                                             center: .center), lineWidth: 1.7)
        }
      }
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

private struct WalletHero: View {
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduced
  let account: Account
  let terms: CardTerms?
  let focused: Bool
  @State private var reversed = false

  var body: some View {
    if let terms {
      Button {
        withAnimation(reduced ? nil : .easeInOut(duration: 0.46)) { reversed.toggle() }
      } label: {
        ZStack {
          Card(account: account, focused: focused && !reversed, canFlip: true)
            .modifier(WalletFlipSide(angle: reversed ? 180 : 0))
            .accessibilityHidden(reversed)
          statement(terms)
            .modifier(WalletFlipSide(angle: reversed ? 0 : -180))
            .accessibilityHidden(!reversed)
        }
        .contentShape(RoundedRectangle(cornerRadius: 24))
      }
      .buttonStyle(.plain)
      .accessibilityHint(reversed ? "Show the card front" : "Show the manual statement")
      .accessibilityIdentifier("wallet-flip-\(account.id)")
      .onChange(of: focused) { _, active in if !active { reversed = false } }
      .onChange(of: store.cards.looks[account.id]) { _, _ in reversed = false }
      .onChange(of: store.cache.faces[String(account.id)]?.finish) { _, _ in reversed = false }
      .sensoryFeedback(.selection, trigger: reversed)
    } else {
      Card(account: account, focused: focused)
    }
  }

  private func statement(_ terms: CardTerms) -> some View {
    let overdue = terms.due.map { $0 < store.ledger.today } ?? false
    let shape = RoundedRectangle(cornerRadius: 24)
    return ZStack {
      if let look = store.cards.looks[account.id] {
        CardPrint(look: look, phase: 1.5)
      } else {
        LinearGradient(colors: [Color(rgb: 0x1F465F), Color(rgb: 0x352656)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
      }
      WalletEngraving().opacity(0.75)
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Manual statement").font(.subheadline.bold())
          Spacer()
          Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
        }
        if let amount = terms.statement_cents {
          Text(terms.paid ? "Paid" : amount == 0 ? "No payment due" : "\(money(amount)) remaining")
            .font(.title2.bold().monospacedDigit())
          if let due = terms.due_date {
            Text("\(overdue ? "Past due" : "Due date") · \(due.day.label("MMM d, yyyy"))")
          } else if !terms.paid && amount > 0 {
            Text("Due date unknown")
          }
        } else {
          Text("No statement recorded").font(.headline)
          Text("Add one in Card details below.").font(.footnote)
        }
      }
      .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
      .padding(16).background(Color(rgb: 0x12182B), in: RoundedRectangle(cornerRadius: 15))
      .padding(.horizontal, 22)
    }
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .frame(height: 192).clipShape(shape).overlay(shape.strokeBorder(.white.opacity(0.5)))
  }
}

private struct WalletPages: View {
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) private var reduced
  let cards: [Account]
  let origins: [Int: CGRect]
  let data: WalletData?
  @Binding var selected: Int?
  @Binding var month: String?
  @State private var position: CGFloat?
  @State private var unfolded = false

  private var current: Int { cards.firstIndex { $0.id == selected } ?? 0 }
  private var index: Binding<Int?> {
    let months = store.ledger.past.map(\.month)
    return Binding(
      get: { month.flatMap { months.firstIndex(of: $0) } },
      set: { newValue in
        month = newValue.flatMap { months.indices.contains($0) ? months[$0] : nil }
      })
  }

  var body: some View {
    VStack(spacing: 8) {
      if cards.count > 1 { tabs }
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(cards) { account in
            WalletHero(account: account, terms: data?.cards[String(account.id)],
                       focused: account.id == selected)
              .padding(.horizontal, 10)
              .containerRelativeFrame(.horizontal)
              .accessibilityHidden(account.id != selected)
          }
        }.scrollTargetLayout()
      }
      .frame(height: 216)
      .scrollIndicators(.hidden)
      .scrollTargetBehavior(.paging)
      .scrollPosition(id: Binding<Int?>(
        get: { selected },
        set: { id in if let id { selected = id } }
      ), anchor: .center)
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        (geometry.contentOffset.x + geometry.contentInsets.leading) / max(1, geometry.containerSize.width)
      } action: { _, page in
        position = page
      }
      histories
    }
  }

  // Only the hero pages horizontally. The history follows its exact displacement
  // while keeping horizontal chart scrubbing independent of account navigation.
  private var histories: some View {
    let page = reduced ? CGFloat(current) : position ?? CGFloat(current)
    return ZStack(alignment: .top) {
      ForEach(Array(cards.enumerated()), id: \.element.id) { i, account in
        let distance = CGFloat(i) - page
        if abs(distance) < 1.01 || i == current {
          BalanceHistory(account: account, data: data, index: index)
            .padding(.horizontal, 10)
            .visualEffect { content, proxy in
              content.offset(x: distance * proxy.size.width)
            }
            .allowsHitTesting(i == current)
            .accessibilityHidden(i != current)
        }
      }
    }.clipped()
  }

  private var tabs: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: 7) {
          ForEach(cards) { account in
            let face = store.cache.faces[String(account.id)]
            let tone = store.cards.looks[account.id]?.first ?? WalletFinish(face).tint(for: account, face: face)
            let active = selected == account.id
            let source = reduced || unfolded ? nil : origins[account.id]
            Button {
              withAnimation(reduced ? nil : .snappy) { selected = account.id }
            } label: {
              HStack(spacing: 6) {
                Image(systemName: active ? "checkmark.circle.fill" : account.glyph)
                Text(account.name).font(.subheadline.bold()).lineLimit(1)
              }
              .foregroundStyle(.white).padding(.horizontal, 13).frame(minHeight: 44)
              .background(tone.mix(with: .black, by: 0.28), in: RoundedRectangle(cornerRadius: 15))
              .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(
                .white.opacity(active ? 0.76 : 0.15), lineWidth: active ? 2 : 1))
              .opacity(active ? 1 : 0.8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(account.name).accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("wallet-tab-\(account.id)")
            .visualEffect { view, proxy in
              let tab = proxy.frame(in: .global)
              let start = source ?? tab
              return view
                .scaleEffect(x: start.width / max(1, tab.width), y: start.height / max(1, tab.height))
                .offset(x: start.midX - tab.midX, y: start.midY - tab.midY)
            }
            .opacity(source == nil ? 1 : 0)
            .id(account.id)
          }
        }.padding(.horizontal, 10)
      }
      .scrollIndicators(.hidden).scrollClipDisabled()
      .onChange(of: selected, initial: true) { _, id in
        guard let id else { return }
        withAnimation(!unfolded || reduced ? nil : .snappy) { proxy.scrollTo(id, anchor: .center) }
      }
      .onAppear {
        withAnimation(reduced ? nil : .spring(duration: 0.48, bounce: 0.1)) { unfolded = true }
      }
      .sensoryFeedback(.selection, trigger: selected)
    }
  }
}

private struct AccountDetail: View {
  @Environment(Store.self) var store
  let initial: Account
  let wallet: WalletState
  let deck: [Account]
  let origins: [Int: CGRect]
  @Binding var selected: Int?
  private var account: Account { deck.first { $0.id == selected } ?? initial }
  @State private var month: String?
  @State private var index: Int?
  @State private var item: PhotosPickerItem?
  @State private var entries: [Entry]?
  @State private var loadedID: Int?
  @State private var retry = 0
  @State private var partial = false
  @State private var editing = false
  @State private var studio: Account?
  private var key: String { String(account.id) }

  var body: some View {
    let account = self.account
    let pending = store.pending.filter { $0.account_id == account.id }
    let cached = loadedID == account.id ? entries : nil
    let rows = cached ?? store.posted.filter { $0.from_id == account.id || $0.to_id == account.id }
    List {
      if deck.isEmpty {
        WalletHero(account: account, terms: wallet.data?.cards[key], focused: true)
          .padding(.vertical, 12).cleanRow().listRowSeparator(.hidden)
      } else {
        WalletPages(cards: deck, origins: origins, data: wallet.data, selected: $selected, month: $month)
          .padding(.vertical, 10).listRowBackground(Color.clear)
          .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
          .listRowSeparator(.hidden)
      }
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
      if deck.isEmpty {
        BalanceHistory(account: account, data: wallet.data, index: $index)
          .padding(.vertical, 8).cleanRow().listRowSeparator(.hidden)
      }
      if !pending.isEmpty {
        Section("Pending") {
          if store.reviewError != nil {
            Text("Showing the last pending activity received.").font(.footnote).foregroundStyle(.secondary)
          }
          ForEach(pending) { row in Pending(row: row, account: account) }
        }
      }
      DisclosureGroup("Customize card") { appearance }.id(account.id)
      Section("Transactions") {
        if loadedID == account.id && partial {
          Button("Showing saved entries only. Retry") { retry += 1 }
        }
        ForEach(rows) { e in EntryLink(entry: e, account: account).cleanRow() }
      }
    }.coordinateSpace(name: "walletViewport")
      .listStyle(.plain).screen().navigationTitle(account.name).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Card Studio", systemImage: "paintpalette.fill") { studio = account }
            .accessibilityIdentifier("cardStudio")
        }
      }
      .sheet(item: $studio) { card in
        CardStudio(account: card, initial: store.cards.looks[card.id]).privacyCover()
      }
      .task(id: store.revision) { await wallet.load(store.client) }
      .task(id: [account.id, store.revision, retry]) {
        await loadEntries()
      }
      .onChange(of: store.entries) { _, _ in
        entries = nil
        partial = true
      }
      .refreshable { await store.refreshWithStatus() }
  }

  private func loadEntries() async {
    let id = account.id
    let page = try? await store.client.get("transactions", Page.self,
      query: ["account": String(id), "end": store.ledger.today, "limit": "100000"])
    guard !Task.isCancelled, id == account.id else { return }
    loadedID = id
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

  private func finishPicker(_ face: CardFace, id: String) -> some View {
    let current = WalletFinish(face)
    return Picker("Finish", selection: Binding(
      get: { current },
      set: { finish in
        guard current != finish else { return }
        store.commit("Card finish updated") { forward in
          let value = forward ? finish : current
          store.cache.faces[id]?.finish = face.finish == nil ? nil : value.rawValue
          store.cache.faces[id]?.glass = value == .glass
        } save: {
          try await saveFinish(finish, for: id, legacy: face.finish == nil)
        } reverse: {
          try await saveFinish(current, for: id, legacy: face.finish == nil)
        }
      })) {
      ForEach(WalletFinish.allCases, id: \.self) { finish in
        Text(finish.rawValue).tag(finish)
          .disabled(face.finish == nil && (finish == .foil || finish == .gold))
      }
    }
  }

  private var appearance: some View {
    let face = store.cache.faces[key]
    let id = key
    return Group {
      Button("Card Studio", systemImage: "paintpalette.fill") { studio = account }
      if store.cards.looks[account.id] != nil {
        Button("Use original picture or finish") { store.cards.set(nil, for: account.id) }
      } else {
        if let face, face.art == nil, face.glass != nil { finishPicker(face, id: id) }
        PhotosPicker(selection: $item, matching: .images) {
          Label("Card Picture", systemImage: "photo")
        }
        if face?.art != nil {
          Button("Remove Picture", role: .destructive) {
            store.attempt {
              try await store.client.write("accounts/\(id)/art", "DELETE")
              await store.refresh()
            }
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
        try await store.client.upload("accounts/\(id)/art", jpeg: jpeg)
        await store.refresh()
      }
    }
  }

  private func saveFinish(_ finish: WalletFinish, for id: String, legacy: Bool) async throws {
    if legacy {
      try await store.client.write("accounts/\(id)/glass", "PUT", ["enabled": finish == .glass])
    } else {
      try await store.client.write("accounts/\(id)/finish", "PUT", ["finish": finish.rawValue])
    }
  }
}
