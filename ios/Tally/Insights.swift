import SwiftUI

struct Highlights: Decodable {
  struct Item: Decodable {
    var name, category, cadence, next_expected: String?
    var usual_amount, last_amount, amount, balance, ahead_by: Int?
    var description: String {
      if balance != nil { return "Owed to you" }
      if ahead_by != nil { return "Above your usual pace" }
      if let usual_amount, let last_amount, last_amount > usual_amount {
        return "Up from " + money(usual_amount)
      }
      if let cadence {
        return cadence.capitalized + (next_expected.map { "  •  " + $0.day.label("MMM d") } ?? "")
      }
      return "Unusually large charge"
    }
  }
  let recurring, notable, owes: [Item]
}
struct Insights: View {
  @Environment(Store.self) var store
  @State private var flow = 0
  @State private var style = 0
  @State private var offset = 0
  @State private var selected: Int?
  @State private var highlights: Highlights?
  var body: some View {
    let ledger = store.ledger
    let months = ledger.past.dropLast(min(offset, max(0, ledger.past.count - 1))).suffix(6).map {
      $0
    }
    let index = min(selected ?? (months.count - 1), months.count - 1)
    let month = months.indices.contains(index) ? months[index].month : ledger.today
    let shares = ledger.breakdown(
      month...month.day.adding(.month, 1).adding(.day, -1).key, flow: flow)
    let values = ledger.trends(months, flow: flow)
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(spacing: 10) {
          Segments(["Spending", "Income"], $flow)
          Segments(["Mix", "Trends"], $style)
        }
        VStack(spacing: 10) {
          StepperTitle(
            title: month.day.label("MMMM yyyy"),
            back: offset + (style == 0 ? 1 : 6) < ledger.past.count, next: offset > 0, move: move)
          if style == 0 {
            Ring(shares: shares, total: shares.reduce(0) { $0 + $1.value })
              .frame(height: 258).id(month + String(flow))
          } else {
            VStack(alignment: .leading, spacing: 5) {
              Amount(value: values.indices.contains(index) ? values[index] : 0, size: 38)
              Text("Monthly average  " + money(values.mean)).font(.caption.monospacedDigit())
                .foregroundStyle(Color.muted)
              Plot(
                values: values, labels: months.map { $0.month.day.label("MMM") }, columns: true,
                average: true, selected: $selected, page: move
              ).frame(height: 176)
            }.frame(height: 258)
          }
        }.surface()
        if let highlights, flow == 0, offset == 0 {
          let list = highlights.notable + highlights.owes + highlights.recurring
          if !list.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
              Label("Highlights", systemImage: "lightbulb").font(.headline)
              ForEach(Array(list.enumerated()), id: \.offset) { _, item in
                HStack {
                  VStack(alignment: .leading) {
                    Text(item.name ?? item.category ?? "Spending").font(.subheadline.bold())
                    Text(item.description).font(.caption).foregroundStyle(Color.muted)
                  }
                  Spacer()
                  Amount(
                    value: item.amount ?? item.balance ?? item.last_amount ?? item.ahead_by ?? 0,
                    size: 16)
                }
              }
            }.surface()
          }
        }
        Text("By Category").font(.title3.bold())
        if shares.isEmpty { Text("No transactions this month").foregroundStyle(Color.muted) }
        VStack(spacing: 0) {
          ForEach(shares) { share in
            NavigationLink {
              CategoryDetail(category: share.category)
            } label: {
              HStack(spacing: 13) {
                Badge(category: share.category)
                Text(share.category.name).font(.body.weight(.medium))
                Spacer()
                Amount(value: share.value, size: 16)
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
              }.padding(.vertical, 11).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider().padding(.leading, 51)
          }
        }
      }.padding(16)
    }.page("Insights")
      .onChange(of: style) { _, _ in
        selected = nil
        offset = 0
      }
      .task(id: store.revision) {
        highlights = try? await store.client.get("insights/highlights", Highlights.self)
      }
  }
  func move(_ n: Int) {
    let amount = style == 0 ? 1 : 6
    offset = max(0, min(max(0, store.ledger.past.count - 1), offset - n * amount))
    selected = nil
  }
}
struct Ring: View {
  let shares: [Share]
  let total: Int
  @State private var index: Int?
  var body: some View {
    let items = shares.filter { $0.value > 0 }
    let sum = Double(max(1, items.reduce(0) { $0 + $1.value }))
    let active = index.flatMap { items.indices.contains($0) ? items[$0] : nil }
    ZStack {
      ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
        let start = Double(items.prefix(i).reduce(0) { $0 + $1.value }) / sum
        let length = Double(item.value) / sum
        let gap = min(0.0028, length / 6)
        Circle().trim(from: start + gap, to: start + length - gap)
          .stroke(
            item.category.pigment.color,
            style: StrokeStyle(lineWidth: index == i ? 39 : 32, lineCap: .butt)
          )
          .rotationEffect(.degrees(-90)).padding(22)
          .animation(.snappy, value: index)
      }
      if items.isEmpty { Circle().stroke(Color.elevated, lineWidth: 32).padding(22) }
      VStack(spacing: 4) {
        Text(active?.category.name ?? "Total").font(.subheadline.weight(.medium)).foregroundStyle(
          .secondary
        ).lineLimit(1)
        Amount(value: active?.value ?? total, size: 28)
        if let active {
          Text("\(Int(Double(active.value)*100/sum))%  ›").font(.caption.bold()).foregroundStyle(
            .tint)
        }
      }.frame(width: 155)
      if let active {
        NavigationLink {
          CategoryDetail(category: active.category)
        } label: {
          Circle().fill(.clear).frame(width: 158).contentShape(Circle())
        }
        .accessibilityLabel("Open " + active.category.name)
      }
    }.aspectRatio(1, contentMode: .fit)
      .simultaneousGesture(
        DragGesture(minimumDistance: 0).onChanged { v in
          let dx = v.location.x - 129
          let dy = v.location.y - 129
          guard hypot(dx, dy) > 82 else { return }
          let f = (atan2(dy, dx) / (2 * .pi) + 1.25).truncatingRemainder(dividingBy: 1)
          var end = 0.0
          index = items.firstIndex {
            end += Double($0.value) / sum
            return f < end
          }
        }
      ).sensoryFeedback(.selection, trigger: index)
  }
}
struct CategoryDetail: View {
  @Environment(Store.self) var store
  var category: Category
  @State private var range = 0
  @State private var selected: Int?
  @State private var all: [Entry]?
  var body: some View {
    let history = store.ledger.past
    let months = Array(history.suffix([6, 12, history.count][range]))
    let values = store.ledger.trends(months, flow: category.flow, category: category.id)
    let date = selected.flatMap { months.indices.contains($0) ? months[$0].month : nil }
    let rows = (all ?? store.posted).filter {
      $0.category_id == category.id && $0.date <= store.ledger.today
        && $0.date >= (months.first?.month ?? "")
        && (date == nil || $0.date.prefix(7) == date?.prefix(7))
    }
    List {
      VStack(alignment: .leading, spacing: 12) {
        Segments(["6M", "Year", "All"], $range)
        Text(date?.day.label("MMMM yyyy") ?? "Total").foregroundStyle(Color.muted)
        Amount(value: rows.reduce(0) { $0 + $1.amount }, size: 38)
        Plot(
          values: values,
          labels: months.enumerated().map {
            $0.offset % max(1, (months.count + 5) / 6) == 0 ? $0.element.month.day.label("MMM") : ""
          }, columns: true, average: true, selected: $selected
        ).frame(height: 180)
        if selected != nil { Button("Show full range") { selected = nil } }
      }.padding(.vertical).cleanRow()
      ForEach(rows) { EntryLink(entry: $0).cleanRow() }
    }.listStyle(.plain).screen().navigationTitle(category.name)
      .onChange(of: range) { _, _ in selected = nil }
      .onChange(of: store.entries) { _, _ in all = nil }.task(id: store.revision) {
        all =
          (try? await store.client.get(
            "transactions", Page.self, query: ["category": String(category.id), "limit": "100000"]))?
          .items
      }
  }
}
