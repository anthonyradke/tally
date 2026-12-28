import SwiftUI

private extension Plan.Candidate {
  var priceChange: Int { abs(amount - (previous ?? amount)) }
}

struct PlanAudit: View {
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var size
  let model: PlanModel
  @Binding var reviewing: Plan.Candidate?
  @State private var toggled = Set<String>()

  private func counted(_ item: Plan.Commitment) -> Bool {
    item.subscription != toggled.contains(item.id)
  }

  var body: some View {
    List {
      if let plan = model.plan {
        if let commitments = plan.commitments {
          let seriesIDs = Set(plan.series.map(\.id))
          let prices = commitments.sorted { $0.annual > $1.annual }
          let included = prices.filter { counted($0) }
          let changes = included.filter { $0.previous != nil && $0.previous != $0.amount }
            .sorted { abs(delta($0)) > abs(delta($1)) }
          Section {
            if included.isEmpty {
              Text("Select subscriptions below to see their monthly and yearly cost.")
            } else {
              totals(included.reduce(0) { $0 + $1.annual })
            }
          } footer: {
            Text("Subscriptions and memberships are preselected by category. Adjust the selection for this visit without changing your bills.")
          }
          if !changes.isEmpty {
            Section {
              ForEach(changes) { item in
                priceChange(item, maximum: abs(delta(changes[0])))
              }
            } header: {
              Text("Price changes")
            } footer: {
              Text("Ranked by change per payment. Includes edits to confirmed prices. Individual date adjustments stay out.")
            }
          }
          Section {
            ForEach(prices) { item in
              HStack(spacing: 10) {
                Button {
                  if !toggled.insert(item.id).inserted { toggled.remove(item.id) }
                } label: {
                  Image(systemName: counted(item) ? "checkmark.circle.fill" : "circle")
                    .font(.title2).frame(width: 36, height: 44).foregroundStyle(Color.ocean)
                    .contentTransition(.symbolEffect(.replace))
                }.buttonStyle(Press()).accessibilityLabel("Count " + item.name)
                  .accessibilityValue(counted(item) ? "Included" : "Excluded")
                if item.source == "Confirmed", seriesIDs.contains(item.id) {
                  NavigationLink {
                    SeriesDetail(model: model, rule: item.id)
                  } label: { price(item) }
                } else {
                  price(item)
                }
              }
            }
            if prices.isEmpty {
              Text("No confirmed recurring bills or spending schedules.").foregroundStyle(Color.muted)
            }
          } header: {
            Text("Confirmed & scheduled · \(included.count) counted")
          } footer: {
            Text("Annual rates use 52 weekly, 26 biweekly, 12 monthly, 4 quarterly or 1 yearly payment. Monthly averages are rounded to cents.")
          }
        } else {
          PlanWarning(text: "Update the server to see confirmed subscription totals.")
        }
        let candidates = plan.review.sorted { $0.priceChange > $1.priceChange }
        Section {
          ForEach(candidates) { item in
            Button { reviewing = item } label: {
              RecurringRow(item: item).contentShape(Rectangle())
            }.buttonStyle(Press())
          }
          if candidates.isEmpty { Text("Nothing to review.").foregroundStyle(Color.muted) }
        } header: {
          Text("Detected · Excluded from totals")
        } footer: {
          Text("Review a payment to confirm it. Estimates may already appear on the calendar.")
        }
      }
    }.screen().navigationTitle("Subscription audit").navigationBarTitleDisplayMode(.inline)
      .animation(reduce ? nil : .snappy, value: toggled)
      .sensoryFeedback(.selection, trigger: toggled)
  }

  private func totals(_ annual: Int) -> some View {
    let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
      : AnyLayout(HStackLayout(spacing: 14))
    return layout {
      VStack(alignment: .leading, spacing: 6) {
        Text("Monthly average").font(.footnote)
        Amount(value: (annual + 6) / 12, size: 24).foregroundStyle(Color.ocean)
      }.frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .leading, spacing: 6) {
        Text("Yearly run rate").font(.footnote)
        Amount(value: annual, size: 24)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(.vertical, 9).transaction { if reduce { $0.disablesAnimations = true } }
  }

  private func delta(_ item: Plan.Commitment) -> Int {
    item.amount - (item.previous ?? item.amount)
  }

  private func priceChange(_ item: Plan.Commitment, maximum: Int) -> some View {
    let change = delta(item)
    let tint = change > 0 ? Color.adaptive(0xA33427, 0xFFAC95) : Color.gain
    return VStack(alignment: .leading, spacing: 6) {
      LabeledContent(item.name, value: money(change, plus: true)).font(.headline.monospacedDigit())
      Text(money(item.amount - change) + " → " + money(item.amount) + " · " + item.freq.capitalized)
        .font(.caption).foregroundStyle(Color.muted)
      GeometryReader { geo in
        Capsule().fill(tint.gradient)
          .frame(width: max(3, geo.size.width * CGFloat(abs(change)) / CGFloat(max(1, maximum))))
      }.frame(height: 5).accessibilityHidden(true)
    }.padding(.vertical, 4)
  }

  private func price(_ item: Plan.Commitment) -> some View {
    let account = store.ledger.account(item.account)?.name ?? "Check account"
    let detail = "\(item.source) · \(item.freq.capitalized) · \(account)"
    return VStack(alignment: .leading, spacing: 4) {
      LabeledContent(item.name, value: money(item.amount)).font(.subheadline.bold())
      Text(detail)
        .font(.caption).foregroundStyle(Color.muted)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
