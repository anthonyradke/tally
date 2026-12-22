import SwiftUI

struct InsightCalendar {
  let days: [InsightDay]
  let leading: Int
  let peak: Int

  init(_ anchor: Date, ledger: Ledger) {
    let first = Period.year.start(anchor)
    leading = Date.gregorian.dateComponents([.day], from: Period.week.start(first), to: first).day ?? 0
    days = InsightDay.days(Period.year.days(first), in: ledger)
    peak = max(1, days.map { abs($0.spending) }.max() ?? 0)
  }

  func week(_ index: Int) -> Int { (leading + index) / 7 }

  func index(week: Int, weekday: Int) -> Int? {
    guard (0..<7).contains(weekday) else { return nil }
    let i = week * 7 + weekday - leading
    return days.indices.contains(i) ? i : nil
  }

  /// Clip partial weeks to tracked days in this year and show the actual dates compared.
  func total(_ week: Int) -> (dates: ClosedRange<String>, cents: Int)? {
    let tracked = (0..<7).compactMap { index(week: week, weekday: $0) }.map { days[$0] }.filter(\.tracked)
    guard let first = tracked.first, let last = tracked.last else { return nil }
    return (first.id...last.id, tracked.reduce(0) { $0 + $1.spending })
  }
}

struct InsightYear: View {
  @Environment(Store.self) private var store
  let month: String
  @State private var year: Date?

  var body: some View {
    let ledger = store.ledger
    let anchor = year ?? month.day
    let first = Period.year.start(anchor)
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        StepperTitle(title: first.label("yyyy"), back: first.key > ledger.start,
                     next: first.adding(.year, 1).key <= ledger.today) { n in
          year = anchor.adding(.year, n)
        }
        InsightYearGrid(calendar: InsightCalendar(first, ledger: ledger),
                        through: min(ledger.today, Period.month.start(anchor).adding(.month, 1).adding(.day, -1).key))
          .id(first.key + ledger.start + ledger.today)
      }.padding(.horizontal, 16)
    }.screen().navigationTitle("Spending by Day").navigationBarTitleDisplayMode(.inline)
  }
}

private struct InsightYearGrid: View {
  let calendar: InsightCalendar
  let through: String
  @State private var selected: Int?
  @State private var anchor: Int?
  @State private var opened: String?
  @GestureState private var horizontal: Bool?
  @Environment(\.accessibilityReduceMotion) private var reduce
  private let columns = 27
  private let rowHeight: CGFloat = 18

