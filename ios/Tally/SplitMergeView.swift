import SwiftUI
import UniformTypeIdentifiers

struct SplitShare: Identifiable, Equatable {
  let id: Int
  let name: String
  let cents: Int

  var initials: String {
    name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first).map(String.init)
      .joined().uppercased()
  }
}

struct SplitPlan: Equatable {
  let entry: Entry
  let category: Category
  let shares: [SplitShare]

  // The server keeps the original id for spending. Match transfers by destination,
  // independent of response order, before issuing a receipt.
  func confirmed(by rows: [Entry]) -> Bool {
    guard rows.count == shares.count, Set(rows.map(\.id)).count == rows.count,
      let original = rows.first(where: { $0.id == entry.id }),
      let group = original.split_group, !group.isEmpty,
      original.amount == shares.first?.cents, original.category_id == entry.category_id,
      rows.allSatisfy({ $0.split_group == group && $0.from_id == entry.from_id })
    else { return false }
    return shares.dropFirst().allSatisfy { part in
      rows.contains {
        $0.id != entry.id && $0.to_id == part.id && $0.category_id == category.id && $0.amount == part.cents
      }
    }
  }
}

private struct SplitDrag: Codable, Transferable {
  let session: UUID
  let id: Int
  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(for: Self.self, contentType: .data).visibility(.ownProcess)
  }
}

struct SplitInitial: View {
  let share: SplitShare
  var size: CGFloat = 36
  var body: some View {
    let dye = Pigment(hue: share.id == 0 ? 240 : Double(share.id % 360) * 137.508)
    Text(share.initials)
      .font(.system(size: size * 0.4, weight: .heavy, design: .rounded))
      .lineLimit(1).minimumScaleFactor(0.6)
      .foregroundStyle(dye.ink).frame(width: size, height: size)
      .background(dye.color.gradient, in: Circle())
      .overlay(Circle().strokeBorder(.white.opacity(0.45)))
      .shadow(color: dye.color.opacity(0.32), radius: 5, y: 3)
      .accessibilityHidden(true)
  }
}

private struct SplitRing: View {
  let shares: [SplitShare]
  let total: Int
  let targeted: Bool
  let cluster: Namespace.ID
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let overflow = shares.count > 10
    let visible = Array(shares.prefix(overflow ? 9 : 10))
    let slots = visible.count + (overflow ? 1 : 0)
    ZStack {
      Circle().fill(.tint.opacity(targeted ? 0.16 : 0.05))
      Circle().strokeBorder(.tint.opacity(targeted ? 0.85 : 0.28),
        style: StrokeStyle(lineWidth: targeted ? 3 : 1.5, dash: targeted ? [] : [3, 5]))
      VStack(spacing: 4) {
        Text(targeted ? "Release to add" : shares.count == 1 ? "Just you" : "\(shares.count) people")
          .font(.caption.bold()).foregroundStyle(.tint).multilineTextAlignment(.center)
          .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        Amount(value: total, size: 26)
      }.padding(.horizontal, 24).accessibilityElement(children: .combine)
      GeometryReader { proxy in
        let r = proxy.size.width / 2
        ForEach(Array(visible.enumerated()), id: \.element.id) { index, share in
          let angle = Double(index) * 2 * .pi / Double(slots)
          SplitInitial(share: share, size: 42)
            .matchedGeometryEffect(id: share.id, in: cluster)
            .position(x: r + r * sin(angle), y: r - r * cos(angle))
        }
        if overflow {
          Text("+\(shares.count - visible.count)").font(.caption.bold())
            .frame(width: 42, height: 42).background(Color.elevated, in: Circle())
            .position(x: r - r * sin(Double.pi / 5), y: r - r * cos(Double.pi / 5)).accessibilityHidden(true)
        }
      }
    }
    .frame(width: 190, height: 190).padding(24)
    .scaleEffect(targeted && !reduce ? 1.045 : 1)
    .animation(reduce ? nil : .spring(duration: 0.34, bounce: 0.25), value: targeted)
    .frame(maxWidth: .infinity).contentShape(Rectangle())
  }
}

