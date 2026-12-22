import SwiftUI

struct InsightTransfer: Decodable, Identifiable {
  struct Posting: Decodable {
    let date: String
    let amount: Int
  }
  let entry: Entry
  let sent, received: [Posting]
  var id: Int { entry.id }
  var outgoing: Int { sent.reduce(0) { $0 + $1.amount } }
  var incoming: Int { received.reduce(0) { $0 + $1.amount } }
  var matched: Bool {
    !sent.isEmpty && !received.isEmpty && outgoing == entry.amount && incoming == entry.amount
  }
  var status: String {
    if matched { return "Both sides match" }
    if sent.isEmpty && received.isEmpty {
      return entry.split_group?.count == 32 ? "Split share · No separate postings" : "Ledger only · No linked postings"
    }
    if outgoing == incoming { return money(abs(entry.amount - outgoing)) + " difference from ledger on both sides" }
    return money(abs(outgoing - incoming)) + " unmatched between banks"
  }
}

struct InsightTransfers: View {
  private struct Paths: Decodable {
    let bank_enabled: Bool
    let items: [InsightTransfer]
  }
  let month: String
  @Environment(Store.self) private var store
  @State private var data: Paths?
  @State private var failed = false
  @State private var retry = 0

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        Text(month.day.label("MMMM yyyy")).font(.title2.bold())
        if let data {
          if data.items.isEmpty {
            ContentUnavailableView("No transfers this month", systemImage: "arrow.left.arrow.right")
          } else {
            Text(data.bank_enabled ? "Open a transfer to compare linked bank postings with the ledger."
                 : "Bank sync is off. Only ledger entries are available.")
              .font(.subheadline).foregroundStyle(Color.muted)
            ForEach(data.items) { item in
              TransferStrip(path: item, enabled: data.bank_enabled)
            }
          }
        } else if failed {
          Button("Transfers unavailable. Retry") { retry += 1 }.frame(minHeight: 44)
        } else {
          ProgressView("Loading transfers…")
        }
      }.padding(.horizontal, 16)
    }.screen().navigationTitle("Transfer Paths").navigationBarTitleDisplayMode(.inline)
      .task(id: [retry, store.revision]) {
        failed = false
        data = nil
        do {
          let result = try await store.client.get("insights/transfers", Paths.self,
                                                  query: ["ym": String(month.prefix(7))])
          if !Task.isCancelled { data = result }
        } catch {
          if !Task.isCancelled { failed = true }
        }
      }
  }
}

private struct TransferStrip: View {
  let path: InsightTransfer
  let enabled: Bool
  @State private var open = false
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    let entry = path.entry
    let source = store.ledger.account(entry.from_id)?.name ?? "Source account"
    let destination = store.ledger.account(entry.to_id)?.name ?? "Destination account"
    let dateLabel = entry.date.day.label("MMMM d, yyyy")
    let statusLabel = enabled ? ", " + path.status : ""
    let spoken = "\(entry.what), \(money(entry.amount)) from \(source) to \(destination), \(dateLabel)\(statusLabel)"
    VStack(alignment: .leading, spacing: 10) {
      Button {
        withAnimation(reduce ? nil : .spring(duration: 0.42, bounce: 0.09)) { open.toggle() }
      } label: {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text(entry.date.day.label("MMM d") + " · " + entry.what).font(.subheadline.weight(.medium))
            Spacer(minLength: 4)
            Amount(value: entry.amount, size: 19)
            Image(systemName: "chevron.down").font(.caption.bold())
              .rotationEffect(.degrees(open ? 180 : 0))
          }
          let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading))
                                            : AnyLayout(HStackLayout(spacing: 10))
          layout {
            Text(source).foregroundStyle(Color.ocean)
            Image(systemName: textSize >= .xxLarge ? "arrow.down" : "arrow.right")
              .font(.caption.bold()).foregroundStyle(Color.muted)
            Text(destination).foregroundStyle(Color.gain)
          }.font(.headline)
          if enabled {
            Label(path.status, systemImage: path.matched ? "checkmark.circle.fill" : "arrow.left.arrow.right")
              .font(.caption.bold()).foregroundStyle(path.matched ? Color.gain : .muted)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(Press())
        .accessibilityLabel(spoken)
        .accessibilityValue(open ? "Expanded" : "Collapsed")
      VStack(spacing: 1) {
        if open {
          leg(source, outgoing: true)
          leg(destination, outgoing: false)
        }
      }.clipShape(RoundedRectangle(cornerRadius: 15))
      if open {
        Button("View ledger entry · " + entry.date.day.label("MMM d, yyyy")) {
          store.panel = .detail(entry)
        }.font(.subheadline.bold()).frame(minHeight: 44)
      }
    }.surface(16).sensoryFeedback(.selection, trigger: open)
  }

  private func leg(_ name: String, outgoing: Bool) -> some View {
    let postings = outgoing ? path.sent : path.received
    let total = outgoing ? path.outgoing : path.incoming
    let tint = outgoing ? Color.ocean : .gain
    let gap = path.entry.amount - total
    return VStack(alignment: .leading, spacing: 6) {
      Label((outgoing ? "From " : "To ") + name, systemImage: outgoing ? "arrow.up.right" : "arrow.down.left")
        .font(.subheadline.bold()).foregroundStyle(tint)
      if !enabled {
        Text("Bank history unavailable")
      } else if postings.isEmpty {
        Text("No linked posting")
      } else {
        ForEach(Array(postings.enumerated()), id: \.offset) { _, posting in
          LabeledContent("Posted " + posting.date.day.label("MMM d, yyyy"),
                         value: money(outgoing ? -posting.amount : posting.amount, plus: true))
        }
        if gap != 0 {
          Text(money(abs(gap)) + (gap > 0 ? " below ledger" : " above ledger")).bold()
        }
      }
    }.font(.footnote.monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading)
      .padding(12).background(tint.opacity(0.1))
      .transition(reduce ? .identity : .modifier(active: InsightFold(angle: outgoing ? -84 : 84, top: outgoing),
                                                  identity: InsightFold(angle: 0, top: outgoing)))
  }
}

private struct InsightFold: ViewModifier {
  var angle: Double
  let top: Bool
  func body(content: Content) -> some View {
    content.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0),
                             anchor: top ? .top : .bottom, perspective: 0.42)
      .opacity(angle == 0 ? 1 : 0.18)
  }
}
