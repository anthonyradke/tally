#if TALLY_DEMOS
  import XCTest

  // Only for a disposable, locally seeded ledger. These flows write demo data.
  @MainActor final class TallyDemos: XCTestCase {
    let app = XCUIApplication()
    func start() async throws {
      continueAfterFailure = false
      let host = "http://127.0.0.1:18099"
      let (data, _) = try await URLSession.shared.data(from: URL(string: host + "/api/bootstrap")!)
      let ledger = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      let accounts = ledger?["accounts"] as? [[String: Any]]
      guard accounts?.first?["bank"] as? String == "Juniper Bank",
        accounts?.first?["start_balance"] as? Int == 324000
      else { return XCTFail("Use a disposable ledger from scripts/seed_demo.py.") }
      app.launchArguments = ["-tallyServer", host, "-biometric", "NO"]
      app.launch()
      XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 10))
    }
    func point(_ x: Double, _ y: Double) -> XCUICoordinate {
      app.coordinate(withNormalizedOffset: CGVector(dx: x / 402, dy: y / 874))
    }
    func testHeroWallet() async throws {
      try await start()
      try await Task.sleep(for: .seconds(1))
      for title in ["Day", "Week", "Year", "Month"] {
        app.buttons[title].tap()
        try await Task.sleep(for: .milliseconds(200))
      }
      app.buttons["Previous"].firstMatch.tap()
      app.buttons["Next"].firstMatch.tap()
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Watch '")).firstMatch.tap()
      try await Task.sleep(for: .milliseconds(850))
      app.buttons["Close"].firstMatch.tap()
      app.tabBars.buttons["Accounts"].tap()
      point(146, 504).press(
        forDuration: 0.07, thenDragTo: point(150, 662), withVelocity: .init(590),
        thenHoldForDuration: 0.08)
      try await Task.sleep(for: .milliseconds(400))
      app.buttons["wallet-1"].firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.24, dy: 0.21))
        .tap()
      XCTAssertTrue(app.navigationBars["Checking"].waitForExistence(timeout: 3))
      try await Task.sleep(for: .milliseconds(700))
    }
    func testKineticFlows() async throws {
      try await start()
      app.tabBars.buttons["Activity"].tap()
      app.buttons["Search"].firstMatch.tap()
      app.buttons["Cancel"].firstMatch.tap()
      let entry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'ledger-entry-'"))
        .firstMatch
      XCTAssertTrue(entry.exists)
      entry.swipeLeft(velocity: .fast)
      if app.buttons["Delete"].firstMatch.exists { app.buttons["Delete"].firstMatch.tap() }
      app.buttons["Undo"].firstMatch.tap()
      app.tabBars.buttons["Summary"].tap()
      app.buttons["checkIn"].firstMatch.tap()
      point(69, 370).press(
        forDuration: 0.06, thenDragTo: point(325, 366), withVelocity: .init(660),
        thenHoldForDuration: 0.05)
      try await Task.sleep(for: .milliseconds(510))
      app.buttons["Close"].firstMatch.tap()
      app.buttons["newEntry"].firstMatch.tap()
      for key in ["1", "2", ".", "5", "0"] { app.buttons[key].tap() }
      app.buttons["Add Transaction"].firstMatch.tap()
      try await Task.sleep(for: .milliseconds(630))
      app.buttons["Settings"].firstMatch.tap()
      app.buttons["Light"].firstMatch.tap()
      try await Task.sleep(for: .milliseconds(640))
      app.buttons["Dark"].firstMatch.tap()
      try await Task.sleep(for: .milliseconds(800))
    }
  }
#endif
