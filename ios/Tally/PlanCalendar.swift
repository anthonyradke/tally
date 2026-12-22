import SwiftUI

private extension Plan.Bill {
  var isMatched: Bool { remaining == 0 && (!links.isEmpty || cleared == true) }
}

struct BillIcons: View {
  let rows: [Plan.Bill]
  var size: CGFloat = 21
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    HStack(spacing: -size * 0.2) {
      ForEach(rows.prefix(2)) { bill in
        Logo(name: bill.name, category: nil, size: size)
          .opacity(bill.skip == true ? 0.38 : 1)
          .overlay(Circle().strokeBorder(Color.surface, lineWidth: 0.8))
          .overlay(alignment: .bottomTrailing) {
            if bill.isMatched || bill.paid == true {
              Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.gain)
                .font(.system(size: size * 0.5, weight: .heavy))
                .transition(.scale.combined(with: .opacity))
            }
          }.animation(reduce ? nil : .spring(duration: 0.42, bounce: 0.28), value: bill.status)
      }
      if rows.count > 2 {
        Text("+\(rows.count - 2)").font(.system(size: 9, weight: .bold, design: .rounded))
          .minimumScaleFactor(0.6).lineLimit(1).frame(width: 16, height: 16)
          .background(Color.elevated, in: Circle()).offset(y: -4)
      }
    }.frame(height: size).accessibilityHidden(true)
  }
}

private struct PlanDayPress: ButtonStyle {
  let date: String
  @Binding var pressed: String?
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.onChange(of: configuration.isPressed) { _, down in
      if down { pressed = date }
      else if pressed == date { pressed = nil }
    }
  }
}

struct BillCalendar: View {
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduce
  let model: PlanModel
  let plan: Plan
  let selection: String
  let days: [String: [Plan.Bill]]
  let select: (String) -> Void
  @State private var pinned: String?
  @State private var pressed: String?

  var body: some View {
    let first = (String(selection.prefix(7)) + "-01").day
    let offset = Date.gregorian.component(.weekday, from: first) - 1
    let n = Date.gregorian.range(of: .day, in: .month, for: first)?.count ?? 31
    VStack(spacing: 5) {
      HStack {
        Button("Previous month", systemImage: "chevron.left") {
          select(max(plan.start, first.adding(.month, -1).key))
        }.disabled(first.key <= plan.start)
        Spacer()
        Text(first.label("MMMM yyyy")).font(.headline)
        Spacer()
        Button("Next month", systemImage: "chevron.right") {
          select(first.adding(.month, 1).key)
        }.disabled(first.adding(.month, 1).key > plan.end)
      }.labelStyle(.iconOnly).buttonStyle(.borderless)
      HStack(spacing: 0) {
        ForEach(0..<7, id: \.self) { i in
          Text(first.adding(.day, i - offset).label("EEEEE")).font(.caption).foregroundStyle(Color.muted)
            .frame(maxWidth: .infinity)
        }
      }
      ForEach(0..<((offset + n + 6) / 7), id: \.self) { week in
        let start = first.adding(.day, week * 7 - offset)
        HStack(spacing: 0) {
          ForEach(0..<7, id: \.self) { column in
            let index = week * 7 + column - offset
            if (0..<n).contains(index) {
              dayButton(start.adding(.day, column).key, number: index + 1)
            } else {
              Color.clear.frame(maxWidth: .infinity, maxHeight: 44)
            }
          }
        }
        let end = start.adding(.day, 7).key
        if let preview = pinned, preview >= start.key, preview < end,
          let rows = days[preview], !rows.isEmpty {
          dayPreview(preview, rows)
            .transition(reduce ? .identity : .scale(scale: 0.95, anchor: .top).combined(with: .opacity))
        }
      }
    }.animation(reduce ? nil : .snappy(duration: 0.24), value: pinned)
      .animation(reduce ? nil : .spring(duration: 0.29, bounce: 0.22), value: pressed)
      .onChange(of: selection) { _, new in if pinned != new { pinned = nil } }
      .sensoryFeedback(.selection, trigger: pinned)
  }

  private func dayButton(_ date: String, number: Int) -> some View {
    let rows = days[date] ?? []
    let highlighted = (pressed ?? selection) == date
    return Button {
      pinned = pinned == date || rows.isEmpty ? nil : date
      select(date)
    } label: {
      VStack(spacing: 2) {
        Text(String(number)).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6)
        BillIcons(rows: rows, size: rows.count > 2 ? 16 : rows.count == 2 ? 19 : 22)
          .frame(width: 0, height: 22)
          .scaleEffect(pressed == date && !reduce ? 1.14 : 1)
      }.frame(maxWidth: .infinity, minHeight: 49)
        .background(highlighted ? Color.ocean.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }.buttonStyle(PlanDayPress(date: date, pressed: $pressed))
      .disabled(date < plan.start || date > plan.end)
      .accessibilityLabel(date.day.label("MMMM d") + ", \(rows.count) bills")
      .accessibilityValue(rows.map { $0.name + ", " + $0.status }.joined(separator: ", "))
      .accessibilityAddTraits(selection == date ? .isSelected : [])
  }

