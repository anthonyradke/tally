import SwiftUI

// Optional collections in Ledger keep older offline snapshots decodable.
struct PlanBudget: Codable {
  let category_id, amount: Int
  let month: String
}

struct PlanSchedule: Codable {
  let id, category_id, amount, horizon_days, active: Int
  let from_account_id, to_account_id, anchor_day: Int?
  let label, what, freq, next_date: String
}

struct Plan: Decodable, Sendable {
  struct Cash: Decodable, Identifiable {
    let id, waiting: Int
    let name: String
    let institution, synced_at, balance_at, issue: String?
    let available: Int?
  }
  struct Limit: Decodable, Identifiable {
    let id, spent: Int
    let name: String
    let standard, override, amount: Int?
  }
  struct Deposit: Decodable {
    let date, name: String
    let account: Int
    let amount: Int?
  }
  struct Commitment: Decodable, Identifiable {
    let id, name, source, freq: String
    let category: String?
    var subscription: Bool {
      guard let category else { return false }
      return ["subscription", "subscriptions", "membership", "memberships"]
        .contains(category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
    let account, previous: Int?
    let amount, annual: Int
  }
  struct Payment: Decodable, Identifiable {
    let id, account, amount: Int
    let destination: Int?
    let date, name: String
  }
  struct Candidate: Decodable, Identifiable {
    let id, name, date, freq, reason, source: String
    let account, amount, count: Int
    let destination, previous: Int?
    let dismissed: Bool

    var estimate: String { source == "Expected" ? "Estimate" : "Suggested" }
  }
  struct Bill: Decodable, Identifiable {
    let id, source, name, date, freq: String
    let issue, rule: String?
    let account, destination, previous: Int?
    let amount, remaining: Int
    let edited, included: Bool
    let confirmed, paid, skip, cleared: Bool?
    let links, candidates: [Int]
    var status: String {
      if skip == true { return "Skipped" }
      if cleared == true { return "Bank posted" }
      if !links.isEmpty { return remaining == 0 ? "Matched" : "Part paid" }
      if paid == true { return "Marked paid" }
      if issue != nil { return "Check match" }
      if confirmed == true { return "Confirmed" }
      if source == "Expected" { return "Estimate" }
      return source
    }
  }

  let today, start, end, month, version: String
  let payday: String?
  let days, reserve, deductions, monthDays: Int
  let left, available, budget: Int?
  let pool, taken: [Int]
  let warnings: [String]
  let bills: [Bill]
  let candidates: [Candidate]?
  let payments: [Payment]
  let categories: [Limit]
  let cash: [Cash]
  let suggestions: [Deposit]
  let commitments: [Commitment]?

  var interval: String {
    guard let payday, days > 0 else { return "Choose payday and cash accounts" }
    return today.day.label("MMM d") + " – " + payday.day.adding(.day, -1).label("MMM d")
      + " · \(days) " + (days == 1 ? "day" : "days")
  }
  var upcoming: [Bill] { bills.filter { $0.remaining > 0 } }
  var review: [Candidate] { (candidates ?? []).filter { !$0.dismissed } }

  struct Series: Identifiable {
    let id: String
    let next: Bill
    let dates: [Bill]

    // A one-off adjustment shouldn't become the default for the whole series.
    var template: Bill { dates.first { !$0.edited && $0.remaining > 0 && $0.date >= next.date } ?? next }
  }
  var series: [Series] {
    let rules = bills.filter { $0.rule != nil && $0.freq != "once" }
    return Dictionary(grouping: rules, by: \.rule).compactMap { rule, dates -> Series? in
      guard let rule, let next = dates.first(where: { $0.date >= today && $0.remaining > 0 })
        ?? dates.last(where: { $0.remaining > 0 }) ?? dates.last else { return nil }
      return Series(id: rule, next: next, dates: dates)
    }.sorted { ($0.next.date, $0.next.name) < ($1.next.date, $1.next.name) }
  }
  @MainActor func concerns(_ store: Store) -> [String] {
    var result = warnings
    if !store.waiting.isEmpty { result.insert("Waiting entries could change this estimate.", at: 0) }
    if let issue = store.syncIssues.first { result.insert(issue, at: 0) }
    if store.offline { result.insert("Offline. Refresh before using these figures.", at: 0) }
    return result
  }
}

@MainActor @Observable final class PlanModel {
  var plan: Plan?
  var error: String?
  var saving = false
  private(set) var changes = 0
  private var request = 0
  var clock = Date.now

