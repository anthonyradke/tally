import SwiftUI

struct MerchantRule: Decodable, Identifiable {
  var id = 0
  var match_type = "contains"
  var pattern = ""
  var what, category_name, account_name: String?
  var category_id, account_id, min_cents, max_cents: Int?
  var auto_file = 1
  var enabled = 1
  var priority = 100
  var match_count = 0
  var display: String {
    match_type == "key" && pattern.dropFirst().first == ":" ? String(pattern.dropFirst(2)) : pattern
  }
}
private struct HistorySheet: Identifiable {
  let rule: MerchantRule
  let plan: RulePreview
  var id: Int { rule.id }
}

private struct RulePreview: Decodable {
  struct Sample: Decodable, Identifiable {
    let id, amount: Int
    let date, what: String
  }
  let ids: [Int]
  let kept: Int
  let samples: [Sample]
}

struct RulesStudio: View {
  @Environment(Store.self) var store
  @State private var rules: [MerchantRule]?
  @State private var editing: MerchantRule?
  @State private var preview: HistorySheet?
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 14) {
        if let rules {
          if rules.isEmpty {
            ContentUnavailableView(
              "No rules yet", systemImage: "wand.and.stars",
              description: Text("Choose how Tally names and files a merchant’s charges."))
            Button("Create Rule") { editing = MerchantRule() }.buttonStyle(.glassProminent)
          }
          ForEach(rules) { rule in card(rule) }
        } else {
          ProgressView()
        }
      }.padding(16).padding(.bottom, 60)
    }.screen().navigationTitle("Rules Studio").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        Button("Create Rule", systemImage: "plus") { editing = MerchantRule() }
      }
      .task { await load() }.refreshable { await load() }
      .sheet(item: $editing, onDismiss: { Task { await load() } }) { rule in
        NavigationStack { RuleForm(rule: rule) }.feedback()
      }
      .sheet(item: $preview) { sheet in
        history(sheet.plan, sheet.rule).feedback().presentationDetents([.medium, .large])
      }
  }
  func card(_ rule: MerchantRule) -> some View {
    let category = store.ledger.category(rule.category_id)
    let tint = category?.pigment.color ?? Color.ocean
    return VStack(alignment: .leading, spacing: 13) {
      Button {
        editing = rule
      } label: {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text(rule.match_type == "key" ? "Merchant" : "Contains").pill(tint)
            Text(rule.display).font(.subheadline.weight(.medium)).foregroundStyle(Color.muted)
              .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 2)
            Image(systemName: "pencil").font(.subheadline).foregroundStyle(Color.muted)
          }
          HStack(spacing: 10) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(Color.muted)
            Badge(category: category, size: 39)
            VStack(alignment: .leading, spacing: 2) {
              Text(rule.what ?? rule.display).font(.title3.bold()).lineLimit(2)
              Text(rule.category_name ?? "Keep category").font(.subheadline).foregroundStyle(
                Color.muted)
            }
          }
          if rule.account_name != nil || rule.min_cents != nil || rule.max_cents != nil {
            HStack {
              if let account = rule.account_name { Text(account).pill(.muted) }
              if let min = rule.min_cents { Text("≥ " + money(min)).pill(.muted) }
              if let max = rule.max_cents { Text("≤ " + money(max)).pill(.muted) }
            }
          }
          HStack {
            Text(rule.enabled == 0 ? "Paused" : rule.auto_file == 1 ? "Auto-file" : "Ask")
              .pill(rule.enabled == 0 ? .muted : rule.auto_file == 1 ? .gain : .ocean)
            Spacer()
            Text("\(rule.match_count) historical \(rule.match_count == 1 ? "match" : "matches")")
              .font(.caption.weight(.medium)).foregroundStyle(Color.muted)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(Press()).accessibilityHint("Edit rule")
      Divider()
      Button {
        store.attempt {
          let result = try await store.client.decode(
            store.client.request("rules/\(rule.id)/preview", "POST", body: [:]), RulePreview.self)
          preview = HistorySheet(rule: rule, plan: result)
        }
      } label: {
        Label("Preview & Backfill History", systemImage: "clock.arrow.circlepath")
          .font(.subheadline.bold()).frame(maxWidth: .infinity).padding(.vertical, 3)
      }
    }.surface(18)
  }
  private func history(_ plan: RulePreview, _ rule: MerchantRule) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Update \(plan.ids.count) entries?").font(.title.bold())
        Text(
          "Apply “\(rule.what ?? rule.category_name ?? rule.display)” to past matches. \(plan.kept) manual \(plan.kept == 1 ? "entry stays" : "entries stay") unchanged."
        )
        .font(.subheadline).foregroundStyle(Color.muted)
        ForEach(plan.samples) { sample in
          HStack {
            Text(sample.date.day.label("MMM d")).foregroundStyle(Color.muted)
            Text(sample.what).lineLimit(1)
            Spacer()
            Text(money(sample.amount)).monospacedDigit()
          }.font(.subheadline)
        }
        if !plan.ids.isEmpty {
          LiftConfirmButton(
            title: "Apply to \(plan.ids.count)", symbol: "checkmark",
            finished: { preview = nil }
          ) {
            let undo = try await store.client.write(
              "rules/\(rule.id)/backfill", "POST", ["ids": plan.ids])
            store.notice("Updated \(plan.ids.count) entries") {
              store.attempt {
                try await store.client.revertNames(undo)
                await store.refresh()
                await load()
              }
            }
            await store.refresh()
            await load()
          }
        }
        Button("Close") { preview = nil }.frame(maxWidth: .infinity)
      }.padding(24)
    }
  }
  func load() async {
    do { rules = try await store.client.get("rules", [MerchantRule].self) } catch {
      rules = []
      store.notice(error.localizedDescription)
    }
  }
}
extension Text {
  fileprivate func pill(_ tint: Color) -> some View {
    font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.78).padding(.horizontal, 10).padding(
      .vertical, 6
    )
    .foregroundStyle(tint).background(tint.opacity(0.13), in: Capsule())
  }
}

