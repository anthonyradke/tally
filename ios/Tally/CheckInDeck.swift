import SwiftUI

extension ReviewGroup {
  static func deal(_ groups: [Self], restoring rowID: Int?) -> [Self] {
    var deck = groups.filter { !$0.rows.isEmpty }
    if let rowID, let index = deck.firstIndex(where: { $0.rows.contains { $0.id == rowID } }) {
      let restored = deck.remove(at: index)
      deck.insert(restored, at: 0)
    }
    return Array(deck.prefix(3))
  }
}

struct CheckInPeek: View {
  @Environment(Store.self) private var store
  let group: ReviewGroup
  let depth: Int

  var body: some View {
    if let row = group.rows.first {
      let category = store.ledger.category(group.suggested_category_id ?? row.guess?.category_id)
      let tint = category?.pigment.color ?? .ocean
      let name = group.suggested_what ?? row.name
      HStack(spacing: 9) {
        Logo(name: name, category: category, size: 26)
        Text(name).lineLimit(1)
        if group.rows.count > 1 {
          Text("×\(group.rows.count)").foregroundStyle(Color.muted)
        }
        Spacer(minLength: 0)
        Amount(value: row.amount > 0 ? -group.total_cents : group.total_cents, size: 15, plus: true)
      }
      .font(.subheadline.weight(.semibold)).padding(.horizontal, 18)
      .padding(.bottom, 12).padding(.top, 46)
      .background {
        RoundedRectangle(cornerRadius: 25).fill(Color.surface)
          .overlay(RoundedRectangle(cornerRadius: 25).fill(tint.opacity(depth == 1 ? 0.10 : 0.05)))
          .shadow(color: .black.opacity(0.11), radius: 8, y: 5)
      }
      .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(Color.hairline))
      .padding(.horizontal, CGFloat(depth) * 11)
      .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

struct CheckInDrag {
  enum Outcome { case skip, review }
  private var horizontal: Bool?
  private var x: CGFloat = 0
  private let stop: CGFloat = 88

  var armed: Bool { abs(x) >= stop }
  var offset: CGFloat {
    let distance = abs(x)
    let over = max(0, distance - stop)
    let damped = min(distance, stop) * 0.76 + 18 * over / (over + 68)
    return x < 0 ? -damped : damped
  }

  mutating func update(_ translation: CGSize) {
    let dx = abs(translation.width)
    let dy = abs(translation.height)
    // Once scrolling wins, a diagonal tail must never arm the card.
    if horizontal == nil { horizontal = dx > dy * 1.6 }
    if dy > 32 && dy * 1.3 >= dx { horizontal = false }
    x = horizontal == true ? translation.width : 0
  }

  func outcome(canSkip: Bool) -> Outcome {
    x < 0 && canSkip ? .skip : .review
  }

  func release(_ translation: CGSize, canSkip: Bool) -> Outcome? {
    // Require an already visible stop. Velocity alone cannot commit a skip.
    guard armed else { return nil }
    var end = self
    end.update(translation)
    guard end.armed, end.x.sign == x.sign else { return nil }
    return outcome(canSkip: canSkip)
  }
}
