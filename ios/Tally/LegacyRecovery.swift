import CryptoKit
import Foundation
import Security
import SwiftUI

// Older versions used AsyncStorage, which spills large values into a separate file.
enum LegacyStorage {
  static var directory: URL {
    URL.applicationSupportDirectory
      .appending(path: Bundle.main.bundleIdentifier ?? "Tally", directoryHint: .isDirectory)
      .appending(path: "RCTAsyncLocalStorage_V1", directoryHint: .isDirectory)
  }

  static func value(_ key: String, in folder: URL = directory) throws -> String? {
    let url = folder.appending(path: "manifest.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let manifest = try JSONDecoder().decode([String: String?].self, from: Data(contentsOf: url))
    guard let entry = manifest[key] else { return nil }
    if let entry { return entry }
    let filename = Insecure.MD5.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    return try String(contentsOf: folder.appending(path: filename), encoding: .utf8)
  }

  static func upgrade(_ configured: Server) -> Server {
    guard !configured.address.isEmpty, configured.address.hasPrefix("https://"),
      !UserDefaults.standard.bool(forKey: "connectionUpgraded"),
      let legacy = try? value("tally.server"), Server(legacy).address == configured.address
    else { return configured }
    let account = Data("tally.token".utf8)
    for service in ["app:no-auth", "app"] {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrGeneric as String: account, kSecAttrAccount as String: account,
        kSecReturnData as String: true,
      ]
      var item: CFTypeRef?
      if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
        let data = item as? Data, let token = String(data: data, encoding: .utf8) {
        return Server(configured.address, token, space: configured.space)
      }
    }
    return configured
  }
}

private struct LegacyItem: Decodable, Identifiable {
  struct Line: Decodable {
    let date, what: String
    let amount, category_id: Int
    var from_id, to_id: Int?
    var note: String?
    var tags: [String]?
  }
  let cid: String
  let lines: [Line]
  var url: String?
  var id: String { cid }
}

// Account IDs can change when a ledger is replaced. Never replay an old queue
// against the new ledger. Keep every split line available for manual recovery.
struct LegacyRecoveryLink: View {
  @State private var items: [LegacyItem] = []
  @State private var failed = false
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if failed {
        Text("Couldn’t read the previous app’s waiting entries. The originals are still on this phone.")
      } else if !items.isEmpty {
        NavigationLink("Previous waiting entries (\(items.count))") {
          List {
            Text("Check Activity before re-entering anything. Account numbers here refer to the previous ledger. Nothing is sent automatically.")
            ForEach(items) { item in
              Section(item.url.flatMap { URL(string: $0)?.host } ?? "Previous ledger") {
                ForEach(item.lines.indices, id: \.self) { index in
                  let line = item.lines[index]
                  VStack(alignment: .leading, spacing: 5) {
                    Text(line.what).font(.headline)
                    Text("\(line.date) · \(money(line.amount))").monospacedDigit()
                    Text("Category \(line.category_id) · From \(line.from_id.map(String.init) ?? "—") to \(line.to_id.map(String.init) ?? "—")")
                    if let note = line.note, !note.isEmpty { Text(note) }
                    if let tags = line.tags, !tags.isEmpty { Text(tags.joined(separator: ", ")) }
                  }.textSelection(.enabled)
                }
                Text(item.cid).font(.caption.monospaced()).textSelection(.enabled)
              }
            }
          }.navigationTitle("Previous entries")
        }
      }
    }.task {
      do {
        if let raw = try LegacyStorage.value("tally.outbox") {
          items = try JSONDecoder().decode([LegacyItem].self, from: Data(raw.utf8))
        }
      } catch { failed = true }
    }
  }
}