struct SplitMergeView: View {
  let entry: Entry
  var initial: Int?
  var completed: (([Entry]) -> Void)?
  @State private var initialized = false
  @State private var saving = false
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var selected: [Int] = []
  @State private var transfer = 0
  @State private var adding = false
  @State private var targeted = false
  @State private var dragSession = UUID()
  @State private var review: SplitPlan?
  @State private var receipt: SplitPlan?
  @Namespace private var cluster

  private var people: [Account] {
    store.ledger.accounts.filter {
      $0.active && $0.kind == "cash" && $0.id != entry.from_id
        && $0.name.localizedCaseInsensitiveContains("owes me")
    }
  }
  private var transfers: [Category] {
    store.ledger.categories.filter { $0.active && $0.type == "Transfer" }
  }

  static func shares(_ cents: Int, count: Int) -> [Int] {
    guard count > 0 else { return [] }
    return (0..<count).map { cents / count + ($0 < cents % count ? 1 : 0) }
  }
  private func name(_ id: Int) -> String {
    if id == 0 { return "You" }
    guard let account = store.ledger.account(id) else { return "Unavailable account" }
    let name = account.name.replacingOccurrences(of: "(owes me)", with: "", options: .caseInsensitive).trimmed
    return name.isEmpty ? account.name : name
  }
  private var parts: [SplitShare] {
    let ids = [0] + selected
    return zip(ids, Self.shares(entry.amount, count: ids.count)).map { id, cents in
      SplitShare(id: id, name: name(id), cents: cents)
    }
  }
  private var plan: SplitPlan? {
    guard !selected.isEmpty, entry.amount > selected.count,
      Set(selected).isSubset(of: people.map(\.id)),
      let category = transfers.first(where: { $0.id == transfer })
    else { return nil }
    return SplitPlan(entry: entry, category: category, shares: parts)
  }
  private func add(_ id: Int) {
    guard !selected.contains(id), people.contains(where: { $0.id == id }) else { return }
    selected.append(id)
  }
  private func chip(_ id: Int) -> some View {
    let person = SplitShare(id: id, name: name(id), cents: 0)
    return Button {
      add(id)
    } label: {
      HStack(spacing: 6) {
        SplitInitial(share: person).matchedGeometryEffect(id: id, in: cluster)
        Text(person.name).font(.subheadline.bold())
      }.padding(.leading, 5).padding(.trailing, 14).frame(minHeight: 46)
        .background(Color.elevated, in: Capsule())
    }.buttonStyle(Press()).accessibilityLabel("Add \(person.name)")
      .draggable(SplitDrag(session: dragSession, id: id)) { SplitInitial(share: person, size: 46) }
  }

  var body: some View {
    Group {
      if let receipt {
        SplitReceipt(plan: receipt)
      } else if let review {
        SplitReview(plan: review, saving: saving, valid: review == plan,
          edit: { self.review = nil }, save: { try await save(review) })
      } else {
        editor
      }
    }
    .screen()
    .navigationTitle(receipt != nil ? "Split saved" : review == nil ? "Split" : "Review split")
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(saving)
    .toolbar {
      if receipt != nil {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      } else if !saving { Close() }
    }
    .interactiveDismissDisabled(saving || receipt != nil)
    .presentationContentInteraction(.scrolls)
    .onAppear {
      guard !initialized else { return }
      initialized = true
      if let initial { add(initial) }
      transfer = transfers.first { $0.name.trimmed.lowercased() == "between accounts" }?.id ?? 0
    }
    .sheet(isPresented: $adding) {
      NavigationStack { AddSplitPerson(created: add) }.feedback().privacyCover()
    }
  }

