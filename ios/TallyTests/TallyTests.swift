import XCTest

@testable import Tally

final class TallyTests: XCTestCase {
  let expense = Category(id: 1, name: "Food", type: "Spending", active: true)
  let income = Category(id: 2, name: "Pay", type: "Money in", active: true)
  let entry = Entry(
    id: 17, date: "2024-02-29", what: "Cafe", category_id: 1, from_id: 4, amount: -909)
  func testMoney() {
    XCTAssertEqual(money(0, plus: true), "$0.00")
    XCTAssertEqual(money(-9), "−$0.09")
    XCTAssertEqual(money(123_456_789, plus: true), "+$1,234,567.89")
    XCTAssertEqual(parseCents("−$1,004.995"), -100500)
    XCTAssertEqual(parseCents("0.005"), 1)
    XCTAssertNil(parseCents("6.1.4"))
    XCTAssertNil(parseCents(""))
  }
  func testCardCredit() {
    let card = Account(id: 4, name: "Card", kind: "card", start_balance: 0, active: true)
    XCTAssertEqual(card.display(-909), "$9.09 credit")
    XCTAssertEqual(entry.signed(for: card), -909)
    var cash = card
    cash.kind = "cash"
    XCTAssertEqual(entry.signed(for: cash), 909)
  }
  func testCorners() {
    XCTAssertEqual(ConcentricRadius.inner(26, padding: 7, border: 1), 18)
    XCTAssertEqual(ConcentricRadius.inner(26, padding: 13), 13)
    XCTAssertEqual(ConcentricRadius.inner(26, padding: 26, natural: 18), 18)
    XCTAssertEqual(ConcentricRadius.inner(20, padding: 15, natural: 16), 13)
    XCTAssertEqual(ConcentricRadius.inner(0, padding: 9), 0)
  }
  func testContrast() {
    for h in 0...360 {
      let p = Pigment(hue: Double(h))
      XCTAssertGreaterThanOrEqual(p.contrast, 4.5)
      XCTAssertGreaterThan((p.luminance + 0.05) / 0.05, 4.5)
    }
  }
  func testAPIRequest() throws {
    let api = Client(server: Server("example.invalid/api/", "example"))
    let r = try api.request("transactions", "POST", query: ["q": "#tag + >5"], body: entry.body)
    XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer example")
    XCTAssertNotNil(r.value(forHTTPHeaderField: "X-Tally-Build"))
    XCTAssertNotNil(r.value(forHTTPHeaderField: "X-Tally-App-Version"))
    XCTAssertEqual(r.url?.path, "/api/transactions")
    XCTAssertTrue(r.url?.absoluteString.contains("%2B") == true)
    let obj = try XCTUnwrap(
      JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
    XCTAssertEqual(obj["amount"] as? Double, -9.09)
    XCTAssertTrue(obj["to_id"] is NSNull)
    XCTAssertThrowsError(try Client(server: Server("http://example.invalid")).request("health"))
  }
  func testDecoding() throws {
    let s =
      #"{"id":17,"date":"2024-02-29","what":"Cafe","category_id":1,"from_id":4,"to_id":null,"amount":-909,"note":"","tags":[]}"#
    XCTAssertEqual(try JSONDecoder().decode(Entry.self, from: Data(s.utf8)), entry)
    let faces =
      #"{"1":{"mask":"0012"},"2":{"bank_current":211,"pending_total":33,"ledger_balance":107,"unreviewed_total":104,"unreviewed_count":1}}"#
    let cards = try JSONDecoder().decode([String: CardFace].self, from: Data(faces.utf8))
    XCTAssertNil(cards["1"]?.bank_current)
    XCTAssertEqual(cards["2"]?.ledger_balance, 107)
    XCTAssertEqual(cards["2"]?.unreviewed_total, 104)
  }
  func testOutboxSurvivesRelaunch() throws {
    let server = Server("example.invalid")
    let disk = Disk(server)
    defer { try? FileManager.default.removeItem(at: disk.folder) }
    let pending = Queued(entry: entry)
    try disk.write([pending], to: "waiting.json")
    let items = try XCTUnwrap(Disk(server).read("waiting.json", as: [Queued].self))
    XCTAssertEqual(items, [pending])
    XCTAssertEqual(items.first?.body["client_id"] as? String, pending.id.uuidString)
    XCTAssertNil(items.first?.body["id"])
    XCTAssertNotEqual(disk.folder, Disk(Server("example.invalid")).folder)
    var cache = Cache()
    cache.entries = [entry]
    try disk.write(cache, to: "cache.json")
    XCTAssertEqual(try disk.read("cache.json", as: Cache.self)?.entries, [entry])
  }
  func testSSE() throws {
    var parser = SSE()
    let stream =
      ": keep-alive\r\n\r\nid: 1\r\nevent: text\r\ndata: {\"delta\":\"café\"}\r\n\r\nevent: text\ndata: {\"replace\":\ndata: \"tea\"}\n\nevent: done\ndata: {\"status\":\"done\"}\n\n"
    let events = stream.utf8.compactMap { parser.feed($0) }
    XCTAssertEqual(events.map(\.type), ["text", "text", "done"])
    XCTAssertEqual(events.first?.id, "1")
    var job = Job(id: "a", text: "", status: "running", proposals: [])
    try job.apply(events[0])
    XCTAssertEqual(job.text, "café")
    try job.apply(events[1])
    XCTAssertEqual(job.text, "tea")
    try job.apply(events[2])
    XCTAssertEqual(job.status, "done")
    job.merge([Step(id: "1", status: "running")])
    job.merge([Step(id: "1", status: "done"), Step(id: "2")])
    XCTAssertEqual(job.events?.count, 2)
    XCTAssertEqual(job.events?.first?.status, "done")
  }
  func testCalendar() {
    XCTAssertEqual(Period.month.days("2024-02-18".day).count, 29)
    XCTAssertEqual(Period.year.days("2024-02-18".day).count, 366)
    XCTAssertEqual(Period.week.start("2024-03-10".day).key, "2024-03-04")
    XCTAssertEqual(Period.week.days("2024-03-10".day).last?.key, "2024-03-10")
  }
  func testCashFlow() {
    let l = Ledger(
      today: "2024-02-03", start: "2024-01-01", categories: [expense, income],
      daily: [
        "2024-01-03": ["1": 70], "2024-01-04": ["1": 30], "2024-02-01": ["1": 200, "2": 400],
        "2024-02-02": ["1": -50], "2024-02-05": ["1": 900],
      ])
    let series = SpendingSeries(l, .month, l.today.day)
    XCTAssertEqual(series.values, [200, 150, 150])
    XCTAssertEqual(series.comparison, 70)
    XCTAssertEqual(series.income - series.total, 250)
    XCTAssertEqual(l.breakdown(l.start...l.today, flow: 0).first?.value, 250)
    XCTAssertEqual(SpendingSeries(l, .year, l.today.day).values.prefix(2), [100, 150])
  }
  func testTrend() {
    let m = Month(
      month: "2024-02-01", money_in: 600, spent: 200, left_over: 400, cash: 0, invested: 0,
      cards: 0, loans: 0, net_worth: 0, by_category: ["1": 80], balances: [:])
    XCTAssertEqual(Ledger().trends([m], flow: 0), [200])
    XCTAssertEqual(Ledger().trends([m], flow: 1), [600])
    XCTAssertEqual(Ledger().trends([m], flow: 0, category: 1), [80])
    XCTAssertEqual([1, 2, 3].mean, 2)
    XCTAssertEqual([Int]().mean, 0)
  }
  func testLock() {
    var lock = PrivacyLock(enabled: true)
    let now = Date()
    XCTAssertTrue(lock.locked)
    lock.unlock()
    lock.leave(at: now)
    lock.resume(at: now.addingTimeInterval(300))
    XCTAssertFalse(lock.locked)
    lock.leave(at: now)
    lock.resume(at: now.addingTimeInterval(301))
    XCTAssertTrue(lock.locked)
    lock = PrivacyLock(enabled: false)
    lock.leave(at: now)
    lock.resume(at: now.addingTimeInterval(1000))
    XCTAssertFalse(lock.locked)
  }
}

extension TallyTests {
  func testOnlyPostedBankRowsCanBeReviewed() throws {
    let inbox = #"""
      [{"id":1,"date":"2026-01-02","raw":"pending","pending":true,"amount":105,"guess":null},
       {"id":2,"date":"2026-01-01","raw":"posted","pending":false,"amount":105,
        "guess":{"amount":105,"what":"Cafe","why":"New name","unclear":{"kind":"name","reason":"Bank text","question":"Who?"}}}]
      """#
    let rows = try JSONDecoder().decode([BankRow].self, from: Data(inbox.utf8))
    XCTAssertEqual(rows.filter(\.reviewable).map(\.id), [2])
    XCTAssertEqual(rows.last?.guess?.unclear?.question, "Who?")
  }
  func testPastEntriesOnlyChangeEditedFields() {
    var edited = entry
    edited.what = "Lunch"
    let nameOnly = entry.changes(to: edited, for: [3, 9])
    XCTAssertNil(nameOnly["category_id"])
    XCTAssertEqual(nameOnly["what"] as? String, "Lunch")
    XCTAssertEqual(nameOnly["ids"] as? [Int], [3, 9])
    edited.what = entry.what
    edited.category_id = 4
    let categoryOnly = entry.changes(to: edited, for: [3, 9])
    XCTAssertNil(categoryOnly["what"])
    XCTAssertEqual(categoryOnly["category_id"] as? Int, 4)
  }
  func testHighlightCompatibility() throws {
    let data =
      #"{"recurring":[{"name":"Music","usual_amount":1000,"last_amount":1200}],"owes":[{"name":"Loan","balance":456}],"notable":[{"category":"Gas","ahead_by":22}]}"#
    let highlights = try JSONDecoder().decode(Highlights.self, from: Data(data.utf8))
    XCTAssertEqual(highlights.recurring.first?.description, "Up from $10.00")
    XCTAssertEqual(highlights.owes.first?.balance, 456)
    XCTAssertEqual(highlights.notable.first?.ahead_by, 22)
  }
  func testProposalDollarsAndStreamCompletion() throws {
    var job = Job(id: "job", text: "", status: "running", proposals: [])
    let card =
      #"{"kind":"add","id":"a","state":"proposed","title":"Coffee","summary":"Add","entries":[{"what":"Coffee","amount":1.99}]}"#
    try job.apply(.init(type: "proposal", data: Data(card.utf8), id: "1"))
    try job.apply(.init(type: "proposal", data: Data(card.utf8), id: "2"))
    XCTAssertEqual(job.proposals.count, 1)
    XCTAssertEqual(job.proposals.first?.entries?.first?.cents, 199)
    try job.apply(
      .init(type: "error", data: Data(#"{"status":"error","error":"Stopped."}"#.utf8), id: "3"))
    XCTAssertEqual(job.error, "Stopped.")
    XCTAssertEqual(job.status, "error")
  }
  @MainActor func testOptimisticRejectionAndEarlyUndo() async throws {
    let model = Store(Server())
    var changed = false
    model.commit("Update") {
      changed = $0
    } save: {
      throw Failure("Rejected")
    }
    XCTAssertTrue(changed)
    for _ in 0..<50 where changed { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertFalse(changed)
    XCTAssertEqual(model.toast?.title, "Rejected")
    var log = [String]()
    model.commit("Update") {
      changed = $0
    } save: {
      try await Task.sleep(for: .milliseconds(20))
      log.append("saved")
    } reverse: {
      log.append("undone")
    }
    XCTAssertTrue(changed)
    model.toast?.undo?()
    XCTAssertFalse(changed)
    for _ in 0..<50 where log.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(log, ["saved", "undone"])
  }
}
