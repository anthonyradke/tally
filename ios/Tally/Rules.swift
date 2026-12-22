import SwiftUI

struct MerchantRule: Decodable, Identifiable {
  var id = 0
  var match_type = "contains"
  var pattern = ""
  var what, category_name, account_name: String?
  var category_id, account_id, min_cents, max_cents: Int?
  var auto_file = 0
  var enabled = 1
  var priority = 100
  var match_count = 0
  var updated_at: String?
  var scope: String {
    var parts = [account_name ?? "All accounts"]
    if let min_cents { parts.append("≥ " + money(min_cents)) }
    if let max_cents { parts.append("≤ " + money(max_cents)) }
    return parts.joined(separator: " · ")
  }
  var effect: String {
    let mode = enabled == 0 ? "Paused" : auto_file == 1 ? "Auto-file" : "Suggest"
    return [what ?? "Keep name", category_name ?? "Keep category", mode].joined(separator: " · ")
  }
  func overlaps(_ other: MerchantRule) -> Bool {
    guard enabled == 1, other.enabled == 1, id != other.id,
      account_id == nil || other.account_id == nil || account_id == other.account_id,
      (min_cents ?? 0) <= (other.max_cents ?? Int.max),
      (other.min_cents ?? 0) <= (max_cents ?? Int.max)
    else { return false }
    let a = display.lowercased(), b = other.display.lowercased()
    return a == b || (match_type == "contains" && b.contains(a))
      || (other.match_type == "contains" && a.contains(b))
  }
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
    let id, amount, category_id, new_category_id: Int
    let from_id, to_id: Int?
    let date, what, new_what: String
  }
  let plan_hash: String
  let ids: [Int]
  let kept: Int
  let samples: [Sample]
}

private struct BackfillReceipt: Codable, Identifiable {
  let id: UUID
  let title: String
  let date: Date
  let data: Data
  static let file = "rules-undo.json"
}

