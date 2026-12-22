import XCTest

@testable import Tally

final class TallyTests: XCTestCase {
  func testSwapRequiresReversiblePair() {
    var ledger = Ledger()
    ledger.accounts = [1, 2].map { Account(id: $0, name: "Cash", kind: "cash", start_balance: 0, active: true) }
    ledger.categories = [Category(id: 3, name: "Between accounts", type: "Transfer", active: true)]
    let route = EntryRoute(category: 3, from: 1, to: 2)
    XCTAssertTrue(route.canReverse(in: ledger))
    ledger.accounts[1].active = false
    XCTAssertFalse(route.canReverse(in: ledger))
    ledger.accounts[1].active = true
    ledger.categories[0].name = "Card payment"
    XCTAssertFalse(route.canReverse(in: ledger))
    ledger.categories[0].type = "Loan"
    ledger.categories[0].name = "Principal"
    XCTAssertFalse(route.canReverse(in: ledger))
  }

  func testPartialRefreshDoesNotShowSuccess() throws {
    let body = #"{"synced":{"1":{},"2":{}},"refresh_results":{"1":"ok","2":"FAILED"}}"#
    let response = try JSONDecoder().decode(SyncResponse.self, from: Data(body.utf8))
    XCTAssertEqual(response.issues(items: []).count, 1)
  }

  @MainActor func testTransferDialLocksDirectionAndKeepsCents() {
    let original = DecimalPad(cents: 1234)
    var horizontal = DialDrag()
    horizontal.update(CGSize(width: -3, height: 1), digits: original)
    horizontal.update(CGSize(width: -37, height: 2), digits: original)
    XCTAssertEqual(horizontal.preview(for: original), 2734)
    XCTAssertNil(horizontal.preview(for: DecimalPad(cents: 1235)))
    horizontal.update(.zero, digits: original)
    XCTAssertNil(horizontal.preview(for: original))
    var vertical = DialDrag()
    vertical.update(CGSize(width: 5, height: 23), digits: original)
    vertical.update(CGSize(width: -70, height: 26), digits: original)
    XCTAssertNil(vertical.preview(for: original))
    XCTAssertEqual(DialDrag.adjusted(250, by: -1), 0)
    XCTAssertEqual(DialDrag.adjusted(DialDrag.maximum, by: 1), DialDrag.maximum)
  }

  @MainActor func testVoiceMeterRespondsAndDecaysAfterSilence() {
    let meter = VoiceMeter()
    meter.push(1)
    let now = Date.timeIntervalSinceReferenceDate
    XCTAssertGreaterThan(meter.level(at: now), 0.5)
    XCTAssertLessThan(meter.level(at: now + 2), 0.001)
    meter.reset()
    XCTAssertEqual(meter.level(at: now), 0)
  }

  let expense = Category(id: 1, name: "Food", type: "Spending", active: true)
  let income = Category(id: 2, name: "Pay", type: "Money in", active: true)
  let entry = Entry(
    id: 17, date: "2024-02-29", what: "Cafe", category_id: 1, from_id: 4, amount: -909)
  func testDayChartKeepsCategoryName() {
    var ledger = Ledger()
    ledger.categories = [Category(id: 1, name: "Dining out", type: "Spending", active: true)]
    ledger.daily = [ledger.today: ["1": 9420]]
    let series = SpendingSeries(ledger, .day, ledger.today.day)
    XCTAssertEqual(series.labels, ["Dining out"])
  }

