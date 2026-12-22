import SwiftUI

struct CategoryAmounts: Identifiable {
  let category: Category
  let net: Int
  let refunds: Int
  var gross: Int { net + refunds }
  var id: Int { category.id }
  var segments: [Share] {
    [gross, -refunds].filter { $0 != 0 }.map { Share(category: category, value: $0) }
  }
  func share(of total: Int) -> String {
    (Double(gross) / Double(max(1, total))).formatted(.percent.precision(.fractionLength(0)))
  }
}

extension Ledger {
  /// The daily net alone cannot separate a purchase and a return on the same day.
  func amounts(_ range: ClosedRange<String>, flow: Int) -> [CategoryAmounts] {
    var net: [String: Int] = [:], credits: [String: Int] = [:]
    for (date, values) in daily ?? [:] where range.contains(date) {
      for (id, value) in values {
        net[id, default: 0] += value
        credits[id, default: 0] += daily_refunds?[date]?[id] ?? max(0, -value)
      }
    }
    return categories.filter { $0.flow == flow }.compactMap { category -> CategoryAmounts? in
      let key = String(category.id)
      let item = CategoryAmounts(category: category, net: net[key] ?? 0, refunds: credits[key] ?? 0)
      return item.gross > 0 || item.refunds > 0 ? item : nil
    }.sorted { ($0.gross, $0.net, $0.id) > ($1.gross, $1.net, $1.id) }
  }
}

func reportDates(_ range: ClosedRange<String>) -> String {
  let a = range.lowerBound.day, b = range.upperBound.day
  if range.lowerBound == range.upperBound { return a.label("MMM d, yyyy") }
  let first = a.label(a.label("yyyy") == b.label("yyyy") ? "MMM d" : "MMM d, yyyy")
  return first + "–" + b.label(a.label("yyyyMM") == b.label("yyyyMM") ? "d, yyyy" : "MMM d, yyyy")
}

struct SpendingSeries {
  let period: Period
  let start: Date
  let days: [Date]
  var previous: [Int] = []
  var values: [Int]
  var labels: [String] = []
  var points: [String] = []
  var stacks: [[Share]] = []
  var firstIndex = 0
  let total: Int
  let income: Int
  let comparison: Int
  let priorIncome: Int
  let previousLabel: String
  let range: ClosedRange<String>
  let items: [CategoryAmounts]
  var refunds: Int { items.reduce(0) { $0 + $1.refunds } }
  var priorName: String { start.adding(.month, -1).label("MMM") }

  init(_ ledger: Ledger, _ period: Period, _ anchor: Date) {
    self.period = period
    let first = period.start(anchor)
    let before = first.adding(period.unit, -1)
    start = first
    let all = period.days(first)
    let active = all.filter { $0.key <= ledger.today }
    let lower = max(ledger.start, first.key)
    let upper = active.last?.key ?? first.key
    let dates = min(lower, upper)...upper
    range = dates
    let tracked = active.filter { dates.contains($0.key) && $0.key >= ledger.start }
    days = tracked
    items = ledger.amounts(dates, flow: 0)
    let prior = period.days(before)
    let p = ledger.values(prior)
    let v = Array(repeating: 0, count: active.count - tracked.count) + ledger.values(tracked)
    total = v.reduce(0, +)
    income = ledger.values(tracked, flow: 1).reduce(0, +)
    // Compare full periods at close. Match the calendar date across leap years.
    let complete = active.count == all.count
    let last = active.last ?? first
    let cutoff = complete ? prior.last ?? before : last.adding(period.unit, -1)
    let matched = prior.prefix { $0 <= cutoff }
    comparison = p.prefix(matched.count).reduce(0, +)
    priorIncome = ledger.values(Array(matched), flow: 1).reduce(0, +)
    let comparable = before.key >= ledger.start && !tracked.isEmpty
    previousLabel = comparable ? reportDates(before.key...max(before.key, cutoff.key)) : ""
    values = v
    firstIndex = active.count - tracked.count
    switch period {
    case .month:
      values = v.cumulative
      previous = comparable ? p.cumulative : []
      let length = max(all.count, previous.count)
      labels = (1...length).map { [1, 7, 14, 21, length].contains($0) ? String($0) : "" }
      points = active.map { "Through " + $0.label("MMMM d, yyyy") }
    case .week:
      labels = all.map { $0.label("EEE") }
      points = active.map { $0.label("EEEE, MMM d, yyyy") }
      stacks = active.map { ledger.amounts($0.key...$0.key, flow: 0).flatMap(\.segments) }
    case .year:
      let months = (0..<12).map { first.adding(.month, $0) }
      labels = months.map { $0.label("MMMMM") }
      points = months.map { $0.label("MMMM yyyy") }
      values = Array(repeating: 0, count: Date.gregorian.component(.month, from: last))
      firstIndex = tracked.first.map { Date.gregorian.component(.month, from: $0) - 1 } ?? values.count
      for (day, amount) in zip(active, v) where day.key >= ledger.start {
        values[Date.gregorian.component(.month, from: day) - 1] += amount
      }
    case .day:
      stacks = items.map(\.segments)
      values = items.map(\.net)
      points = items.map { $0.category.name }
      labels = items.count > 6 ? items.indices.map { String($0 + 1) } : points
    }
  }

