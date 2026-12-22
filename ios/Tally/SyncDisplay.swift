import ActivityKit
import SwiftUI

@MainActor final class SyncDisplay {
  private var monitor: Task<Void, Never>?

  func begin(client: Client, key: String, connections: Int) {
    guard Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true else { return }
    monitor = Task.detached {
      do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
      guard !Task.isCancelled, ActivityAuthorizationInfo().areActivitiesEnabled,
        await MainActor.run(body: { UIApplication.shared.applicationState == .active }) else { return }
      var live: ActivityKit.Activity<SyncAttributes>?
      var prior: SyncAttributes.ContentState?
      while !Task.isCancelled {
        let counts = try? await client.get("bank/sync-progress/" + key, SyncAttributes.ContentState.self)
        guard !Task.isCancelled else { break }
        let state = counts.flatMap { $0.total > 0 ? $0 : nil } ?? prior
          ?? SyncAttributes.ContentState(done: 0, total: connections)
        if state.total > 0, state != prior {
          let content = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(90))
          if let live { await live.update(content) }
          else {
            guard await MainActor.run(body: { UIApplication.shared.applicationState == .active }) else { break }
            live = try? ActivityKit.Activity.request(attributes: SyncAttributes(), content: content)
            guard live != nil else { break }
          }
          prior = state
        }
        do { try await Task.sleep(for: .milliseconds(950)) } catch { break }
      }
      await live?.end(nil, dismissalPolicy: .immediate)
    }
  }

  func finish() async {
    monitor?.cancel()
    await monitor?.value
    monitor = nil
  }

  static func clearPreviousSession() async {
    for activity in ActivityKit.Activity<SyncAttributes>.activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }
}

struct SyncDots: View {
  let label: String
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    let busy = label == "Syncing"
    let success = label == "Synced"
    TimelineView(.animation(minimumInterval: 1 / 24, paused: reduced || !busy)) { clock in
      let phase = clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2)
      Canvas { context, _ in
        for i in 0..<25 {
          let x = i % 5, y = i / 5
          let lit = success ? [9, 13, 15, 17, 21].contains(i) : [2, 7, 12, 22].contains(i)
          let wave = cos(phase * 5.236 - Double(x + y) * 0.83)
          let opacity = busy ? (reduced ? 0.8 : 0.6 + 0.4 * wave) : (lit ? 1 : 0.12)
          context.opacity = opacity
          let dot = CGRect(x: x * 4, y: y * 4, width: 3, height: 3)
          context.fill(Path(ellipseIn: dot), with: .color(busy ? .ocean : success ? .gain : .orange))
        }
      }
    }.frame(width: 19, height: 19).accessibilityHidden(true)
  }
}
