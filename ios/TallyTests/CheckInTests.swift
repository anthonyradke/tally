import XCTest

@testable import Tally

final class CheckInTests: XCTestCase {
  func testScrollLockAndSwipeStops() {
    var scroll = CheckInDrag()
    scroll.update(CGSize(width: 4, height: -24))
    let diagonal = CGSize(width: -124, height: -31)
    scroll.update(diagonal)
    XCTAssertEqual(scroll.offset, 0)
    XCTAssertNil(scroll.release(diagonal, canSkip: true))

    var swipe = CheckInDrag()
    let short = CGSize(width: -42, height: 3)
    swipe.update(short)
    XCTAssertNil(swipe.release(diagonal, canSkip: true))
    swipe.update(diagonal)
    XCTAssertTrue(swipe.armed)
    XCTAssertLessThan(abs(swipe.offset), 88)
    XCTAssertEqual(swipe.release(diagonal, canSkip: true), .skip)
    XCTAssertEqual(swipe.release(diagonal, canSkip: false), .review)
    XCTAssertNil(swipe.release(short, canSkip: true))
    let right = CGSize(width: 107, height: -5)
    XCTAssertNil(swipe.release(right, canSkip: true))
    swipe.update(right)
    XCTAssertEqual(swipe.release(right, canSkip: true), .review)
    XCTAssertEqual(swipe.release(right, canSkip: false), .review)
    swipe.update(.zero)
    XCTAssertNil(swipe.release(right, canSkip: true))
  }

  func testUndoPrioritizesRestoredGroupWithoutReorderingNeighbors() throws {
    let groups = try JSONDecoder().decode([ReviewGroup].self, from: Data("""
      [{"group_key":"a","total_cents":1,"rows":[{"id":1,"date":"2026-03-11","raw":"A","amount":1}]},
       {"group_key":"b","total_cents":2,"rows":[{"id":2,"date":"2026-03-10","raw":"B","amount":2}]},
       {"group_key":"c","total_cents":3,"rows":[{"id":3,"date":"2026-03-09","raw":"C","amount":3}]},
       {"group_key":"d","total_cents":9,"rows":[{"id":4,"date":"2026-03-08","raw":"D","amount":4},
         {"id":5,"date":"2026-03-07","raw":"D","amount":5}]}]
      """.utf8))
    XCTAssertEqual(ReviewGroup.deal(groups, restoring: nil).map(\.id), ["a", "b", "c"])
    XCTAssertEqual(ReviewGroup.deal(groups, restoring: 5).map(\.id), ["d", "a", "b"])
    XCTAssertEqual(ReviewGroup.deal(groups, restoring: 99).map(\.id), ["a", "b", "c"])
  }

  func testImportBranchesKeepTransferLegsAndBankSigns() throws {
    let data = try JSONDecoder().decode(ImportSnapshot.self, from: Data("""
      {"matched":[{"id":1,"date":"2026-01-02","raw":"CARD","amount":-450,"txn_id":11}],
       "auto":[{"id":2,"date":"2026-01-01","raw":"CASH","amount":450,"txn_id":11}],
       "skipped":[],"added":[],
       "waiting":[{"id":3,"date":"2026-01-04","raw":"CAFE","amount":1200,"version":"v1"}]}
      """.utf8))
    XCTAssertEqual(data[.imported].map(\.id), [3, 1, 2])
    XCTAssertEqual(data[.imported].map(\.branch), [.waiting, .matched, .auto])
    XCTAssertEqual(data[.matched].first?.row.amount, -450)
    XCTAssertEqual(data[.auto].first?.row.txn_id, 11)
    XCTAssertEqual(data[.waiting].first?.row.version, "v1")
    XCTAssertThrowsError(try JSONDecoder().decode(ImportSnapshot.self, from: Data("{}".utf8)))
  }
}
