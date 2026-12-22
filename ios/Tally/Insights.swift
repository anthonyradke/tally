import SwiftUI

struct Highlights: Decodable {
  struct Item: Decodable {
    var name, category, cadence, next_expected, status, through, date: String?
    var account_id, entry_id, category_id, spent_so_far, usual_by_today, months_compared: Int?
    var hidden: Bool?
    var usual_amount, last_amount, amount, balance, ahead_by: Int?
    var description: String {
      if balance != nil { return "Owed to you" }
      if let ahead_by { return money(ahead_by) + " above usual" }
      if let usual_amount, let last_amount, last_amount > usual_amount {
        return "Up from " + money(usual_amount)
      }
      if let cadence { return cadence.capitalized }
      return "Unusually large charge"
    }
  }
  let recurring, notable, owes: [Item]
}

struct Insights: View {
  @Environment(Store.self) private var store
  @State private var flow = 0
  @State private var style = 0
  @State private var monthKey: String?
  @State private var categoryID: Int?
  @State private var highlights: Highlights?
  @Environment(\.dynamicTypeSize) private var textSize

  init(month: String? = nil) {
    _monthKey = State(initialValue: month)
  }

  var body: some View {
    let history = store.ledger.past
    let index = history.firstIndex { $0.month == monthKey } ?? (history.count - 1)
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        layout {
          Segments(["Spending", "Income"], $flow)
          Button { style = 1 - style } label: {
            Label(style == 0 ? "Trends" : "Mix", systemImage: style == 0 ? "chart.bar.fill" : "chart.pie.fill")
              .font(.subheadline.bold()).frame(minWidth: 96, minHeight: 44)
          }
        }
        if history.indices.contains(index) {
          report(history, index)
        } else {
          ContentUnavailableView("No tracked months", systemImage: "calendar")
        }
      }.padding(.horizontal, 16).padding(.vertical, 8)
    }.page("Insights")
      .onChange(of: flow) { _, _ in categoryID = nil }
      .onChange(of: monthKey) { _, _ in categoryID = nil }
      .task(id: store.revision) {
        highlights = nil
        let result = try? await store.client.get("insights/highlights", Highlights.self)
        if !Task.isCancelled { highlights = result }
      }
  }

  @ViewBuilder private func report(_ history: [Month], _ index: Int) -> some View {
    let ledger = store.ledger
    let month = history[index].month
    let current = month == Period.month.start(ledger.today.day).key
    let series = SpendingSeries(ledger, .month, month.day)
    let parts = flow == 0 ? series.items : ledger.amounts(series.range, flow: 1)
    let total = flow == 0 ? history[index].spent : history[index].money_in
    let gross = parts.reduce(0) { $0 + $1.gross }
    let active = parts.first { $0.id == categoryID }
    let days = InsightDay.days(series.days, in: ledger)
    VStack(alignment: .leading, spacing: 10) {
      StepperTitle(
        title: month.day.label("MMMM yyyy"), back: index > 0, next: index + 1 < history.count,
        today: current ? nil : { monthKey = nil }
      ) { n in
        if history.indices.contains(index + n) { monthKey = history[index + n].month }
      }
      if current { Text("Through " + ledger.today.day.label("MMM d")).font(.subheadline).foregroundStyle(Color.muted) }
      if ledger.daily != nil && !days.isEmpty {
        let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(alignment: .top))
        layout {
          ForEach([0, 1], id: \.self) { kind in
            InsightStat(days: days, flow: kind, detailed: ledger.daily_refunds != nil)
          }
        }.id(month)
      }
      if style == 0 {
        if ledger.daily != nil {
          Mix(parts: parts, total: gross, flow: flow, selected: $categoryID)
        } else {
          Text("Category breakdown unavailable").foregroundStyle(Color.muted)
        }
      } else {
        trends(history, index)
      }
      Divider()
      if ledger.daily == nil || days.isEmpty {
        LabeledContent(flow == 0 ? "Net spending" : "Net income") {
          Amount(value: total, size: 22)
        }.font(.headline)
      }
      if ledger.daily != nil {
        let average = Int((Double(total) / Double(max(1, series.days.count))).rounded())
        Text(money(average) + " per day").font(.subheadline.monospacedDigit())
        if !series.previousLabel.isEmpty {
          let baseline = flow == 0 ? series.comparison : series.priorIncome
          Text(money(total - baseline, plus: true) + " vs " + series.previousLabel)
            .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
        }
        if ledger.daily_refunds == nil {
          Text("Older history combines same-day refunds with purchases.").font(.caption).foregroundStyle(Color.muted)
        }
      }
      HStack {
        if let active, style == 0 {
          Button("Show total") { categoryID = nil }
          Spacer()
          NavigationLink("View " + active.category.name) {
            CategoryDetail(category: active.category, month: month)
          }
        } else {
          NavigationLink(flow == 0 ? "View spending" : "View deposits") {
            ReportDetail(range: series.range, flow: flow)
          }
        }
      }.font(.subheadline.bold()).frame(minHeight: 44)
      if let active, style == 0 {
        InsightQuestions(range: series.range, flow: flow, category: active.category.name)
      } else if style == 1 {
        InsightQuestions(range: series.range, flow: flow)
      }
    }.surface(16)
    if ledger.daily != nil, let last = days.last {
      let window = InsightDay.window(ending: last.date, in: ledger)
      InsightPulse(month: days, window: window, flow: flow)
        .id(month + ledger.start + last.id + String(flow))
    }
    VStack(alignment: .leading, spacing: 0) {
      if ledger.daily != nil {
        NavigationLink {
          InsightYear(month: month)
        } label: {
          explore("Spending by day · " + month.day.label("yyyy"), "circle.grid.3x3.fill")
        }
        Divider()
      }
      NavigationLink {
        InsightTransfers(month: month)
      } label: {
        explore("Transfer paths · " + month.day.label("MMM"), "arrow.left.arrow.right")
      }
    }.buttonStyle(Press()).surface(14)
    if flow == 1 { ReviewStatus(range: series.range, incomeOnly: true) }
    if current, flow == 0, let highlights {
      HighlightRows(highlights: highlights, today: ledger.today)
    }
    if ledger.daily != nil {
      Text("By Category").font(.title3.bold())
      if parts.isEmpty { Text("No transactions this month").foregroundStyle(Color.muted) }
      ForEach(parts) { part in
        CategoryLine(part: part, total: gross, month: month, mix: style == 0, selected: $categoryID)
        Divider()
      }
    }
  }

  private func explore(_ title: String, _ icon: String) -> some View {
    HStack {
      Image(systemName: icon).foregroundStyle(Color.ocean).frame(width: 24)
      Text(title).font(.subheadline.bold())
      Spacer()
      Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.muted)
    }.frame(minHeight: 48).contentShape(Rectangle())
  }

  @ViewBuilder private func trends(_ history: [Month], _ index: Int) -> some View {
    // Keep the six visible bars fixed while inspecting a page.
    let end = history.count - ((history.count - 1 - index) / 6) * 6
    let months = Array(history.prefix(end).suffix(6))
    let binding = Binding<Int?>(
      get: { index - (end - months.count) },
      set: { if let i = $0, months.indices.contains(i) { monthKey = months[i].month } })
    MonthlyBars(months: months, flow: flow, selected: binding)
  }
}

