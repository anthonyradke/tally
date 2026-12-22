import SwiftUI

extension Plan.Cash {
  var expires: Date? {
    guard issue == nil, let synced_at, let balance_at,
      let sync = try? Date(synced_at, strategy: .iso8601),
      let balance = try? Date(balance_at, strategy: .iso8601),
      max(sync, balance).timeIntervalSinceNow <= 300 else { return nil }
    return min(sync, balance).addingTimeInterval(86_400)
  }

  var freshAmount: Int? {
    guard let expires, expires > .now else { return nil }
    return available
  }
}

extension Plan {
  @MainActor func freshCash(_ store: Store, _ model: PlanModel) -> Int? {
    guard !store.offline, model.error == nil, model.plan?.version == version,
      today == model.clock.key, !pool.isEmpty, let available else { return nil }
    let selected = cash.filter { pool.contains($0.id) }
    guard selected.count == pool.count, selected.allSatisfy({ $0.freshAmount != nil }) else { return nil }
    return available
  }

  @MainActor func estimate(_ store: Store, _ model: PlanModel) -> Int? {
    guard days > 0, freshCash(store, model) != nil else { return nil }
    return left
  }

  // Round down to cents. A shortfall of even one cent must stay visible.
  func dailyCash(_ left: Int) -> String {
    let count = max(1, days)
    let daily = left / count - (left % count < 0 ? 1 : 0)
    return money(daily) + " / day"
  }

  func projected(on date: String) -> Int? {
    guard let left, let payday, date >= today, date < payday else { return nil }
    // Reverse later deductions from the verified end balance. Past-due bills
    // stay deducted on every day. Expected deposits never fund this forecast.
    return bills.lazy.filter { $0.included && $0.date > date }.reduce(left + reserve) { $0 + $1.remaining }
  }
}

struct PlanClock: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var size
  let plan: Plan
  let left: Int
  @State private var drawn = false

  private var dial: some View {
    let span = plan.days <= 31 ? 31 : 366
    let color = left < 0 ? Color.adaptive(0xA33427, 0xFFAC95) : Color.ocean
    return ZStack {
      Circle().stroke(color.opacity(0.1), lineWidth: 9)
      Circle().trim(from: 0, to: drawn || reduce ? CGFloat(plan.days) / CGFloat(span) : 0)
        .stroke(color.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
        .rotationEffect(.degrees(-103))
        .animation(reduce ? nil : .spring(duration: 0.72, bounce: 0.11), value: drawn)
      ForEach(0..<12, id: \.self) { index in
        Capsule().fill(color.opacity(0.55)).frame(width: 1.5, height: index % 3 == 0 ? 6 : 3)
          .offset(y: -38).rotationEffect(.degrees(Double(index) * 30))
      }
      VStack(spacing: 0) {
        Text(String(plan.days)).font(.system(size: 30, weight: .bold, design: .rounded))
        Text(plan.days == 1 ? "day" : "days").font(.system(size: 13, weight: .medium))
      }
    }.frame(width: 104, height: 104).padding(6)
      .accessibilityElement(children: .ignore).accessibilityLabel("\(plan.days) days until payday")
      .onAppear { drawn = true }
  }

  var body: some View {
    let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
      : AnyLayout(HStackLayout(spacing: 16))
    VStack(alignment: .leading, spacing: 10) {
      Text(plan.interval).font(.subheadline).foregroundStyle(Color.muted)
      layout {
        dial
        VStack(alignment: .leading, spacing: 5) {
          Text(left < 0 ? "Estimated shortfall" : "Estimated cash left").font(.subheadline)
          Amount(value: left, size: 27)
          Text(plan.dailyCash(left)).font(.headline.monospacedDigit())
            .foregroundStyle(left < 0 ? Color.adaptive(0xA33427, 0xFFAC95) : Color.ocean)
        }
      }
      if let bill = plan.bills.first(where: \.included) {
        Text((bill.date < plan.today ? "Past due" : "Next") + " · " + bill.name + " · "
          + money(bill.remaining) + " · " + bill.date.day.label("MMM d"))
          .font(.footnote.weight(.medium))
      } else {
        Text("No bills to deduct before payday").font(.footnote).foregroundStyle(Color.muted)
      }
    }.padding(.vertical, 6)
  }
}

struct PlanTimeline: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  let plan: Plan
  let left: Int?
  @State private var expanded = false

  var body: some View {
    let bills = plan.bills.filter(\.included)
    let deposits = plan.suggestions.filter { plan.pool.contains($0.account) && $0.date <= (plan.payday ?? "") }
    let billsByDay = Dictionary(grouping: bills, by: \.date)
    let depositsByDay = Dictionary(grouping: deposits, by: \.date)
    let dates = Set(bills.map(\.date) + deposits.map(\.date) + [plan.today, plan.payday ?? plan.today])
    let low = max(plan.today, bills.last?.date ?? plan.today)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(dates.sorted(), id: \.self) { date in
        HStack(alignment: .top, spacing: 12) {
          Circle().fill(date == low && left != nil ? Color.ocean : Color.muted)
            .frame(width: 9, height: 9).padding(.top, 5)
            .overlay(Circle().stroke(Color.ocean.opacity(0.23), lineWidth: 4)
              .frame(width: 15, height: 15).padding(.top, 5).opacity(date == low && left != nil ? 1 : 0))
          VStack(alignment: .leading, spacing: 7) {
            Text(date.day.label("EEE, MMM d") + (date == plan.payday ? " · Payday" :
              date == plan.today ? " · Today" : date < plan.today ? " · Past due" : ""))
              .font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
            ForEach(billsByDay[date] ?? []) { bill in
              LabeledContent(bill.name + (bill.source == "Expected" ? " · Estimate" : ""),
                             value: money(-bill.remaining))
            }
            let incoming = depositsByDay[date] ?? []
            ForEach(incoming.indices, id: \.self) { i in
              let deposit = incoming[i]
              LabeledContent(deposit.name + " · Excluded", value: deposit.amount.map { money($0, plus: true) } ?? "—")
                .foregroundStyle(Color.muted)
            }
            if let left, date == low, let available = plan.available {
              DisclosureGroup(isExpanded: $expanded) {
                VStack(spacing: 7) {
                  LabeledContent("Available now", value: money(available))
                  ForEach(bills) { bill in
                    LabeledContent(bill.name + " · " + bill.date.day.label("MMM d"), value: money(-bill.remaining))
                  }
                  Divider()
                  LabeledContent("Projected low", value: money(left + plan.reserve))
                  LabeledContent("Reserve", value: money(-plan.reserve))
                  LabeledContent("After reserve", value: money(left)).bold()
                }.font(.footnote).padding(.top, 8)
              } label: {
                LabeledContent("Lowest available", value: money(left + plan.reserve)).bold()
                  .foregroundStyle(Color.ocean)
              }.padding(10).background(Color.ocean.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .animation(reduce ? nil : .snappy, value: expanded)
                .accessibilityIdentifier("planningLow")
            } else if left != nil, let projected = plan.projected(on: date) {
              LabeledContent("Projected available", value: money(projected))
                .font(.footnote).foregroundStyle(Color.muted)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 17)
          .background(alignment: .leading) {
            if date != plan.payday {
              Rectangle().fill(Color.ocean.opacity(0.22)).frame(width: 2).padding(.leading, 3.5).offset(y: 10)
            }
          }
      }
      Text("Selected accounts only. Scheduled deposits are shown for reference. The low is before your reserve.")
        .font(.footnote).foregroundStyle(Color.muted)
    }.font(.subheadline.monospacedDigit()).padding(.vertical, 6)
  }
}
