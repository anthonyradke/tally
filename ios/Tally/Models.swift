import Foundation

struct Account: Identifiable, Codable, Hashable {
  let id: Int
  var name, kind: String
  var bank, color: String?
  var start_balance: Int
  var active: Bool
  var debt: Bool { kind == "card" || kind == "loan" }
  func display(_ value: Int) -> String {
    kind == "card" && value < 0 ? "\(money(-value)) credit" : money(value)
  }
}

struct Category: Identifiable, Codable, Hashable {
  let id: Int
  var name, type: String
  var active: Bool
  var budget: Int?
  var flow: Int { type == "Spending" ? 0 : type == "Money in" ? 1 : 2 }
}

struct Entry: Identifiable, Codable, Hashable {
  var id: Int
  var date, what: String
  var category_id: Int
  var from_id, to_id: Int?
  var amount: Int
  var note = ""
  var tags: [String] = []
  var split_group, receipt: String?
  var recurring_id: Int?
  var revision: String?

  var body: [String: Any] {
    [
      "id": id, "date": date, "what": what, "category_id": category_id,
      "from_id": from_id as Any, "to_id": to_id as Any, "amount": Decimal(amount) / 100,
      "note": note, "tags": tags, "receipt": receipt as Any, "recurring_id": recurring_id as Any,
      "split_group": split_group as Any,
    ]
  }
  func changes(to new: Entry, for ids: [Int]) -> [String: Any] {
    var fields: [String: Any] = ["ids": ids]
    if what != new.what { fields["what"] = new.what }
    if category_id != new.category_id { fields["category_id"] = new.category_id }
    return fields
  }
  func signed(for account: Account) -> Int {
    (from_id == account.id ? -amount : amount) * (account.debt ? -1 : 1)
  }
}
struct Queued: Codable, Identifiable, Equatable {
  var id = UUID()
  var entry: Entry
  var error: String?
  var body: [String: Any] {
    var result = entry.body
    result.removeValue(forKey: "id")
    result["client_id"] = id.uuidString
    return result
  }
}
struct Page: Codable {
  var items: [Entry]
  var total: Int
}
struct Month: Codable, Identifiable {
  var month: String
  var money_in, spent, left_over, cash, invested, cards, loans, net_worth: Int
  var by_category, balances: [String: Int]
  var id: String { month }
  func balance(_ id: Int) -> Int { balances[String(id)] ?? 0 }
}
struct Ledger: Codable {
  var bank_enabled: Bool?
  var today = Date.now.key
  var start = Date.now.key
  var accounts: [Account] = []
  var categories: [Category] = []
  var months: [Month] = []
  var daily: [String: [String: Int]]?
  var daily_refunds: [String: [String: Int]]?
  var budgets: [PlanBudget]?
  var recurring: [PlanSchedule]?
  var past: [Month] { months.filter { $0.month <= today } }
  var current: Month? { past.last }
  func category(_ id: Int?) -> Category? { categories.first { $0.id == id } }
  func account(_ id: Int?) -> Account? { accounts.first { $0.id == id } }
  func breakdown(_ range: ClosedRange<String>, flow: Int) -> [Share] {
    var sums: [String: Int] = [:]
    for (day, values) in daily ?? [:] where range.contains(day) {
      for (k, v) in values { sums[k, default: 0] += v }
    }
    return categories.filter { $0.flow == flow }.map {
      Share(category: $0, value: sums[String($0.id)] ?? 0)
    }
    .filter { $0.value != 0 }.sorted { $0.value > $1.value }
  }
  func values(_ days: [Date], flow: Int = 0) -> [Int] {
    let keys = Set(categories.filter { $0.flow == flow }.map { String($0.id) })
    return days.map { day in
      (daily?[day.key] ?? [:]).reduce(0) { $0 + (keys.contains($1.key) ? $1.value : 0) }
    }
  }
  func trends(_ months: [Month], flow: Int, category: Int? = nil) -> [Int] {
    months.map { m in
      if let category { return m.by_category[String(category)] ?? 0 }
      return flow == 0 ? m.spent : m.money_in
    }
  }
}
struct Share: Identifiable {
  let category: Category
  var value: Int
  var id: Int { category.id }
}
struct CardFace: Codable {
  var finish: String?
  var art, mask, institution, color, subtype, balance_at: String?
  var glass: Bool?
  var bank_current, pending_total, unreviewed_count, unreviewed_total, ledger_balance: Int?
}
struct Cache: Codable {
  var ledger = Ledger()
  var entries: [Entry] = []
  var faces: [String: CardFace] = [:]
}
struct Similar: Decodable {
  let ids: [Int]
  let count: Int
}
struct BankRow: Decodable, Identifiable {
  struct Guess: Decodable {
    struct Question: Decodable { let kind, reason, question: String }
    var what, why: String
    var suggest: String?
    var category_id, from_id, to_id, pair_id: Int?
    var amount: Int
    var unclear: Question?
  }
  var id, amount: Int
  var date, raw: String
  var account_id, category_id, from_id, to_id, txn_id: Int?
  var merchant, what, type: String?
  var mask, institution, version: String?
  var eligible, opening: Bool?
  var pending: Bool?
  var guess: Guess?
  var reviewable: Bool { pending != true && guess != nil }
  var same: Similar?
  var name: String { what ?? guess?.suggest ?? guess?.what ?? merchant ?? raw }
}
struct BankAccount: Decodable, Identifiable {
  let id: Int
  let name: String
  var mask, kind, suggested, institution: String?
  var tally_account_id, current, rows: Int?
  var include: Bool?
  var kinds: [String]?
  var since: String?
  var projected_balance, opening_count, reversals: Int?
}
struct BankItem: Decodable, Identifiable {
  let id: Int
  var institution, error, brand, synced_at: String?
  let accounts: [BankAccount]
}
struct Banks: Decodable {
  var items: [BankItem] = []
  var ask: [BankAccount]?
  var waiting: Int?
  var needed, linking: Bool?
  var reserved_names: [String]?
}