private struct MonthlyBars: View {
  @Environment(Store.self) private var store
  let months: [Month]
  let flow: Int
  var category: Category?
  @Binding var selected: Int?

  var body: some View {
    let ledger = store.ledger
    let current = Period.month.start(ledger.today.day).key
    let values = ledger.trends(months, flow: flow, category: category?.id)
    let finished = months.indices.filter { months[$0].month < current && months[$0].month >= ledger.start }
    let mean = finished.isEmpty ? nil : finished.map { values[$0] }.mean
    let metric = category?.name ?? (flow == 0 ? "Net spending" : "Net income")
    let stride = max(1, (months.count + 5) / 6)
    let names = months.map { $0.month.day.label("MMMM yyyy") + ($0.month == current ? ", so far" : "") }
    let labels = months.indices.map { i -> String in
      guard i % stride == 0 else { return "" }
      return months[i].month.day.label(months.count > 12 ? "MMM yy" : "MMM")
    }
    Plot(values: values, labels: labels, columns: true, selected: $selected,
         metric: metric, pointLabels: names, reference: mean)
      .frame(height: 168)
    if let mean {
      Text("Average · \(money(mean)) across \(finished.count) completed \(finished.count == 1 ? "month" : "months")")
        .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
    }
    if months.last?.month == current {
      Text(current.day.label("MMMM") + " includes entries through " + ledger.today.day.label("MMM d") + ".")
        .font(.caption).foregroundStyle(Color.muted)
    }
  }
}

