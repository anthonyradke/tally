import LocalAuthentication
import Network
import SwiftUI

enum Panel: Identifiable {
  case settings
  case edit(Entry?)
  case ask([Entry], String)
  case check, banks
  case detail(Entry)
  case server
  var id: String {
    switch self {
    case .settings: "settings"
    case .edit: "edit"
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
  var tab = 0
  var toast: Notice?
  var offline = false
  var loaded = false
  var syncing = false
  var syncLabel: String?
  var syncPulse = 0
  func refreshWithStatus() async {
    guard syncLabel != "Syncing" else { return }
    syncPulse += 1
    let id = syncPulse
    syncLabel = "Syncing"
    syncFailed = false
    await refresh(sync: true)
    syncLabel = offline || syncFailed ? "Failed" : "Synced"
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
  @ObservationIgnored private var refreshID = 0
  @ObservationIgnored private var writes = 0
  @ObservationIgnored private var tail: Task<Void, Never>?
  @ObservationIgnored private var queueReadable = true
  init(_ server: Server) {
    client = Client(server: server)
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
      do { try await client.write("bank/sync") } catch let e as Failure where e.status == 404 {
      } catch {
        syncFailed = true
        notice(error.localizedDescription)
      }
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
      async let status = try? client.get("bank", Banks.self)
      let setup = data.accounts.isEmpty ? try? await client.get("setup", Banks.self) : nil
      let results = try await (page, cards, status)
      guard key == refreshID else { return }
      cache = Cache(ledger: data, entries: results.0.items, faces: results.1 ?? cache.faces)
      offline = false
      if setup?.needed == true { showSetup = true }
      loaded = true
      revision += 1
      let snapshot = cache
      let file = disk
      Task.detached(priority: .utility) { try? file.write(snapshot, to: "cache.json") }
      if let bank = results.2 {
        banks = bank
        async let queue = try? client.get("bank/inbox/groups", [ReviewGroup].self)
        async let holds = try? client.get("bank/pending", [BankRow].self)
        async let auto = try? client.get("bank/recent", [BankRow].self)
        let lists = await (queue, holds, auto)
        guard key == refreshID else { return }
        if let grouped = lists.0 {
          groups = grouped
          inbox = grouped.flatMap(\.rows)
        } else if let legacy = try? await client.get("checkin", [BankRow].self, legacyPath: "bank/inbox") {
          guard key == refreshID else { return }
          groups = []
          inbox = legacy.filter(\.reviewable)
        }
        pending = lists.1 ?? pending
        recent = lists.2 ?? recent
      }
    } catch {
      guard key == refreshID, !Task.isCancelled else { return }
      offline = true
      if !loaded || error is Failure || error is DecodingError {
        notice(error.localizedDescription)
      }
    }
  }
  func monitor() async {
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
    while let item = waiting.first(where: {
      !attempted.contains($0.id) && ($0.error == nil || retry)
    }) {
      attempted.insert(item.id)
      do {
        let data = try await client.write("transactions", "POST", item.body)
        let saved = try JSONDecoder().decode(Entry.self, from: data)
        try setQueue(waiting.filter { $0.id != item.id })
        put(saved)
      } catch let e as Failure
        where (400..<500).contains(e.status) && ![408, 429].contains(e.status)
      {
        var items = waiting
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].error = e.message }
        try? setQueue(items)
        notice("Entry needs attention in Settings. " + e.message)
      } catch {
        offline = true
        notice("Saved on this phone. Tally will retry automatically.")
        return
      }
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
      if let auto {
        do { try await client.write("bank/inbox/\(auto.id)/ignore") } catch {
          try await client.write("transactions/restore", "POST", ["rows": [deleted.body]])
          throw error
        }
      }
    } reverse: { [client] in
      try await client.write("transactions/restore", "POST", ["rows": [deleted.body]])
      if let auto {
        try await client.write("bank/txns/\(auto.id)/reset")
        try await client.write(
          "bank/inbox/\(auto.id)/pair", "POST", ["txn_id": e.id, "how": "auto"])
      }
    }
  }
  func edit(_ old: Entry, to new: Entry, others: [Int], remember: Bool = false) {
    var before: Data?
    let ids = Set(others)
    let originals = Dictionary(
      uniqueKeysWithValues: entries.filter { ids.contains($0.id) }.map { ($0.id, $0) })
    let changes = old.changes(to: new, for: others)
    commit("Transaction updated") { [self] forward in
      let chosen = forward ? new : old
      put(chosen)
      guard !ids.isEmpty else { return }
      cache.entries = entries.map { original in
        guard ids.contains(original.id) else { return original }
        var e = original
        if forward {
          if old.what != new.what { e.what = new.what }
          if old.category_id != new.category_id { e.category_id = new.category_id }
        } else if let saved = originals[original.id] {
          e.what = saved.what
          e.category_id = saved.category_id
        }
        return e
      }
    } save: { [client] in
      try await client.write("transactions/\(old.id)", "PUT", new.body)
      if !others.isEmpty && changes.count > 1 {
        do {
          before = try await client.write(
            "names/apply", "POST",
            changes)
        } catch {
          try await client.write("transactions/\(old.id)", "PUT", old.body)
          throw error
        }
      }
      if remember {
        do {
          try await client.write("rules/from-txn/\(old.id)", "POST",
            ["what": new.what, "category_id": new.category_id])
        } catch {
          try await client.revertNames(before)
          try await client.write("transactions/\(old.id)", "PUT", old.body)
          throw error
        }
      }
    } reverse: { [client] in
      try await client.write("transactions/\(old.id)", "PUT", old.body)
      try await client.revertNames(before)
    }
  }
  func hide(_ name: String) {
    let q = ["name": name]
    commit("Logo hidden") { [self] yes in
      if yes { hiddenLogos.insert(name) } else { hiddenLogos.remove(name) }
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
