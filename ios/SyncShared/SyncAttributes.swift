import ActivityKit

struct SyncAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable, Sendable {
    let done: Int
    let total: Int
    var count: String { "\(done)/\(total)" }
  }
}
