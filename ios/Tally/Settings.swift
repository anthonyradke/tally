import LocalAuthentication
import SwiftUI

struct TallyTheme {
  let name: String
  let tint, canvas, surface, elevated: Color

  private init(_ name: String, _ tint: Color, _ light: Int, _ dark: Int, _ card: Int, _ raised: Int) {
    self.name = name
    self.tint = tint
    canvas = .adaptive(light, dark)
    surface = .adaptive(0xffffff, card)
    elevated = .adaptive(light, raised)
  }

  // Keep the original four accent indices for existing installations.
  static let all: [TallyTheme] = [
    .init("Ocean", .ocean, 0xeff6fa, 0x03090e, 0x0e1a22, 0x16252f),
    .init("Classic", .gain, 0xf6f7f9, 0x0b0d10, 0x14181e, 0x1c222a),
    .init("Aurora", Color.accents[2], 0xf5f3ff, 0x08071a, 0x15132b, 0x201d3b),
    .init("Sunset", Color.accents[3], 0xfff5f0, 0x110806, 0x221412, 0x2e1c18),
    .init("Citrus", .adaptive(0x995000, 0xffc53d), 0xfff9ec, 0x0b0903, 0x1c1910, 0x28241a),
    .init("Blossom", .adaptive(0xaf2166, 0xff81bc), 0xfff3f8, 0x0f050a, 0x21121a, 0x2d1924),
    .init("Forest", .adaptive(0x19653e, 0x4bd38a), 0xf2f7f3, 0x030a06, 0x0f1a13, 0x17261c),
    .init("Midnight", .adaptive(0x795413, 0xe8c26a), 0xf7f5f0, 0x05060d, 0x11131f, 0x1a1d2c),
    .init("Glacier", .adaptive(0x006681, 0x54ecff), 0xedfbff, 0x02121b, 0x07212e, 0x103343),
    .init("Laser", .adaptive(0xb11160, 0xff65aa), 0xfff2f8, 0x0b0315, 0x200d2e, 0x34193e),
    .init("Orchid", .adaptive(0x722ab8, 0xd397ff), 0xf8f3ff, 0x0f061b, 0x221335, 0x361d50),
    .init("Lagoon", .adaptive(0x006957, 0x3efad2), 0xedfaf7, 0x021315, 0x082627, 0x103533),
    .init("Ember", .adaptive(0xb52919, 0xff735b), 0xfff3ed, 0x150605, 0x2a1410, 0x412019),
    .init("Volt", .adaptive(0x466500, 0xc8ff41), 0xf6faed, 0x090d03, 0x161e10, 0x253018),
    .init("Indigo", .adaptive(0x383bb3, 0x909bff), 0xf5f6ff, 0x05061c, 0x141634, 0x222652),
    .init("Ink", .adaptive(0x242626, 0xf1f2f5), 0xf6f6f6, 0x000000, 0x151515, 0x292929),
  ]
  static func at(_ index: Int) -> Self { all.indices.contains(index) ? all[index] : all[0] }
  static var current: Self { at(UserDefaults.standard.integer(forKey: "accent")) }
}
struct ThemePicker: View {
  @Binding var accent: Int
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      LabeledContent("Theme", value: TallyTheme.at(accent).name).font(.subheadline.weight(.medium))
      ScrollView(.horizontal) {
        HStack(spacing: 10) {
          ForEach(TallyTheme.all.indices, id: \.self) { index in
            let theme = TallyTheme.at(index)
            Button { accent = index } label: {
              VStack(alignment: .leading, spacing: 9) {
                HStack {
                  Circle().fill(theme.tint.gradient).frame(width: 18, height: 18)
                  Spacer()
                  if accent == index {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(theme.tint)
                  }
                }
                HStack(alignment: .bottom, spacing: 4) {
                  ForEach([10, 17, 13, 24, 20, 28], id: \.self) { height in
                    Capsule().fill(theme.tint.gradient).frame(width: 8, height: CGFloat(height))
                  }
                }.padding(8).background(theme.surface, in: RoundedRectangle(cornerRadius: 11))
                Text(theme.name).font(.caption.bold()).foregroundStyle(.primary)
              }.padding(10).background(theme.canvas, in: RoundedRectangle(cornerRadius: 19))
                .overlay(RoundedRectangle(cornerRadius: 19)
                  .strokeBorder(accent == index ? theme.tint : .hairline, lineWidth: 2))
            }.buttonStyle(Press()).accessibilityLabel(theme.name)
              .accessibilityAddTraits(accent == index ? .isSelected : [])
          }
        }.padding(.vertical, 4)
      }.scrollIndicators(.hidden).sensoryFeedback(.selection, trigger: accent)
    }
  }
}

private struct TickerOptions: Codable {
  var order: [String] = []
  var hidden: Set<String> = []
  var symbols: [String: String] = [:]
  var change = true
  var percent = true

