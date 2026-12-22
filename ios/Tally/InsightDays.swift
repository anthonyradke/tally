import SwiftUI

/// Daily series come from the full ledger, even when only recent entries are cached.
struct InsightDay: Identifiable {
  let date: Date
  let id: String
  let tracked: Bool
  let spending, income, refunds, reversals: Int

  static func days(_ dates: [Date], in ledger: Ledger) -> [Self] {
    let flows = Dictionary(uniqueKeysWithValues: ledger.categories.map { (String($0.id), $0.flow) })
    return dates.map { date in
      let key = date.key
      let tracked = ledger.daily != nil && ledger.start <= key && key <= ledger.today
      var spending = 0, income = 0, refunds = 0, reversals = 0
      if tracked {
        for (category, cents) in ledger.daily?[key] ?? [:] {
          let credit = ledger.daily_refunds?[key]?[category] ?? max(0, -cents)
          if flows[category] == 0 { spending += cents; refunds += credit }
          if flows[category] == 1 { income += cents; reversals += credit }
        }
      }
      return Self(date: date, id: key, tracked: tracked, spending: spending,
                  income: income, refunds: refunds, reversals: reversals)
    }
  }

  static func window(ending end: Date, in ledger: Ledger) -> [Self] {
    days((-30...0).map { end.adding(.day, $0) }, in: ledger).filter(\.tracked)
  }

  func net(_ flow: Int) -> Int { flow == 0 ? spending : income }
  func credits(_ flow: Int) -> Int { flow == 0 ? refunds : reversals }
}

struct InsightSelection: Equatable {
  var first, last: Int

  mutating func move(start: Bool, to index: Int, count: Int) {
    guard count > 0 else { return }
    if start { first = min(last, max(0, index)) }
    else { last = max(first, min(count - 1, index)) }
  }

  func summary(_ days: [InsightDay]) -> (range: ClosedRange<String>, spending: Int, income: Int) {
    let slice = days[first...last]
    return (days[first].id...days[last].id, slice.reduce(0) { $0 + $1.spending },
            slice.reduce(0) { $0 + $1.income })
  }

  static func matches(_ rows: [Entry], in ledger: Ledger, range: ClosedRange<String>, flow: Int?) -> [Entry] {
    let categories = Set(ledger.categories.filter { $0.flow < 2 && (flow == nil || flow == $0.flow) }.map(\.id))
    return rows.filter { range.contains($0.date) && categories.contains($0.category_id) }
  }
}

struct InsightQuestions: View {
  let range: ClosedRange<String>
  let flow: Int?
  var category: String?
  var comparison: ClosedRange<String>?
  @Environment(Store.self) private var store

  var prompts: [String] {
    let when = range.lowerBound == range.upperBound ? "on " + range.lowerBound
      : "from " + range.lowerBound + " through " + range.upperBound
    let subject = (category.map { $0 + " " } ?? "") +
      (flow == 0 ? "spending" : flow == 1 ? "income" : "income minus spending")
    let start = range.lowerBound.day
    let length = (Date.gregorian.dateComponents([.day], from: start, to: range.upperBound.day).day ?? 0) + 1
    let prior = comparison ?? (start.adding(.day, -length).key...start.adding(.day, -1).key)
    let other = prior.lowerBound == prior.upperBound ? "on " + prior.lowerBound
      : "from " + prior.lowerBound + " through " + prior.upperBound
    return [
      "Which entries had the biggest impact on my \(subject) \(when)?",
      "How did my \(subject) \(when) compare with my \(subject) \(other)?",
      flow == 0 ? "Which refunds affected my \(subject) \(when)?"
        : flow == 1 ? "How much of my \(subject) \(when) came from recurring deposits?"
        : "Break down my deposits, purchases and refunds \(when) by category.",
    ]
  }

  var body: some View {
    Menu {
      ForEach(prompts, id: \.self) { prompt in
        Button(prompt) { store.panel = .ask([], prompt) }
      }
    } label: {
      Label("Ask about this selection", systemImage: "bubble.left.and.text.bubble.right")
        .font(.subheadline.bold()).frame(minHeight: 44)
    }.accessibilityHint("Choose from three questions and edit before sending")
  }
}

struct InsightStat: View {
  let days: [InsightDay]
  let flow: Int
  let detailed: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var back = false