private struct Mix: View {
  let parts: [CategoryAmounts]
  let total: Int
  let flow: Int
  @Binding var selected: Int?
  @Environment(\.dynamicTypeSize) private var textSize
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let positive = parts.filter { $0.gross > 0 }
    let active = positive.first { $0.id == selected }
    let noun = flow == 0 ? "purchases" : "deposits"
    if let lead = active ?? positive.first {
      Text(lead.category.name + " accounts for " + lead.share(of: total) + " of " + noun + ".")
        .font(.title3.bold())
      let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
      layout {
        Ring(parts: positive, total: total, selected: $selected)
          .frame(width: 148, height: 148)
        VStack(spacing: 0) {
          ForEach(positive.prefix(3)) { part in
            Button { selected = selected == part.id ? nil : part.id } label: {
              HStack(spacing: 6) {
                Image(systemName: selected == part.id ? "checkmark.circle.fill" : "circle.fill")
                  .font(.caption).foregroundStyle(part.category.chartColor(scheme))
                Text(part.category.name).font(.subheadline.weight(.medium))
                Spacer(minLength: 2)
                Text(part.share(of: total)).font(.caption.bold().monospacedDigit())
              }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(Press()).accessibilityAddTraits(selected == part.id ? .isSelected : [])
          }
        }
      }
      LabeledContent(active?.category.name ?? (flow == 0 ? "Purchases" : "Deposits")) {
        Amount(value: active?.gross ?? total, size: 18)
      }
    } else {
      Text("No " + noun + " this month").font(.headline)
    }
  }
}

private struct Ring: View {
  let parts: [CategoryAmounts]
  let total: Int
  @Binding var selected: Int?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { proxy in
      let radius = min(proxy.size.width, proxy.size.height) / 2
      let active = parts.first { $0.id == selected }
      ZStack {
        ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
          let start = Double(parts.prefix(index).reduce(0) { $0 + $1.gross }) / Double(total)
          let length = Double(part.gross) / Double(total)
          let gap = parts.count == 1 ? 0 : min(0.003, length / 6)
          Circle().trim(from: start + gap, to: start + length - gap)
            .stroke(part.category.chartColor(scheme), lineWidth: part.id == selected ? 28 : 20)
            .rotationEffect(.degrees(-90)).padding(15)
            .opacity(active == nil || selected == part.id ? 1 : 0.46)
        }
        if let active {
          Text(active.share(of: total)).font(.title3.bold().monospacedDigit())
        } else {
          VStack(spacing: 1) {
            Text("\(parts.count)").font(.title2.bold().monospacedDigit())
            Text(parts.count == 1 ? "category" : "categories").font(.caption2)
          }.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
      }.contentShape(Circle())
        .onTapGesture { point in
          let dx = point.x - radius, dy = point.y - radius
          let distance = hypot(dx, dy)
          if distance < radius - 29 { selected = nil; return }
          let fraction = (atan2(dy, dx) / (2 * .pi) + 1.25).truncatingRemainder(dividingBy: 1)
          var sum = 0
          for part in parts {
            sum += part.gross
            if fraction < Double(sum) / Double(total) {
              let halfWidth: CGFloat = part.id == selected ? 14 : 10
              guard abs(distance - (radius - 15)) <= halfWidth else { return }
              selected = selected == part.id ? nil : part.id
              return
            }
          }
        }
        .accessibilityRepresentation {
          ForEach(parts) { part in
            Button(part.category.name + ", " + part.share(of: total) + ", " + money(part.gross)) {
              selected = selected == part.id ? nil : part.id
            }.accessibilityAddTraits(selected == part.id ? .isSelected : [])
          }
        }
    }.sensoryFeedback(.selection, trigger: selected)
  }
}

