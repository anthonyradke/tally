import SwiftUI

extension Plan {
  func remaining(limits: [Int: Int]) -> Int? {
    let values = categories.compactMap { category -> Int? in
      guard let limit = limits[category.id] ?? category.amount else { return nil }
      return limit - category.spent
    }
    return values.isEmpty ? nil : values.reduce(0, +)
  }

  func pace(_ amount: Int) -> Int {
    let days = max(1, monthDays)
    return amount / days - (amount % days < 0 ? 1 : 0)
  }
}

struct PlanImpact: View {
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.accessibilityReduceMotion) private var reduce
  let plan: Plan
  let limit: Plan.Limit
  let amount: Int

  var body: some View {
    let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 12))
    let left = plan.remaining(limits: [limit.id: amount]) ?? 0
    VStack(alignment: .leading, spacing: 10) {
      Text("Preview · " + plan.month.day.label("MMMM")).font(.caption.bold()).foregroundStyle(Color.ocean)
      layout {
        VStack(alignment: .leading, spacing: 4) {
          Text(limit.name + " left").font(.footnote)
          Amount(value: amount - limit.spent, size: 19)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: size >= .xxLarge ? "arrow.down" : "arrow.right").foregroundStyle(Color.ocean)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("All limits / day").font(.footnote)
          Amount(value: plan.pace(left), size: 19).foregroundStyle(Color.ocean)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      if let saved = plan.budget {
        let delta = plan.pace(left) - plan.pace(saved)
        Text("Currently " + money(plan.pace(saved)) + " / day · " + money(delta, plus: true) + " change")
          .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
      }
      Text("\(plan.monthDays) days left · Includes spending so far").font(.caption).foregroundStyle(Color.muted)
    }.padding(.vertical, 5).transaction { if reduce { $0.disablesAnimations = true } }
  }
}

private enum Scenario: Int, CaseIterable, Identifiable {
  case current, conservative, custom
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .current: "Current"
    case .conservative: "Conservative"
    case .custom: "Custom"
    }
  }
  var color: Color { Color.accents[rawValue] }
}

private struct ScenarioCard: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  let scenario: Scenario
  let plan: Plan
  let amounts: [Int: Int]?
  let selected: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(scenario.title).font(.headline).foregroundStyle(scenario.color)
      if let amounts, let left = plan.remaining(limits: amounts) {
        Text(left < 0 ? "Over budget" : "Remaining").font(.subheadline)
        Amount(value: left, size: 32)
        Text(money(plan.pace(left)) + " / day").font(.headline.monospacedDigit())
      } else {
        Text(amounts == nil ? "Check the draft limits" : "No limits set").font(.headline)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(18)
      .background(alignment: .trailing) {
        ZStack {
          ForEach(0..<7, id: \.self) { index in
            let radius = CGFloat(44 + index * 23)
            let angle = scenario == .conservative ? 45.0 : Double(index) * 12
            RoundedRectangle(cornerRadius: scenario == .current ? radius / 2 : 14)
              .stroke(scenario.color.opacity(0.34), lineWidth: 3)
              .frame(width: radius, height: scenario == .custom ? radius * 0.65 : radius)
              .rotationEffect(.degrees(angle + (selected || reduce ? 0 : 36)))
              .offset(x: scenario == .current ? CGFloat(index * 4) : 0)
          }
        }.frame(width: 60, height: 90).offset(x: 20, y: 13)
          .scaleEffect(selected || reduce ? 1 : 0.7)
          .animation(reduce ? nil : .spring(duration: 0.55, bounce: 0.17), value: selected)
          .accessibilityHidden(true)
      }
      .background(scenario.color.opacity(0.09)).clipShape(RoundedRectangle(cornerRadius: 24))
      .transaction { if reduce { $0.disablesAnimations = true } }
  }
}