  func testGroupedCheckInAndRuleContracts() throws {
    let group = try JSONDecoder().decode(ReviewGroup.self, from: Data("""
      {"group_key":"outflow:m:CAFE","total_cents":1550,"suggested_what":"Cafe","suggested_category_id":1,
       "rows":[{"id":11,"amount":750,"date":"2026-09-01","raw":"CAFE"},
               {"id":12,"amount":800,"date":"2026-09-02","raw":"CAFE"}]}
      """.utf8))
    XCTAssertEqual(group.total_cents, group.rows.map(\.amount).reduce(0, +))
    XCTAssertEqual(group.rows.map(\.id), [11, 12])
    let rule = try JSONDecoder().decode(MerchantRule.self, from: Data("""
      {"id":4,"match_type":"key","pattern":"m:CAFE","what":"Cafe","category_id":1,"account_id":null,
       "auto_file":0,"priority":1,"enabled":1,"match_count":2}
      """.utf8))
    XCTAssertEqual(rule.display, "CAFE")
    XCTAssertEqual(rule.auto_file, 0)
  }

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
  func testCleanupSuggestionsAndBrandColor() throws {
    let cleanup = #"""
      [{"id":"weak:SHOP","kind":"weak","plan_hash":"abc","count":1,"title":"SHOP","detail":"Bank text","ids":[11],"fix":{"what":null}},
       {"id":"split:Cafe","kind":"split","plan_hash":"def","count":2,"title":"Cafe","detail":"Move category","ids":[12,13],"fix":{"category_id":2}}]
      """#
    let suggestions = try JSONDecoder().decode([Suggestion].self, from: Data(cleanup.utf8))
    XCTAssertNil(suggestions[0].fix.what)
    XCTAssertEqual(suggestions[1].fix.category_id, 2)
    XCTAssertEqual(suggestions[1].ids, [12, 13])
    let color = ##"{"color":"#10AF83","wash":true}"##
    let brand = try JSONDecoder().decode(Detail.Brand.self, from: Data(color.utf8))
    XCTAssertEqual(brand.color, "#10AF83")
    XCTAssertEqual(brand.wash, true)
    let missing = try JSONDecoder().decode(
      Detail.Brand.self, from: Data(#"{"color":null,"wash":false}"#.utf8))
    XCTAssertNil(missing.color)
    XCTAssertEqual(missing.wash, false)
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

extension TallyTests {
  func testDecimalPad() {
    var pad = DecimalPad()
    for key in ["1", "2", ".", "5", "0"] { XCTAssertTrue(pad.enter(key)) }
    XCTAssertEqual(pad.cents, 1250)
    XCTAssertFalse(pad.enter("1"))
    XCTAssertFalse(pad.enter("."))
    pad.erase()
    pad.erase()
    XCTAssertEqual(pad.cents, 1200)
    pad = DecimalPad()
    XCTAssertTrue(pad.enter("5"))
    XCTAssertEqual(pad.cents, 500)
    pad = DecimalPad()
    XCTAssertTrue(pad.enter("."))
    XCTAssertTrue(pad.enter("0"))
    XCTAssertTrue(pad.enter("1"))
    XCTAssertEqual(pad.cents, 1)
  }

  @MainActor func testSplitConservesCents() {
    XCTAssertEqual(SplitMergeView.shares(1234, count: 3), [412, 411, 411])
    XCTAssertEqual(SplitMergeView.shares(1235, count: 3), [412, 412, 411])
  }

  func testJournalResumeAndToolUpdates() throws {
    let client = Client(server: Server("https://example.invalid"))
    let start = try client.streamRequest("abc", after: 0)
    XCTAssertEqual(start.url?.path, "/api/assistant/jobs/abc/stream")
    XCTAssertNil(start.value(forHTTPHeaderField: "Last-Event-ID"))
    XCTAssertEqual(start.value(forHTTPHeaderField: "Accept"), "text/event-stream")
    var job = Job(id: "abc", text: "", status: "running", proposals: [])
    var parser = SSE()
    let prefix = """
      id: 1
      event: work
      data: {"kind":"tool","id":"tool","status":"running","label":"Checking"}

      id: 2
      event: text
      data: {"delta":"Café"}

      id: 3
      event: text
      data: {"delta":
      """
    let events = prefix.utf8.compactMap { parser.feed($0) }
    XCTAssertEqual(events.count, 2)
    for e in events { try job.apply(e) }
    let resume = try client.streamRequest(
      job.id, after: XCTUnwrap(Int(try XCTUnwrap(events.last?.id))))
    XCTAssertEqual(resume.value(forHTTPHeaderField: "Last-Event-ID"), "2")
    parser = SSE()
    let suffix = """
      id: 3
      event: text
      data: {"delta":" costs"}

      id: 4
      event: work
      data: {"kind":"tool","id":"tool","status":"done"}

      id: 5
      event: proposal
      data: {"id":"card","title":"Add","summary":"Purchase","kind":"add","state":"proposed"}

      id: 6
      event: done
      data: {"status":"done"}


      """
    for e in suffix.utf8.compactMap({ parser.feed($0) }) { try job.apply(e) }
    XCTAssertEqual(job.status, "done")
    XCTAssertEqual(job.events?.count, 1)
    XCTAssertEqual(job.events?.first?.status, "done")
    XCTAssertEqual(job.text, "Café costs")
    XCTAssertEqual(job.proposals.first?.id, "card")
    let error = "id: 1\nevent: error\ndata: {\"status\":\"error\",\"error\":\"Offline\"}\n\n"
    for e in error.utf8.compactMap({ parser.feed($0) }) { try job.apply(e) }
    XCTAssertEqual(job.error, "Offline")
  }
}

#if TALLY_DEMOS
  extension TallyTests {
    /// Exercise the production decoders directly against the seeded loopback API.
    @MainActor func testDemoWireContracts() async throws {
      let client = Client(server: Server("http://127.0.0.1:18099"))
      let ledger = try await client.get("bootstrap", Ledger.self)
      let account = try XCTUnwrap(ledger.accounts.first)
      XCTAssertEqual(account.bank, "Juniper Bank")
      let cards = try await client.get("cards", [String: CardFace].self)
      let face = try XCTUnwrap(cards[String(account.id)])
      let rows = try await client.get("checkin", [BankRow].self)
      let checking = rows.filter { $0.account_id == account.id }
      XCTAssertEqual(face.ledger_balance, ledger.current?.balance(account.id))
      XCTAssertNotNil(face.bank_current)
      XCTAssertNotNil(face.balance_at)
      XCTAssertEqual(face.unreviewed_count, checking.filter(\.reviewable).count)
      XCTAssertEqual(
        face.pending_total, checking.filter { $0.pending == true }.reduce(0) { $0 + $1.amount })
      let brand = try await client.get(
        "logo/color", Detail.Brand.self, query: ["account": String(account.id)])
      XCTAssertEqual(brand.color, face.color)
      XCTAssertNotNil(brand.wash)
      let highlights = try await client.get("insights/highlights", Highlights.self)
      XCTAssertFalse(highlights.recurring.isEmpty)
      let suggestions = try await client.get("cleanup", [Suggestion].self)
      XCTAssertTrue(suggestions.allSatisfy { !$0.ids.isEmpty })
    }
  }
#endif

extension TallyTests {
  func testCardDestinationCannotComeFromWalletOrder() {
    var ledger = Ledger()
    ledger.accounts = [
      Account(id: 1, name: "Investments", kind: "investment", start_balance: 0, active: true),
      Account(id: 2, name: "Checking", kind: "cash", start_balance: 0, active: true),
      Account(id: 3, name: "Savings", kind: "cash", start_balance: 0, active: true),
      Account(id: 4, name: "Card", kind: "card", start_balance: 0, active: true),
    ]
    ledger.categories = [Category(id: 1, name: "Credit Card Payment", type: "Transfer", active: true)]
    var payment = Entry(id: 5, date: "2026-01-01", what: "Payment", category_id: 1,
                        from_id: 2, to_id: 3, amount: 500)
    XCTAssertNotEqual(EntryRoute.defaults(flow: 2, ledger: ledger, recent: [payment]).to, 3)
    payment.to_id = 4
    let route = EntryRoute.defaults(flow: 2, ledger: ledger, recent: [payment])
    XCTAssertEqual(route.from, 2)
    XCTAssertEqual(route.to, 4)
    XCTAssertEqual(EntryRoute.defaults(flow: 1, ledger: ledger, recent: []).to, 2)
  }

  func testPartialSyncIsNotSuccess() throws {
    let body = #"{"synced":{"1":{"added":4},"2":{"error":"ITEM_LOGIN_REQUIRED"}}}"#
    let report = try JSONDecoder().decode(SyncResponse.self, from: Data(body.utf8))
    let issues = report.issues(items: [BankItem(id: 2, institution: "Demo", accounts: [])])
    XCTAssertEqual(issues, ["Demo: ITEM_LOGIN_REQUIRED"])
  }

  func testReadPreviousQueueWithoutReplayingIt() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "manifest.json")
    try Data(#"{"tally.outbox":"[]"}"#.utf8).write(to: file)
    XCTAssertEqual(try LegacyStorage.value("tally.outbox", in: dir), "[]")
    XCTAssertNil(try LegacyStorage.value("unknown", in: dir))
    try Data(#"{"tally.outbox":null}"#.utf8).write(to: file)
    XCTAssertThrowsError(try LegacyStorage.value("tally.outbox", in: dir))
  }
}
