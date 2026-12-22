import ActivityKit
import SwiftUI
import WidgetKit

@main struct SyncWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: SyncAttributes.self) { context in
      HStack(spacing: 14) {
        Image(systemName: "arrow.triangle.2.circlepath").font(.title2)
        VStack(alignment: .leading) {
          Text(context.isStale ? "Open Tally to check status" : "Tally · Bank sync").font(.headline)
          if !context.isStale {
            ProgressView(value: Double(context.state.done), total: Double(max(1, context.state.total)))
              .tint(.mint)
          }
        }
        if !context.isStale { Text(context.state.count).monospacedDigit() }
      }.foregroundStyle(.white).padding().activityBackgroundTint(.black)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) { Label("Tally", systemImage: "arrow.triangle.2.circlepath") }
        DynamicIslandExpandedRegion(.trailing) {
          if !context.isStale { Text(context.state.count).monospacedDigit() }
        }
        DynamicIslandExpandedRegion(.bottom) {
          if context.isStale { Text("Open Tally to check status") }
          else {
            ProgressView(value: Double(context.state.done), total: Double(max(1, context.state.total))) {
              Text("Checking bank connections").font(.caption)
            }.tint(.mint)
          }
        }
      } compactLeading: {
        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.mint)
      } compactTrailing: {
        Text(context.isStale ? "–" : context.state.count).font(.caption.monospacedDigit())
      } minimal: {
        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.mint)
      }
    }
  }
}