  func refresh(_ store: Store) async {
    guard !saving else { return }
    request += 1
    let current = request
    do {
      let result = try await store.client.get("planning", Plan.self)
      guard request == current, !Task.isCancelled else { return }
      plan = result
      error = nil
    } catch {
      guard request == current, !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }
  func change(_ store: Store, _ plan: Plan, _ fields: [String: Any]) async throws {
    guard !saving else { throw Failure("A planning update is already in progress.") }
    saving = true
    request += 1
    defer { saving = false }
    var body = fields
    body["version"] = plan.version
    let data = try await store.client.write("planning", "POST", body)
    self.plan = try JSONDecoder().decode(Plan.self, from: data)
    error = nil
    changes += 1
  }
}

private enum PlanTab: String, Identifiable {
  case bills = "Bills", cash = "Before payday", budgets = "Budgets"
  var id: String { rawValue }
}

struct PlanningPreview: View {
  @AppStorage("billCount") private var count = 3
  @AppStorage("billDates") private var dates = true
  @State private var day: String?
  @Environment(Store.self) private var store
  @Environment(\.scenePhase) private var phase
  @State private var model = PlanModel()
  @State private var tab: PlanTab?
  @State private var detail: Plan.Bill?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Button { tab = .bills } label: {
        HStack {
          Text("Upcoming bills").font(.headline)
          Spacer()
          Image(systemName: "calendar").foregroundStyle(Color.ocean)
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.muted)
        }.contentShape(Rectangle())
      }.buttonStyle(Press()).accessibilityIdentifier("planningBills")
      if let error = model.error {
        Text(error).font(.footnote).foregroundStyle(Color.muted)
        Button("Retry") { Task { await model.refresh(store) } }
      } else if let plan = model.plan {
        if plan.upcoming.isEmpty {
          Text("No bills due in the next year.").font(.subheadline).foregroundStyle(Color.muted)
        }
        let upcoming = plan.upcoming
        let filter = dates && upcoming.contains(where: { $0.date == day }) ? day : nil
        if dates && !upcoming.isEmpty {
          UpcomingDates(items: upcoming, selection: $day)
        }
        if let filter {
          Button("All upcoming bills", systemImage: "arrow.uturn.backward") { day = nil }
            .font(.footnote.bold()).accessibilityValue(filter)
        }
        ForEach(filter == nil ? Array(upcoming.prefix(count)) : upcoming.filter { $0.date == filter }) { bill in
          Button { detail = bill } label: { PlanRow(bill: bill, today: plan.today) }.buttonStyle(Press())
        }
        Divider()
        Button { tab = .cash } label: {
          VStack(alignment: .leading, spacing: 5) {
            HStack {
              Text("Before payday").font(.headline)
              Spacer()
              Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.muted)
            }
            Text(plan.interval).font(.subheadline).foregroundStyle(Color.muted)
            if let warning = plan.concerns(store).first, plan.days > 0 {
              PlanWarning(text: warning)
            }
            if let left = plan.estimate(store, model) {
              HStack(alignment: .firstTextBaseline) {
                Amount(value: left, size: 27)
                Spacer()
                Text(plan.dailyCash(left)).font(.subheadline)
              }
            } else if plan.days > 0 {
              Text("Check cash inputs").foregroundStyle(Color.ocean)
            }
          }.contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityIdentifier("planningCash")
        Button { tab = .budgets } label: {
          HStack {
            Text("Category budgets")
            Spacer()
            if let budget = plan.budget {
              Text(money(budget) + " left").monospacedDigit().foregroundStyle(Color.muted)
            } else { Text("Set limits") }
          }.font(.subheadline.weight(.medium)).frame(minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityIdentifier("planningBudgets")
      } else { ProgressView().frame(maxWidth: .infinity) }
      Divider()
      SavingsGoalsLink()
    }.surface(16)
      .task(id: store.revision) { await model.refresh(store) }
      .task(id: model.plan?.version) {
        guard let plan = model.plan else { return }
        model.clock = .now
        let tomorrow = Date.gregorian.startOfDay(for: .now).adding(.day, 1)
        for deadline in Set(plan.cash.compactMap(\.expires) + [tomorrow]).sorted() where deadline > .now {
          do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
          catch { return }
          model.clock = .now
        }
      }
      .onChange(of: phase) { _, phase in
        if phase == .active {
          model.clock = .now
          Task { await model.refresh(store) }
        }
      }
      .sheet(item: $detail) { bill in
        NavigationStack {
          BillDetail(model: model, id: bill.id).toolbar { Close() }
        }.privacyCover()
      }
      .sheet(item: $tab) { choice in
        NavigationStack {
          Group {
            if let plan = model.plan {
              switch choice {
              case .bills: BillAgenda(model: model, plan: plan)
              case .cash: CashPlan(model: model, plan: plan)
              case .budgets: BudgetPlan(model: model, plan: plan)
              }
            } else { ProgressView() }
          }.navigationTitle(choice.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar { Close() }
            .safeAreaInset(edge: .top) {
              if let error = model.error {
                Button("Refresh failed · Retry\n" + error) { Task { await model.refresh(store) } }
                  .font(.footnote).padding(8).frame(maxWidth: .infinity).background(.regularMaterial)
              }
            }
            .refreshable { await model.refresh(store) }
        }.privacyCover()
      }
  }
}

struct PlanWarning: View {
  let text: String
  var body: some View {
    Label(text, systemImage: "exclamationmark.triangle")
      .font(.footnote.weight(.medium)).foregroundStyle(Color.adaptive(0x934410, 0xFFB477))
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct PlanRow: View {
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var size
  let bill: Plan.Bill
  let today: String
  var body: some View {
    let stacked = size.isAccessibilitySize
    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
      : AnyLayout(HStackLayout(spacing: 10))
    layout {
      if !stacked { Logo(name: bill.name, category: nil, size: 34).accessibilityHidden(true) }
      VStack(alignment: .leading, spacing: 3) {
        Text(bill.name).font(.subheadline.weight(.semibold)).lineLimit(stacked ? nil : 1)
        Text(bill.date.day.label("MMM d") + " · " + (store.ledger.account(bill.account)?.name ?? "Check account"))
          .font(.caption).foregroundStyle(Color.muted).lineLimit(stacked ? nil : 2)
      }
      if !stacked { Spacer(minLength: 2) }
      VStack(alignment: stacked ? .leading : .trailing, spacing: 3) {
        Amount(value: bill.remaining == 0 ? bill.amount : bill.remaining, size: 16)
          .strikethrough(bill.skip == true)
        Text(bill.date < today && bill.remaining > 0 ? "Past due · " + bill.status : bill.status)
          .font(.caption).foregroundStyle(bill.issue != nil || (bill.date < today && bill.remaining > 0)
            ? Color.adaptive(0x934410, 0xFFB477) : Color.muted)
      }
    }.frame(minHeight: 44).contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}

private struct BillAgenda: View {
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var size
  let model: PlanModel
  let plan: Plan
  @State private var account = 0
  @State private var view = 0
  @State private var selection: String
  @State private var position: String?
  @State private var adding = false

  init(model: PlanModel, plan: Plan) {
    self.model = model
    self.plan = plan
    _selection = State(initialValue: plan.upcoming.first?.date ?? plan.today)
  }
  private var filtered: [Plan.Bill] { plan.bills.filter { account == 0 || $0.account == account } }
  var body: some View {
    let byDay = Dictionary(grouping: filtered, by: \.date)
    VStack(spacing: 8) {
      HStack {
        Segments(["Agenda", "Calendar", "Cycle"], $view)
        Menu {
          Picker("Paying account", selection: $account) {
            Text("All accounts").tag(0)
            ForEach(store.ledger.accounts.filter { $0.kind == "cash" || $0.kind == "card" }) {
              Text($0.name).tag($0.id)
            }
          }
        } label: {
          Label(store.ledger.account(account)?.name ?? "All", systemImage: "line.3.horizontal.decrease")
            .font(.subheadline).lineLimit(1).frame(maxWidth: 115, minHeight: 44)
        }
      }.padding(.horizontal)
      if view != 2 {
        HStack {
          DatePicker("Start", selection: Binding(get: { selection.day }, set: { choose($0.key) }),
                     in: plan.start.day...plan.end.day, displayedComponents: .date)
            .labelsHidden().accessibilityLabel("Selected date")
          Spacer()
          Button("Today") { choose(plan.today) }
        }.padding(.horizontal)
      }
      let count = plan.review.count
      NavigationLink {
        RecurringPayments(model: model)
      } label: {
        HStack(spacing: 10) {
          Label(size.isAccessibilitySize ? "Recurring" : "Recurring payments", systemImage: "repeat")
            .font(.subheadline.weight(.semibold))
          Spacer(minLength: 0)
          if count > 0 {
            Text(size.isAccessibilitySize ? String(count) : "\(count) to review").font(.caption.bold())
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(Color.ocean.opacity(0.12), in: Capsule())
          }
          Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
        }.foregroundStyle(Color.ocean).frame(minHeight: 44).contentShape(Rectangle())
          .accessibilityElement(children: .combine)
      }.buttonStyle(Press()).padding(.horizontal)
        .accessibilityLabel("Recurring payments").accessibilityValue("\(count) to review")
        .accessibilityIdentifier("recurringPayments")
      if view == 2 {
        PlanCycle(model: model, plan: plan, bills: filtered)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            if view == 1 {
              BillCalendar(model: model, plan: plan, selection: selection, days: byDay) {
                choose($0)
              }.surface(12).id("calendar")
            }
            if view == 1 && byDay[selection] == nil {
              Text("No bills on " + selection.day.label("MMM d")).foregroundStyle(Color.muted)
            }
            let dates = byDay.keys.sorted().filter { $0 >= selection }
            if dates.isEmpty {
              ContentUnavailableView("No upcoming bills", systemImage: "calendar",
                description: Text("Choose an earlier date or add a bill to your plan."))
            }
            ForEach(dates, id: \.self) { key in
              VStack(alignment: .leading, spacing: 10) {
                Text(key.day.label("EEE, MMM d, yyyy")).font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                ForEach(byDay[key] ?? []) { bill in
                  NavigationLink {
                    BillDetail(model: model, id: bill.id)
                  } label: {
                    PlanRow(bill: bill, today: plan.today)
                  }.buttonStyle(Press())
                }
              }.surface(14)
            }
          }.scrollTargetLayout().padding(16)
        }.scrollPosition(id: $position, anchor: .top)
          .onChange(of: view) { _, mode in
            if mode == 1 { position = "calendar" }
            else { position = filtered.first { $0.date >= (visible ?? selection) }?.date }
          }
          .onChange(of: account) { _, _ in choose(selection) }
          .onChange(of: position) { _, key in
            if view == 0, let key, key != "calendar", key >= selection { visible = key }
          }
      }
    }.modifier(SpringArrival(trigger: view)).screen()
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Add bill", systemImage: "plus") { adding = true }
        }
      }
      .sheet(isPresented: $adding) {
        BillEditor(model: model, plan: plan, mode: .add(max(plan.today, selection)))
      }
  }
  @State private var visible: String?
  private func choose(_ date: String) {
    selection = date
    visible = date
    position = view == 1 ? "calendar" : filtered.first { $0.date >= date }?.date
  }
}

private struct RecurringPayments: View {
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let model: PlanModel
  @State private var reviewing: Plan.Candidate?
  @State private var showDismissed = false
  @State private var message: String?

