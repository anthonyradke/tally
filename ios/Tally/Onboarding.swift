import SwiftUI

private enum Finish: String, CaseIterable {
  case titanium = "Titanium"
  case emerald = "Emerald"
  case cobalt = "Cobalt"
  case champagne = "Champagne"
  case obsidian = "Obsidian"
  case glass = "Liquid Glass"
  case foil = "Foil"
  case gold = "Liquid Gold"
  static let brushed: [Finish] = [.titanium, .emerald, .cobalt, .champagne, .obsidian]
  var color: Color {
    switch self {
    case .titanium: Color(rgb: 0x697D96)
    case .emerald: Color(rgb: 0x008566)
    case .cobalt: Color(rgb: 0x2455BE)
    case .champagne: Color(rgb: 0xBB895A)
    case .obsidian: Color(rgb: 0x30323B)
    case .glass: Color(rgb: 0x157DA1)
    case .foil: Color(rgb: 0x414586)
    case .gold: Color(rgb: 0xA76B1F)
    }
  }
  @MainActor @ViewBuilder func surface(
    _ strength: Float, tilt: CGPoint = .zero, focused: Bool = false
  ) -> some View {
    switch self {
    case .glass:
      GlassFinish(tilt: tilt)
    case .foil:
      FoilFinish(tilt: .zero)
    case .gold:
      GoldFinish(focused: focused)
    default:
      LinearGradient(
        colors: [color.mix(with: .white, by: 0.23), color, color.mix(with: .black, by: 0.57), color],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ).brushed(strength, tilt: tilt)
    }
  }
}
private struct StudioCard: View {
  let name: String
  let bank: String
  let mask: String?
  let balance: Int?
  let finish: Finish
  var hero = false
  var editable = false
  private var animated: Bool { !reduce && (hero || (editable && finish != .gold && finish != .foil)) }
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 24)
    ZStack {
      TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { time in
        let t = animated ? sin(time.date.timeIntervalSinceReferenceDate * 0.85) : 0
        finish.surface(0.98, tilt: CGPoint(x: 0.32 * t, y: 0), focused: editable)
      }
      ForEach(0..<13, id: \.self) { i in
        Circle().strokeBorder(.white.opacity(0.10), lineWidth: 0.8)
          .frame(width: CGFloat(100 + i * 12)).offset(x: 122, y: 73)
      }
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Image(systemName: "building.columns.fill").font(.headline)
          Text(bank).font(.subheadline.weight(.semibold)).lineLimit(1)
          Spacer()
          Image(systemName: "wave.3.right").font(.title3.bold())
        }
        Spacer()
        if hero {
          Image(systemName: "simcard.fill").font(.largeTitle).rotationEffect(.degrees(90))
        } else {
          Text(name).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.65)
        }
        HStack {
          Text(mask.map { "••••  " + $0 } ?? "TALLY").font(
            .subheadline.monospaced().weight(.medium))
          Spacer()
          if let balance { Text(money(balance)).font(.headline.monospacedDigit()) }
        }
      }.padding(20).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 2, y: 1)
    }.frame(height: hero ? 154 : 174).clipShape(shape)
      .overlay(
        shape.strokeBorder(
          .linearGradient(
            colors: [.white.opacity(0.8), .clear, .white.opacity(0.32)],
            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.25)
      )
      .shadow(color: finish.color.opacity(0.24), radius: 15, y: 10)
      .animation(reduce ? nil : .spring(duration: 0.45), value: finish)
      .wave(finish.rawValue)
  }
}
private struct ImportGuide: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(reduce ? nil : .easeInOut(duration: 0.3)) { open.toggle() }
      } label: {
        HStack {
          Label("How imports work", systemImage: open ? "envelope.open.fill" : "envelope.fill")
          Spacer()
          Image(systemName: "chevron.down").font(.caption.bold())
            .rotationEffect(.degrees(open ? 180 : 0))
            .animation(reduce ? nil : .easeInOut(duration: 0.2), value: open)
        }.font(.subheadline.bold()).frame(minHeight: 44).contentShape(Rectangle())
      }.buttonStyle(Press()).accessibilityValue(open ? "Expanded" : "Collapsed")
        .sensoryFeedback(.selection, trigger: open)
      HStack(spacing: 0) {
        panel("Checking", "creditcard.fill", 0xd4ebff, side: -1)
        panel("Café · $5", "receipt.fill", 0xfff5d9, side: 0)
        panel("Dining", "fork.knife", 0xc4efde, side: 1)
      }
      .frame(height: 88).clipShape(RoundedRectangle(cornerRadius: 11))
      .shadow(color: .black.opacity(0.12), radius: 4, y: 4)
      .padding(.vertical, 10)
      .frame(height: open ? 108 : 0, alignment: .top).clipped()
      .animation(reduce ? nil : .easeInOut(duration: 0.26), value: open)
      .accessibilityHidden(true)
      if open {
        Text("Say you spend $5 at a café. If you track Checking and the purchase falls within your import dates, Tally can file it under Dining. Entries that need your help go to Bank Check-In.")
          .font(.subheadline).foregroundStyle(Color.muted)
          .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
      }
    }.surface(12, radius: 20)
  }

  // The two covers share a hinge with the receipt. Close in reverse order.
  private func panel(_ title: String, _ symbol: String, _ paper: Int, side: Int) -> some View {
    let hinge: UnitPoint = side < 0 ? .trailing : side > 0 ? .leading : .top
    let angle = side == 0 ? -85.0 : Double(side) * 165
    let order = side == 0 ? 0 : side < 0 ? 1 : 2
    let delay = Double(open ? order : 2 - order) * 0.09
    return VStack(spacing: 7) {
      Image(systemName: symbol).font(.system(size: 23, weight: .semibold))
      Text(title).font(.system(size: 13, weight: .bold, design: .rounded))
        .lineLimit(1).minimumScaleFactor(0.75)
    }
    .foregroundStyle(Color(rgb: 0x203851))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(rgb: paper))
    .overlay {
      LinearGradient(colors: [.black.opacity(open ? 0.12 : 0.38), .clear, .white.opacity(0.35)],
                     startPoint: hinge, endPoint: side < 0 ? .leading : side > 0 ? .trailing : .bottom)
    }
    .rotation3DEffect(.degrees(open || reduce ? 0 : angle),
                      axis: (x: side == 0 ? 1 : 0, y: side == 0 ? 0 : 1, z: 0),
                      anchor: hinge, perspective: 0.36)
    .zIndex(Double(order))
    .animation(reduce ? nil : .spring(duration: 0.48, bounce: 0.19).delay(delay), value: open)
  }
}

