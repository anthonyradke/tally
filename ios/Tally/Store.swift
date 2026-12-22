import LocalAuthentication
import Network
import SwiftUI

enum Panel: Identifiable {
  case settings
  case edit(Entry?)
  case quickAdd(Int)
  case newFlow(Int), scanReceipt
  case ask([Entry], String)
  case check, banks
  case detail(Entry)
  case server
  var id: String {
    switch self {
    case .settings: "settings"
    case .edit: "edit"
    case .quickAdd: "quickAdd"
    case .newFlow(let flow): "newFlow-\(flow)"
    case .scanReceipt: "scanReceipt"
    case .ask: "ask"
    case .check: "check"
    case .banks: "banks"
    case .server: "server"
    case .detail: "detail"
    }
  }
}
struct Notice: Identifiable {
  let id = UUID()
  let title: String
  let panel: String?
  let undo: (@MainActor () -> Void)?
}
@MainActor @Observable final class Store {
  let client: Client
  let cards: CardBook
  let disk: Disk
  var cache: Cache
  var ledger: Ledger { cache.ledger }
  var entries: [Entry] { cache.entries }
  var posted: [Entry] {
    let today = ledger.today
    return entries.filter { $0.date <= today }
  }
  var waiting: [Queued] = []
  var banks = Banks()
  var showSetup = false
  var reviewError: String?
  var reviewLoaded = false
  var reviewBusy = false
  var syncIssues: [String] = []
  var groups: [ReviewGroup] = []
  var deck: [ReviewGroup] {
    let ids = Set(inbox.map(\.id))
    let current = groups.filter { ids.isSuperset(of: $0.rows.map(\.id)) }
    let grouped = Set(current.flatMap { $0.rows.map(\.id) })
    return current + inbox.filter { !grouped.contains($0.id) }.map { ReviewGroup(single: $0) }
  }
  var inbox: [BankRow] = []
  var pending: [BankRow] = []
  var recent: [BankRow] = []
  var reviewCount: Int { inbox.count + (banks.ask?.count ?? 0) }
  var panel: Panel?
  var tab = min(3, max(0, UserDefaults.standard.integer(forKey: "startTab")))
  var toast: Notice?
  var offline = false
  var loaded = false
  var syncing = false
  var syncLabel: String?
  var syncPulse = 0
  func refreshWithStatus() async {
    guard syncLabel != "Syncing", !syncing, !lock.locked, !client.server.address.isEmpty else { return }
    syncPulse += 1
    let id = syncPulse
    syncLabel = "Syncing"
    syncFailed = false
    await refresh(sync: ledger.bank_enabled != false)
    let partial = !syncIssues.isEmpty || reviewError != nil
    syncLabel = offline || syncFailed ? "Failed" : partial ? "Needs attention" : "Synced"
    try? await Task.sleep(for: .milliseconds(900))
    if syncPulse == id { syncLabel = nil }
  }
  private var syncFailed = false
  var flushing = false
  var lock: PrivacyLock
  var authenticating = false
  var unlockFailed = false
  var hiddenLogos: Set<String> = []
  var revision = 0
  var switchServer: ((Server) -> Void)?
  @ObservationIgnored let images = NSCache<NSString, UIImage>()
  @ObservationIgnored private var imageLoads: [String: Task<UIImage?, Never>] = [:]
  @ObservationIgnored private let logoMisses = NSCache<NSString, NSDate>()

  // Calendar, date strip and agenda can request the same merchant in a single frame.
  func image(_ key: String, path: String, query: [String: String]) async -> UIImage? {
    let cacheKey = key as NSString
    if let hit = images.object(forKey: cacheKey) { return hit }
    if let retry = logoMisses.object(forKey: cacheKey), retry.timeIntervalSinceNow > 0 { return nil }
    if let pending = imageLoads[key] { return await pending.value }
    guard let request = try? client.request(path, query: query) else { return nil }
    let load = Task<UIImage?, Never> { [client, logoMisses] in
      do {
        let data = try await client.send(request)
        return UIImage(data: data)
      } catch let failure as Failure where failure.status == 404 && path.hasPrefix("logo") {
        logoMisses.setObject(NSDate(timeIntervalSinceNow: 120), forKey: cacheKey)
      } catch { }
      return nil
    }
    imageLoads[key] = load
    let result = await load.value
    imageLoads[key] = nil
    if let result { images.setObject(result, forKey: cacheKey) }
    return result
  }