  var body: some View {
    List {
      if let error = model.error {
        PlanWarning(text: error)
        Button("Retry") { Task { await model.refresh(store) } }
      }
      if let plan = model.plan {
        NavigationLink {
          PlanAudit(model: model, reviewing: $reviewing)
        } label: {
          Label("Subscription audit", systemImage: "chart.bar.xaxis")
        }.accessibilityIdentifier("planningAudit")
        let review = plan.review
        let series = plan.series
        let hidden = (plan.candidates ?? []).filter(\.dismissed)
        if !review.isEmpty {
          Section {
            ForEach(review) { item in
              Button { reviewing = item } label: {
                HStack {
                  RecurringRow(item: item)
                  Image(systemName: "chevron.right").font(.caption.bold())
                    .foregroundStyle(Color.muted).accessibilityHidden(true)
                }.contentShape(Rectangle())
              }.buttonStyle(Press()).accessibilityHint("Review and confirm this series")
                .swipeActions {
                  Button("Dismiss", systemImage: "eye.slash") { toggle(item, plan) }.tint(Color.muted)
                }
            }
          } header: {
            Text("For review · \(review.count)")
          } footer: {
            Text("Estimates are already on your calendar. Suggestions appear there once you confirm them.")
          }
        }
        if !series.isEmpty {
          Section("Confirmed · \(series.count)") {
            ForEach(series) { rule in
              NavigationLink {
                SeriesDetail(model: model, rule: rule.id)
              } label: {
                RecurringRow(bill: rule.next)
              }.accessibilityHint("Edit this series or match a payment")
            }
          }
        } else if review.isEmpty && model.error == nil {
          ContentUnavailableView("No recurring payments", systemImage: "repeat",
            description: Text("Repeated charges appear here for review. You can also add a repeating bill from Bills."))
        }
        if !hidden.isEmpty {
          DisclosureGroup("Dismissed · \(hidden.count)", isExpanded: $showDismissed) {
            ForEach(hidden) { item in
              Button { toggle(item, plan) } label: {
                VStack(alignment: .leading, spacing: 4) {
                  RecurringRow(item: item)
                  Label("Restore", systemImage: "arrow.uturn.backward").font(.subheadline.bold())
                    .foregroundStyle(Color.ocean)
                }.contentShape(Rectangle())
              }.buttonStyle(Press()).accessibilityHint("Return this payment to review")
            }
          }
        }
      } else if model.error == nil { ProgressView("Loading payments") }
    }.screen().navigationTitle("Recurring payments").navigationBarTitleDisplayMode(.inline)
      .refreshable { await model.refresh(store) }
      .disabled(model.saving)
      .overlay { if model.saving { ProgressView("Saving").padding().background(.regularMaterial, in: Capsule()) } }
      .animation(reduceMotion ? nil : .snappy, value: model.changes)
      .sensoryFeedback(.success, trigger: model.changes)
      .sheet(item: $reviewing) { item in
        if let plan = model.plan { BillEditor(model: model, plan: plan, mode: .confirm(item)) }
      }
      .alert("Couldn’t update payment", isPresented: Binding(
        get: { message != nil }, set: { if !$0 { message = nil } }
      )) {
        Button("OK", role: .cancel) {}
      } message: { Text(message ?? "") }
  }

