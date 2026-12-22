import XCTest

@testable import Tally

final class WalletTests: XCTestCase {
  func testDragCatchesTheNearestSlotWithoutMovingOtherRows() {
    let start = WalletDrag(source: 1, translation: 39)
    XCTAssertEqual(start.destination(count: 5, step: 80), 1)
    XCTAssertLessThan(start.shift(1, count: 5, step: 80), 39)
    let down = WalletDrag(source: 1, translation: 121)
    XCTAssertEqual(down.destination(count: 5, step: 80), 3)
    XCTAssertEqual(down.shift(0, count: 5, step: 80), 0)
    XCTAssertEqual(down.shift(2, count: 5, step: 80), -80)
    XCTAssertEqual(down.shift(3, count: 5, step: 80), -80)
    XCTAssertEqual(down.shift(4, count: 5, step: 80), 0)
    let up = WalletDrag(source: 3, translation: -160)
    XCTAssertEqual(up.destination(count: 5, step: 80), 1)
    XCTAssertEqual(up.shift(1, count: 5, step: 80), 80)
    XCTAssertEqual(up.shift(3, count: 5, step: 80), -160)
  }

  func testReorderClampsBothEnds() {
    for source in 0..<5 {
      let first = WalletDrag(source: source, translation: -1_000)
      let last = WalletDrag(source: source, translation: 1_000)
      XCTAssertEqual(first.destination(count: 5, step: 80), 0)
      XCTAssertEqual(last.destination(count: 5, step: 80), 4)
      XCTAssertGreaterThan(first.shift(source, count: 5, step: 80), -CGFloat(source) * 80 - 40)
      XCTAssertLessThan(last.shift(source, count: 5, step: 80), CGFloat(4 - source) * 80 + 40)
    }
  }

  func testReorderTracksTheSlotUnderAStationaryFingerWhileScrolling() {
    let drag = WalletDrag(source: 1, translation: 80, startOffset: 200)
    XCTAssertEqual(drag.adjusted(for: 200).destination(count: 8, step: 80), 2)
    XCTAssertEqual(drag.adjusted(for: 360).destination(count: 8, step: 80), 4)
    XCTAssertEqual(drag.adjusted(for: 120).destination(count: 8, step: 80), 1)
  }

  func testFinishDecodesOldCacheAndNewFaces() throws {
    func read(_ json: String) throws -> WalletFinish {
      WalletFinish(try JSONDecoder().decode(CardFace.self, from: Data(json.utf8)))
    }
    XCTAssertEqual(try read("{}"), .brushed)
    XCTAssertEqual(try read(#"{"glass":true}"#), .glass)
    XCTAssertEqual(try read(#"{"glass":false,"finish":"Foil"}"#), .foil)
    XCTAssertEqual(try read(#"{"finish":"Liquid Gold"}"#), .gold)
    XCTAssertEqual(try read(#"{"glass":false,"finish":"Unknown"}"#), .brushed)
  }
}
