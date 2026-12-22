import CoreMotion
import PhotosUI
import SwiftUI

struct Wallet: View {
  @Environment(Store.self) var store
  @Namespace private var zoom
  @State private var detail: Account?
  @State private var expanded = false
  @State private var index: Int?
  @State private var dragged: Int?
  @State private var shift: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduced
  var deck: [Account] {
    store.ledger.accounts.filter { $0.active && ["card", "cash"].contains($0.kind) }
  }
  @GestureState private var fan: CGFloat = 0
  @State private var tilt = WalletTilt()
  @Environment(\.scenePhase) var phase
  var step: CGFloat { min(222, max(71, (expanded ? 208 : 75) + fan * 0.66)) }
  var fanDrag: some Gesture {
    DragGesture(minimumDistance: 10).updating($fan) { v, state, tx in
      if dragged == nil && !reduced {
        tx.animation = .interactiveSpring
        state = v.translation.height
      }
    }.onEnded { v in
      guard dragged == nil else { return }
      if abs(v.translation.height) > 42 { expanded = v.translation.height > 0 }
    }
  }
  var body: some View {
    let ledger = store.ledger
    ScrollView {
      VStack(alignment: .leading, spacing: 13) {
        BalanceHistory(index: $index)
        HStack {
          Text("Wallet").font(.title3.bold())
          Spacer()
          Button(
            expanded ? "Stack" : "Expand",
            systemImage: expanded ? "rectangle.stack" : "rectangle.split.1x2"
          ) { expanded.toggle() }
          .font(.subheadline.weight(.medium))
        }
        if !deck.isEmpty {
          ZStack(alignment: .top) {
            ForEach(Array(deck.enumerated()), id: \.element.id) { i, a in
              Card(account: a, tilt: tilt, compact: !expanded)
                .matchedTransitionSource(id: a.id, in: zoom)
                .contentShape(RoundedRectangle(cornerRadius: 24))
                .simultaneousGesture(TapGesture().onEnded { detail = a })
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { detail = a }
                .accessibilityIdentifier("wallet-\(a.id)")
                .rotation3DEffect(
                  .degrees(Double(min(12, max(-12, fan * 0.06)))), axis: (x: 1, y: 0.18, z: 0),
                  anchor: .top
                )
                .scaleEffect(dragged == a.id ? 1.025 : 1)
                .offset(y: CGFloat(i) * step + (dragged == a.id ? shift : 0))
                .zIndex(dragged == a.id ? 1000 : Double(i))
                .simultaneousGesture(reorder(a, i))
                .accessibilityAction(named: "Move up") { move(i, i - 1) }
                .accessibilityAction(named: "Move down") { move(i, i + 1) }
            }
          }.frame(
            height: (expanded ? 192 : 150) + CGFloat(max(0, deck.count - 1)) * step, alignment: .top
          )
          .simultaneousGesture(fanDrag, isEnabled: !reduced)
          .animation(reduced ? nil : .spring(duration: 0.46, bounce: 0.19), value: fan == 0)
          .animation(reduced ? nil : .spring(duration: 0.46, bounce: 0.18), value: expanded)
          .animation(.snappy, value: deck.map(\.id))
        }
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
      .navigationDestination(item: $detail) { a in
        if reduced {
          AccountDetail(account: a)
        } else {
          AccountDetail(account: a).navigationTransition(.zoom(sourceID: a.id, in: zoom))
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
  func reorder(_ a: Account, _ i: Int) -> some Gesture {
    LongPressGesture(minimumDuration: 0.34).sequenced(before: DragGesture(minimumDistance: 0))
      .onChanged { value in
        if case .second(true, let drag) = value {
          dragged = a.id
          shift = drag?.translation.height ?? 0
        }
      }.onEnded { _ in
        let dest = max(0, min(deck.count - 1, i + Int((shift / step).rounded())))
        withAnimation(.snappy) {
          dragged = nil
          shift = 0
          move(i, dest)
        }
      }
  }
  func move(_ i: Int, _ dest: Int) {
    guard deck.indices.contains(i), deck.indices.contains(dest), i != dest else { return }
    let old = store.ledger.accounts
    var new = deck
    new.insert(new.remove(at: i), at: dest)
    var it = new.makeIterator()
    let order = old.map { a in deck.contains(a) ? it.next()! : a }
    store.commit("Wallet reordered") { forward in
      store.cache.ledger.accounts = forward ? order : old
    } save: {
      try await store.client.write("accounts/order", "PUT", ["ids": order.map(\.id)])
    } reverse: {
      try await store.client.write("accounts/order", "PUT", ["ids": old.map(\.id)])
    }
  }
  @ViewBuilder func group(_ title: String, _ accounts: [Account]) -> some View {
    if !accounts.isEmpty {
      Text(title).font(.headline).padding(.top, 24)
      ForEach(accounts) { a in
        NavigationLink {
          AccountDetail(account: a)
        } label: {
          HStack {
            Image(systemName: a.glyph).foregroundStyle(Color.ocean).frame(width: 36, height: 36)
            Text(a.name).lineLimit(1)
            Spacer()
            Amount(value: store.ledger.current?.balance(a.id) ?? 0, size: 17)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
          }
        }.buttonStyle(.plain)
      }
    }
  }
}
struct BalanceHistory: View {
  @Environment(Store.self) var store
  var account: Account?
  @Binding var index: Int?
  var body: some View {
    let rows = store.ledger.past
    let i = index ?? rows.count - 1
    let current = rows.indices.contains(i) ? rows[i] : rows.last
    let values = rows.map { m in account.map { m.balance($0.id) } ?? m.net_worth }
    let value = values.indices.contains(i) ? values[i] : 0
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(account == nil ? "Net Worth" : "Balance").font(.headline)
        Spacer()
        Text(current?.month.day.label("MMM yyyy") ?? "").font(.subheadline).foregroundStyle(
          .secondary)
      }
      if account?.kind == "card" && value < 0 {
        HStack(alignment: .firstTextBaseline) {
          Amount(value: -value, size: 37)
          Text("credit").font(.title3)
        }
      } else {
        Amount(value: value, size: 40)
      }
      Plot(
        values: values,
        labels: rows.enumerated().map {
          $0.offset % max(1, (rows.count + 4) / 5) == 0 ? $0.element.month.day.label("MMM") : ""
        }, minimumZero: false, selected: $index
      )
      .frame(height: account == nil ? 85 : 120)
      if let current, account == nil {
        let credit = max(0, -current.cards)
        HStack {
          VStack(alignment: .leading) {
            Text("Assets")
            Amount(value: current.cash + current.invested + credit, size: 19).foregroundStyle(
              Color.gain)
          }
          Spacer()
          VStack(alignment: .trailing) {
            Text("Debt")
            Amount(value: current.loans + max(0, current.cards), size: 19)
          }
        }.font(.caption).foregroundStyle(Color.muted)
      }
    }.surface(14)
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
  @GestureState private var drag = CGSize.zero
  var body: some View {
    let face = store.cache.faces[String(account.id)]
    let value = store.ledger.current?.balance(account.id) ?? 0
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    let savings = face?.subtype == "savings" || account.savings
    let gold = account.kind == "loan" || account.kind == "investment"
    let tone = gold ? 0x8D663E : savings ? 0x075344 : account.kind == "card" ? 0x173C85 : 0x333A45
    let base = Color(rgb: account.color.flatMap { Int($0, radix: 16) } ?? tone)
    let point = tilt?.point ?? .zero
    let sheen = CGPoint(x: point.x + drag.width / 220, y: point.y + drag.height / 190)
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
          Text(account.display(value)).font(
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
    }.frame(height: compact ? 150 : 192).clipShape(shape)
      .overlay(
        shape.strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.67), .white.opacity(0.05), .black.opacity(0.55)],
            startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
      )
      .overlay(shape.inset(by: 2).strokeBorder(.black.opacity(0.19), lineWidth: 0.6))
      .touchEdge(24)
      .simultaneousGesture(
        DragGesture(minimumDistance: 1).updating($drag) { v, s, _ in s = v.translation },
        isEnabled: !reduce
      )
      .shadow(color: .black.opacity(0.34), radius: 9, y: -2)
  }
}

struct ReconciliationShelf: View {
  let face: CardFace
  let bank, ledger: Int
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Label("Bank vs Tally", systemImage: "equal.circle").font(.subheadline.bold())
        Spacer()
        Amount(value: bank - ledger, size: 17, plus: true).foregroundStyle(Color.ocean)
      }
      HStack(spacing: 5) {
        metric("Bank", money(bank))
        metric("Tally", money(ledger))
        metric("Pending", face.pending_total.map { money($0) } ?? "—")
        metric("In review", String(face.unreviewed_count ?? 0))
      }
    }.padding(14).padding(.bottom, 24)
      .background(
        Color.elevated.shadow(.inner(color: .black.opacity(0.15), radius: 4, y: 2)),
        in: RoundedRectangle(cornerRadius: 24)
      )
      .padding(.horizontal, 7)
  }
  func metric(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption2).foregroundStyle(Color.muted)
      Text(value).font(.caption.bold().monospacedDigit())
    }.lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity, alignment: .leading)
  }
}
struct AccountDetail: View {
  @Environment(Store.self) var store
  let account: Account
  @State var index: Int?
  @State var item: PhotosPickerItem?
  @State var entries: [Entry]?
  var body: some View {
    let face = store.cache.faces[String(account.id)]
    let pending = store.pending.filter { $0.account_id == account.id }
    let rows = entries ?? store.posted.filter { $0.from_id == account.id || $0.to_id == account.id }
    List {
      VStack(spacing: -24) {
        if let face, let bank = face.bank_current, let ledger = face.ledger_balance {
          ReconciliationShelf(face: face, bank: bank, ledger: ledger)
        }
        Card(account: account)
      }.padding(.vertical, 12).cleanRow().listRowSeparator(.hidden)
      BalanceHistory(account: account, index: $index).padding(.vertical, 8).cleanRow()
        .listRowSeparator(.hidden)
      if let face, let at = face.balance_at {
        DisclosureGroup("Balance details") {
          LabeledContent("In review", value: money(face.unreviewed_total ?? 0))
          Text(at).font(.footnote).foregroundStyle(Color.muted)
        }
      }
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
      if !pending.isEmpty { Section("Pending") { ForEach(pending) { Pending(row: $0) } } }
      Section("Transactions") {
        ForEach(rows) { e in EntryLink(entry: e, account: account).cleanRow() }
      }
    }.listStyle(.plain).screen().navigationTitle(account.name).navigationBarTitleDisplayMode(
      .inline
    )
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
    }.onChange(of: store.entries) { _, _ in entries = nil }.task(id: store.revision) {
      entries =
        (try? await store.client.get(
          "transactions", Page.self,
          query: ["account": String(account.id), "end": store.ledger.today, "limit": "100000"]))?
        .items
    }
  }
}
