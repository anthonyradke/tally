import SwiftUI

struct InsightPulse: View {
  let month: [InsightDay]
  let window: [InsightDay]
  let flow: Int
  @State private var mode = 0
  @State private var focus: Int?
  @State private var selection: InsightSelection
  @GestureState private var horizontal: Bool?
  @Environment(\.accessibilityReduceMotion) private var reduce

  init(month: [InsightDay], window: [InsightDay], flow: Int) {
    self.month = month
    self.window = window
    self.flow = flow
    let last = max(0, window.count - 1)
    _selection = State(initialValue: InsightSelection(first: max(0, last - 6), last: last))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Segments([flow == 0 ? "Spending pulse" : "Income pulse", "Net range"], $mode)
      if !window.isEmpty {
        if mode == 0 {
          if let day = month.last {
            let index = focus ?? month.count - 1
            let current = month.indices.contains(index) ? month[index] : day
            pulse(current, index)
            if focus != nil {
              let range = current.id...current.id
              InsightMatches(window: window, range: range, flow: flow)
            }
          }
        } else if window.indices.contains(selection.last) {
          let result = selection.summary(window)
          Text("Income less spending · " + reportDates(result.range)).font(.subheadline.bold())
          Amount(value: result.income - result.spending, size: 32, plus: true)
          Text(money(result.income) + " income − " + money(result.spending) + " spending")
            .font(.footnote.monospacedDigit()).foregroundStyle(Color.muted)
          InsightBrush(days: window, selection: $selection)
          axisLabels(window)
          Text("Drag either handle. Daily gains rise above zero and losses fall below.")
            .font(.caption).foregroundStyle(Color.muted)
          InsightMatches(window: window, range: result.range, flow: nil)
        }
      }
    }.surface(16)
      .animation(reduce ? nil : .smooth(duration: 0.22), value: mode)
      .sensoryFeedback(.selection, trigger: focus)
  }

  @ViewBuilder private func pulse(_ day: InsightDay, _ index: Int) -> some View {
    let net = day.net(flow), credits = day.credits(flow)
    Text(day.date.label("EEEE, MMM d") + (flow == 0 ? " · Net spending" : " · Net income"))
      .font(.subheadline.bold())
    Amount(value: net, size: 32)
    let adjustment = flow == 0 ? "refunded" : "reversed"
    let summary = "\(day.date.label("MMMM d")), \(money(net)), \(money(credits)) \(adjustment)"
    histogram(index)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(flow == 0 ? "Daily net spending" : "Daily net income")
      .accessibilityValue(summary)
      .accessibilityAdjustableAction { direction in
        let next = index + (direction == .increment ? 1 : -1)
        focus = min(month.count - 1, max(0, next))
      }.accessibilityAction { focus = index }
    axisLabels(month)
    if credits > 0 {
      let grossLabel = flow == 0 ? "purchases" : "deposits"
      let creditLabel = flow == 0 ? "refunds" : "reversals"
      let breakdown = "\(money(net + credits)) \(grossLabel) − \(money(credits)) \(creditLabel)"
      Text(breakdown).font(.caption.monospacedDigit())
    } else {
      Text(flow == 0 ? "Slide to inspect a day. Outlines below zero show refunds."
                     : "Slide to inspect a day. Outlines below zero show reversals.")
        .font(.caption).foregroundStyle(Color.muted)
    }
  }

  private func histogram(_ index: Int) -> some View {
    GeometryReader { geometry in
      let axis = PlotAxis(count: month.count, columns: true, width: geometry.size.width)
      InsightHistogram(days: month, flow: flow, selected: index)
        .contentShape(Rectangle())
        .onTapGesture { point in focus = axis.index(point.x) }
        .simultaneousGesture(scrub(axis))
    }.frame(height: 88)
  }

  private func scrub(_ axis: PlotAxis) -> some Gesture {
    DragGesture(minimumDistance: 10)
      .updating($horizontal) { drag, state, _ in
        if state == nil { state = abs(drag.translation.width) > abs(drag.translation.height) }
      }.onChanged { drag in
        if horizontal == true { focus = axis.index(drag.location.x) }
      }
  }

  private func axisLabels(_ days: [InsightDay]) -> some View {
    HStack {
      Text(days.first?.date.label("MMM d") ?? "")
      Spacer()
      if days.count > 1 { Text(days.last?.date.label("MMM d") ?? "") }
    }.font(.caption.monospacedDigit()).foregroundStyle(Color.muted).accessibilityHidden(true)
  }
}