  func caption(_ selection: Int?) -> String {
    if let i = selection, values.indices.contains(i), points.indices.contains(i), i >= firstIndex {
      var result = points[i] + "  ·  " + money(values[i])
      if stacks.indices.contains(i) {
        let returns = stacks[i].reduce(0) { $0 - min(0, $1.value) }
        if returns > 0 {
          result += "\n" + money(values[i] + returns) + " purchases − " + money(returns) + " refunds"
        }
      }
      if previous.indices.contains(i) {
        result += "  ·  " + priorName + " \(i + 1)  " + money(previous[i])
      }
      return result
    }
    if days.isEmpty { return "Outside tracked history" }
    if range.lowerBound > start.key { return "Tracking began " + range.lowerBound.day.label("MMM d, yyyy") }
    if previousLabel.isEmpty { return "First tracked period" }
    if comparison == total { return "Same as " + previousLabel }
    return money(abs(total - comparison)) + (total > comparison ? " more than " : " less than ") + previousLabel
  }
}

struct Summary: View {
  @Environment(Store.self) var store
  @AppStorage("latestCount") private var latestCount = 6
  @AppStorage("startPeriod") private var startPeriod = 2
  @State private var period = (UserDefaults.standard.object(forKey: "startPeriod") as? Int) ?? 2
  @State private var anchor: Date?
  @State private var pin: Int?
  @State private var story = false
  @State private var explore = false
  @AppStorage("ticker") private var ticker = false

  private var date: Date {
    let ledger = store.ledger
    return min(ledger.today, max(ledger.start, anchor?.key ?? ledger.today)).day
  }
  private func move(to target: Date) {
    let ledger = store.ledger
    let key = min(ledger.today, max(ledger.start, target.key))
    anchor = key == ledger.today ? nil : key.day
    pin = nil
  }