  static func symbol(_ text: String) -> String {
    String(text.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(6))
  }
  func items(_ ledger: Ledger) -> [TickerItem] {
    let months = ledger.past
    let current = months.last
    let previous = months.dropLast().last
    var result = [TickerItem(id: "net", name: "Net worth", symbol: "NET",
                             balance: current?.net_worth, prior: previous?.net_worth, debt: false)]
    var taken: Set<String> = ["NET"]
    for account in ledger.accounts where account.active {
      let key = String(account.id)
      let base = Self.symbol(account.name).isEmpty ? Self.symbol(account.kind) : Self.symbol(account.name)
      var symbol = base
      var n = 2
      while taken.contains(symbol) {
        let suffix = String(n)
        symbol = String(base.prefix(max(0, 6 - suffix.count))) + suffix
        n += 1
      }
      taken.insert(symbol)
      result.append(TickerItem(id: key, name: account.name, symbol: symbol,
                               balance: current?.balances[key], prior: previous?.balances[key], debt: account.debt))
    }
    return result.sorted {
      (order.firstIndex(of: $0.id) ?? Int.max) < (order.firstIndex(of: $1.id) ?? Int.max)
    }
  }
}

private struct TickerItem: Identifiable {
  let id, name, symbol: String
  let balance, prior: Int?
  let debt: Bool

  func movement(_ options: TickerOptions) -> String? {
    guard let balance, let prior else { return nil }
    let delta = balance - prior
    var parts: [String] = []
    if options.change { parts.append(money(delta, plus: true)) }
    if options.percent && prior != 0 {
      let ratio = Double(delta) / abs(Double(prior))
      let percent = ratio.formatted(.percent.precision(.fractionLength(1)))
      parts.append((ratio > 0 ? "+" : "") + percent)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  var color: Color {
    guard let balance, let prior, balance != prior else { return .muted }
    return (balance > prior) != debt ? .gain : .red
  }
}

// A server change can reuse account IDs. Keep custom symbols and order with their own ledger.
private struct TickerPreferences: DynamicProperty {
  @AppStorage private var data: Data
  init(space: UUID) {
    _data = AppStorage(wrappedValue: Data(), "tickerItems.\(space.uuidString)")
  }
  var options: TickerOptions {
    get { (try? JSONDecoder().decode(TickerOptions.self, from: data)) ?? TickerOptions() }
    nonmutating set { if let encoded = try? JSONEncoder().encode(newValue) { data = encoded } }
  }
}

struct Ticker: View {
  @Environment(Store.self) var store
  var body: some View {
    BalanceTicker(space: store.client.server.space)
  }
}
private struct BalanceTicker: View {
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.dynamicTypeSize) private var size
  @AppStorage("tickerSpeed") private var seconds = 5.0
  @State private var index = 0
  private var preferences: TickerPreferences
  init(space: UUID) { preferences = TickerPreferences(space: space) }

  var body: some View {
    let options = preferences.options
    let items = options.items(store.ledger).filter { !options.hidden.contains($0.id) && $0.balance != nil }
    if !items.isEmpty {
      let item = items[index % items.count]
      let auto = !reduced && !voiceOver && items.count > 1
      Group {
        if items.count == 1 {
          tickerLabel(item, options: options)
        } else {
          Button { index += 1 } label: {
            tickerLabel(item, options: options)
          }.buttonStyle(Press()).accessibilityHint("Show the next balance")
        }
      }.task(id: auto ? seconds : 0) {
        guard auto else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          index += 1
        }
      }
    }
  }
  func tickerLabel(_ item: TickerItem, options: TickerOptions) -> some View {
    let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return layout {
      VStack(alignment: .leading, spacing: 3) {
        Text(options.symbols[item.id] ?? item.symbol)
          .font(.system(.subheadline, design: .monospaced, weight: .bold)).foregroundStyle(.tint)
        Text(item.name).foregroundStyle(Color.muted).font(.caption)
      }.frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: size.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
        if let balance = item.balance {
          Text(money(balance)).font(.headline)
        }
        if let movement = item.movement(options) {
          Text("\(movement) this month").font(.caption.weight(.medium)).foregroundStyle(item.color)
        }
      }.monospacedDigit()
    }.padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: 44)
      .contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}
private struct TickerSettings: View {
  @Environment(Store.self) private var store
  @AppStorage("ticker") private var enabled = false
  @AppStorage("tickerSpeed") private var speed = 5.0
  private var preferences: TickerPreferences
  init(space: UUID) { preferences = TickerPreferences(space: space) }
  var body: some View {
    let binding = Binding(get: { preferences.options }, set: { preferences.options = $0 })
    let options = binding.wrappedValue
    let items = options.items(store.ledger)
    List {
      Section {
        Toggle("Show on Summary", isOn: $enabled)
        Toggle("Change this month", isOn: binding.change)
        Toggle("Percent change", isOn: binding.percent)
        Slider(value: $speed, in: 3...12, step: 1) { Text("Interval") }
          .accessibilityValue("\(Int(speed)) seconds")
        Text("Show each balance for \(Int(speed)) seconds.").font(.footnote)
      } footer: {
        Text("Changes compare with last month’s closing balance. Tap the ticker to advance. With Reduce Motion or VoiceOver, it advances only on tap.")
      }
      Section {
        ForEach(items) { item in
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text(item.name).font(.subheadline)
              TextField(item.symbol, text: Binding(
                get: { preferences.options.symbols[item.id] ?? "" },
                set: {
                  let symbol = TickerOptions.symbol($0)
                  preferences.options.symbols[item.id] = symbol.isEmpty ? nil : symbol
                }))
                .font(.system(.body, design: .monospaced, weight: .semibold))
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .accessibilityLabel("Symbol for \(item.name)")
            }
            Toggle("Show \(item.name)", isOn: Binding(
              get: { !preferences.options.hidden.contains(item.id) },
              set: { show in
                if show { preferences.options.hidden.remove(item.id) }
                else { preferences.options.hidden.insert(item.id) }
              })
            ).labelsHidden()
          }
        }.onMove { source, destination in
          var keys = items.map(\.id)
          keys.move(fromOffsets: source, toOffset: destination)
          preferences.options.order = keys
        }
      } header: {
        Text("Items")
      } footer: {
        Text("Drag to reorder. Enter up to six letters or digits. Clear a symbol to restore its default.")
        if items.allSatisfy({ options.hidden.contains($0.id) }) {
          Text("All balances are hidden. Turn one on to see the ticker.")
        }
      }
      Button("Reset to Original") {
        preferences.options = TickerOptions()
        speed = 5
      }
    }.navigationTitle("Ticker").scrollDismissesKeyboard(.interactively)
      .environment(\.editMode, .constant(.active))
  }
}