  private func dayPreview(_ date: String, _ rows: [Plan.Bill]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(date.day.label("EEEE, MMMM d")).font(.subheadline.bold())
      if plan.estimate(store, model) != nil, let projected = plan.projected(on: date) {
        LabeledContent("Projected available", value: money(projected)).bold()
        Text("All selected cash accounts · Before reserve · Deposits excluded").foregroundStyle(Color.muted)
      } else {
        Text(date < plan.today ? "Past date · No forecast" : plan.days == 0 ? "Set up Before payday for a forecast."
          : date >= (plan.payday ?? "") ? "Outside the confirmed pay period." : "Unavailable · Check Before payday.")
          .foregroundStyle(Color.muted)
      }
      ForEach(rows) { bill in
        NavigationLink {
          BillDetail(model: model, id: bill.id)
        } label: {
          HStack {
            BillIcons(rows: [bill], size: 31)
            VStack(alignment: .leading) {
              Text(bill.name).font(.subheadline.weight(.medium))
              Text(bill.status).foregroundStyle(Color.muted)
            }
            Spacer()
            Amount(value: bill.remaining == 0 ? bill.amount : bill.remaining, size: 15)
            Image(systemName: "chevron.right").foregroundStyle(Color.muted)
          }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(Press())
      }
    }.font(.caption).padding(12).background(Color.ocean.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
  }
}

struct PlanCycle: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  let model: PlanModel
  let plan: Plan
  let bills: [Plan.Bill]
  @State private var first: Date?
  @State private var second: Date?
  @State private var picking = false
  @State private var editingStart = true
  @State private var draft = Date.now

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 12) {
          Text("Between paydays").font(.headline)
          HStack {
            endpoint(first, start: true)
            Image(systemName: "arrow.right").foregroundStyle(Color.muted)
            endpoint(second, start: false)
          }
          if let first, let second {
            let rows = inCycle(first, second)
            band(first, second, rows)
            Text("\(rows.count) " + (rows.count == 1 ? "bill" : "bills") + " · \(rows.filter { $0.remaining > 0 }.count) unpaid")
              .font(.headline.monospacedDigit()).contentTransition(.numericText())
          }
          Text("Includes the first payday and stops before the next. Skipped bills stay out. Your saved payday won’t change.")
            .font(.footnote).foregroundStyle(Color.muted)
        }.surface(16)
        if let first, let second {
          ForEach(inCycle(first, second)) { bill in
            NavigationLink {
              BillDetail(model: model, id: bill.id)
            } label: {
              PlanRow(bill: bill, today: plan.today).surface(12)
            }.buttonStyle(Press())
          }
        }
      }.padding(16)
    }.sheet(isPresented: $picking) {
      NavigationStack {
        Form {
          DatePicker("Payday", selection: $draft, in: range, displayedComponents: .date)
            .datePickerStyle(.graphical)
          let deposits = plan.suggestions.filter { range.contains($0.date.day) }
          if !deposits.isEmpty {
            Section("Scheduled deposits") {
              ForEach(deposits.indices, id: \.self) { i in
                let deposit = deposits[i]
                Button {
                  draft = deposit.date.day
                } label: {
                  LabeledContent(deposit.name, value: deposit.date.day.label("MMM d, yyyy"))
                }
              }
            }
          }
        }.navigationTitle(editingStart ? "First payday" : "Next payday")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picking = false } }
            ToolbarItem(placement: .confirmationAction) {
              Button("Select") {
                if editingStart { first = draft } else { second = draft }
                picking = false
              }.disabled(!range.contains(draft))
            }
          }
      }
    }
  }

  private var range: ClosedRange<Date> {
    if editingStart { return plan.start.day...(second ?? plan.end.day).adding(.day, -1) }
    return (first ?? plan.start.day).adding(.day, 1)...plan.end.day
  }

  private func endpoint(_ value: Date?, start: Bool) -> some View {
    Button {
      editingStart = start
      let suggested = value ?? plan.payday?.day ?? plan.today.day
      draft = min(range.upperBound, max(range.lowerBound, suggested))
      picking = true
    } label: {
      VStack(spacing: 4) {
        Text(start ? "First payday" : "Next payday").font(.caption).foregroundStyle(Color.muted)
        Text(value?.label("MMM d, yyyy") ?? "Choose date").font(.subheadline.bold())
      }.frame(maxWidth: .infinity, minHeight: 52)
        .background(Color.ocean.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }.buttonStyle(Press()).foregroundStyle(Color.ocean)
  }

  private func inCycle(_ first: Date, _ second: Date) -> [Plan.Bill] {
    let start = first.key, end = second.key
    return bills.filter { $0.date >= start && $0.date < end && $0.skip != true }
  }

  private func band(_ first: Date, _ second: Date, _ rows: [Plan.Bill]) -> some View {
    let dates = Set(rows.map(\.date)).sorted()
    let total = Date.gregorian.dateComponents([.day], from: first, to: second).day ?? 1
    return GeometryReader { geo in
      let width = max(0, geo.size.width - 18)
      ZStack(alignment: .leading) {
        Capsule().fill(LinearGradient(colors: [.ocean, .gain], startPoint: .leading, endPoint: .trailing))
          .frame(height: 18)
        ForEach([CGFloat(0), width], id: \.self) { x in
          Circle().strokeBorder(Color.white, lineWidth: 2).frame(width: 12, height: 12).offset(x: x + 3)
        }
        ForEach(dates, id: \.self) { date in
          let gap = Date.gregorian.dateComponents([.day], from: first, to: date.day).day ?? 0
          Circle().fill(.white).frame(width: 6, height: 6)
            .offset(x: 6 + width * CGFloat(gap) / CGFloat(max(1, total)))
        }
      }.animation(reduce ? nil : .snappy, value: [first, second])
    }.frame(height: 18).accessibilityHidden(true)
  }
}
