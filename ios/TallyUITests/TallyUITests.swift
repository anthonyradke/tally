import XCTest

extension TallyUITests {
  func testQuickActionsAndReceipts() async throws {
    let url = URL(string: "http://127.0.0.1:18099/api/bootstrap")!
    guard let (_, response) = try? await URLSession.shared.data(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { throw XCTSkip("Run the disposable demo ledger.") }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-tallyServer", "http://127.0.0.1:18099"]
    app.launch()
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 18))
    for title in ["Income", "Transfer", "Scan Receipt"] {
      app.buttons["newEntry"].firstMatch.press(forDuration: 0.7)
      let option = app.buttons[title].firstMatch
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      option.tap()
      if title == "Scan Receipt" {
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
      } else {
        XCTAssertTrue(app.buttons["Add Transaction"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[title].firstMatch.isSelected)
      }
      app.buttons["Close"].firstMatch.tap()
    }
    app.tabBars.buttons["Activity"].tap()
    app.buttons["receipt-gallery"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Receipts"].waitForExistence(timeout: 5))
  }

  func testMotionNavigation() async throws {
    let host = "http://127.0.0.1:18099"
    guard let (data, _) = try? await URLSession.shared.data(from: URL(string: host + "/api/bootstrap")!),
      let ledger = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let accounts = ledger["accounts"] as? [[String: Any]],
      accounts.first?["bank"] as? String == "Juniper Bank"
    else { throw XCTSkip("Run the disposable demo ledger.") }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-tallyServer", host]
    app.launch()
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 18))
    app.buttons["newEntry"].firstMatch.tap()
    app.buttons["Transfer"].firstMatch.tap()
    for key in ["1","2",".","5","0"] { app.buttons[key].tap() }
    let dial = app.descendants(matching: .any)["transferDial"].firstMatch
    XCTAssertTrue(dial.waitForExistence(timeout: 4))
    let original = dial.value as? String
    XCTAssertEqual(original, "$12.50")
    let start = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
    start.press(forDuration: 0.12, thenDragTo: start.withOffset(CGVector(dx: -92, dy: 0)),
      withVelocity: .init(135), thenHoldForDuration: 0.2)
    let changed = try XCTUnwrap(dial.value as? String)
    XCTAssertNotEqual(changed, original)
    XCTAssertTrue(changed.hasSuffix(".50"))
    app.buttons["Expense"].firstMatch.tap()
    if !app.staticTexts["$12.50"].exists { app.buttons["1"].tap() }
    let add = app.buttons["Add Transaction"].firstMatch
    let point = add.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    point.press(forDuration: 0.42, thenDragTo: point.withOffset(CGVector(dx: 0, dy: -36)),
      withVelocity: .init(130), thenHoldForDuration: 0.25)
    try await Task.sleep(for: .milliseconds(900))
    XCTAssertTrue(add.isHittable)
    app.buttons["Close"].firstMatch.tap()
    app.buttons["Ask"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Ask"].waitForExistence(timeout: 6))
    let (status, _) = try await URLSession.shared.data(from: URL(string: host + "/api/assistant/status")!)
    if (try JSONSerialization.jsonObject(with: status) as? [String: Any])?["ready"] as? Bool == true {
      XCTAssertTrue(app.buttons["Dictate question"].waitForExistence(timeout: 6))
    }
    app.buttons["Close"].firstMatch.tap()
    app.buttons["Settings"].firstMatch.tap()
    app.swipeUp()
    app.buttons["Preview Onboarding"].firstMatch.tap()
    app.buttons["Continue"].tap()
    app.buttons.matching(NSPredicate(format: "label CONTAINS 'Manual Tracking'")).firstMatch.tap()
    app.buttons["Liquid Glass"].firstMatch.tap()
    try await Task.sleep(for: .seconds(1))
    app.buttons["Continue"].tap()
    let finish = app.buttons["Preview Finish"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    finish.press(forDuration: 0.45, thenDragTo: finish.withOffset(CGVector(dx: 0, dy: -120)),
      withVelocity: .init(120), thenHoldForDuration: 0.45)
    XCTAssertTrue(app.buttons["Open Tally"].waitForExistence(timeout: 5))
  }
}

@MainActor final class TallyUITests: XCTestCase {
  func testDemoNavigation() async throws {
    let host = "http://127.0.0.1:18099"
    let request = URLRequest(url: URL(string: host + "/api/bootstrap")!, timeoutInterval: 2)
    guard let (_, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200
    else {
      throw XCTSkip("Run the throwaway demo API for navigation tests.")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-tallyServer", host]
    app.launch()
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 18))
    let base = app.buttons["Month"].frame.midY
    for period in ["Week", "Day", "Year", "Month"] {
      app.buttons[period].tap()
      XCTAssertEqual(app.buttons[period].frame.midY, base, accuracy: 1)
    }
    for tab in ["Activity", "Insights", "Accounts", "Summary"] {
      let button = app.tabBars.buttons[tab]
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      button.tap()
      XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 5))
      if tab == "Accounts" {
        let card = app.buttons["wallet-1"].firstMatch
        XCTAssertTrue(card.exists)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.22)).tap()
        XCTAssertTrue(app.navigationBars["Checking"].waitForExistence(timeout: 4))
        app.navigationBars["Checking"].buttons.firstMatch.tap()
      }
    }
    app.buttons["newEntry"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Add Transaction"].waitForExistence(timeout: 4))
    app.buttons["1"].tap()
    app.buttons["2"].tap()
    app.buttons["."].tap()
    app.buttons["5"].tap()
    app.buttons["0"].tap()
    XCTAssertTrue(app.staticTexts["$12.50"].exists)
    app.textFields["Merchant or name"].tap()
    app.textFields["Merchant or name"].typeText("Demo")
    XCTAssertTrue(app.buttons["Add Transaction"].isHittable)
    app.buttons["entryKeyboardDone"].tap()
    app.textFields["Note"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Add Transaction"].isHittable)
    app.buttons["entryKeyboardDone"].tap()
    app.buttons["Close"].firstMatch.tap()
    for name in ["Settings", "Ask"] {
      app.buttons[name].firstMatch.tap()
      XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
      if name == "Settings" {
        let rules = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rules & Memory'")).firstMatch
        XCTAssertTrue(rules.waitForExistence(timeout: 5))
        rules.tap()
        XCTAssertTrue(app.navigationBars["Rules Studio"].waitForExistence(timeout: 5))
        app.navigationBars["Rules Studio"].buttons.firstMatch.tap()
        app.swipeUp()
        app.buttons["Preview Onboarding"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Connect your banks"].waitForExistence(timeout: 5))
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
      }
      app.buttons["Close"].firstMatch.tap()
    }
  }
}

extension TallyUITests {
  func testPlanningNavigation() async throws {
    let host = "http://127.0.0.1:18099"
    let request = URLRequest(url: URL(string: host + "/api/bootstrap")!, timeoutInterval: 2)
    guard let (_, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw XCTSkip("Run the throwaway demo API for planning tests.")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-tallyServer", host]
    app.launch()
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 18))
    func capture(_ name: String) {
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = name
      image.lifetime = .keepAlways
      add(image)
    }
    capture("Summary")
    for (id, title) in [("planningBills", "Bills"), ("planningCash", "Before payday"),
                        ("planningBudgets", "Budgets"), ("planningGoals", "Savings goals")] {
      let control = app.buttons[id]
      XCTAssertTrue(control.waitForExistence(timeout: 8))
      // Let XCTest reveal each target, including rows above the current viewport.
      control.tap()
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 6))
      capture(title)
      if title == "Bills" {
        app.buttons["Calendar"].tap()
        XCTAssertTrue(app.buttons["Calendar"].isSelected)
        capture("Calendar")
        app.buttons["Cycle"].tap()
        XCTAssertTrue(app.staticTexts["Between paydays"].waitForExistence(timeout: 4))
        capture("Cycle")
        app.buttons["Agenda"].tap()
        app.buttons["recurringPayments"].tap()
        app.buttons["planningAudit"].tap()
        let audit = app.navigationBars["Subscription audit"]
        XCTAssertTrue(audit.waitForExistence(timeout: 5))
        capture("Audit")
        audit.buttons.firstMatch.tap()
        app.navigationBars["Recurring payments"].buttons.firstMatch.tap()
      } else if title == "Budgets" {
        app.buttons["planningScenarios"].tap()
        let scenarios = app.navigationBars["Compare scenarios"]
        XCTAssertTrue(scenarios.waitForExistence(timeout: 5))
        capture("Scenarios")
        scenarios.buttons.firstMatch.tap()
      }
      app.buttons["Close"].firstMatch.tap()
      XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 5))
    }
  }
}