struct SettingsView: View {
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) var reduce
  @AppStorage("look") var look = 0
  @AppStorage("accent") var accent = 0
  @AppStorage("ticker") var ticker = false
  @Environment(\.dynamicTypeSize) private var size
  @State private var exporting: String?
  @State private var loaded = false
  @State private var version = ""
  @State private var csv: Export?
  @State private var sharing = false
  @State private var rules: Int?
  @State private var cleanup: Int?
  @State private var preview = false
  struct Health: Decodable { let version, database: String }
  private var bankProblems: [String] {
    var problems = store.syncIssues
    for item in store.banks.items {
      let bank = item.institution ?? "Bank"
      let last = item.synced_at.flatMap { ISO8601DateFormatter().date(from: $0) }
      let failed = !(item.error ?? "").isEmpty
      let stale = last.map { Date.now.timeIntervalSince($0) >= 86400 } ?? true
      let reported = store.syncIssues.contains { $0.contains(bank) }
      if failed || stale || reported {
        let stamp = last.map { "Last sync " + $0.formatted(date: .abbreviated, time: .shortened) }
          ?? "No successful sync yet"
        let issue = failed && !reported ? " · \(item.error ?? "")" : ""
        problems.append("\(bank) · \(stamp)\(issue)")
      }
    }
    return problems
  }
  private var status: Color {
    if store.offline || store.reviewError != nil || store.syncLabel == "Failed" || !bankProblems.isEmpty {
      return .orange
    }
    return store.banks.items.isEmpty ? .muted : .gain
  }
  private var syncText: String {
    if store.syncing { return "Syncing…" }
    if store.offline { return "Offline" }
    if !bankProblems.isEmpty { return "Needs attention" }
    if store.reviewError != nil { return "Check status" }
    if store.ledger.bank_enabled == false { return "Not configured" }
    if let text = store.syncLabel { return text == "Synced" ? "Sync complete" : text }
    let format = ISO8601DateFormatter()
    guard let oldest = store.banks.items.compactMap({ $0.synced_at }).compactMap({ format.date(from: $0) }).min()
    else { return "Add a bank" }
    let relative = RelativeDateTimeFormatter()
    relative.unitsStyle = .abbreviated
    let age = Date.now.timeIntervalSince(oldest) < 60
      ? "just now" : relative.localizedString(for: oldest, relativeTo: .now)
    return store.banks.items.count > 1 ? "Oldest sync \(age)" : "Synced \(age)"
  }
  private var reviewText: String {
    if store.reviewError != nil { return "Check status" }
    if !store.reviewLoaded && !store.banks.items.isEmpty { return "Checking…" }
    if store.reviewCount == 0 && !store.recent.isEmpty { return "Recently added" }
    return "\(store.reviewCount) waiting"
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 15) {
        connections
        appearance
        if !bankProblems.isEmpty {
          NavigationLink {
            BanksView()
          } label: {
            VStack(alignment: .leading, spacing: 7) {
              Label("Review bank connections", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(.orange)
              ForEach(Array(bankProblems.enumerated()), id: \.offset) { _, issue in
                Text(issue).font(.subheadline).foregroundStyle(.primary)
              }
              Text("Open Connected Banks to sync or relink.").font(.footnote).foregroundStyle(Color.muted)
            }.frame(maxWidth: .infinity, alignment: .leading).surface()
          }.buttonStyle(Press())
        }
        maintenance
        HStack {
          Text("Tally \(Client.version) (\(Client.build))")
          Spacer()
          Text(version.isEmpty ? (loaded ? "Server unavailable" : "Checking server…") : version)
        }.font(.caption).foregroundStyle(Color.muted)
      }.padding(.horizontal, 17).padding(.vertical, 10).padding(.bottom, 35)
    }.screen().navigationTitle("Settings").navigationBarTitleDisplayMode(.inline).toolbar {
      Close()
    }
    .preferredColorScheme(look == 0 ? nil : look == 1 ? .light : .dark)
    .sheet(isPresented: $sharing, onDismiss: {
      csv?.remove()
      csv = nil
    }) {
      if let csv { ShareFile(url: csv.url).presentationDetents([.medium, .large]) }
    }
    .task(id: exporting) {
      guard let exporting else { return }
      await export(exporting)
    }
    .fullScreenCover(isPresented: $preview) { Onboarding(preview: true).feedback().privacyCover() }
    .task(id: store.revision) {
      async let memory = try? store.client.get("rules", [MerchantRule].self)
      async let suggestions = try? store.client.get(
        "cleanup", [Suggestion].self, legacyPath: "names/cleanup")
      let health = try? await store.client.get("health", Health.self)
      let results = await (memory, suggestions)
      guard !Task.isCancelled else { return }
      version = health.map { $0.version + "  " + $0.database.uppercased() } ?? ""
      rules = results.0?.filter { $0.enabled == 1 }.count
      cleanup = results.1?.count
      loaded = true
    }
  }
  private func settingsLink(
    _ title: String, _ symbol: String, _ detail: String = "", color: Color = .muted,
    icon: Color = TallyTheme.current.tint
  ) -> some View {
    let layout = size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 8))
    return HStack(spacing: 10) {
      Image(systemName: symbol).foregroundStyle(icon).frame(width: 24).accessibilityHidden(true)
      layout {
        Text(title).foregroundStyle(.primary)
        if !size.isAccessibilitySize { Spacer(minLength: 0) }
        if !detail.isEmpty {
          Text(detail).font(.footnote.weight(.medium)).foregroundStyle(color)
            .monospacedDigit().multilineTextAlignment(size.isAccessibilitySize ? .leading : .trailing)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(Color.muted)
        .accessibilityHidden(true)
    }.frame(minHeight: 44).contentShape(Rectangle()).multilineTextAlignment(.leading)
  }
  private var outboxDetail: String {
    guard store.queueReadable else { return "Waiting entries unavailable" }
    let count = store.waiting.count
    let errors = store.waiting.filter { $0.error != nil }.count
    if errors > 0 { return "\(errors) need attention · \(count) waiting" }
    if count == 0 { return "None waiting" }
    return store.flushing ? "Sending \(count)…" : "\(count) on this phone"
  }
  private var connections: some View {
    let ruleCount = rules.map { "\($0) active" } ?? (loaded ? "Unavailable" : "Checking…")
    return VStack(spacing: 2) {
      NavigationLink { Connection() } label: {
        settingsLink("Server & Token", "server.rack", store.offline ? "Offline" : "Connected",
                     color: store.offline ? .orange : .gain)
      }
      Divider()
      HStack(spacing: 6) {
        NavigationLink { BanksView() } label: {
          settingsLink("Connected Banks", "building.columns.fill", syncText, color: status, icon: status)
        }
        Button {
          Task { await store.refreshWithStatus() }
        } label: {
          Image(systemName: "arrow.clockwise").font(.subheadline.bold())
            .symbolEffect(.rotate, isActive: store.syncing && !reduce).frame(width: 44, height: 44)
            .background(Color.elevated, in: Circle())
        }.accessibilityLabel("Sync Now").disabled(store.syncing)
      }
      NavigationLink { CheckIn() } label: {
        settingsLink("Bank Check-In", "square.stack.3d.up.fill", reviewText,
                     color: store.reviewError == nil ? .ocean : .orange, icon: .ocean)
          .padding(.horizontal, 8)
          .modifier(AgentRimModifier(active: store.reviewCount > 0, subtle: true))
          .padding(.horizontal, -8)
      }
      NavigationLink { Outbox() } label: {
        settingsLink("Waiting to Send", "icloud.and.arrow.up", outboxDetail,
                     color: store.queueReadable && store.waiting.isEmpty ? .muted : .orange)
      }
      Divider()
      NavigationLink { RulesStudio() } label: {
        settingsLink("Rules & Memory", "point.3.connected.trianglepath.dotted", ruleCount,
                     icon: Color.accents[2])
      }.accessibilityLabel("Rules & Memory").accessibilityValue(ruleCount)
    }.font(.subheadline.weight(.semibold)).buttonStyle(Press()).surface(14)
  }
  var appearance: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Appearance").font(.title3.bold())
      ThemeLandscape(look: look, tint: TallyTheme.at(accent).tint)
      CelestialThemeToggle(look: $look)
      StudioLink()
      ThemePicker(accent: $accent)
      Divider()
      Icons()
      Toggle("Ticker", isOn: $ticker).font(.subheadline.weight(.medium))
      NavigationLink {
        TickerSettings(space: store.client.server.space)
      } label: { settingsLink("Customize Ticker", "slider.horizontal.3") }
        .font(.subheadline.weight(.semibold))
    }.surface(17)
  }
  private var maintenance: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Maintenance").font(.title3.bold())
      NavigationLink { AccountSettings() } label: { settingsLink("Accounts", "wallet.bifold.fill") }
      NavigationLink { Cleanup() } label: {
        settingsLink("Cleanup", "wand.and.stars",
                     cleanup.map { "\($0) \($0 == 1 ? "suggestion" : "suggestions")" }
                       ?? (loaded ? "Unavailable" : "Checking…"), icon: Color.accents[3])
      }
      NavigationLink { RecentlyDeleted() } label: { settingsLink("Recently Deleted", "trash") }
      LegacyRecoveryLink()
      Divider()
      Toggle(
        isOn: Binding(
          get: { store.lock.enabled },
          set: { flag in
            store.attempt {
              guard
                try await LAContext().evaluatePolicy(
                  .deviceOwnerAuthentication, localizedReason: "Change the Tally lock")
              else { return }
              UserDefaults.standard.set(flag, forKey: "biometric")
              store.lock.enabled = flag
            }
          })
      ) { Label("Face ID", systemImage: "checkmark.shield.fill") }
      .disabled(!store.lock.enabled && !PrivacyLock.available)
      .frame(minHeight: 44)
      Button {
        preview = true
      } label: {
        Label("Preview Onboarding", systemImage: "play.circle.fill")
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
      }
      Menu {
        Button("Transactions, including scheduled") { exporting = "log" }
        Button("Monthly totals through today") { exporting = "months" }
      } label: {
        Label(exporting == nil ? "Export CSV" : "Preparing CSV…", systemImage: "square.and.arrow.up")
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
      }.disabled(exporting != nil || csv != nil)
      Text("Transactions include scheduled entries. Monthly totals exclude future activity. Both exports use server data and exclude entries waiting to send.")
        .font(.footnote).foregroundStyle(Color.muted)
    }.font(.subheadline.weight(.semibold)).surface()
  }
  func export(_ name: String) async {
    defer { exporting = nil }
    do {
      let data = try await store.client.send(store.client.request("export/\(name).csv"))
      try Task.checkCancellation()
      let file = Export(url: URL.temporaryDirectory.appending(path: "Tally-\(name)-\(UUID().uuidString).csv"))
      try data.write(to: file.url, options: [.atomic, .completeFileProtection])
      csv = file
      sharing = true
    } catch { if !Task.isCancelled { store.notice(error.localizedDescription) } }
  }
}
struct Export {
  let url: URL
  func remove() { try? FileManager.default.removeItem(at: url) }
  static func purge() {
    let files = try? FileManager.default.contentsOfDirectory(
      at: .temporaryDirectory, includingPropertiesForKeys: nil)
    for url in files ?? [] where url.pathExtension == "csv" {
      let stem = url.deletingPathExtension().lastPathComponent
      for prefix in ["Tally-log-", "Tally-months-"] where stem.hasPrefix(prefix) {
        if UUID(uuidString: String(stem.dropFirst(prefix.count))) != nil { Export(url: url).remove() }
      }
    }
  }
}
struct ShareFile: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    vc.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
    return vc
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
struct Connection: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  var welcome = false
  @State var url = ""
  @State var token = ""
  @State var ready = false
  @State var retain = false
  @State private var forgetting = false
  @State private var initialized = false
  var body: some View {
    Form {
      if welcome {
        Section {
          VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "chart.xyaxis.line").font(.system(size: 48)).foregroundStyle(.tint)
            Text("Welcome to Tally").font(.largeTitle.bold())
            Text("Connect your Tally server to see your accounts and spending on this iPhone.")
              .foregroundStyle(Color.muted)
          }.padding(.vertical)
        }.listRowBackground(Color.clear)
      }
      Section("Connection") {
        TextField("Server URL", text: $url).keyboardType(.URL).textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        SecureField(retain ? "Saved token" : "Server token", text: $token).onChange(
          of: token
        ) { _, _ in
          retain = false
          ready = false
        }
        PasteButton(payloadType: String.self) { values in
          if let value = values.first { token = value.trimmed }
        }
        .labelStyle(.titleAndIcon).accessibilityLabel("Paste Token")
        if !store.client.server.token.isEmpty {
          Button("Forget Saved Token", role: .destructive) { forgetting = true }
            .disabled(store.flushing)
            .confirmationDialog("Forget the saved token on this iPhone?", isPresented: $forgetting) {
              Button("Forget Token", role: .destructive) { forgetToken() }
            } message: {
              Text("Keeps this server and all waiting entries on this phone. If the server requires a token, enter a new one before syncing.")
            }
        }
        if ready {
          Label("Connection verified", systemImage: "checkmark.circle.fill").foregroundStyle(
            Color.gain)
        }
      }.onChange(of: url) { _, _ in
        if Server(url).address != store.client.server.address { retain = false }
        ready = false
      }
      Section {
        LiftConfirmButton(
          title: ready ? "Save Connection" : "Test Connection",
          symbol: ready ? "checkmark" : "network", dim: url.trimmed.isEmpty
        ) {
          let old = store.client.server
          let keepToken = retain && Server(url).address == old.address
          var server = Server(url, keepToken ? old.token : token)
          if !ready {
            _ = try await Client(server: server).get("bootstrap", Ledger.self)
            guard server.address == Server(url).address,
              server.token == (retain ? old.token : token.trimmed)
            else { return }
            ready = true
          } else {
            if server.address == old.address {
              server.space = old.space
            } else if !store.queueReadable || !store.waiting.isEmpty {
              throw Failure("Send or remove waiting transactions before switching connections.")
            }
            guard !store.flushing else { throw Failure("Wait for sending to finish.") }
            try server.save()
            if server == old {
              await store.refresh()
              dismiss()
            } else {
              store.switchServer?(server)
            }
          }
        }.disabled(url.trimmed.isEmpty)
      }.listRowBackground(Color.clear)
    }.navigationTitle(welcome ? "" : "Server & Token")
      .onAppear {
        guard !initialized else { return }
        initialized = true
        url = store.client.server.address
        retain = !store.client.server.token.isEmpty
      }
  }
  private func forgetToken() {
    guard !store.flushing else { return }
    var server = store.client.server
    server.token = ""
    do {
      try server.save()
      retain = false
      ready = false
      token = ""
      store.switchServer?(server)
    } catch { store.notice(error.localizedDescription) }
  }
}
private func iconPreview(_ name: String?) -> UIImage? {
  UIImage(named: name.map { "Preview-" + $0 } ?? "Preview-original")
}

