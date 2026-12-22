import XCTest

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
                        ("planningBudgets", "Budgets")] {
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
        app.buttons["Agenda"].tap()
      }
      app.buttons["Close"].firstMatch.tap()
      XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 5))
    }
  }
}
