import XCTest

@testable import Tally

final class PlanTests: XCTestCase {
  func testSubscriptionDefaultsRequireACategory() {
    func item(_ category: String?) -> Plan.Commitment {
      Plan.Commitment(id: "1", name: "Example", source: "Scheduled", freq: "monthly",
                      category: category, account: 1, previous: nil, amount: 100, annual: 1200)
    }
    XCTAssertTrue(item(" Subscriptions ").subscription)
    XCTAssertTrue(item("Membership").subscription)
    XCTAssertFalse(item("Rent").subscription)
    XCTAssertFalse(item(nil).subscription)
  }

  private func example(left: String = "-1") throws -> Plan {
    // Two included payments, one past due. The scheduled deposit is informational.
    try JSONDecoder().decode(Plan.self, from: Data("""
      {
        "today":"2026-12-18","start":"2026-11-01","end":"2027-12-19","month":"2026-12-01",
        "version":"v","payday":"2026-12-25","days":7,"reserve":500,"deductions":1501,
        "monthDays":14,"left":\(left),"available":2000,"pool":[1],"taken":[],"warnings":[],
        "payments":[],"cash":[],"suggestions":[{"name":"Pay","account":1,"date":"2026-12-19","amount":8000}],
        "bills":[
          {"id":"1","source":"Confirmed","name":"Late","date":"2026-12-17","freq":"once",
           "amount":501,"remaining":501,"edited":false,"included":true,"links":[],"candidates":[]},
          {"id":"2","source":"Confirmed","name":"Partial","date":"2026-12-20","freq":"once",
           "amount":2500,"remaining":1000,"edited":true,"included":true,"links":[42],"candidates":[]},
          {"id":"3","source":"Scheduled","name":"Card","date":"2026-12-22","freq":"monthly",
           "amount":200,"remaining":200,"edited":false,"included":false,"links":[],"candidates":[]}
        ],
        "categories":[
          {"id":1,"name":"Food","spent":1200,"standard":4000,"override":2000,"amount":2000},
          {"id":2,"name":"Gas","spent":300},
          {"id":3,"name":"Other","spent":-100,"standard":0,"amount":0}
        ]
      }
      """.utf8))
  }

  func testProjectedCashUsesRemainingAndStopsBeforePayday() throws {
    let plan = try example()
    XCTAssertNil(plan.projected(on: "2026-12-17"))
    XCTAssertEqual(plan.projected(on: "2026-12-18"), 1499)
    XCTAssertEqual(plan.projected(on: "2026-12-19"), 1499)
    XCTAssertEqual(plan.projected(on: "2026-12-20"), 499)
    XCTAssertEqual(plan.projected(on: "2026-12-24"), 499)
    XCTAssertNil(plan.projected(on: "2026-12-25"))
    XCTAssertNil(try example(left: "null").projected(on: "2026-12-20"))
    XCTAssertEqual(plan.dailyCash(-1), "−$0.01 / day")
  }

  func testScenarioIncludesRefundsAndNewlyLimitedSpending() throws {
    let plan = try example()
    XCTAssertEqual(plan.remaining(limits: [:]), 900)
    XCTAssertEqual(plan.remaining(limits: [1: 1800]), 700)
    XCTAssertEqual(plan.remaining(limits: [1: 1800, 2: 0]), 400)
    XCTAssertEqual(plan.pace(-1), -1)
    XCTAssertEqual(plan.pace(400), 28)
  }

  func testCashRequiresBothFreshTimestamps() {
    let now = Date.now.ISO8601Format()
    let old = Date.now.addingTimeInterval(-90_000).ISO8601Format()
    func cash(_ sync: String?, _ balance: String?, _ issue: String? = nil) -> Int? {
      Plan.Cash(id: 1, waiting: 0, name: "Checking", institution: nil, synced_at: sync,
                balance_at: balance, issue: issue, available: 123).freshAmount
    }
    XCTAssertEqual(cash(now, now), 123)
    XCTAssertNil(cash(old, now))
    XCTAssertNil(cash(now, old))
    XCTAssertNil(cash(now, nil))
    XCTAssertNil(cash(now, now, "Refresh"))
  }
}