  var body: some View {
    let ledger = store.ledger
    let periodKind = Period(rawValue: period) ?? .month
    let series = SpendingSeries(ledger, periodKind, date)
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Segments(["Day", "Week", "Month", "Year"], $period)
        VStack(alignment: .leading, spacing: 5) {
          StepperTitle(
            title: title(series), back: series.start.key > ledger.start,
            next: series.start.adding(periodKind.unit, 1).key <= ledger.today,
            today: date.key == ledger.today ? nil : { move(to: ledger.today.day) }
          ) { n in
            move(to: date.adding(periodKind.unit, n))
          }
          if ledger.daily != nil && !series.days.isEmpty {
            hero(series)
            Divider().padding(.vertical, 4)
            CashFlow(series: series)
          } else {
            Label("Spending history unavailable", systemImage: "chart.xyaxis.line")
              .foregroundStyle(Color.muted).padding(.vertical)
          }
        }.surface(15, radius: 26)
          .modifier(SpringArrival(trigger: title(series)))
        ReviewStatus(range: series.range)
        if series.range.contains(ledger.today) {
          PlanningPreview()
          if ticker { Ticker() }
          if latestCount > 0 {
            HStack {
              Text("Latest Activity").font(.title3.bold())
              Spacer()
              Button("All Activity") { store.tab = 1 }.font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
            }
            VStack(spacing: 0) {
              ForEach(store.posted.prefix(latestCount)) { entry in
                EntryLink(entry: entry)
                Divider().padding(.leading, 54)
              }
              if store.posted.isEmpty { Text("No transactions yet").foregroundStyle(Color.muted) }
            }
          }
        } else {
          NavigationLink {
            List { ReportRows(range: series.range, flow: nil, category: nil) }
              .listStyle(.plain).screen().navigationTitle(reportDates(series.range))
          } label: {
            Label("Activity · " + reportDates(series.range), systemImage: "list.bullet")
              .font(.subheadline.bold()).frame(minHeight: 44)
          }
        }
      }.padding(.horizontal, 16).padding(.vertical, 8)
    }.refreshable { await store.refreshWithStatus() }.page("Summary")
      .onChange(of: startPeriod) { _, p in period = p; anchor = nil }
      .onChange(of: period) { _, _ in pin = nil }
      .onChange(of: store.revision) { _, _ in pin = nil }
      .overlay(alignment: .top) { SyncPill() }
      .fullScreenCover(isPresented: $story) {
        Story(date: date) { explore = true }.privacyCover()
      }
      .navigationDestination(isPresented: $explore) { Insights(month: series.start.key) }
  }

  private func title(_ series: SpendingSeries) -> String {
    switch series.period {
    case .day: return date.label("EEE, MMM d, yyyy")
    case .week: return reportDates(series.start.key...series.start.adding(.day, 6).key)
    case .month, .year: return series.period.title(date)
    }
  }

  @ViewBuilder private func hero(_ series: SpendingSeries) -> some View {
    let isMonth = series.period == .month
    Text("Net spending").font(.subheadline.weight(.medium)).foregroundStyle(Color.muted)
    HStack {
      Amount(value: series.total, size: 46).layoutPriority(1)
      Spacer(minLength: 4)
      if isMonth {
        Button { story = true } label: {
          Image(systemName: "play.circle.fill").font(.title).frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }.accessibilityLabel("Watch " + series.start.label("MMMM"))
          .accessibilityHint("Play the monthly story")
      }
    }
    Text(series.caption(nil)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
    if series.refunds > 0 {
      Text("\(money(series.total + series.refunds)) purchases − \(money(series.refunds)) refunds")
        .font(.footnote.monospacedDigit())
    }
    if store.ledger.daily_refunds == nil {
      Text("Older history combines same-day refunds with purchases.")
        .font(.caption).foregroundStyle(Color.muted)
    }
    Plot(
      values: series.values, previous: series.previous, labels: series.labels,
      columns: !isMonth, stacks: series.stacks, selected: $pin,
      metric: isMonth ? "Cumulative net spending" : "Net spending",
      pointLabels: series.points, firstIndex: series.firstIndex, priorLabel: series.priorName, illuminated: true
    ).frame(height: 148).padding(.top, 4)
      .overlay {
        if series.values.isEmpty { Text("No spending").foregroundStyle(Color.muted) }
      }
    if let i = pin, series.values.indices.contains(i), i >= series.firstIndex {
      Text(series.caption(i)).font(.subheadline.bold().monospacedDigit())
      HStack {
        Button("Show total") { pin = nil }
        Spacer()
        drill(series, i)
      }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
    } else if isMonth {
      TraceLegend(series: series)
    } else if !series.values.isEmpty {
      Text(series.period == .day || series.period == .week
           ? "Select a bar for details. Refunds fall below zero." : "Select a month to explore.")
        .font(.caption).foregroundStyle(Color.muted)
    }
  }

  @ViewBuilder private func drill(_ series: SpendingSeries, _ i: Int) -> some View {
    switch series.period {
    case .year, .week:
      let month = series.period == .year
      let target = series.start.adding(month ? .month : .day, i)
      Button("Open " + target.label(month ? "MMMM" : "MMM d")) {
        move(to: target)
        period = (month ? Period.month : Period.day).rawValue
      }
    case .day, .month:
      let end = series.start.adding(.day, i).key
      let category = series.period == .day ? series.items[i].category : nil
      NavigationLink("View entries") {
        ReportDetail(range: series.range.lowerBound...(category == nil ? end : series.range.upperBound),
                     flow: 0, category: category)
      }
    }
  }
}