  @ObservationIgnored private var cacheWrite: Task<Void, Never>?
  @ObservationIgnored private var refreshID = 0
  @ObservationIgnored private var writes = 0
  @ObservationIgnored private var tail: Task<Void, Never>?
  private(set) var queueReadable = true
  init(_ server: Server) {
    client = Client(server: server)
    cards = CardBook(space: server.space)
    let d = Disk(server)
    disk = d
    let cached = try? d.read("cache.json", as: Cache.self)
    cache = cached ?? Cache()
    loaded = cached != nil
    lock = PrivacyLock(
      enabled: UserDefaults.standard.object(forKey: "biometric") as? Bool ?? PrivacyLock.available)
    do { waiting = try d.read("waiting.json", as: [Queued].self) ?? [] } catch {
      queueReadable = false
      notice("Can’t read waiting entries. Unlock your device and reopen Tally.")
    }
    images.countLimit = 120
    logoMisses.countLimit = 240
  }
  func unlock() async {
    guard lock.locked, !authenticating else { return }
    unlockFailed = false
    authenticating = true
    defer { authenticating = false }
    if (try? await LAContext().evaluatePolicy(
      .deviceOwnerAuthentication, localizedReason: "Unlock Tally")) == true
    {
      lock.unlock()
    } else {
      unlockFailed = true
    }
  }
  func notice(_ title: String, undo: (@MainActor () -> Void)? = nil) {
    let n = Notice(title: title, panel: panel?.id, undo: undo)
    toast = n
    Task {
      try? await Task.sleep(for: .seconds(6))
      if toast?.id == n.id { toast = nil }
    }
  }
  func attempt(_ action: @escaping @MainActor () async throws -> Void) {
    Task {
      do { try await action() } catch { notice(error.localizedDescription) }
    }
  }