  private var editor: some View {
    let shares = parts
    let available = people.filter { !selected.contains($0.id) }
    return ScrollView {
      VStack(spacing: 16) {
        Text(entry.what.isEmpty ? "Split purchase" : entry.what).font(.headline)
        SplitRing(shares: shares, total: entry.amount, targeted: targeted, cluster: cluster)
          .dropDestination(for: SplitDrag.self) { items, _ in
            guard let item = items.first, item.session == dragSession else { return false }
            add(item.id)
            return true
          } isTargeted: { targeted = $0 }
        if !available.isEmpty {
          Text("Tap a name or drag it into the ring.").font(.footnote).foregroundStyle(Color.muted)
        }
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(available) { person in chip(person.id) }
            Button("Add person", systemImage: "plus") { adding = true }
              .buttonStyle(.bordered).controlSize(.large)
          }.padding(.vertical, 4)
        }
        VStack(spacing: 6) {
          ForEach(shares) { part in
            HStack {
              SplitInitial(share: part, size: 30)
              HStack {
                Text(part.name)
                Spacer()
                Amount(value: part.cents, size: 19).layoutPriority(1)
              }.accessibilityElement(children: .combine)
              if part.id != 0 {
                Button {
                  selected.removeAll { $0 == part.id }
                } label: {
                  Image(systemName: "minus.circle").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Remove \(part.name)")
              }
            }.frame(minHeight: 44)
              .transition(reduce ? .identity : .scale(scale: 0.85, anchor: .leading).combined(with: .opacity))
          }
        }.surface(12)
        Picker("Transfer category", selection: $transfer) {
          Text("Choose a transfer category").tag(0)
          ForEach(transfers) { Text($0.name).tag($0.id) }
        }
        Text("Your share stays in spending. Everyone else’s share moves to their owes-me account.")
          .font(.footnote).foregroundStyle(Color.muted)
        if shares.last?.cents == 0 {
          Text("Allow at least one cent per person.").font(.footnote).foregroundStyle(.red)
        }
        if !Set(selected).isSubset(of: people.map(\.id)) {
          Text("A selected person is unavailable. Remove them to continue.").font(.footnote)
        }
        if transfers.isEmpty {
          Text("Add a transfer category in Settings to save this split.").font(.footnote)
        }
        Button { review = plan } label: {
          Label("Review Split", systemImage: "receipt").font(.headline).frame(maxWidth: .infinity)
        }.buttonStyle(.glassProminent).controlSize(.large).disabled(plan == nil)
      }.padding().animation(reduce ? nil : .spring(duration: 0.43, bounce: 0.23), value: selected)
        .sensoryFeedback(.selection, trigger: selected)
    }
  }

  private func save(_ reviewed: SplitPlan) async throws {
    guard !saving, receipt == nil, reviewed == plan, reviewed == review else {
      throw Failure("The split changed. Check the details again.")
    }
    saving = true
    defer { saving = false }
    var body: [String: Any] = [
      "people": reviewed.shares.dropFirst().map(\.id), "expected_cents": entry.amount,
      "category_id": reviewed.category.id,
    ]
    if let revision = entry.revision { body["expected_revision"] = revision }
    let data = try await store.client.write("transactions/\(entry.id)/split", "POST", body)
    guard let rows = try? JSONDecoder().decode([Entry].self, from: data), reviewed.confirmed(by: rows) else {
      await store.refresh()
      throw Failure("Couldn’t confirm the split. Refresh this purchase.")
    }
    completed?(rows)
    for row in rows { store.put(row) }
    receipt = reviewed
    saving = false
    await store.refresh()
  }
}

private struct AddSplitPerson: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let created: (Int) -> Void
  @State private var name = ""
  @State private var saving = false
  @FocusState private var focused: Bool
  var body: some View {
    let accountName = name.trimmed + " (owes me)"
    Form {
      Section {
        TextField("Person’s name", text: $name).focused($focused)
          .textContentType(.name).textInputAutocapitalization(.words)
      } footer: {
        Text("Tally will create a cash account called \(name.trimmed.isEmpty ? "Name (owes me)" : accountName) with a zero starting balance.")
      }
      ActionButton(title: "Add Person", symbol: "person.badge.plus", disabled: name.trimmed.isEmpty) {
        guard accountName.unicodeScalars.count <= 200 else { throw Failure("Choose a shorter name.") }
        guard !name.localizedCaseInsensitiveContains("owes me") else { throw Failure("Enter just the person’s name.") }
        saving = true
        defer { saving = false }
        struct Created: Decodable { let id: Int }
        let response = try await store.client.write("accounts", "POST", [
          "name": accountName, "kind": "cash", "start_balance": 0, "active": true,
        ])
        let id = try JSONDecoder().decode(Created.self, from: response).id
        await store.refresh()
        if store.ledger.account(id) != nil { created(id) }
        else { store.notice("Person saved. Refresh to see the new account.") }
        dismiss()
      }
    }.navigationTitle("Add Person").navigationBarTitleDisplayMode(.inline)
      .toolbar { if !saving { Close() } }.interactiveDismissDisabled(saving)
      .disabled(saving).onAppear { focused = true }
  }
}