struct Icons: View {
  @State var icon = UIApplication.shared.alternateIconName
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) var reduce
  let styles = ["classic", "ocean", "forest", "citrus", "sunset", "midnight", "blossom", "aurora", "silver"]
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack {
        Text("App Icon").font(.subheadline.weight(.medium))
        Spacer()
        Text(icon?.replacingOccurrences(of: "-", with: " ").capitalized ?? "Original")
          .font(.caption).foregroundStyle(Color.muted)
      }
      ScrollView(.horizontal) {
        HStack(spacing: 13) {
          item(nil)
          ForEach(["black", "white"], id: \.self) { mode in
            ForEach(styles, id: \.self) { item($0 + "-" + mode) }
          }
        }.padding(.horizontal, 6).padding(.vertical, 10)
      }.scrollIndicators(.hidden).sensoryFeedback(.selection, trigger: icon)
    }
  }
  func item(_ name: String?) -> some View {
    Button {
      guard icon != name else { return }
      store.attempt {
        try await UIApplication.shared.setAlternateIconName(name)
        icon = name
      }
    } label: {
      if let image = iconPreview(name) {
        Image(uiImage: image).resizable().frame(width: 50, height: 50).clipShape(
          RoundedRectangle(cornerRadius: 12)
        )
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.24)))
        .shadow(color: .black.opacity(0.22), radius: 4, y: 3)
        .overlay(alignment: .bottomTrailing) {
          if icon == name {
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
              .foregroundStyle(Color.canvas, Color.ocean).background(Color.canvas, in: Circle())
              .offset(x: 4, y: 4)
          }
        }
        .rotation3DEffect(.degrees(reduce || icon == name ? 0 : 12), axis: (x: 0.4, y: 1, z: 0))
        .scaleEffect(icon == name ? 1.09 : 0.94)
        .animation(reduce ? nil : .spring(duration: 0.36, bounce: 0.28), value: icon)
      }
    }.buttonStyle(Press()).accessibilityLabel(
      name?.replacingOccurrences(of: "-", with: " ") ?? "Original"
    )
    .accessibilityAddTraits(icon == name ? .isSelected : [])
  }
}
struct Outbox: View {
  @Environment(Store.self) var store
  @State private var edit: Queued?
  @State private var discard: Queued?
  var body: some View {
    List {
      if !store.queueReadable {
        ContentUnavailableView("Waiting entries unavailable", systemImage: "lock",
          description: Text("Unlock this phone and reopen Tally."))
      } else if store.waiting.isEmpty {
        ContentUnavailableView("Everything is saved", systemImage: "checkmark.icloud")
      } else {
        Section {
          ForEach(store.waiting) { item in
            VStack(alignment: .leading, spacing: 8) {
              EntryRow(entry: item.entry)
              Text(item.entry.date.day.label("MMM d, yyyy")).font(.caption).foregroundStyle(Color.muted)
              if let issue = item.error {
                Text(issue).foregroundStyle(.red).font(.footnote)
                Button("Edit & Retry") { edit = item }.buttonStyle(.bordered).disabled(store.flushing)
              }
            }.swipeActions(allowsFullSwipe: false) {
              Button("Discard", role: .destructive) { discard = item }.disabled(store.flushing)
            }
          }
          Button(store.flushing ? "Sending…" : "Retry Sending") {
            Task { await store.flush(retry: true) }
          }.disabled(store.flushing || edit != nil)
        } footer: {
          Text("These entries are saved on this iPhone until the server confirms them.")
        }
      }
    }.navigationTitle("Waiting to Send")
      .sheet(item: $edit) { item in
        NavigationStack { Editor(entry: item.entry, queuedID: item.id) }.feedback().privacyCover()
      }
      .confirmationDialog("Discard this waiting entry?", isPresented: Binding(
        get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard
      ) { item in
        Button("Discard", role: .destructive) { remove(item) }
      } message: { item in
        Text("\(item.entry.what) · \(money(item.entry.amount)) will be removed from this phone.")
      }
  }
  func remove(_ item: Queued) {
    guard !store.flushing, let index = store.waiting.firstIndex(of: item) else {
      store.notice("The queue changed. Review waiting entries again.")
      return
    }
    do {
      var queue = store.waiting
      queue.remove(at: index)
      try store.setQueue(queue)
      store.notice("Waiting entry discarded") {
        do {
          var restored = store.waiting
          guard !restored.contains(where: { $0.id == item.id }) else { return }
          restored.insert(item, at: min(index, restored.count))
          try store.setQueue(restored)
          store.notice("Waiting entry restored")
        } catch { store.notice(error.localizedDescription) }
      }
    } catch { store.notice(error.localizedDescription) }
  }
}

private extension Account {
  @MainActor func fields(_ client: Client) async throws -> [String: Any] {
    let raw = try await client.send(client.request("admin"))
    guard let admin = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
      let rows = admin["accounts"] as? [[String: Any]],
      let original = rows.first(where: { $0["id"] as? Int == id }),
      let cents = original["start_balance"] as? Int
    else { throw Failure("Account unavailable.") }
    var body: [String: Any] = [:]
    for key in ["kind", "bank", "sort", "color", "icon", "name"] { body[key] = original[key] }
    body["start_balance"] = Decimal(cents) / 100
    body["ef"] = (original["ef"] as? Int) == 1
    return body
  }
}
struct AccountSettings: View {
  @Environment(Store.self) var store
  @State private var changing: Int?
  private let kinds = ["cash", "card", "investment", "loan"]
  var body: some View {
    List {
      Section {
        NavigationLink("Add Account") {
          AccountEdit(account: Account(id: 0, name: "", kind: "cash", start_balance: 0, active: true))
        }
      } footer: {
        Text("Hidden accounts stay in balances and net worth. Hiding an account removes it from pickers and the active Wallet list.")
      }
      ForEach(kinds, id: \.self) { kind in
        let accounts = store.ledger.accounts.filter { $0.kind == kind }
        if !accounts.isEmpty {
          Section(kind.capitalized) {
            ForEach(accounts) { account in
              HStack {
                NavigationLink {
                  AccountEdit(account: account)
                } label: {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(account.name)
                    if let current = store.ledger.current {
                      Text(account.display(current.balance(account.id))).font(.subheadline)
                        .monospacedDigit().foregroundStyle(Color.muted)
                    }
                  }
                }
                if changing == account.id {
                  ProgressView()
                } else {
                  Toggle("Show \(account.name)", isOn: Binding(
                    get: { account.active }, set: { setVisible($0, account: account) }))
                    .labelsHidden().toggleStyle(.switch)
                }
              }.disabled(changing != nil)
            }
          }
        }
      }
    }.navigationTitle("Accounts")
  }
  func setVisible(_ active: Bool, account: Account) {
    guard changing == nil else { return }
    changing = account.id
    store.attempt {
      defer { changing = nil }
      var body = try await account.fields(store.client)
      body["active"] = active
      try await store.client.write("accounts/\(account.id)", "PUT", body)
      await store.refresh()
    }
  }
}
private struct AccountReference: View {
  let id: Int
  let color: String?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var copies = 0
  @State private var copied = false