private struct TraceLegend: View {
  let series: SpendingSeries
  var body: some View {
    let day = series.range.upperBound.day
    HStack {
      Capsule().fill(.tint).frame(width: 16, height: 3)
      Text("Through " + day.label("MMM d"))
      Spacer()
      if let previous = series.previous.last {
        Text(series.priorName + " close  " + money(previous))
          .padding(.leading, 22)
          .overlay(alignment: .leading) {
            Path { p in
              p.move(to: .init(x: 0, y: 0))
              p.addLine(to: .init(x: 16, y: 0))
            }.stroke(style: StrokeStyle(lineWidth: 2, dash: [4, 3])).frame(width: 16, height: 1)
          }
      }
    }.font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
  }
}

struct ReviewStatus: View {
  @Environment(Store.self) private var store
  let range: ClosedRange<String>
  var incomeOnly = false

  var body: some View {
    let waiting = store.inbox.filter { $0.pending != true && range.contains($0.date) }
    let credits = waiting.filter { $0.amount < 0 && store.ledger.category($0.guess?.category_id)?.flow != 2 }
    let ids = Set(credits.map(\.id))
    let others = waiting.filter { !ids.contains($0.id) }
    VStack(alignment: .leading, spacing: 0) {
      if let error = store.reviewError {
        Button { store.panel = .check } label: {
          Label(error, systemImage: "exclamationmark.triangle").frame(minHeight: 44)
        }
      } else if store.reviewLoaded && (store.banks.waiting ?? 0) > store.inbox.count {
        Button("Some reviews are unavailable. Open Check-In") { store.panel = .check }
          .frame(minHeight: 44)
      } else if store.reviewLoaded {
        if !credits.isEmpty {
          let value = credits.reduce(0) { $0 - $1.amount }
          let income = credits.allSatisfy { store.ledger.category($0.guess?.category_id)?.flow == 1 }
          let noun = (income ? "deposit" : "credit") + (credits.count == 1 ? "" : "s")
          link(credits, "\(credits.count) \(noun) to review · \(money(value))", "arrow.down.left.circle")
        }
        if !incomeOnly {
          if !others.isEmpty {
            let suffix = credits.isEmpty ? " to review" : " more to review"
            link(others, String(others.count) + suffix, "tray.full")
          }
          if store.reviewCount > waiting.count {
            Button { store.panel = .check } label: {
              Label("All bank reviews (\(store.reviewCount))", systemImage: "tray")
                .frame(minHeight: 44)
            }
          } else if store.reviewCount == 0, !store.recent.isEmpty, range.contains(store.ledger.today) {
            Button { store.panel = .check } label: {
              Label("Recently added (\(store.recent.count))", systemImage: "checkmark.circle")
                .frame(minHeight: 44)
            }
          }
        }
      }
    }.font(.subheadline.weight(.semibold)).accessibilityIdentifier("checkIn")
  }

