import SwiftUI

struct WalletLight: View {
  @AppStorage("studioMotion") private var motionEnabled = true
  let finish: WalletFinish
  @Environment(Store.self) private var store
  @State private var motion = WalletTilt()
  @State private var visible = false
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    Group {
      if finish == .foil {
        FoilFinish(tilt: motion.point)
      } else {
        GlassFinish(tilt: motion.point)
      }
    }
    // The nearest scroll view is the horizontal pager. Check vertical clipping by
    // the account list too, so the sensor sleeps while reading transactions.
    .onGeometryChange(for: Bool.self) { proxy in
      guard let viewport = proxy.bounds(of: .named("walletViewport")) else { return false }
      let bounds = CGRect(origin: .zero, size: proxy.size)
      let intersection = bounds.intersection(viewport)
      return intersection.height > bounds.height / 2 && intersection.width > bounds.width / 2
    } action: { visible = $0 }
    .onChange(of: visible && phase == .active && motionEnabled && !reduce && store.panel == nil && store.tab == 3,
              initial: true) { _, enabled in
      motion.enable(enabled)
    }
    .onDisappear { motion.enable(false) }
  }
}

enum WalletFinish: String, CaseIterable {
  case brushed = "Brushed"
  case glass = "Liquid Glass"
  case foil = "Foil"
  case gold = "Liquid Gold"

  init(_ face: CardFace?) {
    self = face?.finish.flatMap(Self.init(rawValue:)) ?? (face?.glass == true ? .glass : .brushed)
  }

  func tint(for account: Account, face: CardFace?) -> Color {
    if face?.art == nil {
      switch self {
      case .glass: return Color(rgb: 0x075E73)
      case .gold: return Color(rgb: 0x915716)
      case .foil: return Color(rgb: 0x414586)
      case .brushed: break
      }
    }
    if let value = account.color.flatMap({ Int($0, radix: 16) }) { return Color(rgb: value) }
    if account.kind == "loan" || account.kind == "investment" { return Color(rgb: 0x8D663E) }
    if face?.subtype == "savings" || account.savings { return Color(rgb: 0x075344) }
    return Color(rgb: account.kind == "card" ? 0x173C85 : 0x333A45)
  }
}

private let spectrum: [Color] = [
  Color(rgb: 0x98DFFF), Color(rgb: 0x7AF8D8), Color(rgb: 0xFFDE99),
  Color(rgb: 0xFFA7DC), Color(rgb: 0xAB98FF), Color(rgb: 0x98DFFF),
]

/// Curves like the fine engraved lines on a banknote.
struct WalletEngraving: View {
  var body: some View {
    Canvas { context, size in
      let w = size.width, h = size.height
      var path = Path()
      for i in 0...58 {
        let t = CGFloat(i) / 58
        path.move(to: CGPoint(x: 0, y: h * (0.2 + t)))
        path.addCurve(
          to: CGPoint(x: w, y: h * (t - 0.06)),
          control1: CGPoint(x: w * 0.48, y: h * (1.8 - 2 * t)),
          control2: CGPoint(x: w * 0.6, y: h * (2.2 * t - 0.8)))
      }
      context.stroke(path, with: .linearGradient(
        Gradient(colors: spectrum), startPoint: .zero, endPoint: CGPoint(x: w, y: h)
      ), lineWidth: 0.8)
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct FoilFinish: View {
  let tilt: CGPoint

  var body: some View {
    let shift = min(0.4, max(-0.4, tilt.x * 0.62 + tilt.y * 0.32))
    ZStack {
      LinearGradient(
        colors: [Color(rgb: 0x454782), Color(rgb: 0x171936), Color(rgb: 0x13546E)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ).brushed(0.74)
      WalletEngraving().opacity(0.24)
      GeometryReader { geo in
        let width = geo.size.width
        let y = geo.size.height * 0.55
        ZStack {
          LinearGradient(
            colors: spectrum, startPoint: UnitPoint(x: shift, y: 0),
            endPoint: UnitPoint(x: 1 + shift, y: 1))
          Canvas { context, size in
            for x in stride(from: CGFloat.zero, to: size.width, by: 9) {
              var mark = Path()
              mark.move(to: CGPoint(x: x, y: 0))
              mark.addLine(to: CGPoint(x: x + 6, y: size.height * 0.5))
              mark.addLine(to: CGPoint(x: x, y: size.height))
              context.stroke(mark, with: .color(.black.opacity(0.38)), lineWidth: 1)
            }
          }
          LinearGradient(
            colors: [.clear, .white.opacity(0.95), .clear],
            startPoint: UnitPoint(x: 0.37 + shift, y: 0),
            endPoint: UnitPoint(x: 0.63 + shift, y: 1))
          Rectangle().strokeBorder(.white.opacity(0.65), lineWidth: 0.8)
        }
        .frame(width: width, height: min(15, geo.size.height * 0.15))
        .position(x: width / 2, y: y)
      }
    }
  }
}

struct GoldFinish: View {
  @AppStorage("studioMotion") private var motionEnabled = true
  let focused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var swept = false

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [Color(rgb: 0x7F4513), Color(rgb: 0xFAD587), Color(rgb: 0xA86722),
                 Color(rgb: 0xF6C375), Color(rgb: 0x6D390C)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ).brushed(0.64)
      EllipticalGradient(
        colors: [.clear, .white.opacity(0.3), .clear, .black.opacity(0.29)],
        center: UnitPoint(x: 0.24, y: 0.98), endRadiusFraction: 0.83)
      if focused && !reduce && motionEnabled {
        GeometryReader { geo in
          LinearGradient(
            colors: [.clear, .white.opacity(0.46), .clear],
            startPoint: .leading, endPoint: .trailing
          )
          .frame(width: geo.size.width * 0.32, height: geo.size.height * 2)
          .rotationEffect(.degrees(22))
          .position(x: geo.size.width * (swept ? 1.5 : -0.5), y: geo.size.height * 0.5)
        }
        .onAppear {
          withAnimation(.easeInOut(duration: 1.05)) { swept = true }
        }
        .onDisappear { swept = false }
      }
      LinearGradient(
        colors: [.black.opacity(0.66), .black.opacity(0.48), .clear, .black.opacity(0.58)],
        startPoint: .top, endPoint: .bottom)
    }.clipped()
  }
}

struct WalletFlipSide: AnimatableModifier {
  nonisolated var angle: Double
  nonisolated var animatableData: Double {
    get { angle }
    set { angle = newValue }
  }

  func body(content: Content) -> some View {
    content.opacity(abs(angle) <= 90 ? 1 : 0)
      .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.44)
  }
}