struct RulesStudio: View {
  @Environment(Store.self) var store
  @State private var rules: [MerchantRule]?
  @State private var failure: String?
  @State private var receipts: [BackfillReceipt] = []
  @State private var showingHistory = false
  @State private var working = false
  @State private var loadID = UUID()
  @State private var editing: MerchantRule?
  @State private var preview: HistorySheet?
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 14) {
        if let failure {
          ContentUnavailableView {
            Label(rules == nil ? "Can’t load rules" : "Showing saved rules", systemImage: "icloud.slash")
          } description: {
            Text(failure)
          } actions: {
            Button("Retry") { Task { await load() } }
          }
        }
        if let rules {
          if rules.isEmpty && failure == nil {
            ContentUnavailableView(
              "No rules yet", systemImage: "wand.and.stars",
              description: Text("Choose how Tally names and files a merchant’s charges."))
            Button("Create Rule") { editing = MerchantRule() }.buttonStyle(.glassProminent)
          }
          if !rules.isEmpty {
            Text("The first enabled match wins. Lower priorities run first, then older rules at the same priority.")
              .font(.subheadline).foregroundStyle(Color.muted)
            ForEach(rules) { rule in
              card(rule, conflicts: rules.filter { rule.overlaps($0) })
                .disabled(failure != nil || working)
            }
          }
        } else if failure == nil {
          ProgressView()
        }
      }.padding(16).padding(.bottom, 60)
    }.screen().navigationTitle("Rules Studio").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItemGroup(placement: .topBarTrailing) {
          if !receipts.isEmpty {
            Button("Backfill history", systemImage: "clock.arrow.circlepath") { showingHistory = true }
          }
          Button("Create Rule", systemImage: "plus") { editing = MerchantRule() }
            .disabled(rules == nil || failure != nil || working)
        }
      }
      .task {
        do { receipts = try store.disk.read(BackfillReceipt.file, as: [BackfillReceipt].self) ?? [] }
        catch { store.notice("Couldn’t read backfill history.") }
        await load()
      }
      .refreshable { await load() }
      .sheet(isPresented: $showingHistory) {
        NavigationStack {
          List(receipts) { receipt in
            VStack(alignment: .leading, spacing: 6) {
              Text(receipt.title).font(.headline)
              Text(receipt.date.formatted()).font(.caption).foregroundStyle(Color.muted)
              Button("Undo backfill") { undo(receipt) }.buttonStyle(.bordered).disabled(working)
            }
          }.navigationTitle("Backfill history").toolbar { Close() }
        }.feedback()
      }
      .sheet(item: $editing, onDismiss: { Task { await load() } }) { rule in
        NavigationStack { RuleForm(rule: rule) }.feedback()
      }
      .sheet(item: $preview) { sheet in
        history(sheet.plan, sheet.rule).feedback().presentationDetents([.medium, .large])
      }
  }
  func card(_ rule: MerchantRule, conflicts: [MerchantRule]) -> some View {
    let category = store.ledger.category(rule.category_id)
    return VStack(alignment: .leading, spacing: 13) {
      Button {
        editing = rule
      } label: {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text(rule.match_type == "key" ? "Merchant" : "Contains").pill(.ocean)
            Text(rule.display).font(.subheadline.weight(.medium))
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
          Text("Priority \(rule.priority) · \(rule.scope)")
            .font(.subheadline).foregroundStyle(Color.muted)
          if !conflicts.isEmpty {
            let names = conflicts.map { "\($0.display) (#\($0.priority))" }.joined(separator: ", ")
            Label("May also match " + names, systemImage: "exclamationmark.triangle")
              .font(.footnote)
          }
          HStack {
            Text(rule.enabled == 0 ? "Paused" : rule.auto_file == 1 ? "Auto-file" : "Suggest")
              .pill(rule.enabled == 0 ? .muted : rule.auto_file == 1 ? .gain : .ocean)
            Spacer()
            Text("\(rule.match_count) historical \(rule.match_count == 1 ? "match" : "matches")")
              .font(.caption.weight(.medium)).foregroundStyle(Color.muted)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(Press()).accessibilityHint("Edit rule")
      Divider()
      Button {
        guard !working else { return }
        working = true
        store.attempt {
          defer { working = false }
          let result = try await store.client.decode(
            store.client.request("rules/\(rule.id)/preview", "POST", body: [:]), RulePreview.self)
          preview = HistorySheet(rule: rule, plan: result)
        }
      } label: {
        Label("Preview & Backfill History", systemImage: "clock.arrow.circlepath")
          .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
      }
    }.surface(18)
  }
  private func history(_ plan: RulePreview, _ rule: MerchantRule) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        Text("Update \(plan.ids.count) entries?").font(.title.bold())
        Text(rule.display).font(.headline)
        Text("Priority \(rule.priority) · \(rule.scope)").font(.subheadline)
        Text("\(plan.kept) manual \(plan.kept == 1 ? "entry stays" : "entries stay") unchanged.")
          .font(.subheadline).foregroundStyle(Color.muted)
        ForEach(plan.samples) { sample in
          change(sample)
          Divider()
        }
        if !plan.ids.isEmpty {
          LiftConfirmButton(
            title: "Apply to \(plan.ids.count)", symbol: "checkmark", finished: { preview = nil }
          ) { try await apply(plan, rule) }.disabled(working)
        }
        Button("Close") { preview = nil }.frame(maxWidth: .infinity, minHeight: 44).disabled(working)
      }.padding(24)
    }.interactiveDismissDisabled(working)
  }

  private func change(_ sample: RulePreview.Sample) -> some View {
    let accounts = [sample.from_id, sample.to_id].compactMap { store.ledger.account($0)?.name }
    let old = store.ledger.category(sample.category_id)?.name ?? "#\(sample.category_id)"
    let new = store.ledger.category(sample.new_category_id)?.name ?? "#\(sample.new_category_id)"
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(sample.date.day.label("MMM d, yyyy"))
        Spacer()
        Text(money(sample.amount)).monospacedDigit()
      }.font(.subheadline.bold())
      Text(accounts.joined(separator: " → ")).font(.caption).foregroundStyle(Color.muted)
      Text("Before · \(sample.what) · \(old)").foregroundStyle(Color.muted)
      Text("After · \(sample.new_what) · \(new)").fontWeight(.medium)
    }.font(.subheadline).accessibilityElement(children: .combine)
  }

  private func apply(_ plan: RulePreview, _ rule: MerchantRule) async throws {
    struct Applied: Decodable { let count: Int }
    working = true
    defer { working = false }
    let data: Data
    do {
      data = try await store.client.write(
        "rules/\(rule.id)/backfill", "POST", ["ids": plan.ids, "plan_hash": plan.plan_hash])
    } catch let error as Failure where error.status == 409 {
      preview = nil
      await load()
      throw error
    }
    let result = try JSONDecoder().decode(Applied.self, from: data)
    let entry = BackfillReceipt(id: UUID(), title: "\(rule.display) · \(result.count) updated",
                                date: .now, data: data)
    receipts = [entry] + Array(receipts.prefix(4))
    persist()
    await store.refresh()
    await load()
    store.notice("Updated \(result.count) entries") { undo(entry) }
  }

  private func persist() {
    do { try store.disk.write(receipts, to: BackfillReceipt.file) }
    catch { store.notice("Couldn’t save backfill history on this device.") }
  }

  private func undo(_ receipt: BackfillReceipt) {
    guard !working, receipts.contains(where: { $0.id == receipt.id }) else { return }
    working = true
    store.attempt {
      defer { working = false }
      try await store.client.revertNames(receipt.data)
      receipts.removeAll { $0.id == receipt.id }
      persist()
      if receipts.isEmpty { showingHistory = false }
      await store.refresh()
      await load()
      store.notice("Backfill undone")
    }
  }

  func load() async {
    let id = UUID()
    loadID = id
    do {
      let result = try await store.client.get("rules", [MerchantRule].self)
      guard id == loadID else { return }
      rules = result
      failure = nil
    } catch {
      if id == loadID && !Task.isCancelled { failure = error.localizedDescription }
    }
  }
}
extension Text {
  fileprivate func pill(_ tint: Color) -> some View {
    font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.78).padding(.horizontal, 10).padding(
      .vertical, 6
    )
    .foregroundStyle(Color.primary).background(tint.opacity(0.13), in: Capsule())
  }
}

