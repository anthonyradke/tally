import Accessibility
import SwiftUI

struct SavingsGoalsLink: View {
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      HStack {
        Text("Savings goals").font(.subheadline.weight(.medium))
        Spacer()
        Image(systemName: "target").foregroundStyle(Color.gain)
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.muted)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(Press()).accessibilityIdentifier("planningGoals")
      .sheet(isPresented: $showing) { SavingsGoals().privacyCover() }
  }
}

private struct Goal: Decodable, Sendable, Identifiable {
  struct Entry: Decodable, Sendable, Identifiable {
    let id: String
    let amount, at: Int
  }

  let id, name: String
  let saved, target: Int
  let entries: [Entry]

  var remaining: Int { target - saved }
  var progress: Double { Double(saved) / Double(target) }
  var color: Color { Color.accents[(Int(id.prefix(2), radix: 16) ?? 0) % Color.accents.count] }

  // Releases take from the most recent contributions first. Each surviving
  // contribution gets one disk, with only the top seven visible in the glass.
  var tokens: [Entry] {
    var removed = 0
    var visible = [Entry]()
    for entry in entries.reversed() {
      if entry.amount <= removed {
        removed -= entry.amount
      } else {
        visible.append(entry)
        removed = 0
        if visible.count == 7 { break }
      }
    }
    return visible.reversed()
  }
}

private struct GoalBook: Decodable, Sendable {
  let version: String
  let goals: [Goal]
}

// Keep the revision that supplied the editable fields, even if an earlier
// pull-to-refresh finishes while the editor is open.
private struct GoalDraft: Identifiable {
  let version: String
  let goal: Goal?
  var id: String { version }
}

@MainActor @Observable private final class GoalModel {
  private(set) var book: GoalBook?
  private(set) var saving = false
  private(set) var issue: String?
  private var request = 0

  func refresh(_ store: Store) async {
    guard !saving else { return }
    request += 1
    let ticket = request
    do {
      let latest = try await store.client.get("goals", GoalBook.self)
      guard request == ticket, !Task.isCancelled else { return }
      book = latest
      issue = nil
    } catch {
      guard request == ticket, !Task.isCancelled else { return }
      issue = error.localizedDescription
    }
  }

  @discardableResult
  func change(_ store: Store, version: String, fields: [String: Any]) async throws -> GoalBook {
    guard !saving else { throw Failure("A change is already in progress.") }
    guard issue == nil, version == book?.version else {
      let message = "Refresh and review your goals before saving."
      issue = message
      throw Failure(message)
    }
    saving = true
    request += 1
    defer { saving = false }
    var body = fields
    body["version"] = version
    do {
      let data = try await store.client.write("goals", "POST", body)
      let updated = try JSONDecoder().decode(GoalBook.self, from: data)
      book = updated
      return updated
    } catch let failure as Failure where failure.status == 422 {
      throw failure
    } catch {
      // If the response was lost the write may already be committed.
      let message = (error as? Failure)?.status == 409
        ? error.localizedDescription
        : "Couldn’t confirm this change. Refresh and check your goals before trying again."
      issue = message
      throw Failure(message)
    }
  }
}

private struct SavingsGoals: View {
  @Environment(Store.self) private var store
  @State private var model = GoalModel()
  @State private var path = [String]()
  @State private var draft: GoalDraft?
  @State private var newID: String?