  private func link(_ rows: [BankRow], _ title: String, _ symbol: String) -> some View {
    NavigationLink {
      CheckIn(rowIDs: Set(rows.map(\.id)))
    } label: {
      HStack {
        Image(systemName: symbol)
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
          Text("Posted " + reportDates(range) + " · Excluded from totals")
            .font(.caption).foregroundStyle(Color.muted)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption.bold())
      }.frame(minHeight: 44).contentShape(Rectangle())
    }
  }
}

struct CashFlow: View {
  let series: SpendingSeries
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var expanded = false

  var body: some View {
    let result = series.income - series.total
    let label = result < 0 ? "Shortfall" : result == 0 ? "Even" : "Left over"
    let stack = typeSize >= .xxLarge || [result, series.income, series.total].contains { money($0).count > 9 }
    let layout = stack
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
    VStack(alignment: .leading, spacing: 4) {
      layout {
        NavigationLink { ReportDetail(range: series.range, flow: 1) } label: {
          term("Income", series.income, stacked: stack)
        }
        if !stack { Text("−").foregroundStyle(Color.muted).accessibilityHidden(true) }
        NavigationLink { ReportDetail(range: series.range, flow: 0) } label: {
          term("Net spent", series.total, stacked: stack)
        }
        if !stack { Text("=").foregroundStyle(Color.muted).accessibilityHidden(true) }
        Button { expanded.toggle() } label: {
          term(label, result, result < 0 ? Color.adaptive(0xAB3430, 0xFFA58E) : .gain, stacked: stack)
        }.accessibilityHint("How this is calculated")
      }.buttonStyle(Press())
      if expanded {
        Text("Income minus net spending. Loan payments, savings and transfers are excluded.")
          .font(.footnote).foregroundStyle(Color.muted).padding(.vertical, 6)
      }
    }
  }

  private func term(_ title: String, _ value: Int, _ color: Color = .primary, stacked: Bool) -> some View {
    let layout = stacked
      ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
    return layout {
      Text(title).font(.caption.weight(.medium)).foregroundStyle(Color.muted)
      if stacked { Spacer(minLength: 4) }
      Amount(value: value, size: 17).foregroundStyle(color)
    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}

private struct StoryProgress: View {
  let slide: Int
  let playing: Bool
  let advance: () -> Void
  @State private var ticks = 0
  var body: some View {
    HStack {
      ForEach(0..<4, id: \.self) { i in
        ProgressView(value: i < slide || slide == 3 ? 1 : i == slide ? max(0.08, Double(ticks) / 80) : 0)
      }
    }.accessibilityHidden(true)
      .task(id: playing) {
        guard playing else { return }
        while ticks < 80 {
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
          ticks += 1
        }
        advance()
      }
  }
}

struct Story: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.scenePhase) private var phase
  @GestureState private var held = false
  @State private var slide = 0
  @State private var paused = false
  var date: Date
  var explore: (() -> Void)?