private struct SetupCard: Identifiable {
  let id: Int
  let institution: String
  var mask: String?
  var balance: Int?
  var kind = "cash"
  var name: String
  var tracked: Bool
  var finish: Finish
}

struct Onboarding: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var step: Int
  let preview: Bool
  @State private var connect = false
  @State private var link = BankLink()
  @State private var canLink = false
  @State private var cards: [SetupCard] = []
  @State private var manual = false
  @State private var selecting = false
  @State private var search = ""
  @State private var reserved: [String] = []
  @State private var loading = true
  @State private var loadFailure: String?
  @State private var finishing = false
  @State private var confirmManual = false
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var cash = SetupCard(
    id: 0, institution: "Manual", name: "Cash", tracked: true, finish: .titanium)
  @State private var index = 0
  @State private var history = 1
  @State private var imported = 0
  @State private var waiting = 0
  @State private var fanned = false
  @State private var custom = ""
  @State private var income = false
  @State private var categories: [Category] = {
    let spending = [
      "Groceries", "Dining", "Transportation", "Shopping", "Bills & Utilities", "Entertainment",
      "Health & Fitness", "Travel", "Services", "Fees", "Gifts & Donations",
      "Subscriptions", "Insurance", "Auto & Maintenance", "Other",
    ]
    return (spending + ["Paycheck", "Interest", "Other Income"]).enumerated().map { i, name in
      Category(
        id: i + 1, name: name, type: i < spending.count ? "Spending" : "Money in", active: true)
    }
  }()
  init(initialStep: Int = 1, preview: Bool = false) {
    _step = State(initialValue: initialStep)
    self.preview = preview
  }
  var body: some View {
    VStack(spacing: 0) {
      header.padding(.horizontal, 22).padding(.vertical, 8)
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          switch step {
          case 1: hero
          case 2: banks
          case 3: engrave
          case 4: chips
          default: complete
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 23).padding(
          .vertical, 16)
      }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden).id(step)
        .transition(.opacity.combined(with: reduce ? .identity : .offset(y: 10)))
      footer.padding(.horizontal, 23).padding(.vertical, 12)
    }.background {
      ZStack {
        Color.canvas
        RadialGradient(
          colors: [Color.ocean.opacity(0.12), .clear], center: .topTrailing,
          startRadius: 0, endRadius: 520)
      }.ignoresSafeArea()
    }.disabled(link.busy || finishing)
      .sensoryFeedback(.selection, trigger: step)
      .sheet(isPresented: $selecting) { accountList }
      .confirmationDialog("Leave all linked accounts untracked?", isPresented: $confirmManual) {
        Button("Use only a manual account") {
          manual = true
          go(3)
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("No bank history will be imported. You can link accounts later in Connected Banks.")
      }
      .sheet(isPresented: $connect) {
        NavigationStack { Connection(welcome: true).toolbar { Close() } }.feedback().privacyCover()
      }
      .fullScreenCover(item: $link.link) { session in session.sheet().interactiveDismissDisabled() }
      .task { if preview || step == 2 { await reload() } }
  }
  var header: some View {
    HStack(spacing: 12) {
      if step > (preview ? 1 : 2) && step < 5 {
        Button("Back", systemImage: "chevron.left") { go(step - 1) }.labelStyle(.iconOnly)
          .buttonStyle(.glass)
      }
      HStack(spacing: 4) {
        ForEach(1...5, id: \.self) { i in
          Capsule().fill(i <= step ? Color.ocean : Color.muted.opacity(0.23))
            .frame(width: i == step ? 30 : 13, height: 5)
        }
      }.accessibilityElement().accessibilityLabel("Step \(step) of 5")
      Spacer()
      if preview {
        Text("Preview").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
        Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(
          .glass)
      } else if step <= 2 {
        Button("Server & Token") { connect = true }.font(.subheadline.bold())
      }
    }.frame(minHeight: 40)
  }
  var hero: some View {
    VStack(alignment: .leading, spacing: 22) {
      ZStack {
        ForEach(0..<3, id: \.self) { i in
          let side = Double(i - 1)
          StudioCard(
            name: "", bank: "Tally", mask: nil, balance: nil,
            finish: [Finish.emerald, .titanium, .cobalt][i], hero: true
          )
          .frame(maxWidth: 243)
          .rotation3DEffect(.degrees(side * 19), axis: (x: 0.5, y: 1, z: 0))
          .rotationEffect(.degrees(fanned || reduce ? side * 19 : 0))
          .offset(x: fanned || reduce ? side * 47 : 0, y: i == 1 ? 20 : -25)
          .zIndex(i == 1 ? 1 : 0)
        }
        Image(decorative: "Preview-original").resizable().frame(width: 84, height: 84)
          .clipShape(RoundedRectangle(cornerRadius: 21))
          .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(.white.opacity(0.38)))
          .shadow(color: .black.opacity(0.4), radius: 15, y: 9).offset(y: 87).zIndex(2)
      }.frame(maxWidth: .infinity, minHeight: 310).accessibilityHidden(true)
        .onAppear {
          withAnimation(reduce ? nil : .spring(duration: 0.85, bounce: 0.21)) { fanned = true }
        }
      Text("Your money,\ncent-exact.").font(.system(size: 48, weight: .bold, design: .rounded))
        .tracking(-1.6)
        .lineLimit(2).minimumScaleFactor(0.68)
      Text("Bring your accounts together. Choose what to track and how far back to go.")
        .font(.title3).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
    }
  }
  func heading(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.system(.largeTitle, design: .rounded, weight: .bold)).tracking(-0.8)
      Text(detail).font(.subheadline).foregroundStyle(Color.muted).fixedSize(
        horizontal: false, vertical: true)
    }
  }
  private var tracked: Int { cards.filter(\.tracked).count }

  private var chooseAccounts: some View {
    Button {
      search = ""
      selecting = true
    } label: {
      HStack {
        Image(systemName: "creditcard")
        VStack(alignment: .leading, spacing: 4) {
          Text("Choose accounts").font(.headline)
          Text("\(tracked) of \(cards.count) tracked").font(.subheadline)
            .foregroundStyle(Color.muted)
        }
        Spacer()
        Image(systemName: "chevron.right")
      }.surface(14)
    }.buttonStyle(Press())
  }

  private func accountTitle(_ i: Int) -> String {
    let card = cards[i]
    return [card.institution, card.kind.capitalized, card.mask.map { "•• " + $0 }, "#\(i + 1)"]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private var accountList: some View {
    NavigationStack {
      List {
        Section {
          HStack {
            Button("Track all") { for i in cards.indices { cards[i].tracked = true } }
            Spacer()
            Button("Track none") { for i in cards.indices { cards[i].tracked = false } }
          }.buttonStyle(.borderless).frame(minHeight: 44)
        } footer: {
          Text("All and none apply to all \(cards.count) accounts. Tap a name to edit it.")
        }
        ForEach(cards.indices.filter { i in
          search.trimmed.isEmpty ||
            (cards[i].name + " " + accountTitle(i)).localizedCaseInsensitiveContains(search.trimmed)
        }, id: \.self) { i in
          HStack {
            Button {
              index = i
              manual = false
              selecting = false
              go(3)
            } label: {
              VStack(alignment: .leading, spacing: 5) {
                Text(cards[i].name).font(.headline)
                Text(accountTitle(i)).font(.caption).foregroundStyle(Color.muted)
                if let amount = cards[i].balance { Text(money(amount)).font(.subheadline.monospacedDigit()) }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(Press()).accessibilityHint("Edit name and finish")
            Toggle("Track " + cards[i].name + " " + accountTitle(i), isOn: $cards[i].tracked)
              .labelsHidden()
          }
        }
      }
      .navigationTitle("\(tracked) of \(cards.count) tracked")
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $search, prompt: "Name, bank, type or last four")
      .toolbar { Button("Done") { selecting = false } }
    }
  }

  var banks: some View {
    VStack(alignment: .leading, spacing: 18) {
      heading(
        "Connect your banks",
        "Link through Plaid, then choose which accounts to track and how much history to import. You can also start with a manual account.")
      ImportGuide()
      if let loadFailure {
        Text(loadFailure).font(.subheadline)
        Button("Retry") { Task { await reload() } }
      } else if loading || link.busy {
        ProgressView(link.busy ? "Finishing connection" : "Checking accounts")
      } else if let first = cards.first {
        StudioCard(name: first.name, bank: first.institution, mask: first.mask,
                   balance: first.balance, finish: first.finish).allowsHitTesting(false)
        chooseAccounts
      }
      if canLink && !preview && loadFailure == nil && !loading {
        ActionButton(title: "Link a Bank", symbol: "building.columns", disabled: link.busy) {
          try await link.begin(nil, store: store, reload: reload)
        }
      }
    }
  }

  @ViewBuilder var engrave: some View {
    heading("Finish your cards", "Name each account and choose its finish.")
    if manual {
      studio($cash)
    } else if cards.indices.contains(index) {
      chooseAccounts
      Text(accountTitle(index)).font(.subheadline).foregroundStyle(Color.muted)
      studio($cards[index])
      Text("Import history").font(.headline)
      Picker("Import history", selection: $history) {
        Text("This month").tag(0)
        Text("3 months").tag(1)
        Text("1 year").tag(2)
        Text("All available").tag(3)
      }.pickerStyle(.menu)
      Text("The opening balance includes posted transactions still in Check-In. Adding those entries adjusts the opening balance automatically.")
        .font(.footnote).foregroundStyle(Color.muted)
    }
  }
  private func studio(_ binding: Binding<SetupCard>) -> some View {
    let card = binding.wrappedValue
    return VStack(alignment: .leading, spacing: 15) {
      StudioCard(
        name: card.name, bank: card.institution, mask: card.mask, balance: card.balance,
        finish: card.finish, editable: true
      )
      .opacity(card.tracked ? 1 : 0.58)
      HStack {
        TextField("Account nickname", text: binding.name).font(.headline).submitLabel(.done)
        if !manual { Toggle("Track", isOn: binding.tracked).fixedSize().tint(.gain) }
      }.surface(14, radius: 18)
      HStack {
        Text("Finish").font(.headline)
        Spacer()
        Text(card.finish.rawValue).font(.subheadline).foregroundStyle(Color.muted)
      }
      LazyVGrid(columns: Array(repeating: GridItem(.adaptive(minimum: 44), spacing: 8), count: 4),
                spacing: 10) {
        ForEach(Finish.allCases, id: \.self) { finish in
          Button {
            binding.finish.wrappedValue = finish
          } label: {
            finish.surface(0.8).frame(width: 44, height: 44).clipShape(Circle())
              .overlay(Circle().stroke(.white.opacity(0.3)))
              .overlay {
                if finish == card.finish {
                  Image(systemName: "checkmark").bold().foregroundStyle(.white)
                }
              }.frame(maxWidth: .infinity)
          }.buttonStyle(Press()).accessibilityLabel(finish.rawValue)
            .accessibilityAddTraits(card.finish == finish ? .isSelected : [])
        }
      }.sensoryFeedback(.selection, trigger: card.finish)
    }
  }
  private var categoryError: String? {
    guard !custom.trimmed.isEmpty else { return nil }
    if reserved.contains(where: { $0.caseInsensitiveCompare(custom.trimmed) == .orderedSame }) {
      return "This name is reserved for moving money between accounts."
    }
    if categories.contains(where: { $0.name.caseInsensitiveCompare(custom.trimmed) == .orderedSame }) {
      return "That category is already in the list."
    }
    return nil
  }

  @ViewBuilder var chips: some View {
    heading("Pick your categories", "Tap to include or remove a category before your first import.")
    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize >= .xxLarge ? 260 : 155))], spacing: 9) {
      ForEach($categories) { $category in
        Button {
          category.active.toggle()
        } label: {
          HStack(spacing: 7) {
            IconBloom(category: category, size: 28, trigger: category.active ? 1 : 0)
              .overlay(alignment: .bottomTrailing) {
                if category.active {
                  Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .bold))
                    .symbolRenderingMode(.palette).foregroundStyle(Color.canvas, Color.primary)
                    .offset(x: 3, y: 2).accessibilityHidden(true)
                }
              }
            Text(category.name).font(.subheadline.weight(.semibold))
              .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
              .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.83)
            Spacer(minLength: 1)
          }.padding(7).frame(minHeight: 44).background(
            category.pigment.color.opacity(category.active ? 0.17 : 0.02), in: Capsule()
          )
          .overlay(
            Capsule().strokeBorder(category.pigment.color.opacity(category.active ? 0.5 : 0.12))
          )
          .opacity(category.active ? 1 : 0.48)
        }.buttonStyle(Press()).accessibilityAddTraits(category.active ? .isSelected : [])
          .sensoryFeedback(.selection, trigger: category.active)
      }
    }
    HStack {
      TextField(
        "New category", text: $custom, prompt: Text("New category").foregroundStyle(Color.muted)
      ).submitLabel(.done)
      Menu(income ? "Money in" : "Spending") {
        Button("Spending") { income = false }
        Button("Money in") { income = true }
      }.font(.subheadline)
      Button("Add category", systemImage: "plus.circle.fill") {
        guard categoryError == nil else { return }
        categories.append(
          Category(
            id: categories.count + 1, name: custom.trimmed,
            type: income ? "Money in" : "Spending", active: true))
        custom = ""
      }.font(.title2).labelStyle(.iconOnly).disabled(custom.trimmed.isEmpty || categoryError != nil)
    }.surface(12, radius: 19)
    if let categoryError {
      Label(categoryError, systemImage: "exclamationmark.circle").font(.footnote)
    } else if !custom.trimmed.isEmpty {
      Text("Tap + to include this category.").font(.footnote)
    }
  }
  var complete: some View {
    VStack(spacing: 24) {
      MilestoneBadgeStack(symbol: "checkmark", celebrate: true).padding(.top, 50)
      Text("You’re in!").font(.system(size: 43, weight: .bold, design: .rounded))
      Text(
        preview
          ? "Your current ledger is unchanged."
          : "\(imported) \(imported == 1 ? "entry" : "entries") imported")
      Text("\(waiting) \(waiting == 1 ? "entry" : "entries") waiting in Check-In").foregroundStyle(
        Color.muted)
    }.frame(maxWidth: .infinity)
  }
  @ViewBuilder var footer: some View {
    VStack(spacing: 13) {
      if step == 4 {
        LiftConfirmButton(
          title: preview ? "Preview Finish" : "Finish Setup", symbol: "checkmark",
          finished: { finishing = false; go(5) }
        ) {
          finishing = true
          do { try await finish() } catch {
            finishing = false
            throw error
          }
        }.disabled(!categories.contains(where: \.active) || !custom.trimmed.isEmpty)
      } else {
        if step == 5 && waiting > 0 {
          Button("Clean Up in Check-In") { open(true) }.buttonStyle(.glass).controlSize(.large)
        }
        Button {
          switch step {
          case 1: if preview { go(2) } else { connect = true }
          case 2:
            manual = cards.isEmpty
            index = 0
            go(3)
          case 3: go(4)
          default: open(false)
          }
        } label: {
          HStack {
            Text(
              step == 1 && !preview
                ? "Connect to Tally"
                : step == 2 && cards.isEmpty
                  ? "Skip — Manual Tracking" : step == 5 ? "Open Tally" : "Continue")
            Image(systemName: "arrow.right")
          }.font(.headline).frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(Color.adaptive(0xffffff, 0x081226)).background(.tint, in: Capsule())
        }.buttonStyle(Press())
        .disabled((step == 2 && (loading || loadFailure != nil)) || (step == 3 && !manual && tracked == 0))
        if step == 2 && !cards.isEmpty && !loading && loadFailure == nil {
          Button("Skip — Manual Tracking") {
            confirmManual = true
          }.font(.subheadline.bold())
        }
      }
    }
  }
  func go(_ next: Int) {
    withAnimation(reduce ? nil : .spring(duration: 0.34, bounce: 0.12)) { step = next }
  }
  func open(_ check: Bool) {
    if preview { dismiss(); return }
    finishing = true
    Task {
      await store.refresh()
      finishing = false
      if store.showSetup {
        store.notice("Setup was saved. Reconnect to load your ledger.")
      } else if check {
        store.panel = .check
      }
    }
  }

  func reload() async {
    loading = true
    loadFailure = nil
    defer { loading = false }
    do {
      let setup = try await store.client.get("setup", Banks.self)
      if !preview && setup.needed == false {
        await store.refresh()
        if store.showSetup { loadFailure = "Setup is complete. Reload your ledger." }
        return
      }
      reserved = setup.reserved_names ?? []
      canLink = setup.linking != false
      var result: [SetupCard] = []
      for item in setup.items {
        for a in item.accounts where a.kind != nil {
          let old = cards.first { $0.id == a.id }
          result.append(
            old
              ?? SetupCard(
                id: a.id, institution: item.brand ?? item.institution ?? "Bank",
                mask: a.mask, balance: a.current, kind: a.kind ?? "cash", name: a.suggested ?? a.name,
                tracked: a.include == true,
                finish: Finish.brushed[result.count % Finish.brushed.count]))
        }
      }
      cards = result
    } catch { loadFailure = error.localizedDescription }
  }

  func finish() async throws {
    if !preview {
      struct Finished: Decodable { let added, waiting: Int }
      struct Status: Decodable { let needed: Bool; let receipt: Finished? }
      let picks: [[String: Any]] =
        manual
        ? []
        : cards.map {
          ["id": $0.id, "name": $0.name, "include": $0.tracked, "finish": $0.finish.rawValue]
        }
      let types = categories.filter(\.active).map {
        ["name": $0.name, "type": $0.type, "icon": $0.symbol]
      }
      let body: [String: Any] = [
        "accounts": picks, "history": ["month", "3months", "year", "all"][history],
        "categories": types, "manual": manual, "name": cash.name, "finish": cash.finish.rawValue,
      ]
      let result: Finished
      do {
        result = try await store.client.decode(
          store.client.request("setup", "POST", body: body), Finished.self)
      } catch {
        guard let status = try? await store.client.get("setup", Status.self), !status.needed else {
          throw error
        }
        guard let receipt = status.receipt else {
          await store.refresh()
          throw Failure("Setup is already complete. Reopen your ledger.")
        }
        result = receipt
      }
      imported = result.added
      waiting = result.waiting
    } else {
      waiting = store.inbox.count
    }
  }
}