  private var accent: Color {
    guard let color, let rgb = Int(color, radix: 16) else { return TallyTheme.current.tint }
    return Color(rgb: rgb).mix(with: .primary, by: 0.38)
  }

  var body: some View {
    HStack {
      Text("Tally account ID")
      Spacer()
      Text(String(id)).font(.body.monospacedDigit()).foregroundStyle(Color.muted)
      Button {
        UIPasteboard.general.setItems([["public.utf8-plain-text": String(id)]], options: [.localOnly: true])
        copies += 1
        copied = true
        UIAccessibility.post(notification: .announcement, argument: "Tally account ID copied")
      } label: {
        ZStack {
          Image(systemName: "doc.on.doc").foregroundStyle(Color.muted)
            .frame(width: 32, height: 32)
            .mask { Rectangle().scaleEffect(x: copied ? 0 : 1, y: 1, anchor: .trailing) }
          Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
            .frame(width: 32, height: 32)
            .mask { Rectangle().scaleEffect(x: copied ? 1 : 0, y: 1, anchor: .leading) }
          if !reduce {
            Capsule().fill(accent.gradient).frame(width: 2, height: 20)
              .shadow(color: accent, radius: 3)
              .offset(x: copied ? 16 : -16)
              .frame(width: 28, height: 32).clipped()
          }
        }.font(.title2.weight(.medium))
          .animation(reduce ? nil : .easeInOut(duration: 0.32), value: copied)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(.borderless).accessibilityLabel("Copy Tally account ID")
        .accessibilityValue(copied ? "Copied" : String(id))
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
          guard copied else { return }
          do { try await Task.sleep(for: .seconds(1.3)) } catch { return }
          copied = false
        }
    }
  }
}

