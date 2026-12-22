import SwiftUI

private extension Step {
  // Legacy labels can contain free-form search terms. Use only known tool names and typed metadata.
  var activity: (title: String, source: String, unit: String) {
    if isThinking { return ("Thinking", "Ask", "") }
    switch name {
    case "search_entries": return ("Entry search", "Ledger", "Matches")
    case "month_summary": return ("Month summary", "Monthly totals", "Categories")
    case "list_categories": return ("Categories", "Category list", "Categories")
    case "list_accounts": return ("Accounts", "Account list", "Accounts")
    case "merchant_history": return ("Merchant history", "Ledger", "Entries")
    case "get_entries": return ("Attached entries", "Ledger", "Entries found")
    case "checkin_list": return ("Check-In", "Bank inbox", "Waiting")
    case "propose_change": return ("Change preview", "Proposal", "Proposed entries")
    default: return ("Work step", "Ask", "Results")
    }
  }

  var tint: Color {
    switch status {
    case "done": .gain
    case "stopped": .orange
    case "error": .red
    default: .ocean
    }
  }

  var scope: String {
    func formatted(_ value: String?) -> String? {
      guard let value, value.count == 10, value.day.key == value else { return nil }
      return value.day.label("MMM d, yyyy")
    }
    switch (formatted(start_date), formatted(end_date)) {
    case let (a?, b?): return a == b ? a : "\(a) – \(b)"
    case let (a?, nil): return "From \(a)"
    case let (nil, b?): return "Through \(b)"
    default:
      // Older month summaries only stored a short label. Accept an exact month and year.
      if name == "month_summary", let label, label.hasPrefix("Month summary · ") {
        let month = String(label.dropFirst("Month summary · ".count))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM yyyy"
        if let date = formatter.date(from: month), formatter.string(from: date) == month { return month }
      }
      return "Not recorded"
    }
  }

  var duration: String? {
    guard let start_ms, let end_ms, start_ms >= 0, end_ms >= start_ms else { return nil }
    let ms = end_ms - start_ms
    return ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000)
  }
}

struct WorkLog: View {
  let tools: [Step]
  var durationMS: Int?
  var running = false
  var interrupted = false
  @State private var expanded = false
  @State private var selected: Int?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var type

  private var summary: String {
    if interrupted { return "Updates interrupted" }
    if running { return tools.last(where: { $0.status == "running" })?.activity.title ?? "Working…" }
    let n = tools.count
    let steps = "\(n) \(n == 1 ? "step" : "steps")"
    guard let durationMS else { return steps }
    return steps + (durationMS < 1000 ? " · <1s" : " · \(durationMS / 1000)s")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(reduce ? nil : .snappy) { expanded.toggle() }
      } label: {
        HStack(spacing: 10) {
          if running || interrupted {
            AskWaitingWave(interrupted: interrupted).frame(width: 44, height: 24)
          } else {
            Image(systemName: "list.bullet.indent").foregroundStyle(Color.ocean)
          }
          Text(summary).font(.subheadline.weight(.semibold))
          Spacer(minLength: 0)
          if tools.contains(where: { $0.status == "error" || $0.status == "stopped" }) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
              .accessibilityLabel("Some steps didn’t finish")
          }
          if !tools.isEmpty {
            Image(systemName: "chevron.down").font(.caption.bold())
              .rotationEffect(.degrees(expanded ? 180 : 0))
          }
        }.frame(minHeight: 44).contentShape(Rectangle())
      }.buttonStyle(Press()).disabled(tools.isEmpty).accessibilityValue(expanded ? "Expanded" : "Collapsed")
      if expanded {
        ForEach(Array(tools.enumerated()), id: \.offset) { index, step in
          timelineRow(index, step)
        }
      }
    }.padding(.horizontal, 14).padding(.vertical, 2)
      .glassEffect(.regular, in: .rect(cornerRadius: 23))
  }

  private func timelineRow(_ index: Int, _ step: Step) -> some View {
    let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    let open = selected == index
    let state = interrupted && step.status == "running" ? "Last seen running" : step.status?.capitalized ?? "Unknown"
    return HStack(alignment: .top, spacing: 10) {
      VStack(spacing: 0) {
        Image(systemName: step.symbol).foregroundStyle(step.tint).frame(width: 22, height: 44)
        if index + 1 < tools.count {
          Rectangle().fill(Color.ocean.opacity(0.22)).frame(width: 1.5).padding(.vertical, -10)
        }
      }.accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 0) {
        Button {
          withAnimation(reduce ? nil : .snappy) { selected = open ? nil : index }
        } label: {
          layout {
            Text(step.activity.title).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
            HStack {
              Text(state).foregroundStyle(step.tint)
              Image(systemName: "chevron.right").font(.caption2.bold())
                .rotationEffect(.degrees(open ? 90 : 0))
            }
          }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityValue(open ? "Expanded" : "Collapsed")
        if open {
          VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Source", value: step.activity.source)
            if !step.isThinking {
              LabeledContent("Dates", value: step.scope)
              LabeledContent(step.activity.unit, value: step.result_count.map { String($0) } ?? "Not recorded")
            }
            if let duration = step.duration { LabeledContent("Duration", value: duration) }
          }.monospacedDigit().padding(12).background(Color.elevated, in: .rect(cornerRadius: 15))
            .padding(.bottom, 10)
            .transition(reduce ? .identity : .opacity.combined(with: .offset(y: -5)))
        }
      }
    }.font(.footnote)
  }
}
