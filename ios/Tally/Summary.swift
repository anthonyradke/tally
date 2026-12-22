import SwiftUI

struct SpendingSeries {
  let period: Period
  let start: Date
  var days: [Date]
  var previous: [Int]
  var values: [Int]
  var labels: [String] = []
  var stacks: [[Share]] = []
  var total: Int
  var income: Int
  var comparison: Int
  var previousLabel: String
  init(_ ledger: Ledger, _ period: Period, _ anchor: Date) {
    self.period = period
    let first = period.start(anchor)
    let before = first.adding(period.unit, -1)
    start = first
    let all = period.days(first)
    let active = all.filter { $0.key <= ledger.today }
    days = active
    let prior = period.days(before)
    let p = ledger.values(prior)
    let v = ledger.values(active)
    total = v.reduce(0, +)
    income = ledger.values(active, flow: 1).reduce(0, +)
    let end = active.count == all.count ? prior.count : min(active.count, prior.count)
    comparison = p.prefix(end).reduce(0, +)
    previousLabel = before.label("MMM d")
    if end > 1 {
      previousLabel +=
        "–" + prior[end - 1].label(period == .year || period == .week ? "MMM d" : "d")
    }
    if (prior.last?.key ?? "") < ledger.start { previousLabel = "" }
    previous = []
    values = v
    switch period {
    case .month:
      values = v.cumulative
      previous = (prior.last?.key ?? "") < ledger.start ? [] : p.cumulative
      labels = (1...max(all.count, previous.count)).map {
        [1, 7, 14, 21, 28].contains($0) ? String($0) : ""
      }
    case .week:
      labels = all.map { $0.label("EEE") }
      stacks = active.map { ledger.breakdown($0.key...$0.key, flow: 0) }
    case .year:
      let months = (0..<12).map { first.adding(.month, $0) }
      labels = months.map { $0.label("MMMMM") }
      values = Array(repeating: 0, count: 12)
      let calendar = Date.gregorian
      for (day, amount) in zip(active, v) {
        values[calendar.component(.month, from: day) - 1] += amount
      }
    case .day:
      let pieces = ledger.breakdown(first.key...first.key, flow: 0)
      stacks = pieces.map { [$0] }
      values = pieces.map(\.value)
      labels =
        pieces.count > 6
        ? pieces.indices.map { String($0 + 1) } : pieces.map { String($0.category.name.prefix(5)) }
    }
  }
  func caption(_ selection: Int?) -> String {
    if let i = selection, values.indices.contains(i) {
      switch period {
      case .month:
        let then = previous.indices.contains(i) ? money(previous[i]) : "—"
        let delta = previous.indices.contains(i) ? money(values[i] - previous[i], plus: true) : then
        return days[i].label("MMM d") + "    " + delta + " vs prior month"
      case .week: return days[i].label("EEEE") + "   " + money(values[i])
      case .day: return stacks[i][0].category.name + "   " + money(values[i])
      case .year: return start.adding(.month, i).label("MMMM") + "   " + money(values[i])
      }
    }
    if previousLabel.isEmpty { return "First tracked period" }
    if comparison == total { return "Same as " + previousLabel }
    return money(abs(total - comparison)) + (total > comparison ? " more than " : " less than ")
      + previousLabel
  }
}

