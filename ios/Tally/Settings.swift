import LocalAuthentication
import SwiftUI

struct SettingsView: View {
  @Environment(Store.self) var store
  @AppStorage("look") var look = 0
  @AppStorage("accent") var accent = 0
  @AppStorage("ticker") var ticker = false
  @AppStorage("tickerSpeed") var speed = 5.0
  @State private var icon = UIApplication.shared.alternateIconName
  @State private var version = ""
  @State private var csv: Export?
  struct Health: Decodable { let version, database: String }
  var body: some View {
    Form {
      Section {
        NavigationLink {
          AccountSettings()
        } label: {
          Label("Accounts", systemImage: "wallet.bifold")
        }
        NavigationLink {
          BanksView()
        } label: {
          Label("Connected Banks", systemImage: "building.columns")
        }
        NavigationLink {
          CheckIn()
        } label: {
          Label("Bank Check-In", systemImage: "tray")
        }.badge(store.reviewCount)
        NavigationLink {
          Cleanup()
        } label: {
          Label("Cleanup", systemImage: "wand.and.stars")
        }
        NavigationLink {
          Outbox()
        } label: {
          Label("Waiting to Send", systemImage: "icloud.and.arrow.up")
        }.badge(store.waiting.count)
      }
      Section("Appearance") {
        CelestialThemeToggle(look: $look).alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        HStack {
          Text("Accent")
          Spacer()
          ForEach(0..<Color.accents.count, id: \.self) { i in
            Button {
              accent = i
            } label: {
              Circle().fill(Color.accents[i]).frame(width: 31, height: 31)
                .overlay {
                  if i == accent {
                    Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(
                      Color.adaptive(0xffffff, 0x0b0d10))
                  }
                }
            }.buttonStyle(.plain).accessibilityLabel(["Blue", "Jade", "Violet", "Clay"][i])
          }
        }
        NavigationLink {
          Icons()
        } label: {
          Label {
            Text("App Icon")
          } icon: {
            if let image = iconPreview(icon) {
              Image(uiImage: image).resizable().frame(width: 27, height: 27).clipShape(
                RoundedRectangle(cornerRadius: 6))
            } else {
              Image(systemName: "app.fill")
            }
          }.onAppear { icon = UIApplication.shared.alternateIconName }
        }.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        Toggle("Ticker", isOn: $ticker)
        if ticker {
          Slider(value: $speed, in: 3...12, step: 1) { Text("Interval") }
          Text("Show each account for \(Int(speed)) seconds")
        }
      }
      Section("Security & Data") {
        Toggle(
          "Face ID",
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
        ).disabled(!store.lock.enabled && !PrivacyLock.available)
        NavigationLink {
          Connection()
        } label: {
          Label("Server & Token", systemImage: "server.rack")
        }.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        Menu {
          Button("Transactions") { export("log") }
          Button("Month Totals") { export("months") }
        } label: {
          Label("Export CSV", systemImage: "square.and.arrow.up")
        }
      }
      Section {
        LabeledContent("Tally", value: "\(Client.version) (\(Client.build))")
        LabeledContent("Server", value: version.isEmpty ? "Unavailable" : version)
      }.foregroundStyle(Color.muted).font(.footnote)
    }.environment(\.defaultMinListRowHeight, 48).navigationTitle("Settings").toolbar { Close() }
      .preferredColorScheme(look == 0 ? nil : look == 1 ? .light : .dark)
      .sheet(item: $csv) { file in ShareFile(url: file.url).presentationDetents([.medium, .large]) }
      .task {
        if let health = try? await store.client.get("health", Health.self) {
          version = health.version + "  " + health.database.uppercased()
        }
      }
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
        ActionButton(
          title: ready ? "Save Connection" : "Test Connection",
          symbol: ready ? "checkmark" : "network", disabled: url.trimmed.isEmpty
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
        }
      }.listRowBackground(Color.clear)
    }.navigationTitle(welcome ? "" : "Server & Token")
      .onAppear {
        url = store.client.server.address
        retain = !store.client.server.token.isEmpty
      }
  }
}
private func iconPreview(_ name: String?) -> UIImage? {
  UIImage(named: name.map { "Preview-" + $0 } ?? "AppIcon60x60")
}

struct Icons: View {
  @State var icon = UIApplication.shared.alternateIconName
  @Environment(Store.self) var store
  var body: some View {
    List {
      item(nil)
      ForEach(
        ["classic", "ocean", "forest", "citrus", "sunset", "midnight", "blossom", "aurora"],
        id: \.self
      ) { name in
        item(name + "-black")
        item(name + "-white")
      }
    }.navigationTitle("App Icon")
  }
  func item(_ name: String?) -> some View {
    Button {
      store.attempt {
        try await UIApplication.shared.setAlternateIconName(name)
        icon = name
      }
    } label: {
      HStack {
        if let image = iconPreview(name) {
          Image(uiImage: image).resizable().frame(width: 42, height: 42).clipShape(
            RoundedRectangle(cornerRadius: 10))
        }
        Text(name?.replacingOccurrences(of: "-", with: " ").capitalized ?? "Original")
        Spacer()
        if icon == name { Image(systemName: "checkmark") }
      }
    }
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