private struct RuleForm: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State var rule: MerchantRule
  @State private var low = ""
  @State private var high = ""
  @State private var saving = false
  @State private var duplicate: MerchantRule?
  @State private var replacing = false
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
          Text("Lower numbers run first. The first enabled match wins.")
            .font(.footnote).foregroundStyle(Color.muted)
          Toggle(
            "Auto-file",
            isOn: Binding(get: { rule.auto_file == 1 }, set: { rule.auto_file = $0 ? 1 : 0 }))
          Text(rule.auto_file == 1
            ? "Future matches are filed automatically."
            : "Future matches appear as suggestions in Check-In.")
            .font(.footnote).foregroundStyle(Color.muted)
          Toggle(
            "Enabled", isOn: Binding(get: { rule.enabled == 1 }, set: { rule.enabled = $0 ? 1 : 0 })
          )
        }.surface()
        Button {
          save()
        } label: {
          Label(saving ? "Saving…" : "Save Rule", systemImage: "checkmark")
            .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.borderedProminent)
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
    .navigationBarTitleDisplayMode(.inline).toolbar { if !saving { Close() } }
    .disabled(saving).interactiveDismissDisabled(saving)
    .alert("Replace the existing rule?", isPresented: $replacing, presenting: duplicate) { existing in
      Button("Replace rule", role: .destructive) { save(replace: existing) }
      Button("Cancel", role: .cancel) {}
    } message: { existing in
      Text("“\(existing.display)” already matches \(existing.scope). Its current settings are \(existing.effect), priority \(existing.priority). Saving will replace those settings.")
    }
    .onAppear {
      low = rule.min_cents.map { money($0) } ?? ""
      high = rule.max_cents.map { money($0) } ?? ""
    }
  }

  private func save(replace existing: MerchantRule? = nil) {
    guard !saving else { return }
    saving = true
    store.attempt {
      defer { saving = false }
      func amount(_ input: String) throws -> Int? {
        if input.trimmed.isEmpty { return nil }
        guard let value = parseCents(input), value >= 0 else {
          throw Failure("Enter a valid amount.")
        }
        return value
      }
      let lower = try amount(low)
      let upper = try amount(high)
      let body: [String: Any] = [
        "match_type": rule.match_type, "pattern": rule.pattern.trimmed,
        "what": rule.what as Any, "category_id": rule.category_id as Any,
        "account_id": rule.account_id as Any,
        "min_cents": lower as Any, "max_cents": upper as Any,
        "priority": rule.priority, "auto_file": rule.auto_file, "enabled": rule.enabled,
      ]
      let id = existing?.id ?? rule.id
      if let existing {
        let rules = try await store.client.get("rules", [MerchantRule].self)
        guard let current = rules.first(where: { $0.id == id }), current.updated_at == existing.updated_at
        else { throw Failure("The existing rule changed. Save again to review the latest version.") }
      }
      do {
        try await store.client.write(
          id == 0 ? "rules" : "rules/\(id)", id == 0 ? "POST" : "PUT", body)
      } catch let error as Failure where error.status == 409 && id == 0 {
        let rules = try await store.client.get("rules", [MerchantRule].self)
        guard let match = rules.first(where: {
          $0.match_type == rule.match_type &&
            $0.pattern.lowercased() == rule.pattern.trimmed.lowercased() &&
            $0.account_id == rule.account_id && $0.min_cents == lower && $0.max_cents == upper
        }) else { throw error }
        duplicate = match
        replacing = true
        return
      }
      await store.refresh()
      dismiss()
    }
  }
}