  private func toggle(_ item: Plan.Candidate, _ plan: Plan) {
    Task {
      do {
        try await model.change(store, plan, ["action": item.dismissed ? "restore" : "dismiss", "id": item.id])
      } catch { message = error.localizedDescription }
    }
  }
}

struct RecurringRow: View {
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var size
  let name, date, frequency, status: String
  let account, previous: Int?
  let amount: Int

  init(item: Plan.Candidate) {
    name = item.name
    date = item.date
    frequency = item.freq
    account = item.account
    previous = item.previous
    amount = item.amount
    status = item.dismissed ? "Dismissed" : item.estimate
  }

  init(bill: Plan.Bill) {
    name = bill.name
    date = bill.date
    frequency = bill.freq
    account = bill.account
    previous = bill.previous
    amount = bill.amount
    status = bill.status
  }

  var body: some View {
    let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    HStack(alignment: .top, spacing: 12) {
      if !size.isAccessibilitySize {
        Logo(name: name, category: nil, size: 38).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 4) {
        layout {
          Text(name).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
          Text(money(amount)).font(.headline.monospacedDigit()).layoutPriority(1)
        }
        Text((frequency == "biweekly" ? "Every 2 weeks" : frequency.capitalized)
             + " · " + (store.ledger.account(account)?.name ?? "Check account"))
          .font(.subheadline).foregroundStyle(Color.muted)
        Text(status + " · " + date.day.label("MMM d, yyyy"))
          .font(.footnote.weight(.medium)).foregroundStyle(Color.muted)
        if let previous, previous != amount {
          Label((amount > previous ? "Up from " : "Down from ") + money(previous),
                systemImage: amount > previous ? "arrow.up.right" : "arrow.down.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(amount > previous ? Color.adaptive(0x934410, 0xFFB477) : Color.gain)
        }
      }
    }.padding(.vertical, 5).accessibilityElement(children: .combine)
  }
}

struct SeriesDetail: View {
  @Environment(\.dismiss) private var dismiss
  let model: PlanModel
  let rule: String
  @State private var editing = false

  var body: some View {
    Group {
      if let plan = model.plan, let series = plan.series.first(where: { $0.id == rule }) {
        List {
          Section {
            RecurringRow(bill: series.next)
            Button("Edit series", systemImage: "pencil") { editing = true }
          } footer: {
            Text("Choose a date to match a payment in Activity or change just that bill.")
          }
          dates("Earlier", series.dates.filter { $0.date < plan.today }.reversed())
          dates("Upcoming", series.dates.filter { $0.date >= plan.today })
        }.screen()
          .sheet(isPresented: $editing) {
            BillEditor(model: model, plan: plan, mode: .update(series.template))
          }
      } else {
        ContentUnavailableView("Series removed", systemImage: "repeat").onAppear { dismiss() }
      }
    }.navigationTitle("Payment series").navigationBarTitleDisplayMode(.inline)
  }

