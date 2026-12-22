import XCTest

@testable import Tally

final class InsightTests: XCTestCase {
  private var ledger: Ledger {
    var ledger = Ledger()
    ledger.start = "2024-02-28"
    ledger.today = "2024-03-02"
    ledger.categories = [
      Category(id: 1, name: "Food", type: "Spending", active: false),
      Category(id: 2, name: "Salary", type: "Money in", active: true),
      Category(id: 3, name: "Move", type: "Transfer", active: true),
    ]
    ledger.daily = ["2024-02-28": ["1": 150, "2": 900, "3": 300],
                    "2024-02-29": ["1": -41], "2024-03-02": ["1": 0]]
    ledger.daily_refunds = ["2024-02-28": ["1": 51], "2024-02-29": ["1": 41], "2024-03-02": ["1": 80]]
    return ledger
  }

  func testPulsePreservesSameDayCreditsAndInactiveCategories() {
    let days = InsightDay.window(ending: ledger.today.day, in: ledger)
    XCTAssertEqual(days.map(\.spending), [150, -41, 0, 0])
    XCTAssertEqual(days.map(\.refunds), [51, 41, 0, 80])
    XCTAssertEqual(days.map(\.income), [900, 0, 0, 0])
    XCTAssertEqual(days.map { $0.net(0) + $0.credits(0) }, [201, 0, 0, 80])
    var legacy = ledger
    legacy.daily_refunds = nil
    XCTAssertEqual(InsightDay.window(ending: ledger.today.day, in: legacy).map(\.refunds), [0, 41, 0, 0])
  }

  func testRangeIsInclusiveClampsAndCanSelectOneDay() {
    let days = InsightDay.window(ending: ledger.today.day, in: ledger)
    var selection = InsightSelection(first: 0, last: 3)
    let summary = selection.summary(days)
    XCTAssertEqual(summary.range, "2024-02-28"..."2024-03-02")
    XCTAssertEqual(summary.income - summary.spending, 791)
    selection.move(start: false, to: 1, count: days.count)
    selection.move(start: true, to: 6, count: days.count)
    XCTAssertEqual(selection.summary(days).spending, -41)
    selection.move(start: false, to: -5, count: days.count)
    XCTAssertEqual(selection.summary(days).range, "2024-02-29"..."2024-02-29")
    selection.move(start: true, to: -1, count: days.count)
    selection.move(start: false, to: 20, count: days.count)
    XCTAssertEqual(selection.summary(days).range, summary.range)
  }

  func testMatchingRowsExcludeTransfersAndOutsideDates() {
    let rows = [1, 2, 3, 1].enumerated().map { i, category in
      Entry(id: i, date: i == 3 ? "2024-03-01" : "2024-02-29", what: "Sample", category_id: category, amount: 123)
    }
    let range = "2024-02-28"..."2024-02-29"
    XCTAssertEqual(InsightSelection.matches(rows, in: ledger, range: range, flow: nil).map(\.id), [0, 1])
    XCTAssertEqual(InsightSelection.matches(rows, in: ledger, range: range, flow: 1).map(\.id), [1])
  }

  func testCalendarHasHollowDaysZeroDaysAndPartialWeeks() {
    let grid = InsightCalendar("2024-02-29".day, ledger: ledger)
    XCTAssertEqual(grid.days.count, 366)
    XCTAssertNil(grid.total(0))
    XCTAssertFalse(grid.days[57].tracked)
    XCTAssertEqual(grid.days[59].id, "2024-02-29")
    XCTAssertTrue(grid.days[60].tracked)
    XCTAssertFalse(grid.days[62].tracked)
    XCTAssertEqual(grid.total(grid.week(59))?.dates, "2024-02-28"..."2024-03-02")
    XCTAssertEqual(grid.total(grid.week(59))?.cents, 109)
    let sunday = InsightCalendar("2023-01-01".day, ledger: ledger)
    XCTAssertNil(sunday.index(week: 0, weekday: 5))
    XCTAssertEqual(sunday.index(week: 0, weekday: 6), 0)
    XCTAssertEqual(sunday.index(week: 52, weekday: 6), 364)
  }

  @MainActor func testQuestionsCarryCategoryAndBothDateWindows() {
    let prompts = InsightQuestions(range: "2024-02-29"..."2024-03-01", flow: 0, category: "Food").prompts
    XCTAssertEqual(Set(prompts).count, 3)
    XCTAssertTrue(prompts.allSatisfy { $0.contains("Food") && $0.contains("2024-02-29") && $0.contains("2024-03-01") })
    XCTAssertTrue(prompts[1].contains("2024-02-27 through 2024-02-28"))
  }

  func testBankLegsMustAlsoMatchLedger() {
    let entry = Entry(id: 201, date: "2024-02-29", what: "Move", category_id: 3, amount: 400)
    let sent = InsightTransfer.Posting(date: "2024-02-29", amount: 400)
    let credit = InsightTransfer.Posting(date: "2024-03-01", amount: 399)
    XCTAssertTrue(InsightTransfer(entry: entry, sent: [sent], received: [sent]).matched)
    XCTAssertFalse(InsightTransfer(entry: entry, sent: [credit], received: [credit]).matched)
    XCTAssertTrue(InsightTransfer(entry: entry, sent: [sent], received: [credit]).status.contains("$0.01"))
    XCTAssertTrue(InsightTransfer(entry: entry, sent: [], received: [credit]).status.contains("$3.99"))
    XCTAssertFalse(InsightTransfer(entry: entry, sent: [], received: []).matched)
  }
}