struct AccountEdit: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @State var account: Account
  @State var balance = ""
  var body: some View {
    Form {
      TextField("Name", text: $account.name)
      if account.id > 0 {
        AccountReference(id: account.id, color: account.color)
      }
      if account.id == 0 {
        Picker("Type", selection: $account.kind) {
          ForEach(["cash", "card", "investment", "loan"], id: \.self) { Text($0.capitalized) }
        }
      }
      Toggle("Show in Wallet", isOn: $account.active)
      LabeledContent("Starting balance") {
        TextField("0", text: $balance).multilineTextAlignment(.trailing).keyboardType(
          .numbersAndPunctuation)
      }
      ActionButton(title: "Save") {
        guard let value = parseCents(balance), !account.name.trimmed.isEmpty else {
          throw Failure("Check the name and starting balance.")
        }
        var body: [String: Any] = [:]
        if account.id != 0 { body = try await account.fields(store.client) }
        body["name"] = account.name
        body["kind"] = account.kind
        body["active"] = account.active
        body["start_balance"] = Decimal(value) / 100
        try await store.client.write(
          account.id == 0 ? "accounts" : "accounts/\(account.id)", account.id == 0 ? "POST" : "PUT",
          body)
        await store.refresh()
        dismiss()
      }
      if account.id != 0 {
        let mapped = store.banks.items.contains { item in
          item.accounts.contains { $0.tally_account_id == account.id }
        }
        Section {
          HoldToDelete(title: "Delete Account") {
            store.attempt {
              try await store.client.write("accounts/\(account.id)", "DELETE")
              await store.refresh()
              dismiss()
            }
          }.disabled(mapped || store.offline)
        } footer: {
          Text(mapped ? "Unlink this account in Connected Banks before deleting it." :
            "Only unused accounts can be deleted. This can’t be undone.")
        }
      }
    }.navigationTitle("Account").onAppear { balance = money(account.start_balance) }
  }
}
struct Suggestion: Decodable, Identifiable {
  struct Fix: Decodable {
    let what: String?
    let category_id: Int?
  }
  let id, title, detail, kind, plan_hash: String
  let raw: String?
  let ids: [Int]
  let count: Int
  let fix: Fix