  @ViewBuilder private func dates(_ title: String, _ bills: [Plan.Bill]) -> some View {
    if !bills.isEmpty {
      Section(title) {
        ForEach(bills) { bill in
          NavigationLink {
            BillDetail(model: model, id: bill.id)
          } label: {
            LabeledContent {
              Text(money(bill.amount)).monospacedDigit()
            } label: {
              Text(bill.date.day.label("EEE, MMM d, yyyy"))
              Text(bill.status)
            }
          }
        }
      }
    }
  }
}

struct BillDetail: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let model: PlanModel
  let id: String
  @State private var edit = false
  @State private var reviewing: Plan.Candidate?
  @State private var remove = false
  @State private var message: String?

  var body: some View {
    Group {
      if let plan = model.plan, let bill = plan.bills.first(where: { $0.id == id }) {
        List {
          Section {
            PlanRow(bill: bill, today: plan.today)
            LabeledContent("Source", value: bill.source + " · " + bill.freq.capitalized)
            if let to = store.ledger.account(bill.destination) {
              LabeledContent("To", value: to.name)
            }
            if let previous = bill.previous {
              PlanWarning(text: "Changed from " + money(previous) + " to " + money(bill.amount))
            }
            if let issue = bill.issue { PlanWarning(text: issue) }
            if !bill.links.isEmpty {
              LabeledContent("Bill amount", value: money(bill.amount))
              ForEach(plan.payments.filter { bill.links.contains($0.id) }) { payment in
                LabeledContent(payment.name + " · " + payment.date.day.label("MMM d"),
                               value: money(payment.amount))
              }
              LabeledContent("Remaining", value: money(bill.remaining))
            }
          } footer: {
            Text("Changes apply only to this plan. They leave your ledger, bank, Wallet and recurring schedules unchanged.")
          }
          if bill.source == "Expected", let item = plan.review.first(where: {
            $0.source == "Expected" && $0.account == bill.account && $0.destination == bill.destination
              && $0.name == bill.name && $0.freq == bill.freq
          }) {
            Button("Review recurring payment", systemImage: "repeat") { reviewing = item }
          }
          if bill.cleared != true {
            Section("This occurrence") {
              if bill.remaining > 0 {
                Button(bill.source == "Expected" && bill.confirmed != true
                       ? "Confirm or adjust" : "Change date or amount") { edit = true }
              }
              NavigationLink("Match from Activity") {
                PaymentPicker(model: model, plan: plan, bill: bill)
              }
              if !bill.candidates.isEmpty || !bill.links.isEmpty || (bill.rule != nil && bill.issue != nil) {
                Button("Keep separate from Activity") { run("distinct", plan) }
              }
              if bill.remaining > 0 {
                Button("Already deducted from available cash") { run("paid", plan) }
                Button("Skip this bill") { run("skip", plan) }
              }
              if bill.edited { Button("Reset this occurrence") { run("reset", plan) } }
            }
          }
          if bill.rule != nil {
            Section {
              Button(bill.freq == "once" ? "Remove bill" : "Remove series", role: .destructive) {
                remove = true
              }
            }
          }
          if let message { PlanWarning(text: message) }
        }.disabled(model.saving)
          .sheet(isPresented: $edit) {
            BillEditor(model: model, plan: plan, mode: .adjust(bill))
          }
          .confirmationDialog(bill.freq == "once" ? "Remove this bill from your plan?" : "Remove this series?",
                              isPresented: $remove, titleVisibility: .visible) {
            Button("Remove from plan", role: .destructive) { run("remove", plan) }
          } message: {
            if bill.freq != "once" {
              Text("Estimates may return. You can dismiss them in Recurring payments.")
            }
          }
      } else {
        ContentUnavailableView("Bill no longer in plan", systemImage: "calendar")
      }
    }.navigationTitle("Bill details").navigationBarTitleDisplayMode(.inline)
      .sheet(item: $reviewing, onDismiss: {
        if model.plan?.bills.contains(where: { $0.id == id }) == false { dismiss() }
      }) { item in
        if let plan = model.plan { BillEditor(model: model, plan: plan, mode: .confirm(item)) }
      }
  }

  private func run(_ action: String, _ plan: Plan) {
    Task {
      do {
        try await model.change(store, plan, ["action": action, "id": id])
        dismiss()
      } catch { message = error.localizedDescription }
    }
  }
}

private struct PaymentPicker: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let model: PlanModel
  let plan: Plan
  let bill: Plan.Bill
  @State private var selected: Set<Int> = []
  @State private var search = ""
  @State private var message: String?

  var body: some View {
    let matches = plan.payments.reversed().filter { p in
      p.account == bill.account && p.destination == bill.destination
        && (!plan.taken.contains(p.id) || bill.links.contains(p.id))
        && abs(Date.gregorian.dateComponents([.day], from: bill.date.day, to: p.date.day).day ?? 32) <= 31
    }
    let total = matches.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.amount }
    List {
      Section {
        LabeledContent("Bill", value: money(bill.amount))
        LabeledContent("Selected", value: money(total))
        if total != bill.amount && !selected.isEmpty {
          PlanWarning(text: total < bill.amount
            ? "Part paid. The remaining amount stays in your plan."
            : "This is more than the bill. Linking it will settle the full amount.")
        }
        if let message { PlanWarning(text: message) }
      } footer: {
        Text("Select one payment or several parts from the paying account within 31 days of the bill. Each payment can cover one bill.")
      }
      ForEach(matches.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { p in
        Button {
          if !selected.insert(p.id).inserted { selected.remove(p.id) }
        } label: {
          HStack {
            Image(systemName: selected.contains(p.id) ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(Color.ocean)
            VStack(alignment: .leading) {
              Text(p.name)
              Text(p.date.day.label("MMM d") + (bill.candidates.contains(p.id) ? " · Possible match" : ""))
                .font(.caption).foregroundStyle(Color.muted)
            }
            Spacer()
            Amount(value: p.amount, size: 16)
          }.contentShape(Rectangle())
        }.buttonStyle(Press())
      }
      if matches.isEmpty { Text("No eligible payments in Activity.").foregroundStyle(Color.muted) }
    }.navigationTitle("Match payment").searchable(text: $search)
      .onAppear { selected = Set(bill.links) }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Link") {
            Task {
              do {
                try await model.change(store, plan, ["action": "link", "id": bill.id, "ids": Array(selected)])
                dismiss()
              } catch { message = error.localizedDescription }
            }
          }.disabled(selected.isEmpty || model.saving)
        }
      }
  }
}

