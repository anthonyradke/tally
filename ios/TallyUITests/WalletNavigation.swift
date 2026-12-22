import XCTest

extension TallyUITests {
  func testWalletPagingAndVerticalScroll() async throws {
    let host = "http://127.0.0.1:18099"
    let request = URLRequest(url: URL(string: host + "/api/bootstrap")!, timeoutInterval: 2)
    guard let (data, _) = try? await URLSession.shared.data(for: request),
      let ledger = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let accounts = ledger["accounts"] as? [[String: Any]],
      accounts.first?["bank"] as? String == "Juniper Bank",
      accounts.prefix(3).compactMap({ $0["name"] as? String }) == ["Checking", "High-yield savings", "Credit card"]
    else { throw XCTSkip("Run the disposable demo ledger.") }

    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-tallyServer", host, "-biometric", "NO"]
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Accounts"].waitForExistence(timeout: 18))
    app.tabBars.buttons["Accounts"].tap()
    let deck = app.buttons["wallet-1"].firstMatch
    XCTAssertTrue(deck.waitForExistence(timeout: 5))
    let origin = deck.frame.minY
    deck.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()

    let plot = app.descendants(matching: .any)["wallet-plot-1"].firstMatch
    XCTAssertTrue(plot.waitForExistence(timeout: 5))
    plot.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)).tap()
    XCTAssertTrue(app.buttons["Current"].waitForExistence(timeout: 4))
    let month = app.staticTexts["wallet-month-1"].firstMatch.label
    app.buttons["wallet-tab-2"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["High-yield savings"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["wallet-month-2"].firstMatch.label, month)
    app.buttons["wallet-tab-3"].firstMatch.tap()
    let card = app.buttons["wallet-flip-3"].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["wallet-month-3"].firstMatch.label, month)
    card.tap()
    XCTAssertTrue(card.label.localizedCaseInsensitiveContains("Manual statement"))
    card.tap()

    let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
    let before = card.frame.minY
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 1, dy: -125)),
                withVelocity: .init(180), thenHoldForDuration: 0.2)
    XCTAssertTrue(!card.isHittable || card.frame.minY < before - 45)
    app.navigationBars["Credit card"].buttons.firstMatch.tap()
    XCTAssertTrue(deck.waitForExistence(timeout: 5))
    XCTAssertEqual(deck.frame.minY, origin, accuracy: 3)
  }
}