  var body: some View {
    let days = calendar.days
    let current = selected ?? days.lastIndex(where: { $0.id <= through && $0.tracked })
      ?? days.firstIndex(where: \.tracked) ?? 0
    let week = calendar.week(current)
    let fallback = calendar.total(week - 1) != nil ? week - 1 : week + 1
    let other = anchor == week ? fallback : (anchor ?? fallback)
    VStack(alignment: .leading, spacing: 8) {
      Text("Tap a day to open it. Drag across weeks to compare net spending.")
        .font(.subheadline).foregroundStyle(Color.muted)
      ForEach(0..<2, id: \.self) { band in
        HStack(spacing: 5) {
          VStack(spacing: 0) {
            ForEach(["M", "T", "W", "T", "F", "S", "S"].indices, id: \.self) { i in
              Text(["M", "T", "W", "T", "F", "S", "S"][i]).font(.system(size: 10, weight: .semibold))
                .frame(width: 12, height: rowHeight)
            }
          }.padding(.top, 20).foregroundStyle(Color.muted).accessibilityHidden(true)
          bandView(band * columns, current: current, comparison: other)
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) { legend }
        VStack(alignment: .leading) { legend }
      }.font(.caption)
      Divider()
      if let first = days.first(where: \.tracked), let last = days.last(where: \.tracked) {
        let day = days[current]
        DatePicker("Choose day", selection: Binding(
          get: { day.date },
          set: { date in
            if let i = days.firstIndex(where: { $0.id == date.key }) { selected = i; anchor = nil }
          }), in: first.date...last.date, displayedComponents: .date)
        Button {
          opened = day.id
        } label: {
          HStack {
            Text(day.date.label("EEE, MMM d")).font(.headline)
            Spacer()
            Amount(value: day.spending, size: 21)
            Image(systemName: "chevron.right").font(.caption.bold())
          }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityHint("Open this day’s spending")
        comparisons(week, other)
      } else {
        Text("No tracked days this year").foregroundStyle(Color.muted)
      }
    }.surface(14)
      .sensoryFeedback(.selection, trigger: week)
      .navigationDestination(item: $opened) { key in
        ReportDetail(range: key...key, flow: 0)
      }
  }

  @ViewBuilder private var legend: some View {
    Label("Spent", systemImage: "circle.fill").foregroundStyle(Color.ocean)
    Label("Net refund", systemImage: "minus.circle.fill").foregroundStyle(Color.gain)
    Label {
      Text("Zero")
    } icon: {
      Circle().fill(Color.muted).frame(width: 4, height: 4)
    }
    Label("Untracked", systemImage: "circle").foregroundStyle(Color.muted)
  }

  @ViewBuilder private func comparisons(_ week: Int, _ other: Int) -> some View {
    if let current = calendar.total(week) {
      let previous = calendar.total(other)
      HStack {
        Text("Weekly net spending").font(.headline)
        Spacer()
        if previous != nil {
          Menu {
            ForEach(0..<(columns * 2), id: \.self) { index in
              if index != week, let match = calendar.total(index) {
                Button {
                  anchor = index
                } label: {
                  if index == other {
                    Label(reportDates(match.dates), systemImage: "checkmark")
                  } else {
                    Text(reportDates(match.dates))
                  }
                }
              }
            }
          } label: {
            Text("Compare").font(.subheadline.bold()).frame(minHeight: 44)
          }.accessibilityHint("Choose another tracked week to compare")
        }
      }
      LabeledContent(reportDates(current.dates), value: money(current.cents)).foregroundStyle(Color.ocean)
      if let previous {
        LabeledContent(reportDates(previous.dates), value: money(previous.cents)).foregroundStyle(Color.muted)
        Text(money(current.cents - previous.cents, plus: true) + " difference")
          .font(.subheadline.bold())
          .contentTransition(.numericText()).animation(reduce ? nil : .snappy, value: current.cents)
      }
      InsightQuestions(range: current.dates, flow: 0, comparison: previous?.dates)
    }
  }

  private func bandView(_ start: Int, current: Int, comparison: Int) -> some View {
    GeometryReader { geometry in
      let step = geometry.size.width / CGFloat(columns)
      Canvas { context, _ in
        var lastMonth = "", rightEdge: CGFloat = -1
        for column in 0..<columns {
          let week = start + column
          let x = (CGFloat(column) + 0.5) * step
          if week == calendar.week(current) || (week == comparison && calendar.total(week) != nil) {
            let band = CGRect(x: x - step / 2, y: 20, width: step, height: 7 * rowHeight)
            let color = week == comparison ? Color.muted : .ocean
            context.fill(Path(roundedRect: band, cornerRadius: 6), with: .color(color.opacity(0.16)))
          }
          for row in 0..<7 {
            guard let i = calendar.index(week: week, weekday: row) else { continue }
            let day = calendar.days[i]
            let month = String(day.id.prefix(7))
            if month != lastMonth {
              lastMonth = month
              if x >= rightEdge {
                let label = Text(day.date.label("MMM")).font(.system(size: 11, weight: .medium))
                  .foregroundStyle(Color.muted)
                let left = min(x - step / 2, geometry.size.width - 26)
                if left >= rightEdge {
                  context.draw(label, at: CGPoint(x: left, y: 9), anchor: .leading)
                  rightEdge = left + 30
                }
              }
            }
            let y = 20 + rowHeight * (CGFloat(row) + 0.5)
            let weight = sqrt(CGFloat(abs(day.spending)) / CGFloat(calendar.peak))
            let maxSize = min(13, step * 0.84)
            let diameter = !day.tracked ? maxSize * 0.72 : day.spending == 0 ? 3 : maxSize * (0.55 + weight * 0.45)
            let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
            let dot = Path(ellipseIn: rect)
            if day.tracked {
              let color = day.spending == 0 ? Color.muted : day.spending > 0 ? .ocean : .gain
              context.fill(dot, with: .color(color.opacity(0.66 + 0.34 * Double(weight))))
              if day.spending < 0 {
                let minus = CGRect(x: x - diameter * 0.32, y: y - 0.75, width: diameter * 0.64, height: 1.5)
                context.fill(Path(minus), with: .color(.surface))
              }
            } else {
              context.stroke(dot, with: .color(.muted.opacity(0.7)), lineWidth: 1)
            }
            if current == i {
              context.stroke(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(.primary), lineWidth: 1.5)
            }
          }
        }
      }.contentShape(Rectangle())
        .onTapGesture { point in
          guard let i = hit(point, start, step) else { return }
          selected = i
          anchor = nil
          opened = calendar.days[i].id
        }
        .simultaneousGesture(DragGesture(minimumDistance: 9)
          .updating($horizontal) { drag, state, _ in
            if state == nil { state = abs(drag.translation.width) > abs(drag.translation.height) }
          }.onChanged { drag in
            guard horizontal == true, let i = hit(drag.location, start, step) else { return }
            anchor = hit(drag.startLocation, start, step).map { calendar.week($0) }
            selected = i
          })
    }.frame(height: 20 + rowHeight * 7)
      .accessibilityHidden(true)
  }

  private func hit(_ point: CGPoint, _ start: Int, _ step: CGFloat) -> Int? {
    guard step > 0, point.y >= 20, point.x >= 0, point.x < step * CGFloat(columns),
          let i = calendar.index(week: start + Int(point.x / step), weekday: Int((point.y - 20) / rowHeight)),
          calendar.days[i].tracked else { return nil }
    return i
  }
}