func decimalText(_ cents: Int) -> String {
  NSDecimalNumber(decimal: Decimal(cents) / 100).stringValue
}

private struct BillEditor: View {
  enum Mode {
    case add(String), adjust(Plan.Bill), confirm(Plan.Candidate), update(Plan.Bill)

    var title: String {
      switch self {
      case .add: "Add bill"
      case .adjust: "Confirm bill"
      case .confirm: "Review payment"
      case .update: "Edit series"
      }
    }
    var footer: String {
      switch self {
      case .add: "Adds a reminder to your plan. No expenses will be created."
      case .adjust: "Confirms this date and amount in your plan only. Other dates stay unchanged."
      case .confirm: "Confirm once for all future dates. Tally won’t send money or create expenses."
      case .update(let bill):
        "Applies from " + bill.date.day.label("MMM d, yyyy") + " onward. Payments in Activity stay unchanged."
      }
    }
  }

  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let model: PlanModel
  let mode: Mode
  let action, id: String
  let destination: Int?
  @State private var plan: Plan
  @State private var name: String
  @State private var frequency: String
  @State private var amount: String
  @State private var account: Int
  @State private var due: Date
  @State private var message: String?
  @State private var removing = false

  init(model: PlanModel, plan: Plan, mode: Mode) {
    self.model = model
    self.mode = mode
    _plan = State(initialValue: plan)
    switch mode {
    case .add(let date):
      action = "add"
      id = ""
      destination = nil
      _name = State(initialValue: "")
      _account = State(initialValue: 0)
      _frequency = State(initialValue: "once")
      _amount = State(initialValue: "")
      _due = State(initialValue: date.day)
    case .confirm(let item):
      action = "confirm"
      id = item.id
      destination = item.destination
      _name = State(initialValue: item.name)
      _account = State(initialValue: item.account)
      _frequency = State(initialValue: item.freq)
      _amount = State(initialValue: decimalText(item.amount))
      _due = State(initialValue: item.date.day)
    case .adjust(let bill), .update(let bill):
      if case .adjust = mode { action = "adjust" } else { action = "update" }
      id = bill.id
      destination = bill.destination
      _name = State(initialValue: bill.name)
      _account = State(initialValue: bill.account ?? 0)
      _frequency = State(initialValue: bill.freq)
      _amount = State(initialValue: decimalText(bill.amount))
      _due = State(initialValue: bill.date.day)
    }
  }

  private var accounts: [Account] {
    store.ledger.accounts.filter { $0.active && ["cash", "card"].contains($0.kind) && $0.id != destination }
  }
  private var valid: Bool {
    (parseCents(amount) ?? 0) > 0 && (action == "adjust" ||
      (!name.trimmed.isEmpty && accounts.contains { $0.id == account }))
  }