struct Summary: View {
  @Environment(Store.self) var store
  @State private var period = 2
  @State private var anchor: Date?
  @State private var pin: Int?
  @State private var story = false
  @AppStorage("ticker") private var ticker = false
  var body: some View {
    let ledger = store.ledger
    let range = Period(rawValue: period) ?? .month
    let date = anchor ?? ledger.today.day
    let series = SpendingSeries(ledger, range, date)
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          StepperTitle(
            title: range.title(date), back: series.start.key > ledger.start,
            next: series.start.adding(range.unit, 1).key <= ledger.today
          ) { n in
            pin = nil
            anchor = series.start.adding(range.unit, n)
          }
          HStack {
            Text("Spending").font(.subheadline.weight(.medium)).foregroundStyle(Color.muted)
            Spacer()
            if store.reviewCount > 0 || !store.recent.isEmpty {
              Button {
                store.panel = .check
              } label: {
                Label(
                  "Bank Check-In  \(store.reviewCount > 0 ? store.reviewCount : store.recent.count)",
                  systemImage: "tray.full.fill"
                )
                .font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.ocean.opacity(0.1), in: Capsule())
              }.buttonStyle(.plain).foregroundStyle(Color.ocean).accessibilityIdentifier("checkIn")
            }
          }.frame(height: 26)
          Amount(
            value: pin.flatMap { series.values.indices.contains($0) ? series.values[$0] : nil }
              ?? series.total, size: 46
          ).frame(height: 52)
          Text(series.caption(pin)).font(.subheadline.monospacedDigit()).foregroundStyle(
            Color.muted
          )
          .lineLimit(1).minimumScaleFactor(0.68).frame(height: 21).padding(
            .horizontal, pin == nil ? 0 : 10
          )
          .background { if pin != nil { Capsule().fill(Color.elevated) } }
          .onTapGesture { pin = nil }
          Plot(
            values: series.values, previous: series.previous, labels: series.labels,
            columns: range != .month, stacks: series.stacks, selected: $pin,
            pick: { i in
              if range == .year {
                let month = series.start.adding(.month, i)
                if month.key <= ledger.today {
                  anchor = month
                  period = 2
                }
              }
            }
          ).frame(height: 120)
            .overlay {
              if series.values.isEmpty { Text("No spending").foregroundStyle(Color.muted) }
            }
          CurvedArcScrubber(count: series.values.count, selection: $pin)
          Segments(["Day", "Week", "Month", "Year"], $period)
        }.padding(15)
          .background {
            RoundedRectangle(cornerRadius: 27)
              .fill(
                LinearGradient(
                  colors: [.surface, Color.ocean.opacity(0.065), .surface],
                  startPoint: .topLeading, endPoint: .bottomTrailing)
              )
              .background(Color.surface, in: RoundedRectangle(cornerRadius: 27)).brushed(0.23)
          }
          .overlay(RoundedRectangle(cornerRadius: 27).strokeBorder(Color.hairline))
          .touchEdge(27)
          .wave("\(period)-\(date.key)-\(store.syncPulse)")
          .onChange(of: period) { _, _ in pin = nil }
        CashFlow(income: series.income, spent: series.total, month: date.label("MMMM")) {
          story = true
        }
        if ticker { Ticker() }
        HStack {
          Text("Latest Activity").font(.title3.bold())
          Spacer()
          Button("All Activity") { store.tab = 1 }.font(.subheadline.weight(.medium))
        }.padding(.top, 8)
        VStack(spacing: 0) {
          ForEach(store.posted.prefix(6)) { e in
            EntryLink(entry: e)
            Divider().padding(.leading, 54)
          }
          if store.posted.isEmpty { Text("No transactions yet").foregroundStyle(Color.muted) }
        }
      }.padding(.horizontal, 16).padding(.vertical, 8)
    }.refreshable { await store.refreshWithStatus() }.page("Summary")
      .overlay(alignment: .top) { SyncPill() }
      .fullScreenCover(isPresented: $story) { Story(date: date).privacyCover() }
  }
}
struct CashFlow: View {
  let income, spent: Int
  let month: String
  let watch: () -> Void
  @State private var focus: Int?
  @State private var appeared = false
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    let labels = ["Income", "Spent", "Left Over"]
    let values = [income, spent, income - spent]
    let colors: [Color] = [.gain, .ocean, income >= spent ? .adaptive(0x7355B0, 0xB9A0FF) : .red]
    VStack(spacing: 10) {
      HStack {
        Text("Cash Flow").font(.headline)
        Spacer()
        Button("Watch " + month, systemImage: "play.fill", action: watch)
          .font(.caption.bold()).buttonStyle(.plain).foregroundStyle(
            Color.adaptive(0x133B79, 0xE7F2FF)
          )
          .padding(.horizontal, 12).padding(.vertical, 8)
          .background(Color.adaptive(0xE4EEFF, 0x263F62), in: Capsule())
      }
      HStack(spacing: 9) {
        ForEach(0..<3, id: \.self) { i in
          Button {
            focus = focus == i ? nil : i
          } label: {
            VStack(spacing: 4) {
              LiquidColumn(
                level: appeared
                  ? Double(abs(values[i])) / Double(max(1, values.map { abs($0) }.max() ?? 0)) : 0,
                color: colors[i]
              ).frame(height: 50)
              Text(labels[i]).font(.caption.weight(.medium)).foregroundStyle(Color.muted)
              Amount(value: values[i], size: 16)
            }.frame(maxWidth: .infinity)
              .opacity(focus == nil || focus == i ? 1 : 0.52)
          }.buttonStyle(Press()).accessibilityAddTraits(focus == i ? .isSelected : [])
        }
      }
    }.surface(14, radius: 23).onAppear { appeared = true }
      .animation(reduce ? nil : .spring(duration: 0.58, bounce: 0.22), value: appeared)
      .animation(reduce ? nil : .spring(duration: 0.55, bounce: 0.22), value: values)
      .animation(reduce ? nil : .snappy, value: focus).sensoryFeedback(.selection, trigger: focus)
  }
}

