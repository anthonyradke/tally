import SwiftUI

enum ImportBranch: String, CaseIterable, Identifiable {
  case imported, matched, auto, waiting, added, skipped
  var id: Self { self }

  var title: String {
    switch self {
    case .imported: "Imported"
    case .matched: "Matched"
    case .auto: "Auto-filed"
    case .waiting: "Waiting"
    case .added: "Added by you"
    case .skipped: "Set aside"
    }
  }

  var symbol: String {
    switch self {
    case .imported: "tray.and.arrow.down.fill"
    case .matched: "link"
    case .auto: "bolt.fill"
    case .waiting: "clock.fill"
    case .added: "checkmark"
    case .skipped: "forward.fill"
    }
  }

  var tint: Color {
    switch self {
    case .imported: .primary
    case .matched: .ocean
    case .auto: .gain
    case .waiting: .adaptive(0xA45309, 0xF5B569)
    case .added: .accents[2]
    case .skipped: .muted
    }
  }
}

struct ImportSnapshot: Decodable {
  struct Item: Identifiable {
    let branch: ImportBranch
    let row: BankRow
    var id: Int { row.id }
  }

  private let items: [ImportBranch: [Item]]

  init(from decoder: Decoder) throws {
    let data = try [String: [BankRow]](from: decoder)
    var grouped: [ImportBranch: [Item]] = [:]
    for branch in ImportBranch.allCases where branch != .imported {
      guard let rows = data[branch.rawValue] else {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
          debugDescription: "Incomplete import history"))
      }
      grouped[branch] = rows.map { Item(branch: branch, row: $0) }
    }
    grouped[.imported] = grouped.values.flatMap { $0 }.sorted {
      ($0.row.date, $0.id) > ($1.row.date, $1.id)
    }
    items = grouped
  }

  subscript(_ branch: ImportBranch) -> [Item] { items[branch] ?? [] }
}

struct CheckInImports: View {
  @Environment(Store.self) private var store
  @Environment(ReviewActions.self) private var actions
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var snapshot: ImportSnapshot?
  @State private var loading = true
  @State private var errorText: String?
  @State private var retry = 0
  @State private var selected: ImportSnapshot.Item?
  @State private var appeared = false

  var body: some View {
    NavigationStack {
      overview
        .navigationTitle("Import flow").navigationBarTitleDisplayMode(.inline)
        .toolbar { Close() }
        .navigationDestination(for: ImportBranch.self) { branch in
          rows(for: branch)
            .navigationTitle(branch.title).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $selected) { item in
              NavigationStack {
                ImportDetail(item: item).toolbar { Close() }
              }.environment(actions).feedback()
            }
        }
    }
    .disabled(store.reviewBusy)
    .task(id: "\(store.revision)/\(retry)") { await load() }
    .refreshable { await store.refresh() }
  }

  @ViewBuilder private var overview: some View {
    if let snapshot {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          tree(snapshot)
            .onAppear {
              withAnimation(reduce ? nil : .easeOut(duration: 0.45)) { appeared = true }
            }
          Text("Posted rows across tracked accounts, from each account’s history start. A transfer can have two bank rows for one entry.")
            .font(.footnote).foregroundStyle(Color.muted)
        }.padding(20)
      }.screen()
    } else {
      status
    }
  }

  @ViewBuilder private func rows(for branch: ImportBranch) -> some View {
    if let snapshot {
      let items = snapshot[branch]
      List {
        Section("\(items.count) \(items.count == 1 ? "row" : "rows")") {
          ForEach(items) { item in
            Button { selected = item } label: {
              ImportLine(item: item)
            }.buttonStyle(Press()).disabled(loading)
          }
        }
      }.screen()
        .overlay {
          if items.isEmpty { ContentUnavailableView("No rows here", systemImage: branch.symbol) }
        }
    } else {
      status
    }
  }

  @ViewBuilder private var status: some View {
    if let errorText {
      ContentUnavailableView {
        Label("Couldn’t load imports", systemImage: "exclamationmark.triangle")
      } description: {
        Text(errorText)
      } actions: {
        Button("Retry") { retry += 1 }
      }
    } else {
      ProgressView("Loading imports")
    }
  }

  private func load() async {
    loading = true
    errorText = nil
    do {
      let result = try await store.client.get("bank/imports", ImportSnapshot.self)
      guard !Task.isCancelled else { return }
      snapshot = result
      loading = false
      if let selected, !result[selected.branch].contains(where: {
        $0.id == selected.id && $0.row.version == selected.row.version
          && $0.row.txn_id == selected.row.txn_id
      }) {
        self.selected = nil
      }
    } catch {
      guard !Task.isCancelled else { return }
      snapshot = nil
      errorText = (error as? Failure)?.status == 404
        ? "Import history isn’t available on this server." : error.localizedDescription
    }
  }

  private func tree(_ data: ImportSnapshot) -> some View {
    let branches = ImportBranch.allCases.filter {
      ($0 != .added && $0 != .skipped) || !data[$0].isEmpty
    }
    return VStack(spacing: 0) {
      ForEach(branches) { branch in
        let root = branch == .imported
        HStack(spacing: 0) {
          if !root {
            ImportConnector(last: branch == branches.last)
              .trim(from: 0, to: appeared ? 1 : 0)
              .stroke(branch.tint.opacity(0.55), style: StrokeStyle(lineWidth: 2, lineCap: .round))
              .frame(width: 44)
              .accessibilityHidden(true)
          }
          NavigationLink(value: branch) {
            HStack(spacing: 12) {
              Image(systemName: branch.symbol).foregroundStyle(branch.tint)
                .frame(width: 32, height: 32).background(branch.tint.opacity(0.11), in: Circle())
              Text(branch.title).font(root ? .title3.bold() : .headline)
              Spacer(minLength: 0)
              Text(data[branch].count, format: .number)
                .font(.system(root ? .largeTitle : .title2, design: .rounded, weight: .bold))
                .monospacedDigit().foregroundStyle(branch.tint).contentTransition(.numericText())
              Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.muted)
            }
            .padding(.horizontal, 14).frame(minHeight: root ? 76 : 60)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(branch.tint.opacity(0.18)))
            .contentShape(Rectangle())
          }
          .buttonStyle(Press()).foregroundStyle(.primary)
          .padding(.vertical, root ? 0 : 6)
        }
      }
    }
  }
}

