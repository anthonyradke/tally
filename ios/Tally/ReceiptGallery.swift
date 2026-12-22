import PDFKit
import SwiftUI

struct ReceiptGalleryLink: View {
  var body: some View {
    NavigationLink {
      ReceiptGallery()
    } label: {
      Label("Receipts", systemImage: "photo.stack")
    }.accessibilityIdentifier("receipt-gallery")
  }
}

struct ReceiptRecord: Decodable, Identifiable {
  let id: Int
  let date, what, receipt: String

  struct Month: Identifiable {
    let id: String
    let records: [ReceiptRecord]
  }
  static func months(_ records: [ReceiptRecord]) -> [Month] {
    Dictionary(grouping: records) { String($0.date.prefix(7)) }
      .map { Month(id: $0.key, records: $0.value) }
      .sorted { $0.id > $1.id }
  }
}

private struct ReceiptGallery: View {
  @Environment(Store.self) private var store
  @Environment(\.scenePhase) private var phase
  @State private var months: [ReceiptRecord.Month]?
  @State private var failure: String?
  @State private var retry = 0
  @State private var reveal = false

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        if let failure {
          VStack(alignment: .leading, spacing: 8) {
            Label(failure, systemImage: "wifi.exclamationmark")
            Button("Retry") { retry += 1 }
          }.surface()
        }
        if let months, !months.isEmpty {
          Toggle(isOn: $reveal) {
            Label("Show receipt photos", systemImage: reveal ? "eye" : "eye.slash")
            Text("Photos can show amounts. They hide again when you leave.").font(.footnote)
          }.surface()
          ForEach(months) { month in
            ReceiptMonth(month: month, reveal: reveal)
          }
        } else if failure == nil {
          if months == nil {
            ProgressView("Loading receipts…").frame(maxWidth: .infinity)
          } else {
            ContentUnavailableView("No receipts yet", systemImage: "photo.stack",
              description: Text("Open a transaction and choose Add Receipt, or hold Add and choose Scan Receipt."))
          }
        }
      }.padding()
    }
    .background(Color.canvas).navigationTitle("Receipts").privacyCover()
    .onChange(of: phase) { _, value in if value != .active { reveal = false } }
    .onDisappear { reveal = false }
    .task(id: "\(store.revision)/\(retry)") {
      do {
        let rows = try await store.client.get("receipts", [ReceiptRecord].self)
        try Task.checkCancellation()
        months = ReceiptRecord.months(rows)
        failure = nil
      } catch {
        guard !Task.isCancelled else { return }
        months = ReceiptRecord.months(store.entries.compactMap { entry in
          guard let name = entry.receipt else { return nil }
          return ReceiptRecord(id: entry.id, date: entry.date, what: entry.what, receipt: name)
        })
        failure = "Can’t load the full gallery. Only cached entries are available."
      }
    }
  }
}

private struct ReceiptMonth: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  let month: ReceiptRecord.Month
  let reveal: Bool
  @State private var expanded = true
  private let columns = [GridItem(.adaptive(minimum: 125, maximum: 210), spacing: 14)]

  var body: some View {
    VStack(spacing: 16) {
      Button {
        withAnimation(reduce ? nil : .smooth(duration: 0.25)) { expanded.toggle() }
      } label: {
        HStack(spacing: 16) {
          ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.ocean.opacity(0.28))
              .rotationEffect(.degrees(-14)).offset(x: -5)
            RoundedRectangle(cornerRadius: 6).fill(Color.gain.opacity(0.48))
              .rotationEffect(.degrees(12)).offset(x: 4)
            if let first = month.records.first {
              ReceiptCover(record: first, reveal: reveal)
            }
          }.frame(width: 42, height: 54).accessibilityHidden(true)
          VStack(alignment: .leading) {
            Text((month.id + "-01").day.label("MMMM yyyy")).font(.title3.bold())
            Text(month.records.count == 1 ? "1 receipt" : "\(month.records.count) receipts")
              .font(.footnote).foregroundStyle(Color.muted)
          }
          Spacer()
          Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(Color.muted)
        }.contentShape(Rectangle())
      }.buttonStyle(Press()).accessibilityValue(expanded ? "Expanded" : "Collapsed")
      if expanded {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
          ForEach(month.records) { row in
            NavigationLink {
              ReceiptEntry(record: row)
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                ReceiptCover(record: row, reveal: reveal)
                  .frame(maxWidth: .infinity).frame(height: 136).padding(.bottom, 4)
                Text(row.what.isEmpty ? "Transaction" : row.what).font(.subheadline.bold()).lineLimit(2)
                Text(row.date.day.label("MMM d")).font(.footnote).foregroundStyle(Color.muted)
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(Press())
              .accessibilityElement(children: .combine)
              .accessibilityHint("Open transaction")
              .accessibilityIdentifier("receipt-entry-\(row.id)")
          }
        }
      }
    }.surface()
  }
}

private struct ReceiptCover: View {
  @Environment(Store.self) private var store
  let record: ReceiptRecord
  let reveal: Bool
  @State private var thumbnail: UIImage?
  @State private var failed = false

  var body: some View {
    ZStack {
      Color.elevated
      if reveal, let thumbnail {
        Image(uiImage: thumbnail).resizable().scaledToFit().privacySensitive()
      } else if reveal && !failed {
        ProgressView()
      } else {
        LinearGradient(colors: [Color.ocean.opacity(0.15), Color.gain.opacity(0.12)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        Image(systemName: reveal ? "doc.badge.ellipsis" : "lock.doc")
          .font(.title2).foregroundStyle(Color.ocean)
      }
    }.clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
      .task(id: reveal ? record.receipt : "") {
        thumbnail = nil
        failed = false
        guard reveal else { return }
        do {
          let data = try await store.client.send(store.client.request("receipts/" + record.receipt))
          try Task.checkCancellation()
          let image = try await Task.detached(priority: .utility) {
            if data.starts(with: "%PDF-".utf8) {
              guard let page = try ReceiptFrame.document(data).page(at: 0) else {
                throw Failure("No preview available.")
              }
              return page.thumbnail(of: CGSize(width: 330, height: 400), for: .cropBox)
            }
            return try ReceiptFrame.downsample(data, size: 400)
          }.value
          try Task.checkCancellation()
          thumbnail = image
        } catch { if !Task.isCancelled { failed = true } }
      }
  }
}

private struct ReceiptEntry: View {
  @Environment(Store.self) private var store
  let record: ReceiptRecord
  @State private var entry: Entry?
  @State private var failure: String?
  @State private var retry = 0

  var body: some View {
    Group {
      if let entry {
        Detail(entry: entry)
      } else if let failure {
        ContentUnavailableView {
          Label("Transaction unavailable", systemImage: "tray")
        } description: {
          Text(failure)
        } actions: {
          Button("Retry") { retry += 1 }
        }
      } else { ProgressView("Opening transaction…") }
    }
    .task(id: retry) {
      guard entry == nil else { return }
      failure = nil
      if let cached = store.entries.first(where: { $0.id == record.id }) {
        entry = cached
        return
      }
      do { entry = try await store.client.get("transactions/\(record.id)", Entry.self) }
      catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
  }
}