struct PlanScenarios: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 170
  let model: PlanModel
  @State private var plan: Plan
  @State private var page = Scenario.current
  @State private var drafts: [Int: String] = [:]
  @State private var reviewing = false
  @State private var message: String?

  init(model: PlanModel, plan: Plan) {
    self.model = model
    _plan = State(initialValue: plan)
  }

  private func changes(_ scenario: Scenario) -> [Int: Int]? {
    var changes: [Int: Int] = [:]
    for category in plan.categories {
      switch scenario {
      case .current: break
      case .conservative:
        if let amount = category.amount, amount > 0 {
          changes[category.id] = amount * 9 / 10
        }
      case .custom:
        guard let text = drafts[category.id], !text.trimmed.isEmpty else { continue }
        guard let amount = parseCents(text), amount >= 0 else { return nil }
        if amount != category.amount { changes[category.id] = amount }
      }
    }
    return changes
  }

  var body: some View {
    List {
      Section {
        TabView(selection: $page) {
          ForEach(Scenario.allCases) { item in
            ScenarioCard(scenario: item, plan: plan, amounts: changes(item), selected: page == item)
              .tag(item)
          }
        }.tabViewStyle(.page(indexDisplayMode: .never)).frame(height: height)
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        Picker("Scenario", selection: $page) {
          ForEach(Scenario.allCases) { item in Text(item.title).tag(item) }
        }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
          .sensoryFeedback(.selection, trigger: page)
      } header: {
        Text(plan.month.day.label("MMMM yyyy") + " · \(plan.monthDays) days left")
      } footer: {
        switch page {
        case .current: Text("Swipe to preview a different monthly budget. Daily amounts use net spending through today.")
        case .conservative: Text("Reduces each existing limit by 10%, rounded down to cents. Unbudgeted categories stay unchanged.")
        case .custom: Text("Enter a new limit, or leave it blank to keep the current one. Zero still counts spending.")
        }
      }
      if page != .current {
        Button("Review changes") { message = nil; reviewing = true }
          .disabled(changes(page)?.isEmpty != false || model.saving)
          .accessibilityIdentifier("planningReviewLimits")
      }
      Section("Monthly limits") {
        let amounts = changes(page)
        ForEach(plan.categories) { category in
          if page == .custom {
            LabeledContent(category.name) {
              TextField(category.amount.map { money($0) } ?? "No limit", text: Binding(
                get: { drafts[category.id] ?? "" },
                set: { drafts[category.id] = $0 }
              )).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .accessibilityLabel(category.name + " limit in dollars")
            }
          } else if let change = amounts?[category.id] {
            changedRow(category, change)
          } else {
            LabeledContent(category.name, value: category.amount.map { money($0) } ?? "No limit")
          }
        }
      }
    }.screen().navigationTitle("Compare scenarios").navigationBarTitleDisplayMode(.inline)
      .scrollDismissesKeyboard(.interactively)
      .animation(reduce ? nil : .snappy, value: page)
      .sheet(isPresented: $reviewing) {
        if let changes = changes(page) { review(changes) }
      }
  }

  private func changedRow(_ category: Plan.Limit, _ amount: Int) -> some View {
    LabeledContent {
      Text((category.amount.map { money($0) } ?? "None") + " → " + money(amount)).monospacedDigit()
    } label: {
      Text(category.name)
      if category.override != nil { Text("Replaces this month’s override") }
    }
  }

  private func review(_ limits: [Int: Int]) -> some View {
    NavigationStack {
      List {
        Section {
          ForEach(plan.categories) { category in
            if let amount = limits[category.id] { changedRow(category, amount) }
          }
        } header: {
          Text(page.title + " · " + plan.month.day.label("MMMM yyyy"))
        } footer: {
          Text("Only these limits will change for this month. Monthly defaults stay the same.")
        }
        if let message { PlanWarning(text: message) }
        Button("Apply for " + plan.month.day.label("MMMM")) { apply(limits) }
          .disabled(model.saving || limits.isEmpty)
          .accessibilityIdentifier("planningApplyLimits")
      }.navigationTitle("Review changes").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { reviewing = false }.disabled(model.saving)
          }
        }
    }.interactiveDismissDisabled(model.saving)
  }

  private func apply(_ limits: [Int: Int]) {
    let rows: [[String: Any]] = limits.map { ["id": $0.key, "amount": decimalText($0.value)] }
    Task {
      do {
        try await model.change(store, plan, ["action": "scenario", "month": plan.month, "limits": rows])
        reviewing = false
        await store.refresh()
        dismiss()
      } catch { message = error.localizedDescription }
    }
  }
}
