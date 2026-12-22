import Foundation

struct SSE {
  struct Event {
    let type: String
    let data: Data
    let id: String
  }
  private var buffer = Data()
  private var type = "message"
  private var id = ""
  private var payload: [String] = []
  mutating func feed(_ byte: UInt8) -> Event? {
    if byte != 10 {
      if byte != 13 { buffer.append(byte) }
      return nil
    }
    let line = String(decoding: buffer, as: UTF8.self)
    buffer.removeAll(keepingCapacity: true)
    if line.isEmpty {
      defer {
        payload = []
        type = "message"
      }
      return payload.isEmpty
        ? nil : Event(type: type, data: Data(payload.joined(separator: "\n").utf8), id: id)
    }
    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let value = String(parts[1].dropFirst(parts[1].first == " " ? 1 : 0))
    switch parts[0] {
    case "data": payload.append(value)
    case "event": type = value
    case "id": id = value
    default: break
    }
    return nil
  }
}
struct AssistantStatus: Decodable {
  let ready: Bool
  let reason: String?
}
struct Citation: Decodable {
  var id: Int?
  let what: String
  let amount: Decimal
  var date, category, from, to: String?
  var scheduled: Bool?
  var row_id: Int?
  var route: String { [from, to].compactMap { $0 }.joined(separator: " → ") }
  var cents: Int { NSDecimalNumber(decimal: amount * 100).intValue }
}
struct Proposal: Decodable, Identifiable {
  var id, kind, title, summary, state: String
  var detail: String?
  var entries: [Citation]?
  var count, proposed_count, skipped: Int?
  var row_ids, skipped_ids: [Int]?
  var proposed: Int { proposed_count ?? count ?? entries?.count ?? 0 }
  // Bank row identifiers and ledger entry identifiers belong to different namespaces.
  // A skipped total alone doesn't identify which rows changed.
  var receipt: AskReceipt {
    let rows = entries ?? []
    let skippedIDs = Set(skipped_ids ?? [])
    let bankIDs: [Int?] = rows.enumerated().map { i, row in
      row.row_id ?? row_ids.flatMap { $0.count == rows.count ? $0[i] : nil }
    }
    let skippedRows = rows.indices.filter { bankIDs[$0].map(skippedIDs.contains) == true }
    let expected = skipped ?? skippedIDs.count
    guard state == "applied", proposed == rows.count, let count,
      expected == skippedIDs.count, expected == skippedRows.count, rows.count - expected == count,
      expected == 0 || Set(bankIDs.compactMap { $0 }).count == rows.count
    else { return AskReceipt(unverified: Array(rows.indices)) }
    let skippedSet = Set(skippedRows)
    return AskReceipt(changed: rows.indices.filter { !skippedSet.contains($0) }, skipped: skippedRows)
  }

  func untouched(in attached: [Citation]) -> [Citation] {
    guard state == "applied", let entries, entries.count == proposed else { return [] }
    let ledgerRows: ArraySlice<Citation>
    switch kind {
    case "names": ledgerRows = entries[...]
    case "answer": ledgerRows = entries.dropFirst()
    case "add", "accept": ledgerRows = []
    default: return []
    }
    let ids = Set(ledgerRows.compactMap(\.id))
    guard ids.count == ledgerRows.count else { return [] }
    return attached.filter { row in row.id.map { !ids.contains($0) } == true }
  }
}
struct AskReceipt {
  var changed: [Int] = []
  var skipped: [Int] = []
  var unverified: [Int] = []
}
struct ProposalResult: Decodable {
  let proposal: Proposal
  let count: Int
}
struct Step: Decodable {
  var id, kind, name, label, status: String?
  var start_ms, end_ms, result_count: Int?
  var start_date, end_date: String?
  var isThinking: Bool { kind == "thinking" || name == "thinking" }
  var symbol: String {
    switch status {
    case "done": "checkmark.circle"
    case "error": "exclamationmark.triangle"
    case "stopped": "stop.circle"
    case "running": "clock"
    default: "circle.dotted"
    }
  }
  var seq: Int?
}
struct Log: Decodable {
  var tools: [Step]
  var duration_ms: Int
}
struct Message: Decodable, Identifiable {
  let id: Int
  let role, text: String
  var error: String?
  var work: Log?
  var cited: [Citation]?
  var proposals: [Proposal]
}
struct Job: Decodable, Identifiable {
  let id: String
  var text, status: String
  var proposals: [Proposal]
  var events: [Step]?
  var seq, elapsed_ms: Int?
  var error: String?
  mutating func merge(_ updates: [Step]) {
    var rows = events ?? []
    for update in updates {
      if let i = rows.firstIndex(where: { $0.id == update.id }) {
        rows[i] = update
      } else {
        rows.append(update)
      }
    }
    events = rows
  }
  mutating func apply(_ e: SSE.Event) throws {
    struct Delta: Decodable { var delta, replace, text, status, error: String? }
    let decoder = JSONDecoder()
    switch e.type {
    case "text":
      let d = try decoder.decode(Delta.self, from: e.data)
      text = d.replace ?? (text + (d.delta ?? ""))
    case "work": merge([try decoder.decode(Step.self, from: e.data)])
    case "proposal":
      let card = try decoder.decode(Proposal.self, from: e.data)
      proposals.removeAll { $0.id == card.id }
      proposals.append(card)
    case "error", "done":
      let d = try decoder.decode(Delta.self, from: e.data)
      text = d.text ?? text
      status = d.status ?? e.type
      error = d.error
    default: break
    }
  }
}
struct ThreadInfo: Decodable, Identifiable { let id, title, preview: String }
struct Conversation: Decodable {
  let messages: [Message]
  var job: Job?
}
struct Started: Decodable {
  let job: Job
  let conversation_id: String
  let message: Message
}
extension Client {
  func streamRequest(_ jobID: String, after: Int) throws -> URLRequest {
    var request = try request("assistant/jobs/" + jobID + "/stream")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    if after > 0 { request.setValue(String(after), forHTTPHeaderField: "Last-Event-ID") }
    return request
  }

  func follow(_ initial: Job, update: @MainActor @Sendable (Job) -> Void) async throws {
    let path = "assistant/jobs/" + initial.id
    var job = initial
    // The snapshot and journal share a cursor. Advance it only after decoding
    // an entire event, so a disconnect inside a UTF-8 character is replayable.
    var cursor = initial.seq ?? 0
    for attempt in 0..<3 where job.status == "running" {
      try Task.checkCancellation()
      do {
        let r = try streamRequest(initial.id, after: cursor)
        let (bytes, response) = try await Self.session.bytes(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
          response.mimeType == "text/event-stream"
        else { break }
        if cursor == 0 {
          job.text = ""
          job.events = []
          job.proposals = []
        }
        var parser = SSE()
        for try await byte in bytes {
          guard let event = parser.feed(byte), let id = Int(event.id), id > cursor else { continue }
          try job.apply(event)
          cursor = id
          job.seq = id
          await update(job)
          if job.status != "running" { return }
        }
      } catch { try Task.checkCancellation() }
      if attempt < 2 { try await Task.sleep(for: .milliseconds(180 * (attempt + 1))) }
    }
    var after = 0
    while job.status == "running" {
      try Task.checkCancellation()
      var next = try await get(path, Job.self, query: ["after": String(after)])
      let changes = next.events ?? []
      next.events = after == 0 ? [] : job.events
      next.merge(changes)
      after = next.seq ?? 0
      job = next
      await update(next)
      if job.status == "running" { try await Task.sleep(for: .milliseconds(300)) }
    }
  }
}