  var body: some View {
    NavigationStack {
      Form {
        if case .confirm(let item) = mode {
          Section {
            RecurringRow(item: item)
          } footer: {
            Text(item.reason.isEmpty ? "\(item.count) payments in Activity" : item.reason)
          }
        }
        Section {
          if action == "adjust" {
            Text(name).font(.headline)
          } else {
            TextField("Bill name", text: $name)
            Picker("Pay from", selection: $account) {
              Text("Choose").tag(0)
              if account != 0 && !accounts.contains(where: { $0.id == account }) {
                Text("Choose another account").tag(account)
              }
              ForEach(accounts) { a in Text(a.name).tag(a.id) }
            }
            if let to = store.ledger.account(destination) { LabeledContent("To", value: to.name) }
            Picker("Repeat", selection: $frequency) {
              if action == "add" { Text("Once").tag("once") }
              ForEach(["weekly", "biweekly", "monthly", "quarterly", "yearly"], id: \.self) {
                Text($0 == "biweekly" ? "Every 2 weeks" : $0.capitalized).tag($0)
              }
            }
          }
          LabeledContent("Amount") {
            TextField("Dollars", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
              .accessibilityLabel("Amount in dollars")
          }
          DatePicker("Due", selection: $due, in: plan.start.day...plan.end.day, displayedComponents: .date)
        } footer: { Text(mode.footer) }
        if action == "confirm" {
          Section {
            Button("Dismiss suggestion", systemImage: "eye.slash") { save("dismiss") }
          } footer: {
            Text("Hides this series and its estimates. You can restore it in Recurring payments.")
          }
        } else if action == "update" {
          Button("Remove series", role: .destructive) { removing = true }
            .confirmationDialog("Remove this series?", isPresented: $removing, titleVisibility: .visible) {
              Button("Remove from plan", role: .destructive) { save("remove") }
            } message: {
              Text("Estimates may return. You can dismiss them in Recurring payments.")
            }
        }
      }.navigationTitle(mode.title).navigationBarTitleDisplayMode(.inline)
        .disabled(model.saving)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") { dismiss() }.disabled(model.saving)
          }
          ToolbarItem(placement: .confirmationAction) {
            if model.saving { ProgressView("Saving") }
            else {
              Button(action == "confirm" ? "Confirm" : "Save") { save(action) }.disabled(!valid)
            }
          }
        }
        .alert("Couldn’t save bill", isPresented: Binding(
          get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
          Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }.interactiveDismissDisabled(model.saving)
  }

  private func save(_ operation: String) {
    var fields: [String: Any] = ["action": operation, "id": id]
    if operation == action {
      guard valid, let cents = parseCents(amount) else { return }
      fields["amount"] = decimalText(cents)
      fields["date"] = due.key
      if action != "adjust" {
        fields["name"] = name.trimmed
        fields["account"] = account
        fields["freq"] = frequency
      }
    }
    Task {
      do {
        try await model.change(store, plan, fields)
        dismiss()
      } catch { message = error.localizedDescription }
    }
  }
}

private struct CashPlan: View {
  @Environment(Store.self) private var store
  let model: PlanModel
  let plan: Plan
  @State private var edit = false
  var body: some View {
    List {
      Section {
        Button(plan.days == 0 ? "Set up before payday" : "Change payday, cash or reserve") { edit = true }
        if plan.days > 0 {
          ForEach(plan.concerns(store), id: \.self) { PlanWarning(text: $0) }
          if let left = plan.estimate(store, model) {
            PlanClock(plan: plan, left: left)
          } else {
            Text("Estimate unavailable. Check the accounts and bills below.").foregroundStyle(Color.muted)
          }
        }
      } footer: {
        Text("Uses bank available cash through the day before your confirmed payday. Expected deposits and credit limits are excluded. Pending holds are never subtracted separately.")
      }
      if plan.days > 0 {
        Section("To payday") {
          PlanTimeline(plan: plan, left: plan.estimate(store, model))
        }
        Section("Available cash") {
          ForEach(plan.cash.filter { plan.pool.contains($0.id) }) { a in
            VStack(alignment: .leading, spacing: 4) {
              LabeledContent(a.name, value: a.freshAmount.map { money($0) } ?? "Unavailable")
              Text(a.institution ?? "Bank").font(.footnote)
              Text("Balance · " + stamp(a.balance_at) + "\nSync · " + stamp(a.synced_at))
                .font(.caption).foregroundStyle(Color.muted)
            }
          }
          LabeledContent("Available", value: plan.freshCash(store, model).map { money($0) } ?? "Unavailable")
          LabeledContent("Minimum reserve", value: money(-plan.reserve))
        }
        Section {
          ForEach(plan.bills.filter(\.included)) { bill in
            NavigationLink {
              BillDetail(model: model, id: bill.id)
            } label: {
              PlanRow(bill: bill, today: plan.today)
            }
          }
          LabeledContent("Deductions", value: money(-plan.deductions))
        } header: {
          Text("Bills included")
        } footer: {
          Text("Includes expected charges and card payments from selected cash accounts. Card purchases and transfers within the pool stay out.")
        }
        let others = plan.bills.filter { !$0.included && $0.date < (plan.payday ?? "") }
        if !others.isEmpty {
          Section("Other bills and payments") {
            ForEach(others) { bill in
              NavigationLink {
                BillDetail(model: model, id: bill.id)
              } label: {
                PlanRow(bill: bill, today: plan.today)
              }
            }
          }
        }
      }
      Section {
        NavigationLink {
          BudgetPlan(model: model, plan: model.plan ?? plan)
        } label: {
          if let budget = plan.budget {
            PlanPace(title: "Category budgets left", range: plan.month.day.label("MMMM yyyy"),
                     amount: budget, days: plan.monthDays)
          } else { Text("Set category budgets") }
        }
      } footer: {
        Text("Monthly budgets track net spending across all accounts. They are separate from your cash estimate.")
      }
    }.sheet(isPresented: $edit) { ForecastEditor(model: model, plan: plan) }
  }

  private func stamp(_ value: String?) -> String {
    guard let value, let date = try? Date(value, strategy: .iso8601) else { return "Unknown" }
    return date.formatted(date: .abbreviated, time: .shortened)
  }
}

private struct PlanPace: View {
  let title, range: String
  let amount, days: Int
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.headline)
      Text(range).font(.subheadline).foregroundStyle(Color.muted)
      Amount(value: amount, size: 34)
      if amount >= 0 && days > 0 {
        Text(money(amount / days) + " per day").font(.subheadline.weight(.semibold))
          .foregroundStyle(Color.ocean)
      }
    }.padding(.vertical, 5)
  }
}