  // Mutate before suspending. Serialize requests (including fast Undo taps) and
  // discard snapshots fetched before the final write settled.
  func commit(
    _ title: String, change: @escaping @MainActor (Bool) -> Void,
    save: @escaping @MainActor () async throws -> Void,
    reverse: (@MainActor () async throws -> Void)? = nil
  ) {
    change(true)
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    writes += 1
    refreshID += 1
    let previous = tail
    var undone = false
    let job = Task { () -> Bool in
      await previous?.value
      do {
        try await save()
        return true
      } catch {
        if !undone { change(false) }
        notice(error.localizedDescription)
        return false
      }
    }
    tail = Task {
      _ = await job.value
      await finish()
    }
    if let reverse {
      notice(title) { [self] in
        undone = true
        change(false)
        writes += 1
        refreshID += 1
        let last = tail
        tail = Task {
          await last?.value
          if await job.value {
            do { try await reverse() } catch {
              change(true)
              notice(error.localizedDescription)
            }
          }
          await finish()
        }
      }
    } else {
      notice(title)
    }
  }
  private func finish() async {
    writes -= 1
    if writes == 0 { await refresh() }
  }
  func refresh(sync: Bool = false) async {
    guard !client.server.address.isEmpty, !lock.locked else { return }
    if sync && !syncing {
      syncing = true
      let display = SyncDisplay()
      let key = UUID().uuidString
      display.begin(client: client, key: key, connections: banks.items.count)
      do {
        let data = try await client.write("bank/sync", query: ["progress_id": key])
        let result = try JSONDecoder().decode(SyncResponse.self, from: data)
        syncIssues = result.issues(items: banks.items)
        if let first = syncIssues.first { notice(first) }
      } catch let e as Failure where e.status == 404 {
        syncFailed = true
        syncIssues = ["Bank sync is unavailable."]
      } catch {
        syncFailed = true
        notice(error.localizedDescription)
      }
      await display.finish()
      syncing = false
    }
    guard writes == 0 else { return }
    refreshID += 1
    let key = refreshID
    do {
      let data = try await client.get("bootstrap", Ledger.self)
      guard key == refreshID else { return }
      async let page = client.get("transactions", Page.self, query: ["limit": "2000"])
      async let cards = try? client.get("cards", [String: CardFace].self)
      async let status: Banks? = data.bank_enabled == false ? nil : try? client.get("bank", Banks.self)
      let setup = data.accounts.isEmpty ? try? await client.get("setup", Banks.self) : nil
      let results = try await (page, cards, status)
      guard key == refreshID else { return }
      cache = Cache(ledger: data, entries: results.0.items, faces: results.1 ?? cache.faces)
      offline = false
      if data.accounts.isEmpty && setup == nil {
        throw Failure("Cannot verify account setup. Reconnect and try again.")
      }
      showSetup = setup?.needed == true
      loaded = true
      revision += 1
      let snapshot = cache
      let file = disk
      let older = cacheWrite
      cacheWrite = Task.detached(priority: .utility) {
        await older?.value
        try? file.write(snapshot, to: "cache.json")
      }
      if data.bank_enabled == false {
        banks = Banks()
        groups = []
        inbox = []
        recent = []
        pending = []
        reviewError = nil
        reviewLoaded = true
        syncIssues = []
      } else if let bank = results.2 {
        banks = bank
        if !sync {
          syncIssues = bank.items.compactMap { item in
            guard let error = item.error, !error.isEmpty else { return nil }
            return (item.institution ?? "Bank") + " needs attention: " + error
          }
        }
        async let queue = try? client.get("bank/inbox/groups", [ReviewGroup].self)
        async let holds = try? client.get("bank/pending", [BankRow].self)
        async let auto = try? client.get("bank/recent", [BankRow].self)
        let lists = await (queue, holds, auto)
        guard key == refreshID else { return }
        reviewError = nil
        if let grouped = lists.0 {
          reviewLoaded = true
          groups = grouped
          inbox = grouped.flatMap(\.rows)
        } else if let legacy = try? await client.get("checkin", [BankRow].self, legacyPath: "bank/inbox") {
          guard key == refreshID else { return }
          reviewLoaded = true
          groups = []
          inbox = legacy.filter(\.reviewable)
        } else {
          guard key == refreshID else { return }
          reviewError = "Check-In could not refresh. Try again before reviewing."
        }
        if lists.1 == nil || lists.2 == nil {
          reviewError = reviewError ?? "Some bank activity could not refresh."
        }
        pending = lists.1 ?? pending
        recent = lists.2 ?? recent
      } else {
        reviewError = "Bank status is unavailable."
        if sync { syncFailed = true }
      }
    } catch {
      guard key == refreshID, !Task.isCancelled else { return }
      offline = true
      reviewError = "Bank activity may be out of date."
      if !loaded || error is Failure || error is DecodingError {
        notice(error.localizedDescription)
      }
    }
  }
  func monitor() async {
    await SyncDisplay.clearPreviousSession()
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      if path.status == .satisfied { Task { @MainActor in await self?.flush() } }
    }
    monitor.start(queue: DispatchQueue(label: "Tally.connection"))
    defer { monitor.cancel() }
    while !Task.isCancelled {
      do { try await Task.sleep(for: .seconds(45)) } catch { return }
      await flush()
      if offline { await refresh() }
    }
  }
  func setQueue(_ items: [Queued]) throws {
    guard queueReadable else { throw Failure("Waiting entries are unavailable.") }
    try disk.write(items, to: "waiting.json")
    waiting = items
  }
  func enqueue(_ entry: Entry) throws {
    try setQueue(waiting + [Queued(entry: entry)])
    Task { await flush() }
  }
  func flush(retry: Bool = false) async {
    guard !lock.locked, !flushing, !waiting.isEmpty, !client.server.address.isEmpty else { return }
    flushing = true
    defer { flushing = false }
    var attempted = Set<UUID>()
    var sent = 0
    while let item = waiting.first(where: {
      !attempted.contains($0.id) && ($0.error == nil || retry)
    }) {
      guard !lock.locked, !Task.isCancelled else { break }
      attempted.insert(item.id)
      do {
        let data = try await client.write("transactions", "POST", item.body)
        let saved = try JSONDecoder().decode(Entry.self, from: data)
        try setQueue(waiting.filter { $0.id != item.id })
        put(saved)
        sent += 1
      } catch let e as Failure
        where (400..<500).contains(e.status) && ![408, 429].contains(e.status)
      {
        if e.status == 410 {
          do { try setQueue(waiting.filter { $0.id != item.id }) }
          catch { notice("Cannot update waiting entries."); return }
          notice("Already deleted. Check Recently Deleted to restore it.")
          continue
        }
        if e.status == 401 || e.status == 403 {
          notice("Check Server & Token. Waiting entries are still on this phone.")
          break
        }
        var items = waiting
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].error = e.message }
        do { try setQueue(items) } catch { notice("Cannot update waiting entries."); return }
        notice("Entry needs attention in Settings. " + e.message)
      } catch {
        offline = true
        notice("Saved on this phone. Tally will retry automatically.")
        return
      }
    }
    if sent > 0 && waiting.isEmpty && toast?.undo == nil {
      notice(sent == 1 ? "Transaction saved" : "\(sent) transactions saved")
    }
    if !attempted.isEmpty { await refresh() }
  }
  func put(_ e: Entry) {
    cache.entries.removeAll { $0.id == e.id }
    cache.entries.append(e)
    cache.entries.sort { ($0.date, $0.id) > ($1.date, $1.id) }
  }
  func delete(_ e: Entry, auto: BankRow? = nil) {
    var deleted = e
    commit("Transaction deleted") { [self] forward in
      if forward {
        cache.entries.removeAll { $0.id == e.id }
        if let auto { recent.removeAll { $0.id == auto.id } }
      } else {
        put(e)
        if let auto { recent.insert(auto, at: 0) }
      }
    } save: { [client] in
      deleted = try await client.decode(
        client.request("transactions/\(e.id)", "DELETE"), Entry.self)
      // The bank reconciliation pass preserves the original link when an
      // automatic entry is deleted, including both legs of a transfer.
    } reverse: { [client] in
      try await client.write("transactions/restore", "POST", ["rows": [deleted.body]])
    }
  }
  @discardableResult
  func edit(_ old: Entry, to new: Entry, others: [Int], remember: Bool = false) async throws -> Entry {
    struct EditResult: Decodable {
      let entry: Entry
      let count: Int
      let undo: String
    }
    var body = new.body
    body["others"] = others.filter { $0 != old.id }
    body["remember"] = remember
    if let revision = old.revision {
      body["expected_revision"] = revision
    } else {
      body["expected_cents"] = old.amount
      body["expected_split_group"] = old.split_group as Any
    }
    await tail?.value
    refreshID += 1
    let data = try await client.write("transactions/\(old.id)/edit", "POST", body)
    let result = try JSONDecoder().decode(EditResult.self, from: data)
    put(result.entry)
    await refresh()
    notice(result.count == 1 ? "Transaction updated" : "\(result.count) transactions updated") { [self] in
      attempt { [self] in
        try await client.write("transactions/\(old.id)/undo-edit", "POST", ["undo": result.undo])
        await refresh()
        notice("Edit undone")
      }
    }
    return result.entry
  }
  func hide(_ name: String) {
    let q = ["name": name]
    commit("Logo hidden") { [self] yes in
      if yes { hiddenLogos.insert(name) } else { hiddenLogos.remove(name); logoMisses.removeAllObjects() }
    } save: { [client] in
      try await client.write("logo", "DELETE", query: q)
    } reverse: { [client] in
      try await client.write("logo/show", query: q)
    }
  }
}
extension Client {
  @MainActor func revertNames(_ data: Data?) async throws {
    if let data, let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let before = response["before"]
    {
      try await write("names/apply", "POST", ["action": "revert", "rows": before])
    }
  }
}

struct SyncResponse: Decodable {
  struct Outcome: Decodable {
    var error, message: String?
  }
  let synced: [String: Outcome]
  let refresh_results: [String: String]?
  func issues(items: [BankItem]) -> [String] {
    Set(synced.keys).union(refresh_results?.keys.map { $0 } ?? []).sorted().compactMap { key in
      let item = items.first { String($0.id) == key }
      let name = item?.institution ?? "Bank"
      if let outcome = synced[key], let code = outcome.error, !code.isEmpty {
        return name + ": " + (outcome.message ?? code)
      }
      if let refresh = refresh_results?[key], refresh != "ok" {
        return name + ": Latest bank refresh unavailable. Showing last reported activity."
      }
      return nil
    }
  }
}