  var body: some View {
    let net = days.reduce(0) { $0 + $1.net(flow) }
    let credits = days.reduce(0) { $0 + $1.credits(flow) }
    let label = flow == 0 ? "Net spending" : "Net income"
    let tint = flow == 0 ? Color.ocean : .gain
    let calculation = money(net + credits) + (flow == 0 ? " purchases − " : " deposits − ")
      + money(credits) + (flow == 0 ? " refunds" : " reversals") + " = " + money(net)
    Button {
      withAnimation(reduce ? nil : .smooth(duration: 0.46)) { back.toggle() }
    } label: {
      ZStack {
        VStack(alignment: .leading, spacing: 7) {
          Label(label, systemImage: flow == 0 ? "arrow.up.right" : "arrow.down.left")
            .font(.subheadline.bold()).foregroundStyle(tint)
          Amount(value: net, size: 23)
          Label("Daily chart", systemImage: "arrow.triangle.2.circlepath")
            .font(.caption).foregroundStyle(Color.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
          .padding(12).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
          .modifier(InsightFace(angle: back && !reduce ? 180 : 0))
          .opacity(back && reduce ? 0 : 1)
        VStack(alignment: .leading, spacing: 5) {
          Text(flow == 0 ? "Spending by day" : "Income by day").font(.caption.bold())
          InsightHistogram(days: days, flow: flow).frame(height: 34)
          Text(calculation).font(.caption.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
          if !detailed { Text("Same-day credits combined").font(.caption2) }
        }.padding(12).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
          .modifier(InsightFace(angle: back || reduce ? 0 : -180))
          .opacity(!back && reduce ? 0 : 1)
      }.contentShape(Rectangle())
    }.buttonStyle(Press())
      .accessibilityLabel(label)
      .accessibilityValue(back ? calculation + (detailed ? "" : ", same-day credits combined") : money(net))
      .accessibilityHint(back ? "Show total" : "Show daily chart and calculation")
      .sensoryFeedback(.selection, trigger: back)
  }
}

private struct InsightFace: ViewModifier, Animatable {
  nonisolated var angle: Double
  nonisolated var animatableData: Double {
    get { angle }
    set { angle = newValue }
  }
  func body(content: Content) -> some View {
    content.opacity(abs(angle) < 90 ? 1 : 0)
      .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.48)
  }
}

/// Purchases above zero, outlined credits below. The readout uses their signed net.
struct InsightHistogram: View {
  let days: [InsightDay]
  let flow: Int
  var selected: Int?
  var brush: InsightSelection?

  var body: some View {
    Canvas { context, size in
      let axis = PlotAxis(count: days.count, columns: true, width: size.width)
      let income = brush != nil
      let above = days.map { income ? max(0, $0.income - $0.spending) : $0.net(flow) + $0.credits(flow) }
      let below = days.map { income ? max(0, $0.spending - $0.income) : $0.credits(flow) }
      let high = above.max() ?? 0, low = below.max() ?? 0
      let scale = (size.height - 8) / CGFloat(max(1, high + low))
      let zero = 4 + CGFloat(high) * scale + (high + low == 0 ? (size.height - 8) / 2 : 0)
      let width = min(22, axis.step * 0.68)
      let baseline = CGRect(x: 0, y: zero - 0.5, width: size.width, height: 1)
      context.fill(Path(baseline), with: .color(.muted.opacity(0.5)))
      if let brush {
        let band = CGRect(x: axis.x(brush.first) - axis.step / 2, y: 0,
                          width: axis.step * CGFloat(brush.last - brush.first + 1), height: size.height)
        context.fill(Path(roundedRect: band, cornerRadius: 6), with: .color(.ocean.opacity(0.09)))
      }
      for i in days.indices {
        let x = axis.x(i)
        let inRange = brush.map { ($0.first...$0.last).contains(i) } ?? true
        let opacity = !inRange ? 0.22 : selected == nil || selected == i ? 1.0 : 0.54
        if selected == i {
          let marker = CGRect(x: x - width / 2 - 2, y: 0, width: width + 4, height: size.height)
          context.fill(Path(roundedRect: marker, cornerRadius: 5), with: .color(.primary.opacity(0.1)))
        }
        for positive in [true, false] {
          let cents = positive ? above[i] : below[i]
          guard cents > 0 else { continue }
          let height = max(2, CGFloat(cents) * scale)
          let rect = CGRect(x: x - width / 2, y: positive ? zero - height : zero, width: width, height: height)
          let bar = Path(roundedRect: rect, cornerRadius: min(3, width / 2, height / 2))
          let fill = (income ? positive : positive == (flow == 1)) ? Color.gain : .ocean
          if positive || income {
            context.fill(bar, with: .color(fill.opacity(opacity)))
          } else {
            context.stroke(bar, with: .color(fill.opacity(opacity)), lineWidth: 1.5)
          }
        }
        if above[i] == 0 && below[i] == 0 {
          let dot = CGRect(x: x - 1.5, y: zero - 1.5, width: 3, height: 3)
          context.fill(Path(ellipseIn: dot), with: .color(.muted.opacity(opacity)))
        }
      }
    }
  }
}