  var body: some View {
    let month = SpendingSeries(store.ledger, .month, date)
    let manual = reduce || voiceOver
    let playing = !manual && !paused && !held && phase == .active && slide < 3
    VStack(spacing: 12) {
      StoryProgress(slide: slide, playing: playing) {
        if slide < 3 { slide += 1 } else { paused = true }
      }.id(slide)
      HStack {
        VStack(alignment: .leading) {
          Text(date.label("MMMM yyyy")).font(.headline)
          Text("Chapter \(slide + 1) of 4").font(.subheadline.monospacedDigit())
        }.accessibilityElement(children: .combine)
        Spacer()
        if !manual && slide < 3 {
          Button(paused ? "Play" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
            paused.toggle()
          }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }
        Button("Close", systemImage: "xmark") { dismiss() }
          .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          MilestoneBadgeStack(symbol: ["banknote.fill", "cart.fill",
            month.items.first?.category.symbol ?? "tag.fill", "equal"][slide],
            celebrate: slide == 3 && month.income > month.total)
          chapter(month)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom)
      }.id(slide)
        .simultaneousGesture(LongPressGesture(minimumDuration: 60, maximumDistance: 500)
          .updating($held) { value, state, _ in state = value })
      HStack {
        Button("Previous") { slide = max(0, slide - 1) }.disabled(slide == 0)
        Spacer()
        if slide == 3 {
          Button("Explore " + date.label("MMMM")) {
            dismiss()
            explore?()
          }
        } else {
          Button("Next") { slide = min(3, slide + 1) }
        }
      }.font(.headline).buttonStyle(.bordered)
    }.padding(.horizontal, 22).padding(.vertical, 12)
      .background(MilestoneBadgeStack.backdrop).environment(\.colorScheme, .dark).tint(Color.gain)
  }

  @ViewBuilder private func chapter(_ m: SpendingSeries) -> some View {
    switch slide {
    case 0:
      Text("Income").font(.largeTitle.bold())
      Amount(value: m.income, size: 56)
      comparison(m.income, m.priorIncome, m.previousLabel)
      let income = store.ledger.values(m.days, flow: 1)
      Text("Income by day").font(.headline)
      Plot(values: income, labels: m.labels, columns: true, selected: .constant(nil),
           metric: "Income", interactive: false).frame(height: 134)
      if let i = income.indices.max(by: { income[$0] < income[$1] }), income[i] > 0 {
        Text("Highest day · " + m.days[i].label("MMM d") + " · " + money(income[i]))
      }
    case 1:
      Text(m.total < 0 ? "Refunds exceeded purchases by" : "Net spending").font(.largeTitle.bold())
      Amount(value: abs(m.total), size: 56)
      Text(m.caption(nil)).foregroundStyle(Color.muted)
      Plot(values: m.values, previous: m.previous, labels: m.labels, selected: .constant(nil),
           firstIndex: m.firstIndex, interactive: false).frame(height: 154)
      TraceLegend(series: m)
      if m.refunds > 0 {
        Text("\(money(m.total + m.refunds)) in purchases less \(money(m.refunds)) in refunds")
      }
    case 2:
      if let top = m.items.first, top.gross > 0 {
        let total = m.total + m.refunds
        Text(top.category.name).font(.largeTitle.bold())
        Amount(value: top.gross, size: 56)
        Text(top.share(of: total) + " of purchases").font(.headline)
        ProgressView(value: Double(top.gross), total: Double(total))
        if top.refunds > 0 {
          Text("\(money(top.refunds)) refunded · \(money(top.net)) net")
        }
        let purchases = store.posted.filter {
          $0.category_id == top.id && $0.amount > 0 && m.range.contains($0.date)
        }
        if purchases.reduce(0, { $0 + $1.amount }) == top.gross {
          ForEach(purchases.sorted { $0.amount > $1.amount }.prefix(2)) { purchase in
            LabeledContent(purchase.what.isEmpty ? purchase.date.day.label("MMM d") : purchase.what,
                           value: money(purchase.amount))
          }
        }
      } else {
        Text("No purchases").font(.largeTitle.bold())
        Text(reportDates(m.range))
      }
    default:
      let result = m.income - m.total
      Text(result < 0 ? "Spending exceeded income by" : result == 0 ? "You broke even" : "Left over")
        .font(.largeTitle.bold())
      Amount(value: abs(result), size: 56)
      comparison(result, m.priorIncome - m.comparison, m.previousLabel)
      VStack(spacing: 12) {
        LabeledContent("Income", value: money(m.income))
        LabeledContent("Net spending", value: money(m.total))
        Divider()
        LabeledContent(result < 0 ? "Shortfall" : "Difference", value: money(result)).bold()
      }.monospacedDigit()
      Text("Excludes savings, transfers and loan payments.").font(.footnote).foregroundStyle(Color.muted)
    }
  }

  @ViewBuilder private func comparison(_ amount: Int, _ baseline: Int, _ label: String) -> some View {
    if !label.isEmpty {
      Text(money(amount - baseline, plus: true) + " vs " + label).foregroundStyle(Color.muted)
    }
  }
}
