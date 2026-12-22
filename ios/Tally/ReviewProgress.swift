import ActivityKit
import SwiftUI

struct ReviewCounts: Equatable {
  var seen: Set<Int> = []
  var remaining: Set<Int> = []
  mutating func refresh(_ ids: Set<Int>) {
    seen.formUnion(ids)
    remaining = ids
  }
  var done: Int { seen.count - remaining.count }
}

// The widget receives counts only. The system resumes the open review on tap.
@MainActor final class ReviewActivity {
  private var channel: AsyncStream<SyncAttributes.ContentState>.Continuation?
  private var counts = ReviewCounts()

  func update(_ ids: Set<Int>) {
    guard !ids.isEmpty, ActivityAuthorizationInfo().areActivitiesEnabled else { stop(); return }
    counts.refresh(ids)
    if channel == nil {
      guard UIApplication.shared.applicationState == .active else { return }
      let (stream, continuation) = AsyncStream<SyncAttributes.ContentState>.makeStream(bufferingPolicy: .bufferingNewest(1))
      channel = continuation
      Task.detached {
        var live: ActivityKit.Activity<SyncAttributes>?
        for await state in stream {
          let content = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(300))
          if let live {
            await live.update(content)
          } else {
            live = try? ActivityKit.Activity.request(attributes: SyncAttributes(review: true), content: content)
          }
        }
        await live?.end(nil, dismissalPolicy: .immediate)
      }
    }
    channel?.yield(.init(done: counts.done, total: counts.seen.count))
  }

  func stop() {
    counts = ReviewCounts()
    channel?.finish()
    channel = nil
  }
}

struct ReviewProgress: ViewModifier {
  let ids: Set<Int>
  @AppStorage("showIslandReview") private var enabled = false
  @Environment(\.scenePhase) private var phase
  @State private var session = ReviewActivity()
  func body(content: Content) -> some View {
    content
      .onChange(of: enabled ? ids : [], initial: true) { _, current in
        if Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true {
          session.update(current)
        }
      }
      .onChange(of: phase) { _, value in
        if value == .active && enabled && Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true {
          session.update(ids)
        }
      }
      .onDisappear { session.stop() }
  }
}