  var body: some View {
    NavigationStack(path: $path) {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          GoalIssue(model: model)
          if let book = model.book {
            if book.goals.isEmpty {
              VStack(spacing: 12) {
                GoalCapsule(tokens: [], drop: nil, color: .gain)
                Text("What are you saving for?").font(.title3.bold())
                Text("Choose a target and add a token each time you set money aside.")
                  .foregroundStyle(Color.muted)
                Button("Create a goal") { draft = GoalDraft(version: book.version, goal: nil) }
                  .buttonStyle(.glassProminent).tint(Color(red: 0.09, green: 0.35, blue: 0.72))
                  .controlSize(.large).disabled(model.issue != nil)
              }.multilineTextAlignment(.center).frame(maxWidth: .infinity).surface()
            } else {
              ForEach(book.goals) { goal in
                NavigationLink(value: goal.id) {
                  VStack(alignment: .leading, spacing: 10) {
                    HStack {
                      Text(goal.name).font(.headline)
                      Spacer()
                      Image(systemName: goal.remaining == 0 ? "checkmark.seal.fill" : "chevron.right")
                        .foregroundStyle(goal.color)
                    }
                    ProgressView(value: goal.progress).tint(goal.color).accessibilityHidden(true)
                    Text(money(goal.saved) + " of " + money(goal.target))
                      .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
                  }.surface().contentShape(Rectangle()).accessibilityElement(children: .ignore)
                    .accessibilityLabel(goal.name)
                    .accessibilityValue("\(money(goal.saved)) of \(money(goal.target)) saved")
                }.buttonStyle(Press())
              }
            }
            Text("Manual tracking only. Goals don’t move money or change balances, budgets or cash forecasts.")
              .font(.footnote).foregroundStyle(Color.muted)
          } else if model.issue == nil {
            ProgressView("Loading goals").frame(maxWidth: .infinity)
          }
        }.padding()
      }.screen().navigationTitle("Savings goals").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          Close()
          ToolbarItem(placement: .primaryAction) {
            Button("New goal", systemImage: "plus") {
              if let book = model.book { draft = GoalDraft(version: book.version, goal: nil) }
            }.disabled(model.book == nil || model.issue != nil)
              .accessibilityIdentifier("newSavingsGoal")
          }
        }
        .navigationDestination(for: String.self) { id in
          GoalDetail(model: model, id: id)
        }
        .refreshable { await model.refresh(store) }
        .sheet(item: $draft, onDismiss: {
          if let newID { path.append(newID) }
          newID = nil
        }) { item in
          GoalEditor(model: model, version: item.version, goal: nil) { newID = $0 }
        }
    }.task { await model.refresh(store) }.interactiveDismissDisabled(model.saving)
  }
}

private struct GoalIssue: View {
  let model: GoalModel
  @Environment(Store.self) private var store
  var body: some View {
    if let issue = model.issue {
      VStack(alignment: .leading) {
        Text(issue).font(.callout)
        Button("Refresh goals", systemImage: "arrow.clockwise") {
          Task { await model.refresh(store) }
        }.frame(minHeight: 44)
      }.frame(maxWidth: .infinity, alignment: .leading).surface()
    }
  }
}

private func goalCents(_ input: String) -> Int? {
  let value = input.trimmed.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
  guard value.wholeMatch(of: /(?:[0-9]{1,11}(?:\.[0-9]{0,2})?|\.[0-9]{1,2})/) != nil,
    let cents = parseCents(value), (1...1_000_000_000_000).contains(cents)
  else { return nil }
  return cents
}

private func goalDollars(_ cents: Int) -> String {
  NSDecimalNumber(decimal: Decimal(cents) / 100).stringValue
}