private struct InsightBrush: View {
  let days: [InsightDay]
  @Binding var selection: InsightSelection
  @Namespace private var space
  @GestureState private var dragging: (start: Bool, index: Int)?
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    GeometryReader { geometry in
      let axis = PlotAxis(count: days.count, columns: true, width: geometry.size.width)
      ZStack(alignment: .topLeading) {
        InsightHistogram(days: days, flow: 0, brush: selection)
          .padding(.vertical, 22).accessibilityHidden(true)
        handle(true, axis, height: geometry.size.height)
        handle(false, axis, height: geometry.size.height)
      }.coordinateSpace(name: space)
    }.frame(height: 142)
      .sensoryFeedback(.selection, trigger: selection)
  }

  private func handle(_ start: Bool, _ axis: PlotAxis, height: CGFloat) -> some View {
    let index = start ? selection.first : selection.last
    let x = axis.x(index) + (start ? -1 : 1) * axis.step / 2
    let y: CGFloat = start ? 22 : height - 22
    return ZStack {
      Capsule().fill(Color.ocean).frame(width: 2, height: height - 44)
        .position(x: x, y: height / 2).allowsHitTesting(false).accessibilityHidden(true)
      Image(systemName: "arrow.left.and.right").font(.caption2.bold())
        .foregroundStyle(Color.surface).frame(width: 30, height: 25)
        .background(Color.ocean, in: Capsule())
        .scaleEffect(dragging?.start == start && !reduce ? 1.18 : 1)
        .animation(reduce ? nil : .snappy(duration: 0.18), value: dragging?.start)
        .frame(width: 44, height: 44).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
          .updating($dragging) { _, state, _ in
            if state == nil { state = (start, index) }
          }
          .onChanged { drag in
            let delta = Int((drag.translation.width / axis.step).rounded())
            selection.move(start: start, to: (dragging?.index ?? index) + delta, count: days.count)
          })
        .accessibilityLabel(start ? "Start date" : "End date")
        .accessibilityValue(days[index].date.label("EEEE, MMMM d, yyyy"))
        .accessibilityAdjustableAction { direction in
          selection.move(start: start, to: index + (direction == .increment ? 1 : -1), count: days.count)
        }
        .position(x: x, y: y)
    }
  }
}

/// Fetch the whole chart window once. Moving a handle never starts another request.
private struct InsightMatches: View {
  let window: [InsightDay]
  let range: ClosedRange<String>
  let flow: Int?
  @Environment(Store.self) private var store
  @State private var rows: [Entry]?
  @State private var failed = false
  @State private var changed = false
  @State private var retry = 0
  @State private var visible = 3

  var body: some View {
    let ledger = store.ledger
    let matching = InsightSelection.matches(rows ?? store.posted, in: ledger, range: range, flow: flow)
    VStack(alignment: .leading, spacing: 0) {
      Divider()
      InsightQuestions(range: range, flow: flow)
      if changed {
        Button("Entries changed. Refresh totals") { Task { await store.refresh() } }
          .font(.footnote).frame(minHeight: 44)
      } else if failed {
        Button("Saved entries may be incomplete. Retry") { retry += 1 }.font(.footnote).frame(minHeight: 44)
      } else if rows == nil {
        ProgressView("Checking entries…").font(.footnote)
      } else if matching.isEmpty {
        Text("No matching entries").font(.subheadline).foregroundStyle(Color.muted)
      }
      ForEach(matching.prefix(visible)) { entry in
        Button { store.panel = .detail(entry) } label: {
          EntryRow(entry: entry, showDate: flow == nil)
        }.buttonStyle(Press())
      }
      if matching.count > visible {
        Button("Show more · \(visible) of \(matching.count)") { visible += 20 }.frame(minHeight: 44)
      }
    }.onChange(of: range) { _, _ in visible = 3 }
      .task(id: [store.revision, retry]) {
        rows = nil
        failed = false
        changed = false
        guard let first = window.first, let last = window.last else { return }
        do {
          var fetched: [Entry] = []
          var seen = Set<Int>()
          while true {
            let query = ["start": first.id, "end": last.id, "type": "Spending,Money in",
                         "limit": "500", "offset": String(fetched.count)]
            let next = try await store.client.get("transactions", Page.self, query: query)
            try Task.checkCancellation()
            guard next.items.allSatisfy({ seen.insert($0.id).inserted }),
                  !next.items.isEmpty || fetched.count == next.total else { throw Failure("Entries changed") }
            fetched += next.items
            if fetched.count >= next.total { break }
          }
          let grouped = Dictionary(grouping: fetched, by: \.date)
          // A second device can edit a transaction between bootstrap and the history read.
          changed = window.contains { day in
            let entries = grouped[day.id] ?? []
            for flow in 0...1 {
              let values = entries.filter { ledger.category($0.category_id)?.flow == flow }.map(\.amount)
              if values.reduce(0, +) != day.net(flow) { return true }
              if ledger.daily_refunds != nil && values.filter({ $0 < 0 }).reduce(0, -) != day.credits(flow) {
                return true
              }
            }
            return false
          }
          if !changed { rows = fetched }
        } catch {
          if !Task.isCancelled { failed = true }
        }
      }
  }
}