private struct ImportConnector: Shape {
  let last: Bool
  func path(in rect: CGRect) -> Path {
    Path { path in
      path.move(to: CGPoint(x: rect.midX, y: 0))
      path.addLine(to: CGPoint(x: rect.midX, y: rect.midY - 16))
      path.addQuadCurve(to: CGPoint(x: rect.midX + 16, y: rect.midY),
                        control: CGPoint(x: rect.midX, y: rect.midY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
      if !last {
        path.move(to: CGPoint(x: rect.midX, y: rect.midY - 16))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
      }
    }
  }
}

private struct ImportLine: View {
  @Environment(Store.self) private var store
  let item: ImportSnapshot.Item

  var body: some View {
    let row = item.row
    let branch = item.branch
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(row.name).font(.headline).lineLimit(2)
        Spacer()
        Amount(value: -row.amount, size: 16, plus: true)
        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.muted)
      }
      Text(row.date.day.label("MMM d, yyyy") + " · " + row.accountLabel(store.ledger))
        .font(.caption).foregroundStyle(Color.muted)
      if !row.raw.isEmpty && row.name != row.raw {
        Text(row.raw).font(.caption).foregroundStyle(Color.muted)
      }
      Label(branch.title, systemImage: branch.symbol)
        .font(.caption.bold()).foregroundStyle(branch.tint)
    }.padding(.vertical, 5).contentShape(Rectangle())
  }
}

private struct ImportDetail: View {
  @Environment(Store.self) private var store
  @Environment(ReviewActions.self) private var actions
  @Environment(\.dismiss) private var dismiss
  let item: ImportSnapshot.Item
  @State private var entry: Entry?
  @State private var errorText: String?
  @State private var retry = 0

  var body: some View {
    Group {
      if let id = item.row.txn_id {
        if let entry { Detail(entry: entry) }
        else if let errorText {
          ContentUnavailableView {
            Label("Can’t open entry", systemImage: "exclamationmark.triangle")
          } description: {
            Text(errorText)
          } actions: {
            Button("Retry") {
              self.errorText = nil
              retry += 1
            }
          }
        } else {
          ProgressView("Opening entry")
            .task(id: retry) {
              do { entry = try await store.client.get("transactions/\(id)", Entry.self) }
              catch { if !Task.isCancelled { errorText = error.localizedDescription } }
            }
        }
      } else if item.branch == .waiting {
        Form { Review(row: item.row, open: true) }
          .navigationTitle("Review")
          .onChange(of: store.inbox.map(\.version), initial: true) {
            if !store.reviewBusy && !store.inbox.contains(where: {
              $0.id == item.id && $0.version == item.row.version
            }) {
              dismiss()
              store.notice("Check-In changed. Pull down to refresh before reviewing.")
            }
          }
      } else {
        Form {
          Section { ImportLine(item: item) } footer: {
            Text("This row was skipped or its entry was removed. Return it to Check-In to review it manually.")
          }
          Button("Return to Check-In") { actions.reopen(item.row, store: store) }
        }.navigationTitle("Set aside")
      }
    }
    .disabled(store.reviewBusy || store.offline || store.reviewError != nil)
    .onChange(of: actions.result) { if actions.result != nil { dismiss() } }
  }
}
