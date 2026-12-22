import ActivityKit

struct SyncAttributes: ActivityAttributes {
  var review: Bool? = nil
  struct ContentState: Codable, Hashable, Sendable {
    let done: Int
    let total: Int
    var count: String { "\(done)/\(total)" }
  }
}