private struct RuleForm: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State var rule: MerchantRule
  @State private var low = ""
  @State private var high = ""
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 14) {
          Picker("Match", selection: $rule.match_type) {
            Text("Merchant").tag("key")
            Text("Contains").tag("contains")
          }.pickerStyle(.segmented)
          Text("Match").font(.caption.bold()).foregroundStyle(Color.muted)
          TextField(
            "Pattern", text: $rule.pattern,
            prompt: Text(
              rule.match_type == "key" ? "Merchant key or name" : "Text on the bank statement"
            ).foregroundStyle(Color.muted)
          )
          .autocorrectionDisabled()
          Divider()
          Text("Display name").font(.caption.bold()).foregroundStyle(Color.muted)
          TextField(
            "Display name", text: Binding(get: { rule.what ?? "" }, set: { rule.what = $0 }),
            prompt: Text("Keep the bank name").foregroundStyle(Color.muted))
          Picker("Category", selection: $rule.category_id) {
            Text("Keep category").tag(nil as Int?)
            ForEach(store.ledger.categories.filter { $0.active && $0.flow != 2 }) { c in
              Text(c.name).tag(Optional(c.id))
            }
          }
        }.surface()
        VStack(spacing: 14) {
          Picker("Account", selection: $rule.account_id) {
            Text("Any account").tag(nil as Int?)
            ForEach(store.ledger.accounts.filter(\.active)) { a in Text(a.name).tag(Optional(a.id))
            }
          }
          HStack {
            TextField("Min $", text: $low, prompt: Text("Min $").foregroundStyle(Color.muted))
            Image(systemName: "arrow.right").foregroundStyle(Color.muted)
            TextField("Max $", text: $high, prompt: Text("Max $").foregroundStyle(Color.muted))
          }.keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
          Stepper("Priority \(rule.priority)", value: $rule.priority)
          Toggle(
            "Auto-file",
            isOn: Binding(get: { rule.auto_file == 1 }, set: { rule.auto_file = $0 ? 1 : 0 }))
          Toggle(
            "Enabled", isOn: Binding(get: { rule.enabled == 1 }, set: { rule.enabled = $0 ? 1 : 0 })
          )
        }.surface()
        LiftConfirmButton(title: "Save Rule", symbol: "checkmark", finished: { dismiss() }) {
          func amount(_ input: String) throws -> Int? {
            if input.trimmed.isEmpty { return nil }
            guard let value = parseCents(input), value >= 0 else {
              throw Failure("Enter a valid amount.")
            }
            return value
          }
          let body: [String: Any] = [
            "match_type": rule.match_type, "pattern": rule.pattern,
            "what": rule.what as Any, "category_id": rule.category_id as Any,
            "account_id": rule.account_id as Any,
            "min_cents": try amount(low) as Any, "max_cents": try amount(high) as Any,
            "priority": rule.priority, "auto_file": rule.auto_file, "enabled": rule.enabled,
          ]
          try await store.client.write(
            rule.id == 0 ? "rules" : "rules/\(rule.id)", rule.id == 0 ? "POST" : "PUT", body)
          await store.refresh()
        }
        if rule.id != 0 {
          HoldToDelete(title: "Delete Rule") {
            store.attempt {
              try await store.client.write("rules/\(rule.id)", "DELETE")
              await store.refresh()
              dismiss()
            }
          }
        }
      }.padding()
    }.scrollDismissesKeyboard(.interactively).screen().navigationTitle(
      rule.id == 0 ? "New Rule" : "Edit Rule"
    )
    .navigationBarTitleDisplayMode(.inline).toolbar { Close() }
    .onAppear {
      low = rule.min_cents.map { money($0) } ?? ""
      high = rule.max_cents.map { money($0) } ?? ""
    }
  }
}