private struct CategoryLine: View {
  let part: CategoryAmounts
  let total: Int
  let month: String
  let mix: Bool
  @Binding var selected: Int?
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let active = mix && part.id == selected
    let selectable = mix && part.gross > 0
    HStack {
      let label = HStack(spacing: 12) {
          Badge(category: part.category, size: 36)
          VStack(alignment: .leading, spacing: 4) {
            let layout = typeSize.isAccessibilitySize
              ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
              Text(part.category.name).font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
              Amount(value: part.net, size: 17)
            }
            if part.gross > 0 {
              Text(part.share(of: total) + (part.category.flow == 0 ? " of purchases" : " of deposits"))
                .font(.caption).foregroundStyle(Color.muted)
            }
            if part.refunds > 0 {
              Text(money(part.refunds) + (part.category.flow == 0 ? " refunded" : " reversed"))
                .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
            }
          }
          if active { Image(systemName: "checkmark").foregroundStyle(Color.ocean) }
      }.frame(minHeight: 48).contentShape(Rectangle())
      if selectable {
        Button { selected = active ? nil : part.id } label: { label }
          .buttonStyle(Press()).accessibilityAddTraits(active ? .isSelected : [])
          .accessibilityHint("Highlight this category in the chart")
        NavigationLink {
          CategoryDetail(category: part.category, month: month)
        } label: {
          Image(systemName: "list.bullet").frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("View " + part.category.name + " transactions")
      } else {
        NavigationLink {
          CategoryDetail(category: part.category, month: month)
        } label: {
          label
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.muted)
        }.buttonStyle(Press())
      }
    }
  }
}

struct CategoryDetail: View {
  @Environment(Store.self) private var store
  let category: Category
  let month: String?
  @State private var span = 0
  @State private var focus: String?

  init(category: Category, month: String? = nil) {
    self.category = category
    self.month = month
    _focus = State(initialValue: month)
  }

  var body: some View {
    let ledger = store.ledger
    let history = ledger.past
    let end = history.firstIndex { $0.month == month } ?? history.count - 1
    let length = [6, 12, history.count][span]
    let upper = span == 2 ? history.count : min(history.count, max(length, end + 1))
    let months = Array(history.prefix(upper).suffix(length))
    let selected = months.firstIndex { $0.month == focus }
    let scope = selected.map { [months[$0]] } ?? months
    let total = ledger.trends(scope, flow: category.flow, category: category.id).reduce(0, +)
    List {
      if let first = scope.first, let last = scope.last {
        let lower = max(ledger.start, first.month)
        let upperDay = min(ledger.today, last.month.day.adding(.month, 1).adding(.day, -1).key)
        let dates = min(lower, upperDay)...upperDay
        VStack(alignment: .leading, spacing: 10) {
          Segments(["6M", "Year", "All"], $span)
          Text(reportDates(dates)).font(.headline)
          Amount(value: total, size: 38)
          MonthlyBars(months: months, flow: category.flow, category: category, selected: Binding(
            get: { selected },
            set: { i in
              if let i, months.indices.contains(i) { focus = months[i].month }
            }))
          if selected != nil {
            Button("Show full range") { focus = nil }.buttonStyle(.borderless).frame(minHeight: 44)
            InsightQuestions(range: dates, flow: category.flow, category: category.name)
          } else if let month {
            Button("Return to " + month.day.label("MMMM yyyy")) { focus = month }
              .buttonStyle(.borderless).frame(minHeight: 44)
          }
        }.padding(.vertical).cleanRow()
        ReportRows(range: dates, flow: category.flow, category: category)
          .id(dates)
      } else {
        Text("No tracked months")
      }
    }.listStyle(.plain).screen().navigationTitle(category.name)
      .onChange(of: span) { _, _ in
        if !months.contains(where: { $0.month == focus }) { focus = month }
      }
  }
}

