import XCTest

extension TallyUITests {
  func testCardStudio() async throws {
    let host = "http://127.0.0.1:18099"
    guard let (data, _) = try? await URLSession.shared.data(from: URL(string: host + "/api/bootstrap")!),
      let ledger = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let accounts = ledger["accounts"] as? [[String: Any]],
      accounts.first?["bank"] as? String == "Juniper Bank"
    else { throw XCTSkip("Run the disposable demo ledger.") }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-tallyServer", host, "-biometric", "NO"]
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 18))
    capture("Home")
    app.buttons["Settings"].firstMatch.tap()
    app.buttons["personalize"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Personalize"].waitForExistence(timeout: 5))
    capture("Personalize")
    app.buttons["deckGallery"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Deck collections"].waitForExistence(timeout: 5))
    app.buttons["Pacific"].firstMatch.tap()
    capture("Collection")
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Apply to '")).firstMatch.tap()
    app.buttons["Apply collection"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Undo"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Undo"].firstMatch.tap()
    app.navigationBars["Deck collections"].buttons.firstMatch.tap()
    app.buttons["Customize Checking"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Card Studio"].waitForExistence(timeout: 5))
    app.buttons["Hologram"].firstMatch.tap()
    capture("Hologram")
    app.buttons["Stardust"].firstMatch.tap()
    capture("Stardust")
    app.buttons["Silk"].firstMatch.tap()
    capture("Art")
    app.buttons["Color"].firstMatch.tap()
    app.buttons["Plasma"].firstMatch.tap()
    capture("Palette")
    app.buttons["Light"].firstMatch.tap()
    capture("Light")
    app.buttons["Details"].firstMatch.tap()
    XCTAssertTrue(app.switches["Oversized emblem"].waitForExistence(timeout: 4))
    capture("Details")
    app.buttons["saveCardLook"].tap()
    XCTAssertTrue(app.navigationBars["Card Studio"].waitForNonExistence(timeout: 4))
    app.navigationBars["Personalize"].buttons.firstMatch.tap()
    app.buttons["Close"].firstMatch.tap()
    app.tabBars.buttons["Accounts"].tap()
    let card = app.buttons["wallet-1"].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    capture("Deck")
    card.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.22)).tap()
    app.buttons["cardStudio"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Silk"].firstMatch.isSelected)
    app.buttons["Remix"].tap()
    app.buttons["Cancel"].firstMatch.tap()
    app.buttons["cardStudio"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Silk"].firstMatch.isSelected)
    app.buttons["More"].firstMatch.tap()
    app.buttons["Restore original card"].firstMatch.tap()
    app.buttons["Restore original card"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Card Studio"].waitForNonExistence(timeout: 5))
  }
}
