import XCTest
@testable import Tally

final class StudioTests: XCTestCase {
  @MainActor func testLooksAreLocalToAccountAndServer() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let space = UUID()
    let book = CardBook(space: space, defaults: defaults)
    var draft = CardLook()
    draft.art = .silk
    draft.balance = false
    draft.mask = false
    book.set(draft, for: 7)
    XCTAssertEqual(CardBook(space: space, defaults: defaults).looks[7], draft)
    XCTAssertNil(book.looks[8])
    XCTAssertNil(CardBook(space: UUID(), defaults: defaults).looks[7])
    book.set(nil, for: 7)
    XCTAssertTrue(CardBook(space: space, defaults: defaults).looks.isEmpty)
  }

  func testReviewProgressHandlesNewImportsAndUndo() {
    var counts = ReviewCounts()
    counts.refresh([1, 2, 3])
    counts.refresh([2, 3, 4])
    XCTAssertEqual(counts.done, 1)
    XCTAssertEqual(counts.seen.count, 4)
    counts.refresh([1, 2, 3, 4])
    XCTAssertEqual(counts.done, 0)
  }

  func testCollectionsPreserveVisibilityAndOtherCards() {
    var hidden = CardLook()
    hidden.mask = false
    hidden.balance = false
    hidden.tilt = false
    for collection in DeckCollection.allCases {
      let result = collection.applying(to: [1, 2], over: [1: hidden, 3: hidden])
      XCTAssertEqual(result[1]?.balance, false)
      XCTAssertEqual(result[1]?.mask, false)
      XCTAssertEqual(result[1]?.tilt, false)
      XCTAssertEqual(result[2], collection.design(1))
      XCTAssertEqual(result[3], hidden)
    }
  }

  func testRemixPreservesCardDetails() {
    var look = CardLook()
    look.balance = false
    look.mask = false
    look.tilt = false
    look.glyph = "bolt.fill"
    for _ in 0..<50 {
      let old = look
      look.remix()
      XCTAssertNotEqual(look.art, old.art)
      XCTAssertFalse(look.balance || look.mask || look.tilt)
      XCTAssertEqual(look.glyph, "bolt.fill")
      XCTAssertTrue((0...360).contains(look.end))
    }
  }
}