private struct GoalEditor: View {
  let model: GoalModel
  let version: String
  let goal: Goal?
  var created: (String) -> Void = { _ in }
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var target = ""
  @State private var error: String?
  @State private var confirming = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Goal name", text: $name).textInputAutocapitalization(.sentences)
            .accessibilityLabel("Goal name")
          LabeledContent("Target") {
            TextField("0.00", text: $target).keyboardType(.decimalPad)
              .multilineTextAlignment(.trailing).accessibilityLabel("Target in dollars")
          }
        } footer: {
          if !target.isEmpty && goalCents(target) == nil {
            Text("Enter a positive dollar amount with up to two decimal places.")
          } else if let goal {
            Text(money(goal.saved) + " already set aside.")
          } else {
            Text("Start at zero and record what you’ve saved after creating your goal.")
          }
        }
        if let error { Text(error).foregroundStyle(.red) }
        if let goal {
          Button("Delete goal", role: .destructive) { confirming = true }
            .confirmationDialog("Delete \(goal.name)?", isPresented: $confirming, titleVisibility: .visible) {
              Button("Delete goal and history", role: .destructive) {
                submit(["action": "delete", "id": goal.id])
              }
            } message: {
              Text("This permanently deletes the goal and its history. Account balances stay the same.")
            }
        }
      }.navigationTitle(goal == nil ? "New goal" : "Edit goal").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }.disabled(model.saving)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              guard let cents = goalCents(target) else { return }
              var fields = ["name": name.trimmed, "target": goalDollars(cents), "action": "create"]
              if let goal {
                fields["id"] = goal.id
                fields["action"] = "edit"
              }
              submit(fields)
            }.disabled(name.trimmed.isEmpty || goalCents(target) == nil || model.issue != nil)
          }
        }.disabled(model.saving)
    }.interactiveDismissDisabled(model.saving).privacyCover()
      .onAppear {
        if let goal { name = goal.name; target = goalDollars(goal.target) }
      }
  }

  private func submit(_ fields: [String: Any]) {
    Task {
      do {
        let result = try await model.change(store, version: version, fields: fields)
        if goal == nil, let id = result.goals.last?.id { created(id) }
        dismiss()
      } catch {
        if model.issue != nil { dismiss() }
        else { self.error = error.localizedDescription }
      }
    }
  }
}

private struct GoalDetail: View {
  let model: GoalModel
  let id: String
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var draft: GoalDraft?
  @State private var releasing = false
  @State private var input = ""
  @State private var error: String?
  @State private var drop: String?
  @FocusState private var focused: Bool

  private var goal: Goal? { model.book?.goals.first { $0.id == id } }

