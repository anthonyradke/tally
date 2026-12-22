import SwiftUI

struct Highlights: Decodable {
  struct Item: Decodable {
    var name, category, cadence, next_expected, status: String?
    var account_id, entry_id: Int?
    var hidden: Bool?
    var usual_amount, last_amount, amount, balance, ahead_by: Int?
    var description: String {
      if balance != nil { return "Owed to you" }
      if ahead_by != nil { return "Above your usual pace" }
      if let usual_amount, let last_amount, last_amount > usual_amount {
        return "Up from " + money(usual_amount)
      }
      if let cadence {
        return cadence.capitalized + (next_expected.map { " on " + $0.day.label("MMM d") } ?? "")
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
  @State private var blooming: Int?
  @Environment(\.accessibilityReduceMotion) var reduce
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
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          Segments(["Spending", "Income"], $flow)
          Button {
            style = 1 - style
          } label: {
            Label(
              style == 0 ? "Trends" : "Mix",
              systemImage: style == 0 ? "chart.bar.fill" : "chart.pie.fill"
            )
            .font(.subheadline.bold()).frame(width: 99, height: 40)
          }.buttonStyle(.plain).glassEffect()
        }
        VStack(spacing: 10) {
          StepperTitle(
            title: month.day.label("MMMM yyyy"),
            back: offset + (style == 0 ? 1 : 6) < ledger.past.count, next: offset > 0, move: move)
          if style == 0 {
            Ring(
              shares: shares, total: shares.reduce(0) { $0 + $1.value },
              categories: ledger.categories
            )
            .frame(height: 218)
          } else {
            VStack(alignment: .leading, spacing: 5) {
              Amount(value: values.indices.contains(index) ? values[index] : 0, size: 38)
              Text("Monthly average  " + money(values.mean)).font(.caption.monospacedDigit())
                .foregroundStyle(Color.muted)
              Plot(
                values: values, labels: months.map { $0.month.day.label("MMM") }, columns: true,
                average: true, selected: $selected, page: move
              ).frame(height: 149)
            }.frame(height: 218)
          }
        }.surface(12)
        if let highlights, flow == 0, offset == 0 {
          HighlightRows(highlights: highlights, today: ledger.today)
        }
        Text("By Category").font(.title3.bold())
        if shares.isEmpty { Text("No transactions this month").foregroundStyle(Color.muted) }
        VStack(spacing: 0) {
          ForEach(shares) { share in
            NavigationLink {
              CategoryDetail(category: share.category)
            } label: {
              HStack(spacing: 13) {
                let sum = shares.reduce(0) { $0 + max(0, $1.value) }
                let ratio = Double(max(0, share.value)) / Double(max(1, sum))
                IconBloom(category: share.category, trigger: blooming == share.id ? 1 : 0)
                VStack(spacing: 8) {
                  HStack {
                    Text(share.category.name).font(.body.weight(.medium))
                    Text(ratio, format: .percent.precision(.fractionLength(0))).font(
                      .caption.monospacedDigit()
                    ).foregroundStyle(Color.muted)
                    Spacer()
                    Amount(value: share.value, size: 16)
                  }
                  GeometryReader { g in
                    Capsule().fill(Color.elevated).overlay(alignment: .leading) {
                      Capsule().fill(share.category.pigment.color).frame(
                        width: max(0, g.size.width * ratio)
                      )
                      .animation(reduce ? nil : .spring(duration: 0.52), value: ratio)
                    }
                  }.frame(height: 4)
                }
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
              }.padding(.vertical, 11).contentShape(Rectangle())
            }.buttonStyle(.plain)
              .simultaneousGesture(TapGesture().onEnded { blooming = share.id })
              .onAppear { if blooming == share.id { blooming = nil } }
            Divider().padding(.leading, 51)
          }
        }
      }.padding(.horizontal, 16).padding(.vertical, 8)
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
  let categories: [Category]
  @Environment(\.accessibilityReduceMotion) var reduce
  @State private var index: Int?
  var body: some View {
    let items = categories.map { c in
      Share(category: c, value: max(0, shares.first { $0.id == c.id }?.value ?? 0))
    }
    let sum = Double(max(1, items.reduce(0) { $0 + $1.value }))
    let active = index.flatMap {
      items.indices.contains($0) && items[$0].value > 0 ? items[$0] : nil
    }
    ZStack {
      ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
        let start = Double(items.prefix(i).reduce(0) { $0 + $1.value }) / sum
        let length = Double(item.value) / sum
        let gap = min(0.0028, length / 6)
        Circle().trim(from: start + gap, to: start + length - gap)
          .stroke(
            item.category.pigment.color,
            style: StrokeStyle(lineWidth: index == i ? 32 : 26, lineCap: .butt)
          )
          .rotationEffect(.degrees(-90)).padding(22)
          .animation(reduce ? nil : .spring(duration: 0.52, bounce: 0.1), value: [start, length])
          .animation(reduce ? nil : .snappy, value: index)
      }
      if !items.contains(where: { $0.value > 0 }) {
        Circle().stroke(Color.elevated, lineWidth: 26).padding(22)
      }
      VStack(spacing: 4) {
        Text(active?.category.name ?? "Total").font(.subheadline.weight(.medium)).foregroundStyle(
          .secondary
        ).lineLimit(1)
        Amount(value: active?.value ?? total, size: 28)
        if let active {
          Text("\(Int(Double(active.value)*100/sum))%  ›").font(.caption.bold()).foregroundStyle(
            .tint)
        }
      }.frame(width: 134)
      if let active {
        NavigationLink {
          CategoryDetail(category: active.category)
        } label: {
          Circle().fill(.clear).frame(width: 158).contentShape(Circle())
        }
        .accessibilityLabel("Open " + active.category.name)
      }
    }.aspectRatio(1, contentMode: .fit)
      .onChange(of: shares.map(\.value)) { _, _ in index = nil }
      .simultaneousGesture(
        DragGesture(minimumDistance: 0).onChanged { v in
          let dx = v.location.x - 109
          let dy = v.location.y - 109
          guard hypot(dx, dy) > 68 else { return }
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
    let items = highlights.notable + owed + bills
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
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text(item.name ?? item.category ?? "Spending").font(.subheadline.bold())
              Text(item.description).font(.caption).foregroundStyle(Color.muted)
            }
            Spacer()
            Amount(
              value: item.amount ?? item.balance ?? item.last_amount ?? item.ahead_by ?? 0, size: 16
            )
            if item.balance != nil, let id = item.account_id {
              Button("Split") { person = id }.font(.caption.bold()).buttonStyle(.bordered)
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