  func valid(_ name: String, ledger: Ledger) -> Bool {
    guard !plan_hash.isEmpty, !ids.isEmpty, ids.count == count else { return false }
    if let category = fix.category_id { return ledger.category(category) != nil }
    return !name.isEmpty && name.unicodeScalars.count <= 200 && (kind != "weak" || name != title)
  }
}
struct Cleanup: View {
  @Environment(Store.self) var store
  @State private var items: [Suggestion] = []
  @State private var names: [String: String] = [:]
  @State private var loading = true
  @State private var saving = false
  @State private var failure: String?
  @State private var request = 0
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    List {
      if loading || saving {
        ProgressView(saving ? "Updating…" : "Checking entries…")
      } else if let failure {
        VStack(alignment: .leading, spacing: 8) {
          Label(items.isEmpty ? "Couldn’t load Cleanup" : "These suggestions may be out of date",
                systemImage: "exclamationmark.triangle").font(.headline)
          Text(failure).font(.subheadline)
          Button("Retry") { Task { await load() } }.buttonStyle(.bordered)
        }
      } else if items.isEmpty {
        ContentUnavailableView("No suggestions right now", systemImage: "checkmark.circle")
      }
      ForEach(items) { s in
        suggestion(s).disabled(saving || loading || failure != nil)
      }
    }.navigationTitle("Cleanup").scrollDismissesKeyboard(.interactively)
      .task(id: store.revision) { await reloadIfIdle() }
      .refreshable { await reloadIfIdle() }
  }
  func reloadIfIdle() async {
    if !saving { await load() }
  }
  func suggestion(_ s: Suggestion) -> some View {
    let name = Binding(
      get: { names[s.plan_hash] ?? s.fix.what ?? "" }, set: { names[s.plan_hash] = $0 })
    let value = name.wrappedValue.trimmed
    let action = s.fix.category_id == nil ? "Rename" : "Move"
    let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return VStack(alignment: .leading, spacing: 10) {
      Text(s.title).font(.headline)
      Text(s.detail).font(.subheadline)
      if let raw = s.raw, !raw.isEmpty {
        Label(raw, systemImage: "building.columns").font(.footnote).foregroundStyle(Color.muted)
          .accessibilityLabel("Bank text, \(raw)")
      }
      if let id = s.fix.category_id {
        Label(store.ledger.category(id).map { "Move to \($0.name)" } ?? "Category unavailable",
              systemImage: "folder").font(.subheadline.bold())
      } else {
        TextField("New name", text: name).textFieldStyle(.roundedBorder).autocorrectionDisabled()
          .accessibilityLabel("New name for \(s.title)")
        if value.unicodeScalars.count > 200 {
          Text("Use up to 200 characters.").font(.footnote).foregroundStyle(.red)
        }
      }
      layout {
        Button("Dismiss") { save(s, name: nil) }.buttonStyle(.bordered)
        Spacer(minLength: 0)
        Button("\(action) \(s.count) \(s.count == 1 ? "entry" : "entries")") {
          save(s, name: value)
        }.buttonStyle(.borderedProminent).disabled(!s.valid(value, ledger: store.ledger))
      }
    }.padding(.vertical, 6)
  }
  func load() async {
    request += 1
    let current = request
    loading = true
    defer { if request == current { loading = false } }
    do {
      let suggestions = try await store.client.get(
        "cleanup", [Suggestion].self, legacyPath: "names/cleanup")
      guard request == current else { return }
      items = suggestions
      let hashes = Set(suggestions.map(\.plan_hash))
      names = names.filter { hashes.contains($0.key) }
      failure = nil
    } catch {
      if request == current { failure = error.localizedDescription }
    }
  }
  func save(_ suggestion: Suggestion, name: String?) {
    guard !saving, !loading, failure == nil else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        let result: (String, Data?)
        if let name {
          result = try await apply(suggestion, name: name)
        } else {
          try await store.client.write("names/cleanup/dismiss", "POST", ["id": suggestion.id])
          result = ("Suggestion dismissed", nil)
        }
        await store.refresh()
        await load()
        store.notice(result.0) { undo(suggestion, receipt: result.1) }
      } catch {
        store.notice(error.localizedDescription)
        await load()
      }
    }
  }
  func apply(_ s: Suggestion, name: String) async throws -> (String, Data?) {
    struct Result: Decodable { let count: Int }
    guard s.valid(name, ledger: store.ledger) else { throw Failure("Review this suggestion again.") }
    var body: [String: Any] = ["ids": s.ids, "suggestion_id": s.id, "plan_hash": s.plan_hash]
    if let id = s.fix.category_id { body["category_id"] = id } else { body["what"] = name }
    let data = try await store.client.write("names/apply", "POST", body)
    let count = try JSONDecoder().decode(Result.self, from: data).count
    let action = s.fix.category_id == nil ? "Renamed" : "Moved"
    return ("\(action) \(count) \(count == 1 ? "entry" : "entries")", data)
  }
  func undo(_ suggestion: Suggestion, receipt: Data?) {
    saving = true
    Task {
      defer { saving = false }
      do {
        if let receipt {
          try await store.client.revertNames(receipt)
        } else {
          try await store.client.write("names/cleanup/dismiss", "POST", ["id": suggestion.id, "back": true])
        }
        store.notice("Undone")
      } catch { store.notice(error.localizedDescription) }
      await store.refresh()
      await load()
    }
  }
}
