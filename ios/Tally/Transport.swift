import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct Failure: LocalizedError {
  var message: String
  var status: Int = 0
  init(_ message: String, _ status: Int = 0) {
    self.message = message
    self.status = status
  }
  var errorDescription: String? { message }
}

struct Server: Codable, Equatable {
  var address: String
  var token: String
  var space: UUID
  init(_ address: String = "", _ token: String = "", space: UUID = UUID()) {
    var url = address.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if url.hasSuffix("/api") { url.removeLast(4) }
    if !url.isEmpty && !url.contains("://") { url = "https://" + url }
    self.address = url
    self.token = token.trimmed
    self.space = space
  }
  static var saved: Server {
    #if DEBUG
      if let url = UserDefaults.standard.string(forKey: "tallyServer") {
        let bytes = SHA256.hash(data: Data(("debug/" + url).utf8))
        let space = bytes.withUnsafeBytes { $0.loadUnaligned(as: UUID.self) }
        return Server(url, space: space)
      }
    #endif
    var query = key
    query[kSecReturnData as String] = true
    var item: CFTypeRef?
    let result = SecItemCopyMatching(query as CFDictionary, &item)
    if result == errSecSuccess,
      let data = item as? Data, let server = try? JSONDecoder().decode(Self.self, from: data)
    {
      return server
    }
    let configured = Server(
      Bundle.main.object(forInfoDictionaryKey: "TallyServer") as? String ?? "")
    guard result == errSecItemNotFound else { return Server() }
    let upgraded = LegacyStorage.upgrade(configured)
    if !upgraded.address.isEmpty { try? upgraded.save() }
    return upgraded
  }
  private static var key: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.anthonyradke.tally", kSecAttrAccount as String: "connection",
    ]
  }
  func save() throws {
    let attrs: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(self),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let status = SecItemUpdate(Self.key as CFDictionary, attrs as CFDictionary)
    guard
      status == errSecSuccess
        || (status == errSecItemNotFound
          && SecItemAdd(Self.key.merging(attrs) { $1 } as CFDictionary, nil) == errSecSuccess)
    else {
      throw Failure("Couldn’t save this connection in Keychain.")
    }
    UserDefaults.standard.set(true, forKey: "connectionUpgraded")
  }
}

struct Disk {
  let folder: URL
  init(_ server: Server) {
    folder = URL.applicationSupportDirectory.appending(
      path: server.space.uuidString, directoryHint: .isDirectory)
  }
  func read<T: Decodable>(_ file: String, as type: T.Type) throws -> T? {
    let url = folder.appending(path: file)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
  }
  func write<T: Encodable>(_ value: T, to file: String) throws {
    var url = folder
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try url.setResourceValues(flags)
    try JSONEncoder().encode(value).write(
      to: url.appending(path: file), options: [.atomic, .completeFileProtection])
  }
}
struct PrivacyLock {
  private(set) var locked: Bool
  private var backgroundAt: Date?
  var enabled: Bool
  init(enabled: Bool) {
    self.enabled = enabled
    locked = enabled
  }
  mutating func unlock() { locked = false }
  mutating func leave(at date: Date) { backgroundAt = date }
  mutating func resume(at date: Date) {
    if enabled, let backgroundAt, date.timeIntervalSince(backgroundAt) > 300 { locked = true }
    backgroundAt = nil
  }
  static var available: Bool {
    LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
  }
}

struct Client: Sendable {
  let server: Server
  static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    return URLSession(configuration: configuration)
  }()
  static var version: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "6.0.0"
  }
  static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "600" }

  func request(
    _ path: String, _ method: String = "GET", query: [String: String] = [:],
    body: [String: Any]? = nil
  ) throws -> URLRequest {
    guard var c = URLComponents(string: server.address), let host = c.host, !host.isEmpty,
      c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
      c.scheme == "https"
        || (c.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host))
    else { throw Failure("Enter a valid HTTPS server address.") }
    c.path += (path.hasPrefix("export/") ? "/" : "/api/") + path
    if !query.isEmpty {
      c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
      c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
    guard let url = c.url else { throw Failure("Invalid server address.") }
    var r = URLRequest(
      url: url, timeoutInterval: path == "bank/connect" || path == "setup" ? 180 : path.hasPrefix("bank/") ? 90 : 25)
    r.httpMethod = method
    r.setValue(Self.version, forHTTPHeaderField: "X-Tally-App-Version")
    r.setValue(Self.build, forHTTPHeaderField: "X-Tally-Build")
    if !server.token.isEmpty {
      r.setValue("Bearer " + server.token, forHTTPHeaderField: "Authorization")
    }
    if let body {
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    return r
  }
  func send(_ r: URLRequest) async throws -> Data {
    let (data, response) = try await Self.session.data(for: r)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200...299).contains(code) else {
      if code == 401 {
        throw Failure(
          server.token.isEmpty
            ? "This server requires a token. Enter it in Server & Token."
            : "The server rejected the saved token. Check Server & Token.", code)
      }
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      let detail = obj?["detail"]
      let errors = ((detail as? [String: Any])?["errors"] ?? obj?["errors"]) as? [String]
      throw Failure(
        errors?.joined(separator: " ") ?? detail as? String ?? "Server returned \(code).", code)
    }
    return data
  }
  func get<T: Decodable & Sendable>(
    _ path: String, _ type: T.Type, query: [String: String] = [:], legacyPath: String? = nil
  )
    async throws -> T
  {
    do { return try await decode(request(path, query: query), type) } catch let failure as Failure
      where failure.status == 404
    {
      guard let legacyPath else { throw failure }
      return try await decode(request(legacyPath, query: query), type)
    }
  }
  func decode<T: Decodable & Sendable>(_ request: URLRequest, _ type: T.Type) async throws -> T {
    let data = try await send(request)
    return try JSONDecoder().decode(type, from: data)
  }
  @discardableResult @MainActor
  func write(
    _ path: String, _ method: String = "POST", _ body: [String: Any]? = nil,
    query: [String: String] = [:]
  ) async throws -> Data {
    try await send(request(path, method, query: query, body: body))
  }
  func upload(_ path: String, jpeg: Data, method: String = "PUT") async throws {
    let boundary = UUID().uuidString
    var req = try request(path, method)
    req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    var bytes = Data(
      "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
        .utf8)
    bytes.append(jpeg)
    bytes.append(Data("\r\n--\(boundary)--\r\n".utf8))
    req.httpBody = bytes
    _ = try await send(req)
  }
}
