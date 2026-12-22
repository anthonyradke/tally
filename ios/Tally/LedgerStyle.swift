import SwiftUI

struct BudgetMeter: View {
  let limit: Plan.Limit
  let amount: Int
  @AppStorage("budgetMeter") private var style = 1
  @AppStorage("studioMotion") private var motion = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(Store.self) private var store
  @State private var ready = false

  var body: some View {
    let ratio = min(1, max(0, Double(limit.spent) / Double(max(1, amount))))
    let color = limit.spent > amount ? Color.red : store.ledger.category(limit.id)?.pigment.color ?? Color.ocean
    let length = ready || reduced || !motion ? ratio : 0
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Rectangle().fill(Color.secondary.opacity(0.16))
        LinearGradient(colors: [color.mix(with: .black, by: 0.27), color],
                       startPoint: .leading, endPoint: .trailing)
          .mask(alignment: .leading) { Rectangle().frame(width: proxy.size.width * length) }
      }.mask {
        if style == 0 { Capsule() }
        else {
          HStack(spacing: style == 1 ? 2 : 4) {
            ForEach(0..<(style == 1 ? 38 : 14), id: \.self) { index in
              Capsule().frame(height: style == 1 && index % 5 != 0 ? 9 : 15)
            }
          }
        }
      }
    }.frame(height: style == 0 ? 6 : 16)
      .animation(reduced || !motion ? nil : .easeOut(duration: 0.54), value: length)
      .onAppear { ready = true }
      .accessibilityHidden(true)
  }
}

struct ReceiptEdge: Shape {
  func path(in rect: CGRect) -> Path {
    let n = max(1, Int(rect.width / 12))
    let step = rect.width / CGFloat(n)
    var path = Path()
    path.move(to: .zero)
    for i in 0..<n {
      let x = CGFloat(i) * step
      path.addLine(to: CGPoint(x: x + step / 2, y: rect.height))
      path.addLine(to: CGPoint(x: x + step, y: 0))
    }
    path.closeSubpath()
    return path
  }
}

struct EntryPaper: ViewModifier {
  let tint: Color
  @AppStorage("entryPaper") private var mode = 1
  @AppStorage("studioMotion") private var motion = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var shown = false

  func body(content: Content) -> some View {
    if mode == 0 {
      content.surface()
    } else {
      let paper = Color.surface.mix(with: tint, by: 0.07)
      content.padding(19).background {
        UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: 0,
                               bottomTrailingRadius: 0, topTrailingRadius: 21).fill(paper)
          .overlay(alignment: .bottom) { ReceiptEdge().fill(paper).frame(height: 7).offset(y: 6) }
          .shadow(color: .black.opacity(0.13), radius: 9, y: 7)
      }.padding(.bottom, 7)
        .mask(alignment: .top) {
          Rectangle().scaleEffect(x: 1, y: shown || !motion || reduced ? 1 : 0.08, anchor: .top)
        }.onAppear { withAnimation(.easeOut(duration: 0.41)) { shown = true } }
    }
  }
}
