import LocalAuthentication
import SwiftUI

struct SettingsView: View {
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) var reduce
  @AppStorage("look") var look = 0
  @AppStorage("accent") var accent = 0
  @AppStorage("ticker") var ticker = false
  @AppStorage("tickerSpeed") var speed = 5.0
  @State private var version = ""
  @State private var csv: Export?
  @State private var rules: Int?
  @State private var cleanup: Int?
  @State private var preview = false
  @State private var pop = 0
  struct Health: Decodable { let version, database: String }
  var status: Color {
    store.offline || store.banks.items.isEmpty || store.banks.items.contains { $0.error != nil }
      ? .orange : .gain
  }
  var syncText: String {
    if let text = store.syncLabel { return text }
    let format = ISO8601DateFormatter()
    let last = store.banks.items.compactMap { $0.synced_at }.compactMap { format.date(from: $0) }
      .max()
    guard let last else { return "Sync now" }
    let relative = RelativeDateTimeFormatter()
    relative.unitsStyle = .abbreviated
    return Date.now.timeIntervalSince(last) < 60
      ? "Just now" : relative.localizedString(for: last, relativeTo: .now)
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 15) {
        grid
        appearance
        HStack {
          NavigationLink {
            AccountSettings()
          } label: {
            Label("Accounts", systemImage: "wallet.bifold.fill").frame(maxWidth: .infinity)
          }
          NavigationLink {
            Outbox()
          } label: {
            Label("Waiting to Send", systemImage: "icloud.and.arrow.up")
            if !store.waiting.isEmpty {
              Text("\(store.waiting.count)").bold().foregroundStyle(.orange)
            }
          }
        }.font(.subheadline.weight(.semibold)).buttonStyle(.glass).controlSize(.large)
          .lineLimit(1).minimumScaleFactor(0.75)
        security
        HStack {
          Text("Tally \(Client.version) (\(Client.build))")
          Spacer()
          Text(version.isEmpty ? "Server unavailable" : version)
        }.font(.caption).foregroundStyle(Color.muted)
      }.padding(.horizontal, 17).padding(.vertical, 10).padding(.bottom, 35)
    }.screen().navigationTitle("Settings").navigationBarTitleDisplayMode(.inline).toolbar {
      Close()
    }
    .preferredColorScheme(look == 0 ? nil : look == 1 ? .light : .dark)
    .sheet(item: $csv) { file in ShareFile(url: file.url).presentationDetents([.medium, .large]) }
    .fullScreenCover(isPresented: $preview) { Onboarding(preview: true).feedback().privacyCover() }
    .task(id: store.revision) {
      async let memory = try? store.client.get("rules", [MerchantRule].self)
      async let suggestions = try? store.client.get(
        "cleanup", [Suggestion].self, legacyPath: "names/cleanup")
      if let health = try? await store.client.get("health", Health.self) {
        version = health.version + "  " + health.database.uppercased()
      }
      rules = await memory?.filter { $0.enabled == 1 }.count
      cleanup = await suggestions?.count
    }
  }
  var grid: some View {
    LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) {
      ZStack(alignment: .topTrailing) {
        NavigationLink {
          BanksView()
        } label: {
          tile(
            "Connected Banks", "building.columns.fill", .gain,
            "\(store.banks.items.count) · \(syncText)", dot: status)
        }
        Button {
          Task { await store.refreshWithStatus() }
        } label: {
          Image(systemName: "arrow.clockwise").font(.subheadline.bold()).foregroundStyle(Color.gain)
            .symbolEffect(.rotate, isActive: store.syncing && !reduce).frame(width: 44, height: 44)
        }.accessibilityLabel("Sync Now").disabled(store.syncing).padding(4)
      }
      NavigationLink {
        CheckIn()
      } label: {
        tile("Bank Check-In", "square.stack.3d.up.fill", .ocean, "\(store.reviewCount) waiting")
          .modifier(AgentRimModifier(active: store.reviewCount > 0, subtle: true))
      }
      NavigationLink {
        RulesStudio()
      } label: {
        tile(
          "Rules & Memory", "point.3.connected.trianglepath.dotted", Color.accents[2],
          rules.map { "\($0) active" } ?? "Unavailable")
      }
      NavigationLink {
        Cleanup()
      } label: {
        tile(
          "Cleanup", "wand.and.stars", Color.accents[3],
          cleanup.map { "\($0) \($0 == 1 ? "suggestion" : "suggestions")" } ?? "Unavailable")
      }
    }.buttonStyle(Press())
  }
  func tile(_ title: String, _ symbol: String, _ color: Color, _ detail: String, dot: Color? = nil)
    -> some View
  {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
          .foregroundStyle(color).frame(width: 34, height: 34)
          .background(color.opacity(0.13), in: Circle())
        Spacer()
        if dot == nil {
          Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(Color.muted)
        }
      }
      Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.72)
      HStack(spacing: 6) {
        if let dot { Circle().fill(dot).frame(width: 7, height: 7).shadow(color: dot, radius: 4) }
        Text(detail).font(.subheadline.weight(.medium)).foregroundStyle(color)
          .lineLimit(1).minimumScaleFactor(0.76).contentTransition(.numericText())
      }
    }.padding(.horizontal, 16).padding(.vertical, 13).background {
      RoundedRectangle(cornerRadius: 28).fill(
        LinearGradient(
          colors: [color.opacity(0.12), Color.surface],
          startPoint: .topLeading, endPoint: .bottomTrailing)
      )
      .background(Color.surface, in: RoundedRectangle(cornerRadius: 28)).brushed(0.18)
    }.overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(color.opacity(0.17))).contentShape(
      RoundedRectangle(cornerRadius: 28))
  }
  var appearance: some View {
    let reduce = reduce
    let accentIndex = accent
    return VStack(alignment: .leading, spacing: 12) {
      Text("Appearance").font(.title3.bold())
      CelestialThemeToggle(look: $look)
      HStack(spacing: 13) {
        Text("Accent").font(.subheadline.weight(.medium))
        Spacer()
        ForEach(Color.accents.indices, id: \.self) { i in
          Button {
            accent = i
            pop += 1
          } label: {
            Circle().fill(Color.accents[i].gradient).frame(width: 32, height: 32)
              .overlay {
                if i == accent {
                  Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(
                    Color.adaptive(0xffffff, 0x0b0d10))
                }
              }.keyframeAnimator(initialValue: 1.0, trigger: pop) { view, progress in
                view.background {
                  if !reduce && i == accentIndex && progress < 1 {
                    Burst(tint: Color.accents[i], progress: progress, count: 26, spread: 37).frame(
                      width: 90, height: 90)
                  }
                }
              } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(1, duration: 0.5)
              }
          }.buttonStyle(Press()).accessibilityLabel(["Blue", "Jade", "Violet", "Clay"][i])
            .accessibilityAddTraits(i == accent ? .isSelected : [])
        }
      }.sensoryFeedback(.selection, trigger: pop)
      Divider()
      Icons()
      Toggle("Ticker", isOn: $ticker).font(.subheadline.weight(.medium))
      if ticker {
        Slider(value: $speed, in: 3...12, step: 1) { Text("Interval") }
        Text("Show each account for \(Int(speed)) seconds").font(.footnote)
      }
    }.surface(17)
  }
  var security: some View {
    VStack(alignment: .leading, spacing: 16) {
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
      NavigationLink {
        Connection()
      } label: {
        HStack {
          Label("Server & Token", systemImage: "server.rack")
          Spacer()
          Text(store.offline ? "Offline" : "Connected").font(.caption.bold())
            .foregroundStyle(store.offline ? Color.orange : .gain).padding(7).background(
              Color.elevated, in: Capsule())
        }
      }
      Button {
        preview = true
      } label: {
        Label("Preview Onboarding", systemImage: "play.circle.fill")
      }
      Menu {
        Button("Transactions") { export("log") }
        Button("Month Totals") { export("months") }
      } label: {
        Label("Export CSV", systemImage: "square.and.arrow.up")
      }
    }.font(.subheadline.weight(.semibold)).surface()
  }
  func export(_ name: String) {
    store.attempt {
      let data = try await store.client.send(store.client.request("export/\(name).csv"))
      let file = URL.temporaryDirectory.appending(path: "Tally-\(name)-\(UUID().uuidString).csv")
      try data.write(to: file, options: [.atomic, .completeFileProtection])
      csv = Export(url: file)
    }
  }
}
struct Export: Identifiable {
  let url: URL
  var id: URL { url }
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
        SecureField(retain ? "Saved token" : "Bearer token (optional)", text: $token).onChange(
          of: token
        ) { _, _ in
          retain = false
          ready = false
        }
        PasteButton(payloadType: String.self) { values in
          if let value = values.first { token = value.trimmed }
        }
        .labelStyle(.titleAndIcon).accessibilityLabel("Paste Token")
        if retain {
          Button("Clear saved token") {
            retain = false
            ready = false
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
          var server = Server(url, retain ? old.token : token)
          if !ready {
            _ = try await Client(server: server).get("bootstrap", Ledger.self)
            guard server.address == Server(url).address,
              server.token == (retain ? old.token : token.trimmed)
            else { return }
            ready = true
          } else {
            if server.address == old.address {
              server.space = old.space
            } else if !store.waiting.isEmpty {
              throw Failure("Send or remove waiting transactions before switching connections.")
            }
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
        url = store.client.server.address
        retain = !store.client.server.token.isEmpty
      }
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
  var body: some View {
    List {
      if store.waiting.isEmpty { Text("Everything is saved.") }
      ForEach(store.waiting) { item in
        VStack(alignment: .leading) {
          EntryRow(entry: item.entry)
          if let issue = item.error { Text(issue).foregroundStyle(.red).font(.footnote) }
        }.swipeActions {
          if !store.flushing {
            Button("Discard", role: .destructive) {
              store.attempt { try store.setQueue(store.waiting.filter { $0.id != item.id }) }
            }
          }
        }
      }
      Button("Retry") { Task { await store.flush(retry: true) } }.disabled(
        store.flushing || store.waiting.isEmpty)
    }.navigationTitle("Waiting to Send")
  }
}
struct AccountSettings: View {
  @Environment(Store.self) var store
  var body: some View {
    List {
      ForEach(store.ledger.accounts) { account in
        NavigationLink {
          AccountEdit(account: account)
        } label: {
          HStack {
            Text(account.name)
            Spacer()
            if !account.active { Image(systemName: "eye.slash").foregroundStyle(Color.muted) }
          }
        }
      }
      NavigationLink("Add Account") {
        AccountEdit(account: Account(id: 0, name: "", kind: "cash", start_balance: 0, active: true))
      }
    }.navigationTitle("Accounts")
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
        if account.id != 0 {
          let raw = try await store.client.send(store.client.request("admin"))
          guard let admin = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
            let rows = admin["accounts"] as? [[String: Any]],
            let original = rows.first(where: { $0["id"] as? Int == account.id })
          else { throw Failure("Account unavailable.") }
          for key in ["kind", "bank", "sort", "color", "icon"] { body[key] = original[key] }
          body["ef"] = (original["ef"] as? Int) == 1
        }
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
        Section {
          HoldToDelete(title: "Delete Account") {
            store.attempt {
              try await store.client.write("accounts/\(account.id)", "DELETE")
              await store.refresh()
              dismiss()
            }
          }
        } footer: {
          Text("Only unused accounts can be deleted. This can’t be undone.")
        }
      }
    }.navigationTitle("Account").onAppear { balance = money(account.start_balance) }
  }
}
struct Suggestion: Decodable, Identifiable {
  struct Fix: Decodable {
    var what: String?
    var category_id: Int?
  }
  let id, title, detail: String
  let ids: [Int]
  let fix: Fix
}
struct Cleanup: View {
  @Environment(Store.self) var store
  @State var items: [Suggestion] = []
  @State var names: [String: String] = [:]
  var body: some View {
    List {
      if items.isEmpty { Text("No suggestions right now.").foregroundStyle(Color.muted) }
      ForEach(items) { s in
        VStack(alignment: .leading, spacing: 10) {
          Text(s.title).font(.headline)
          Text(s.detail).font(.subheadline)
          if let id = s.fix.category_id {
            Text(store.ledger.category(id)?.name ?? "Category")
          } else {
            TextField(
              "Name",
              text: Binding(get: { names[s.id] ?? s.fix.what ?? "" }, set: { names[s.id] = $0 }))
          }
          HStack {
            Button("Apply") { apply(s) }
            Spacer()
            Button("Dismiss") {
              store.commit("Dismissed") { yes in
                if yes { items.removeAll { $0.id == s.id } } else { items.append(s) }
              } save: {
                try await store.client.write("names/cleanup/dismiss", "POST", ["id": s.id])
              } reverse: {
                try await store.client.write(
                  "names/cleanup/dismiss", "POST", ["id": s.id, "back": true])
              }
            }
          }.buttonStyle(.bordered)
        }
      }
    }.navigationTitle("Cleanup").task {
      do {
        items = try await store.client.get(
          "cleanup", [Suggestion].self, legacyPath: "names/cleanup")
      } catch {
        store.notice(error.localizedDescription)
      }
    }
  }
  func apply(_ s: Suggestion) {
    var body: [String: Any] = ["ids": s.ids]
    if let id = s.fix.category_id {
      body["category_id"] = id
    } else {
      body["what"] = names[s.id] ?? s.fix.what ?? ""
    }
    var response: Data?
    store.commit("Updated \(s.ids.count) entries") { yes in
      if yes { items.removeAll { $0.id == s.id } } else { items.append(s) }
    } save: {
      response = try await store.client.write("names/apply", "POST", body)
    } reverse: {
      try await store.client.revertNames(response)
    }
  }
}