  var body: some View {
    Group {
      if let goal, let book = model.book {
        ScrollViewReader { reader in
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              GoalIssue(model: model)
              GoalProgress(goal: goal, drop: drop).id("capsule")
              controls(goal) { fields in
                submit(fields, version: book.version, reader: reader)
              }
              if !goal.entries.isEmpty {
                history(goal) { entry in
                  submit(["action": "undo", "entry": entry.id], version: book.version, reader: reader)
                }
              }
            }.padding()
          }.scrollDismissesKeyboard(.interactively)
            .refreshable { await model.refresh(store) }
        }.screen().navigationTitle(goal.name).navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .primaryAction) {
              Button("Edit") {
                focused = false
                draft = GoalDraft(version: book.version, goal: goal)
              }.disabled(model.saving || model.issue != nil)
            }
          }
      } else {
        ContentUnavailableView("Goal removed", systemImage: "target")
      }
    }
    .sheet(item: $draft, onDismiss: {
      if goal == nil { dismiss() }
    }) { item in
      GoalEditor(model: model, version: item.version, goal: item.goal)
    }
    .onChange(of: model.book?.version) { _, _ in
      input = ""
      error = nil
    }
    .sensoryFeedback(.success, trigger: drop)
  }

  private func controls(_ goal: Goal, save: @escaping ([String: Any]) -> Void) -> some View {
    let limit = releasing ? goal.saved : goal.remaining
    let cents = goalCents(input)
    let valid = cents.map { $0 <= limit } ?? false
    return VStack(alignment: .leading, spacing: 12) {
      Picker("Change savings", selection: $releasing) {
        Text("Set aside").tag(false)
        Text("Remove").tag(true)
      }.pickerStyle(.segmented).onChange(of: releasing) { _, _ in
        input = ""
        error = nil
      }
      if limit > 0 {
        HStack {
          Text("$").foregroundStyle(Color.muted)
          TextField("0.00", text: $input).keyboardType(.decimalPad)
            .focused($focused).accessibilityLabel("Amount in dollars")
            .accessibilityIdentifier("goalAmount")
            .onChange(of: input) { _, _ in error = nil }
          Button(releasing ? "All" : "Fill goal") { input = goalDollars(limit) }
            .font(.subheadline.bold()).fixedSize().frame(minHeight: 44)
            .accessibilityHint("Enter \(money(limit))")
        }.font(.title2.monospacedDigit())
        if !input.isEmpty && !valid {
          Text("Enter $0.01 to \(money(limit)) with up to two decimal places.")
            .font(.footnote).foregroundStyle(Color.muted)
        }
        Button {
          guard let cents, valid else { return }
          save(["action": releasing ? "release" : "allocate", "amount": goalDollars(cents)])
        } label: {
          Text(releasing ? "Remove from goal" : "Add to goal")
            .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
        }.buttonStyle(.glassProminent).disabled(!valid).accessibilityIdentifier("saveGoalAmount")
      } else {
        Text(releasing ? "Nothing set aside yet." : "Goal reached. Edit the target to keep saving.")
          .font(.subheadline)
      }
      if let error { Text(error).font(.callout).foregroundStyle(.red) }
      if model.saving { ProgressView("Saving") }
      Text("Only this goal changes. No money moves.")
        .font(.footnote).foregroundStyle(Color.muted)
    }.surface().disabled(model.saving || model.issue != nil)
  }

  private func history(_ goal: Goal, undo: @escaping (Goal.Entry) -> Void) -> some View {
    LazyVStack(alignment: .leading, spacing: 10) {
      Text("History").font(.headline)
      ForEach(goal.entries.reversed()) { entry in
        Divider()
        VStack(alignment: .leading, spacing: 4) {
          Text(Date(timeIntervalSince1970: Double(entry.at)), format: .dateTime.month().day().year().hour().minute())
            .font(.footnote).foregroundStyle(Color.muted)
          Text(money(entry.amount, plus: true)).font(.body.monospacedDigit().weight(.semibold))
        }.accessibilityElement(children: .combine)
        if entry.id == goal.entries.last?.id {
          if goal.saved - entry.amount > goal.target {
            Text("Raise the target to \(money(goal.saved - entry.amount)) to undo this removal.")
              .font(.footnote).foregroundStyle(Color.muted)
          } else {
            Button("Undo last change", systemImage: "arrow.uturn.backward") { undo(entry) }
              .frame(minHeight: 44).disabled(model.saving || model.issue != nil)
              .accessibilityHint("Undo \(money(entry.amount, plus: true))")
          }
        }
      }
    }.surface()
  }

  private func submit(_ fields: [String: Any], version: String, reader: ScrollViewProxy) {
    focused = false
    error = nil
    reader.scrollTo("capsule", anchor: .top)
    var body = fields
    body["id"] = id
    Task {
      do {
        let updated = try await model.change(store, version: version, fields: body)
        guard let saved = updated.goals.first(where: { $0.id == id }) else { return }
        if fields["action"] as? String == "allocate" {
          drop = saved.entries.last?.id
        }
        if saved.saved == 0 { releasing = false }
        let message = "\(money(saved.saved)) saved. "
          + (saved.remaining == 0 ? "Goal reached." : "\(money(saved.remaining)) left.")
        AccessibilityNotification.Announcement(message).post()
      } catch {
        if model.issue == nil { self.error = error.localizedDescription }
      }
    }
  }
}