struct ReportDetail: View {
  @Environment(Store.self) private var store
  let range: ClosedRange<String>
  let flow: Int
  var category: Category?

  var body: some View {
    let items = store.ledger.amounts(range, flow: flow).filter { category == nil || $0.id == category?.id }
    let total = items.reduce(0) { $0 + $1.net }
    let credits = items.reduce(0) { $0 + $1.refunds }
    List {
      VStack(alignment: .leading, spacing: 8) {
        Text(reportDates(range)).font(.headline)
        if store.ledger.daily != nil {
          Amount(value: total, size: 38)
          if credits > 0 {
            Text(money(total + credits) + (flow == 0 ? " purchases − " : " deposits − ") + money(credits)
              + (flow == 0 ? " refunds" : " reversals")).font(.subheadline.monospacedDigit())
          }
        }
        if flow == 1 && category == nil { ReviewStatus(range: range, incomeOnly: true) }
        InsightQuestions(range: range, flow: flow, category: category?.name)
      }.padding(.vertical).cleanRow()
      ReportRows(range: range, flow: flow, category: category)
    }.listStyle(.plain).screen()
      .navigationTitle(category?.name ?? (flow == 0 ? "Net Spending" : "Income"))
  }
}

struct ReportRows: View {
  @Environment(Store.self) private var store
  let range: ClosedRange<String>
  let flow: Int?
  let category: Category?
  @State private var page: Page?
  @State private var failed = false
  @State private var loading = false
  @State private var request = 0
  @State private var loadedRevision: Int?

  private var snapshot: [Entry] {
    store.posted.filter { entry in
      range.contains(entry.date) && (flow == nil || store.ledger.category(entry.category_id)?.flow == flow)
        && (category == nil || category?.id == entry.category_id)
    }
  }

  var body: some View {
    let rows = page?.items ?? snapshot
    Section {
      if failed {
        Button { request += 1 } label: {
          Label(page == nil ? "Saved entries may be incomplete. Retry" : "More entries unavailable. Retry",
                systemImage: "arrow.clockwise")
        }
      } else if page == nil {
        Text("Checking saved entries against full history…").font(.footnote).foregroundStyle(Color.muted)
      } else if rows.isEmpty {
        Text("No entries in this period").foregroundStyle(Color.muted)
      }
      ForEach(rows) { entry in EntryLink(entry: entry, showDate: true).cleanRow() }
      if let page, rows.count < page.total, !failed {
        Button("Load more · \(rows.count) of \(page.total)") { request += 1 }.disabled(loading)
      }
      if loading { ProgressView().frame(maxWidth: .infinity) }
    } header: {
      Text("Transactions")
    }
    .onChange(of: store.entries) { _, _ in page = nil }
    .task(id: [request, store.revision]) {
      if loadedRevision != store.revision { page = nil }
      loadedRevision = store.revision
      loading = true
      failed = false
      let offset = page?.items.count ?? 0
      var query = ["start": range.lowerBound, "end": range.upperBound, "limit": "100", "offset": String(offset)]
      if let category { query["category"] = String(category.id) }
      else if let flow { query["type"] = flow == 0 ? "Spending" : "Money in" }
      do {
        let next = try await store.client.get("transactions", Page.self, query: query)
        guard !Task.isCancelled else { return }
        var items = page?.items ?? []
        let ids = Set(items.map(\.id))
        if next.items.contains(where: { ids.contains($0.id) }) || (next.items.isEmpty && offset < next.total) {
          page = nil
          failed = true
        } else {
          items += next.items
          page = Page(items: items, total: next.total)
        }
      } catch {
        if Task.isCancelled { return }
        failed = true
      }
      loading = false
    }
  }

}