struct LiquidColumn: View, @MainActor Animatable {
  var level: Double
  let color: Color
  var animatableData: Double {
    get { level }
    set { level = newValue }
  }
  var body: some View {
    Canvas { ctx, size in
      let w = size.width
      let h = size.height
      let y = max(4, h - (h - 4) * level)
      let wave = sin(level * 14) * 2.4
      let shell = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 12)
      ctx.clip(to: shell)
      ctx.fill(shell, with: .color(color.opacity(0.1)))
      guard level > 0 else { return }
      var liquid = Path()
      liquid.move(to: .init(x: 0, y: y - 3))
      liquid.addCurve(
        to: .init(x: w, y: y - 3), control1: .init(x: 0.3 * w, y: y + 6 + wave),
        control2: .init(x: 0.65 * w, y: y - wave))
      let rim = liquid
      liquid.addLine(to: .init(x: w, y: h))
      liquid.addLine(to: .init(x: 0, y: h))
      liquid.closeSubpath()
      ctx.fill(
        liquid,
        with: .linearGradient(
          Gradient(colors: [color, color.mix(with: .black, by: 0.26)]),
          startPoint: CGPoint(x: 0, y: y), endPoint: CGPoint(x: 0, y: h)))
      ctx.stroke(rim, with: .color(.white.opacity(0.62)), lineWidth: 2)
      ctx.fill(
        liquid,
        with: .linearGradient(
          Gradient(colors: [.clear, .white.opacity(0.2), .clear, .clear]),
          startPoint: .zero, endPoint: .init(x: w, y: 0)))
    }
  }
}
struct Ticker: View {
  @Environment(Store.self) var store
  @AppStorage("tickerSpeed") var seconds = 5.0
  @Environment(\.accessibilityReduceMotion) var reduced
  @State var index = 0
  var body: some View {
    let list = store.ledger.accounts.filter(\.active)
    if !list.isEmpty {
      let account = list[index % list.count]
      Button {
        index += 1
      } label: {
        HStack {
          Image(systemName: "wallet.bifold")
          Text(account.name).lineLimit(1)
          Spacer()
          Amount(value: store.ledger.current?.balance(account.id) ?? 0, size: 16)
        }.font(.subheadline).padding(.horizontal, 8)
      }.task(id: seconds) {
        while !Task.isCancelled && !reduced {
          do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          index += 1
        }
      }
    }
  }
}
struct Story: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @Environment(\.accessibilityReduceMotion) var reduce
  var date: Date
  @State var slide = 0
  @State var progress = 0.0
  @State var paused = false
  @State var touch: Date?
  func turn(_ n: Int) {
    if slide + n >= 4 {
      dismiss()
      return
    }
    progress = 0
    withAnimation(.snappy) { slide = max(0, slide + n) }
  }
  var body: some View {
    let month = SpendingSeries(store.ledger, .month, date)
    let shares = store.ledger.breakdown(
      month.start.key...month.start.adding(.month, 1).adding(.day, -1).key, flow: 0)
    let lines = [
      "You brought in", "You spent", shares.first?.category.name ?? "No top category",
      "You had left over",
    ]
    let numbers = [month.income, month.total, shares.first?.value ?? 0, month.income - month.total]
    GeometryReader { geo in
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          ForEach(0..<4, id: \.self) { i in
            ProgressView(value: i < slide ? 1 : i == slide ? progress : 0)
          }
        }
        HStack {
          Text(date.label("MMMM yyyy")).bold()
          Spacer()
          Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(
            .glass)
        }
        Spacer()
        MilestoneBadgeStack(
          symbol: [
            "banknote.fill", "cart.fill", shares.first?.category.symbol ?? "tag.fill", "checkmark",
          ][slide],
          celebrate: month.income > month.total && (slide == 0 || slide == 3))
        Text(lines[slide]).font(.largeTitle.bold()).contentTransition(.opacity)
        Amount(value: numbers[slide], size: 62).shadow(color: .black, radius: 1, y: 3)
        if slide == 2 { Text("Your biggest spending category").foregroundStyle(Color.muted) }
        Spacer()
        Plot(
          values: month.values, previous: month.previous, labels: month.labels,
          selected: .constant(nil)
        ).frame(height: 136).allowsHitTesting(false)
        HStack {
          Button("Previous") { turn(-1) }
          Spacer()
          Button(slide == 3 ? "Done" : "Next") { turn(1) }
        }
      }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(
        MilestoneBadgeStack.backdrop
      )
      .environment(\.colorScheme, .dark).tint(Color.gain)
      .simultaneousGesture(
        DragGesture(minimumDistance: 0).onChanged { _ in
          if touch == nil { touch = .now }
          paused = true
        }.onEnded { e in
          defer {
            touch = nil
            paused = false
          }
          if e.translation.height > 70 {
            dismiss()
          } else if e.startLocation.y > 110 && e.startLocation.y < geo.size.height - 80
            && Date.now.timeIntervalSince(touch ?? .now) < 0.28
          {
            turn(e.location.x < geo.size.width * 0.35 ? -1 : 1)
          }
        })
    }.task(id: reduce) {
      while !reduce && !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
        if !paused {
          progress += 0.0066
          if progress >= 1 { turn(1) }
        }
      }
    }
  }
}
