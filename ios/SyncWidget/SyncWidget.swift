import ActivityKit
import SwiftUI
import WidgetKit

@main struct SyncWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: SyncAttributes.self) { context in
      HStack(spacing: 14) {
        Indicator(context: context).font(.title2)
        VStack(alignment: .leading) {
          Text(context.isStale ? "Open Tally to check status" : context.attributes.review == true ? "Tally · Check-In" : "Tally · Bank sync").font(.headline)
          if !context.isStale {
            ProgressView(value: Double(context.state.done), total: Double(max(1, context.state.total)))
              .tint(.mint)
          }
        }
        if !context.isStale { Text(context.state.count).monospacedDigit() }
      }.foregroundStyle(.white).padding().activityBackgroundTint(.black)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) { Label(context.attributes.review == true ? "Check-In" : "Tally", systemImage: context.attributes.review == true ? "square.stack.3d.up.fill" : "arrow.triangle.2.circlepath") }
        DynamicIslandExpandedRegion(.trailing) {
          if !context.isStale { Text(context.state.count).monospacedDigit() }
        }
        DynamicIslandExpandedRegion(.bottom) {
          if context.isStale { Text("Open Tally to check status") }
          else if context.attributes.review == true {
            VStack(alignment: .leading, spacing: 8) {
              Text("\(context.state.total - context.state.done) left to review").font(.headline)
              HStack(spacing: 4) {
                let steps = min(16, max(context.state.total, 1))
                ForEach(0..<steps, id: \.self) { i in
                  Capsule().fill(i < context.state.done * steps / max(1, context.state.total) ? Color.mint : .white.opacity(0.22))
                }
              }.frame(height: 7)
              Text("Resume in Tally").font(.caption).foregroundStyle(.secondary)
            }
          } else {
            ProgressView(value: Double(context.state.done), total: Double(max(1, context.state.total))) {
              Text("Checking bank connections").font(.caption)
            }.tint(.mint)
          }
        }
      } compactLeading: {
        Indicator(context: context).foregroundStyle(.mint)
      } compactTrailing: {
        Text(context.isStale ? "–" : context.state.count).font(.caption.monospacedDigit())
      } minimal: {
        Indicator(context: context).foregroundStyle(.mint)
      }
    }
  }
}

private struct Indicator: View {
  let context: ActivityViewContext<SyncAttributes>
  var body: some View {
    if context.attributes.review == true && !context.isStale {
      ZStack {
        Circle().stroke(.white.opacity(0.24), lineWidth: 3)
        Circle().trim(from: 0, to: CGFloat(context.state.done) / CGFloat(max(1, context.state.total)))
          .stroke(.mint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }.frame(width: 16, height: 16)
    } else {
      Image(systemName: context.isStale ? "clock" : "arrow.triangle.2.circlepath")
    }
  }
}