struct HighlightRows: View {
  let highlights: Highlights
  let today: String
  @Environment(Store.self) var store
  @State private var expanded = false
  @State private var person: Int?
  var body: some View {
    let bills = highlights.recurring.filter { ($0.next_expected ?? "") >= today }
      .sorted { ($0.next_expected ?? "") < ($1.next_expected ?? "") }
    let owed = highlights.owes.filter { $0.hidden != true && ($0.balance ?? 0) > 0 }
    let month = Period.month.start(today.day).key
    let items = highlights.notable.filter { ($0.through ?? $0.date ?? today) >= month } + owed + bills
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 13) {
        HStack {
          Label("Highlights", systemImage: "lightbulb.fill").font(.headline)
          Spacer()
          if items.count > 2 {
            Button(expanded ? "Less" : "All \(items.count)") { expanded.toggle() }.font(
              .subheadline)
          }
        }
        ForEach(Array(items.prefix(expanded ? items.count : 2).enumerated()), id: \.offset) {
          _, item in
          let category = store.ledger.category(item.category_id)
            ?? store.ledger.categories.first { $0.name == item.category && $0.flow == 0 }
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(item.name ?? item.category ?? "Spending").font(.subheadline.bold())
              Spacer()
              if let amount = item.amount ?? item.balance ?? item.last_amount {
                Amount(value: amount, size: 16)
              }
              if item.balance != nil, let id = item.account_id {
                Button("Split") { person = id }.font(.caption.bold()).buttonStyle(.bordered)
              }
            }
            Text(item.description).font(.subheadline.monospacedDigit())
            if let through = item.through {
              Text("Through " + through.day.label("MMM d") + (item.months_compared.map { " · Compared with \($0) months" } ?? ""))
                .font(.caption).foregroundStyle(Color.muted)
              if let actual = item.spent_so_far, let usual = item.usual_by_today {
                Text(money(actual) + " spent · " + money(usual) + " usual")
                  .font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
              }
            }
            if let date = item.next_expected {
              Text("Expected " + date.day.label("MMM d, yyyy")).font(.caption).foregroundStyle(Color.muted)
            }
            if let id = item.entry_id, let entry = store.posted.first(where: { $0.id == id }) {
              Button("View charge · " + entry.date.day.label("MMM d")) { store.panel = .detail(entry) }
                .font(.subheadline).frame(minHeight: 44)
            } else if let category, item.ahead_by != nil || item.entry_id != nil {
              NavigationLink("View purchases") { CategoryDetail(category: category, month: month) }
                .font(.subheadline).frame(minHeight: 44)
            }
          }
        }
      }.surface(16, radius: 22)
        .sheet(isPresented: Binding(get: { person != nil }, set: { if !$0 { person = nil } })) {
          NavigationStack {
            List(
              store.posted.filter {
                store.ledger.category($0.category_id)?.flow == 0 && $0.amount > 1
                  && $0.split_group == nil
              }
            ) { entry in
              NavigationLink {
                SplitMergeView(entry: entry, initial: person)
              } label: {
                EntryRow(entry: entry)
              }
            }.navigationTitle("Choose a Purchase").toolbar { Close() }
          }.feedback()
        }
    }
  }
}
