import SwiftUI

struct WalletDrag: Equatable {
  let source: Int
  let translation: CGFloat
  var startOffset: CGFloat = 0

  func adjusted(for offset: CGFloat) -> WalletDrag {
    WalletDrag(source: source, translation: translation + offset - startOffset)
  }

  func destination(count: Int, step: CGFloat) -> Int {
    min(count - 1, max(0, source + Int((translation / step).rounded())))
  }

  func shift(_ index: Int, count: Int, step: CGFloat) -> CGFloat {
    let target = destination(count: count, step: step)
    if index == source {
      // Ease the remaining distance into the nearest detent.
      let slot = CGFloat(target - source) * step
      return slot + min(step / 2, max(-step / 2, translation - slot)) * 0.78
    }
    if index > source && index <= target { return -step }
    if index < source && index >= target { return step }
    return 0
  }
}

private struct CurvedCard: Shape {
  var pull: CGFloat
  var animatableData: CGFloat {
    get { pull }
    set { pull = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let w = rect.width, h = rect.height, r: CGFloat = 17
    var path = Path()
    path.move(to: CGPoint(x: 0, y: r))
    path.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
    path.addQuadCurve(to: CGPoint(x: w - r, y: 0), control: CGPoint(x: w / 2, y: pull))
    path.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0))
    path.addLine(to: CGPoint(x: w, y: h - r))
    path.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
    path.addQuadCurve(to: CGPoint(x: r, y: h), control: CGPoint(x: w / 2, y: h + pull))
    path.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
    path.closeSubpath()
    return path
  }
}

struct WalletSlots: View {
  @Binding var cards: [Account]
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduced
  @ScaledMetric private var height: CGFloat = 68
  @GestureState private var grab: WalletDrag?
  @State private var viewport = CGRect.zero
  @State private var moved: Int?

  private var drag: WalletDrag? { grab?.adjusted(for: viewport.minY) }
  private var step: CGFloat { height + 12 }
  private var target: Int? { drag?.destination(count: cards.count, step: step) }

  var body: some View {
    ScrollViewReader { scroller in
      ScrollView {
        VStack(spacing: 12) {
          ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
            ZStack {
              if target == i {
                RoundedRectangle(cornerRadius: 17)
                  .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                  .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 17))
              }
              row(card, at: i)
            }
            .frame(height: height).id(card.id)
            .zIndex(drag?.source == i ? 1 : 0)
          }
        }.padding(20)
        .animation(reduced ? nil : .spring(duration: 0.3, bounce: 0.16), value: target)
        .animation(reduced ? nil : .snappy, value: cards.map(\.id))
      }
      .screen()
      .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
        viewport = rect
      }
      // Only a held handle at the edge advances a long deck. Moving to a new
      // slot or releasing the handle cancels the pending scroll.
      .task(id: target) {
        guard let target, viewport.height > step else { return }
        try? await Task.sleep(for: .milliseconds(320))
        guard !Task.isCancelled, let drag, cards.indices.contains(target) else { return }
        let center = 20 + CGFloat(drag.source) * step + height / 2 + drag.translation
        let next: Int
        if center < viewport.minY + 32 {
          next = target - 1
        } else if center > viewport.maxY - 32 {
          next = target + 1
        } else { return }
        guard cards.indices.contains(next) else { return }
        withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { scroller.scrollTo(cards[next].id) }
      }
      .onChange(of: cards.map(\.id)) { _, _ in
        if let moved { scroller.scrollTo(moved) }
      }
      .sensoryFeedback(.selection, trigger: target)
    }
  }

  private func row(_ account: Account, at i: Int) -> some View {
    let face = store.cache.faces[String(account.id)]
    let tone = WalletFinish(face).tint(for: account, face: face)
    let moving = drag?.source == i
    let offset = drag?.shift(i, count: cards.count, step: step) ?? 0
    let distance = CGFloat((target ?? i) - i) * step - offset
    let bend = moving && !reduced ? min(1, max(-1, distance / 32)) : 0
    let shape = CurvedCard(pull: bend * 12)
    return HStack(spacing: 10) {
      Image(systemName: account.glyph)
      Text(account.name).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
      Spacer(minLength: 0)
      Image(systemName: "line.3.horizontal").font(.title3.weight(.semibold))
        .frame(width: 50, height: height).contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($grab) { event, state, _ in
              let origin = state?.startOffset ?? viewport.minY
              state = WalletDrag(source: i, translation: event.translation.height, startOffset: origin)
            }
            .onEnded { event in
              let end = drag ?? WalletDrag(source: i, translation: event.translation.height)
              move(i, to: end.destination(count: cards.count, step: step))
            })
    }
    .padding(.leading, 16).padding(.trailing, 4)
    .foregroundStyle(.white)
    .background(shape.fill(LinearGradient(
      colors: [tone.mix(with: .black, by: 0.24), tone.mix(with: .black, by: 0.64)],
      startPoint: .topLeading, endPoint: .bottomTrailing)))
    .overlay(shape.stroke(.white.opacity(moving ? 0.95 : 0.26), lineWidth: moving ? 2 : 1))
    .rotation3DEffect(.degrees(Double(bend) * 7), axis: (x: 1, y: 0, z: 0))
    .scaleEffect(moving && !reduced ? 1.025 : 1)
    .shadow(color: .black.opacity(moving ? 0.25 : 0.08), radius: moving ? 12 : 3, y: 4)
    .offset(y: offset)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(account.name)
    .accessibilityValue("\(i + 1) of \(cards.count)")
    .accessibilityAdjustableAction { direction in
      move(i, to: i + (direction == .increment ? 1 : -1))
    }
    .contextMenu {
      Button("Move up", systemImage: "arrow.up") { move(i, to: i - 1) }.disabled(i == 0)
      Button("Move down", systemImage: "arrow.down") { move(i, to: i + 1) }
        .disabled(i == cards.count - 1)
    }
  }

  private func move(_ index: Int, to target: Int) {
    guard index != target, cards.indices.contains(target) else { return }
    moved = cards[index].id
    cards.move(fromOffsets: IndexSet(integer: index), toOffset: target > index ? target + 1 : target)
  }
}