func money(_ cents: Int, plus: Bool = false) -> String {
  let n = cents.magnitude
  let unit = (n / 100).formatted(.number.locale(Locale(identifier: "en_US")))
  return (cents < 0 ? "−" : plus && cents > 0 ? "+" : "") + "$" + unit
    + String(format: ".%02d", Int(n % 100))
}
func parseCents(_ input: String) -> Int? {
  let s = input.filter { !"$, ".contains($0) }.replacingOccurrences(of: "−", with: "-")
  guard s.wholeMatch(of: /-?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)/) != nil,
    var n = Decimal(string: s, locale: Locale(identifier: "en_US")), abs(n) < 1_000_000_000_000
  else { return nil }
  n *= 100
  var rounded = Decimal()
  NSDecimalRound(&rounded, &n, 0, .plain)
  return NSDecimalNumber(decimal: rounded).intValue
}

extension Date {
  static var gregorian: Calendar { Calendar(identifier: .gregorian) }
  var key: String {
    let c = Self.gregorian.dateComponents([.year, .month, .day], from: self)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }
  func adding(_ unit: Calendar.Component, _ n: Int) -> Date {
    Self.gregorian.date(byAdding: unit, value: n, to: self) ?? self
  }
  func label(_ pattern: String) -> String {
    let cache = Thread.current.threadDictionary
    let key = "Tally.Date." + pattern
    if let formatter = cache[key] as? DateFormatter { return formatter.string(from: self) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = pattern
    cache[key] = f
    return f.string(from: self)
  }
}
extension String {
  var day: Date {
    let parts = split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return .now }
    return Date.gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
      ?? .now
  }
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
enum Period: Int, CaseIterable {
  case day, week, month, year
  var unit: Calendar.Component { [.day, .weekOfYear, .month, .year][rawValue] }
  func start(_ anchor: Date) -> Date {
    var calendar = Date.gregorian
    calendar.firstWeekday = 2
    return calendar.dateInterval(of: unit, for: anchor)!.start
  }
  func days(_ anchor: Date, through end: Date? = nil) -> [Date] {
    let first = start(anchor)
    let after = first.adding(unit, 1)
    let last = min(end ?? after, after.adding(.day, -1))
    let count = Date.gregorian.dateComponents([.day], from: first, to: last).day! + 1
    return (0..<max(0, count)).map { first.adding(.day, $0) }
  }
  func title(_ date: Date) -> String {
    let d = start(date)
    switch self {
    case .day: return d.label("EEE, MMM d")
    case .week: return d.label("MMM d") + " – " + d.adding(.day, 6).label("MMM d")
    case .month: return d.label("MMMM yyyy")
    case .year: return d.label("yyyy")
    }
  }
}
extension Array where Element == Int {
  var cumulative: [Int] {
    var sum = 0
    return map {
      sum += $0
      return sum
    }
  }
  var mean: Int { isEmpty ? 0 : Int((Double(reduce(0, +)) / Double(count)).rounded()) }
}
