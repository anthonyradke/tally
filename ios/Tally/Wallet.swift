import PhotosUI
import SwiftUI

struct Wallet: View {
  @Environment(Store.self) var store
  @Namespace private var zoom
  @State private var expanded = false
  @State private var index: Int?
  @State private var dragged: Int?
  @State private var shift: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduced
  var deck: [Account] {
    store.ledger.accounts.filter { $0.active && ["card", "cash"].contains($0.kind) }
  }
  var step: CGFloat { expanded ? 208 : 76 }
  var body: some View {
    let ledger = store.ledger
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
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
              NavigationLink {
                AccountDetail(account: a).navigationTransition(.zoom(sourceID: a.id, in: zoom))
              } label: {
                Card(account: a).matchedTransitionSource(id: a.id, in: zoom)
              }.buttonStyle(Press())
                .scaleEffect(dragged == a.id ? 1.025 : 1)
                .offset(y: CGFloat(i) * step + (dragged == a.id ? shift : 0))
                .zIndex(dragged == a.id ? 1000 : Double(i))
                .simultaneousGesture(reorder(a, i))
                .accessibilityAction(named: "Move up") { move(i, i - 1) }
                .accessibilityAction(named: "Move down") { move(i, i + 1) }
            }
          }.frame(height: 192 + CGFloat(deck.count - 1) * step, alignment: .top)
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
      }.padding(16)
    }.refreshable { await store.refresh(sync: true) }.page("Accounts")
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
      Text(title).font(.headline).padding(.top, 4)
      ForEach(accounts) { a in
        NavigationLink {
          AccountDetail(account: a)
        } label: {
          HStack {
            Logo(name: a.name, account: a.id, size: 36)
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
    VStack(alignment: .leading, spacing: 9) {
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
      .frame(height: 120)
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
    }.surface()
  }
}
struct Card: View {
  @Environment(Store.self) var store
  let account: Account
  var body: some View {
    let face = store.cache.faces[String(account.id)]
    let value = store.ledger.current?.balance(account.id) ?? 0
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    ZStack {
      if let art = face?.art {
        GeometryReader { g in
          RemoteImage(path: "receipts/" + art) { metal }
            .frame(width: g.size.width, height: g.size.height)
        }
      } else {
        metal
      }
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 10) {
          if face?.art == nil {
            Logo(name: account.name, account: account.id, size: 34)
            Text(face?.institution ?? account.bank ?? account.name).font(.headline).lineLimit(1)
              .minimumScaleFactor(0.72)
          }
          Spacer(minLength: 0)
          HStack(spacing: 4) {
            let credit = account.kind == "card" && value < 0
            Amount(value: credit ? -value : value, size: 16)
            if credit { Text("credit").font(.caption.weight(.medium)) }
          }.padding(.vertical, 9).padding(.horizontal, 13).glassEffect(
            .regular, in: .rect(cornerRadius: ConcentricRadius.inner(24, padding: 16)))
        }
        Spacer()
        if face?.art == nil {
          Text(account.name).font(.title3.weight(.semibold))
          if let mask = face?.mask {
            Text("••••  " + mask).font(.body.monospacedDigit())
          } else {
            Text(account.kind.capitalized).font(.subheadline).foregroundStyle(Color.muted)
          }
        }
      }.padding(18)
    }.frame(height: 192).clipShape(shape)
      .overlay(
        shape.strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.48), .hairline, .hairline], startPoint: .top,
            endPoint: .bottom), lineWidth: 1)
      )
      .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
  }
  var metal: some View {
    let colors: [Color] = [
      .adaptive(0xCFDBE8, 0x334455), .adaptive(0xD3E3DC, 0x324541), .adaptive(0xE5DCD2, 0x504840),
    ]
    let c = colors[
      Int(account.id.magnitude % UInt(colors.count) + UInt(colors.count - 1)) % colors.count]
    return LinearGradient(
      colors: [c, Color.surface, c, c.opacity(0.85)], startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    .background(Color.surface)
    .overlay {
      Canvas { ctx, size in
        for i in 0..<Int(size.height * 2) {
          let y = Double(i) / 2
          ctx.fill(
            Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)),
            with: .color(
              (i % 2 == 0 ? Color.white : .black).opacity(0.018 + 0.014 * sin(Double(i) * 11))))
        }
      }
    }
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
      Card(account: account).padding(.vertical, 8).cleanRow().listRowSeparator(.hidden)
      BalanceHistory(account: account, index: $index).padding(.vertical, 8).cleanRow()
        .listRowSeparator(.hidden)
      if let face, let bank = face.bank_current {
        let value = face.ledger_balance ?? store.ledger.current?.balance(account.id) ?? 0
        DisclosureGroup {
          LabeledContent("Bank", value: money(bank))
          LabeledContent("Tally", value: money(value))
          if let pending = face.pending_total { LabeledContent("Pending", value: money(pending)) }
          if let n = face.unreviewed_count {
            LabeledContent("Needs review (\(n))", value: money(face.unreviewed_total ?? 0))
          }
          if let at = face.balance_at { Text(at).font(.footnote).foregroundStyle(Color.muted) }
        } label: {
          Label(
            bank == value
              ? "Bank and Tally agree" : "Bank vs Tally  " + money(bank - value, plus: true),
            systemImage: bank == value ? "checkmark.circle" : "equal.circle")
        }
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