private struct GoalProgress: View {
  let goal: Goal
  let drop: String?
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let layout = size >= .xxLarge || goal.saved >= 100_000_000 ? AnyLayout(VStackLayout(spacing: 12))
      : AnyLayout(HStackLayout(spacing: 18))
    layout {
      GoalCapsule(tokens: goal.tokens, drop: drop, color: goal.color)
      VStack(alignment: .leading, spacing: 7) {
        Text("Set aside").font(.subheadline.weight(.medium)).foregroundStyle(Color.muted)
        Text(money(goal.saved)).font(.title.bold().monospacedDigit())
          .lineLimit(1).minimumScaleFactor(0.5)
          .contentTransition(reduce ? .identity : .numericText(value: Double(goal.saved)))
          .animation(reduce ? nil : .snappy, value: goal.saved)
        Text("of \(money(goal.target))").font(.subheadline).foregroundStyle(Color.muted)
        ProgressView(value: goal.progress).tint(goal.color).accessibilityHidden(true)
        if goal.remaining == 0 {
          Label("Goal reached", systemImage: "checkmark.seal.fill").foregroundStyle(Color.gain)
            .font(.subheadline.bold())
        } else {
          Text(money(goal.remaining) + " left").font(.subheadline.weight(.medium))
        }
        if let latest = goal.entries.last {
          Text("Last change \(money(latest.amount, plus: true))")
            .font(.footnote.bold().monospacedDigit()).foregroundStyle(goal.color)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }.surface()
  }
}

// The falling disk has a stable identity, including on the first allocation.
// Only the local save receipt changes the trigger. A reload simply sets the stack.
private struct GoalCapsule: View {
  let tokens: [Goal.Entry]
  let drop: String?
  let color: Color
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityReduceTransparency) private var opaque

  var body: some View {
    let height = CGFloat(max(tokens.count - 1, 0)) * 16
    let reduce = reduce
    ZStack(alignment: .bottom) {
      Capsule().fill(opaque ? Color.elevated : color.opacity(0.08))
        .glassEffect(.regular, in: Capsule())
      Ellipse().fill(color.opacity(0.24)).frame(width: 58, height: 10)
        .blur(radius: 5).padding(.bottom, 10)
      ForEach(Array(tokens.dropLast().enumerated()), id: \.element.id) { i, token in
        disk(token).offset(y: -CGFloat(i) * 16 - 14)
      }
      disk(tokens.last).opacity(tokens.isEmpty ? 0 : 1)
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: reduce ? nil : drop) { coin, t in
          coin.rotationEffect(.degrees(reduce ? 0 : -14 * Double(t)))
            .offset(y: -height - 14 - (reduce ? 0 : (134 - height) * t))
        } keyframes: { _ in
          MoveKeyframe(CGFloat(1))
          CubicKeyframe(CGFloat.zero, duration: 0.36, startVelocity: 0, endVelocity: -5)
          CubicKeyframe(CGFloat(0.13), duration: 0.10, startVelocity: 2, endVelocity: 0)
          CubicKeyframe(CGFloat.zero, duration: 0.14)
        }
      Capsule().fill(
        LinearGradient(
          colors: [.white.opacity(0.34), .clear, .clear, color.opacity(0.12), .white.opacity(0.22)],
          startPoint: .leading, endPoint: .trailing))
      Capsule().strokeBorder(
        LinearGradient(colors: [.white.opacity(0.92), color.opacity(0.22), .white.opacity(0.65)],
                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5)
      Capsule().trim(from: 0.53, to: 0.77)
        .stroke(.white.opacity(0.64), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .padding(7)
    }.frame(width: 94, height: 184).clipShape(Capsule())
      .shadow(color: color.opacity(0.12), radius: 9, y: 6)
      .accessibilityHidden(true).allowsHitTesting(false)
  }

  private func disk(_ entry: Goal.Entry?) -> some View {
    let hue = Int((entry?.id ?? "").prefix(2), radix: 16) ?? 0
    let tint = Pigment(hue: Double(hue % 90 + 155)).color
    return ZStack(alignment: .top) {
      Capsule().fill(tint.gradient).brightness(-0.14).frame(height: 24)
      Ellipse().fill(
        LinearGradient(colors: [tint, color], startPoint: .topLeading, endPoint: .bottomTrailing)
      ).overlay(Ellipse().strokeBorder(.white.opacity(0.62), lineWidth: 1)).frame(height: 15)
      Ellipse().strokeBorder(.white.opacity(0.38), lineWidth: 1)
        .frame(width: 36, height: 8).offset(y: 3)
    }.frame(width: 65, height: 24).shadow(color: .black.opacity(0.16), radius: 2, y: 2)
  }
}