private struct ForecastEditor: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let model: PlanModel
  let plan: Plan
  @State private var payday: Date
  @State private var pool: Set<Int>
  @State private var reserve: String
  @State private var message: String?

  init(model: PlanModel, plan: Plan) {
    self.model = model
    self.plan = plan
    let next = plan.days > 0 ? plan.payday : plan.suggestions.first?.date
    _payday = State(initialValue: next?.day ?? plan.today.day.adding(.day, 1))
    _pool = State(initialValue: Set(plan.pool).intersection(plan.cash.map(\.id)))
    _reserve = State(initialValue: decimalText(plan.reserve))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          DatePicker("Next payday", selection: $payday,
                     in: plan.today.day.adding(.day, 1)...plan.end.day, displayedComponents: .date)
          LabeledContent("Reserve") {
            TextField("Dollars", text: $reserve).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
          }
        } footer: {
          Text("Confirm the date you expect to be paid. You can change it whenever it moves.")
        }
        if !plan.suggestions.isEmpty {
          Section("Scheduled deposits") {
            ForEach(plan.suggestions.indices, id: \.self) { i in
              let s = plan.suggestions[i]
              Button {
                payday = s.date.day
              } label: {
                LabeledContent(s.name + " · " + (store.ledger.account(s.account)?.name ?? "Unknown"),
                               value: s.date.day.label("MMM d"))
              }
            }
          }
        }
        Section("Cash accounts") {
          ForEach(plan.cash) { account in
            Toggle(isOn: Binding(get: { pool.contains(account.id) }, set: { selected in
              if selected { pool.insert(account.id) } else { pool.remove(account.id) }
            })) {
              VStack(alignment: .leading, spacing: 3) {
                Text(account.name)
                if let issue = account.issue { PlanWarning(text: issue) }
                else if let value = account.freshAmount { Text(money(value)).font(.footnote) }
              }
            }
          }
          if plan.cash.isEmpty { Text("Connect a cash account in Wallet to get started.") }
        }
        if let message { PlanWarning(text: message) }
      }.navigationTitle("Cash estimate").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          Close()
          ToolbarItem(placement: .confirmationAction) {
            Button("Confirm") { save() }
              .disabled(model.saving || pool.isEmpty || (parseCents(reserve) ?? -1) < 0)
          }
        }
    }
  }
  private func save() {
    guard let cents = parseCents(reserve) else { return }
    Task {
      do {
        try await model.change(store, plan, ["action": "forecast", "reserve": decimalText(cents),
                                             "pool": Array(pool), "payday": payday.key])
        dismiss()
      } catch { message = error.localizedDescription }
    }
  }
}

private struct BudgetPlan: View {
  @Environment(Store.self) private var store
  let model: PlanModel
  let plan: Plan
  @State private var selected: Plan.Limit?
  var body: some View {
    List {
      Section {
        if let budget = plan.budget {
          PlanPace(title: budget < 0 ? "Over budget" : "Left in budgeted categories",
                   range: plan.month.day.label("MMMM yyyy") + " · \(plan.monthDays) days left",
                   amount: budget, days: plan.monthDays)
        } else { Text("Select a category to set its first monthly limit.") }
      } footer: {
        Text("Net spending includes refunds through today. Only active categories with a limit count toward this daily pace.")
      }
      if !plan.categories.isEmpty {
        NavigationLink {
          PlanScenarios(model: model, plan: plan)
        } label: {
          Label("Compare scenarios", systemImage: "rectangle.stack")
        }.accessibilityIdentifier("planningScenarios")
      }
      Section("Spending categories") {
        ForEach(plan.categories) { limit in
          Button { selected = limit } label: {
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(limit.name).font(.headline)
                Spacer()
                if let amount = limit.amount {
                  Amount(value: amount - limit.spent, size: 17)
                    .foregroundStyle(limit.spent > amount ? Color.red : Color.primary)
                } else { Text("Set limit").foregroundStyle(Color.ocean) }
              }
              if let amount = limit.amount {
                BudgetMeter(limit: limit, amount: amount)
              }
              Text(caption(limit)).font(.footnote).foregroundStyle(Color.muted)
            }.padding(.vertical, 4).contentShape(Rectangle())
          }.buttonStyle(Press())
        }
        if plan.categories.isEmpty { Text("Add a spending category to set a budget.") }
      }
    }.navigationTitle("Budgets")
      .sheet(item: $selected) { limit in
        LimitEditor(model: model, plan: plan, limit: limit)
      }
  }
  private func caption(_ limit: Plan.Limit) -> String {
    var value = money(limit.spent) + " spent"
    if let amount = limit.amount { value += " of " + money(amount) }
    if limit.override != nil { value += " · This month only" }
    return value
  }
}

private struct LimitEditor: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let model: PlanModel
  let plan: Plan
  var month: String { plan.month }
  let limit: Plan.Limit
  @State private var current = false
  @State private var amount = ""
  @State private var saving = false
  @State private var message: String?
  private var existing: Int? { current ? limit.override : limit.standard }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Applies to", selection: $current) {
            Text("Monthly default").tag(false)
            Text(month.day.label("MMMM") + " only").tag(true)
          }
          TextField("Limit in dollars", text: $amount).keyboardType(.decimalPad)
          if let cents = parseCents(amount), cents >= 0 {
            PlanImpact(plan: plan, limit: limit, amount: current ? cents : (limit.override ?? cents))
            if !current && limit.override != nil {
              Text("This month’s override keeps your daily amount unchanged.").font(.footnote)
            }
          }
          LabeledContent("Default", value: limit.standard.map { money($0) } ?? "None")
          LabeledContent(month.day.label("MMMM"), value: limit.override.map { money($0) } ?? "Uses default")
        } footer: {
          Text("A monthly override takes priority over the default. A limit of zero still tracks spending.")
        }
        if existing != nil {
          Button(current ? "Clear override" : "Clear default", role: .destructive) { save(nil) }
        }
        if let message { PlanWarning(text: message) }
      }.navigationTitle(limit.name).navigationBarTitleDisplayMode(.inline)
        .onAppear { current = limit.override != nil }
        .onChange(of: current, initial: true) { _, _ in amount = existing.map(decimalText) ?? "" }
        .disabled(saving)
        .toolbar {
          Close()
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              if let value = parseCents(amount) { save(value) }
            }.disabled(saving || (parseCents(amount) ?? -1) < 0)
          }
        }
    }
  }
  private func save(_ value: Int?) {
    saving = true
    Task {
      defer { saving = false }
      do {
        var body: [String: Any] = ["amount": NSNull()]
        if let value { body["amount"] = decimalText(value) }
        if current { body["month"] = month }
        try await store.client.write("budgets/\(limit.id)", "PUT", body)
        await model.refresh(store)
        await store.refresh()
        dismiss()
      } catch { message = error.localizedDescription }
    }
  }
}
