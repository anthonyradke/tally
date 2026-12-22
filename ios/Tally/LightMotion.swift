import SwiftUI

// Sample one continuous color wheel. The endpoints have the same value and tangent.
enum LightSpectrum {
  static let colors: [Color] = (0...60).map { i in
    let t = Double(i % 60) * .pi / 30 + .pi
    func channel(_ shift: Double) -> Double { 0.69 + 0.30 * cos(t + shift) }
    return Color(red: channel(0), green: channel(-2.094395), blue: channel(2.094395))
  }
  static func tinted(_ a: Color, _ b: Color) -> [Color] {
    colors.enumerated().map { index, color in
      let weight = 0.5 - 0.5 * cos(Double(index) * .pi / 30)
      return color.mix(with: a.mix(with: b, by: weight), by: 0.38)
    }
  }
}

// Keep time updates local to the decoration, independent of ledger calculations.
struct AmbientClock<Content: View>: View {
  @Environment(\.scenePhase) private var scene
  @Environment(\.accessibilityReduceMotion) private var reduce
  @AppStorage("studioMotion") private var motion = true
  @State private var visible = false
  @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
  @ViewBuilder var content: (Double) -> Content
  var body: some View {
    let running = visible && motion && !reduce && scene == .active && !lowPower
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running)) { clock in
      content(running ? clock.date.timeIntervalSinceReferenceDate : 0)
    }
    .onAppear { visible = true }
    .onDisappear { visible = false }
    .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
      lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct LightField: View {
  let tint: Color
  let vivid: Bool
  let dark: Bool
  var body: some View {
    AmbientClock { time in
      Canvas { context, size in
        let w = size.width, h = size.height
        let phase = time * 0.44
        let strength = dark ? 1.0 : 0.56
        func pool(_ x: Double, _ y: Double, _ radius: Double, _ color: Color, _ opacity: Double) {
          let p = CGPoint(x: w*x, y: h*y)
          let r = radius * w
          let bounds = CGRect(x: p.x-r, y: p.y-r, width: r*2, height: r*2)
          let shades = Gradient(colors: [color.opacity(opacity * strength),
                                          color.opacity(opacity * 0.43 * strength), color.opacity(0)])
          context.fill(Path(bounds), with: .radialGradient(shades, center: p, startRadius: 0, endRadius: r))
        }
        pool(0.55 + 0.38 * sin(phase), 0.08 + 0.095 * cos(phase), 0.85, tint, vivid ? 0.49 : 0.35)
        pool(0.35 + 0.38 * cos(phase * 0.71), 0.50 + 0.33 * sin(phase * 0.81),
             0.76, tint.mix(with: .purple, by: 0.67), vivid ? 0.38 : 0.18)
        pool(0.75 + 0.28 * cos(phase), 0.88 + 0.16 * sin(phase), 0.71,
             tint.mix(with: .mint, by: 0.78), vivid ? 0.34 : 0.14)
        for i in 0..<(vivid ? 48 : 25) {
          let seed = Double(i) * 2.39996
          let y = (Double(i) * 0.61803 + time * (0.018 + 0.008 * sin(seed))).truncatingRemainder(dividingBy: 1)
          let x = (0.50 + 0.49 * sin(seed) + 0.044 * cos(seed + phase)) * w
          let pulse = 0.5 + 0.5 * sin(seed * 3 + time * 1.9)
          let r = 0.65 + 0.92 * pulse
          let ink = dark ? tint.mix(with: .white, by: 0.72) : tint
          let alpha = (0.16 + 0.62 * pulse) * sin(.pi * y) * strength
          context.fill(Path(ellipseIn: CGRect(x: x-r, y: (1-y)*h-r, width: r*2, height: r*2)), with: .color(ink.opacity(alpha)))
        }
      }
    }
  }
}

// A short spring impulse with no gesture recognizer, so scroll views retain the entire drag.
struct SpringArrival<Value: Equatable & Sendable>: ViewModifier {
  let trigger: Value
  @Environment(\.accessibilityReduceMotion) private var reduce
  @AppStorage("studioMotion") private var motion = true
  func body(content: Content) -> some View {
    let enabled = motion && !reduce
    return content.keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, phase in
      let x = enabled ? phase : 0
      view.scaleEffect(x: 1 - x * 0.024, y: 1 + x * 0.012)
        .offset(y: x * 5).opacity(1 - max(0, x) * 0.14)
    } keyframes: { _ in
      CubicKeyframe(1, duration: 0.072)
      SpringKeyframe(0, duration: 0.4, spring: .bouncy)
    }
  }
}

struct Sparks<Value: Equatable & Sendable>: View {
  let trigger: Value
  @Environment(\.accessibilityReduceMotion) private var reduce
  @AppStorage("studioMotion") private var motion = true
  var body: some View {
    if !reduce && motion {
      Color.clear.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, t in
        view.overlay {
          if t < 1 {
            Canvas { ctx, size in
              for i in 0..<14 {
                let a = Double(i) * 2.39996
                let spread = 1 - pow(1-t, 3)
                let dx = cos(a) * (size.width * 0.38 + 28 * spread)
                let dy = sin(a) * (size.height * 0.36 + 27 * spread) - 9 * t
                let point = CGPoint(x: size.width / 2 + dx, y: size.height / 2 + dy)
                let r = (1 - t) * (1.6 + 1.2 * abs(sin(4*a)))
                let color = LightSpectrum.colors[i * 4]
                ctx.opacity = 1 - t
                ctx.fill(Path(ellipseIn: CGRect(x: point.x-r, y: point.y-r, width: 2*r, height: 2*r)), with: .color(color))
              }
            }.shadow(color: .cyan.opacity(0.6), radius: 3)
          }
        }
      } keyframes: { _ in
        MoveKeyframe(0)
        LinearKeyframe(1, duration: 0.54)
      }.allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

struct TraceLight: View {
  let path: Path
  let point: CGPoint
  let color: Color
  let inspecting: Bool
  var body: some View {
    if !inspecting {
      AmbientClock { time in
        let t = time.truncatingRemainder(dividingBy: 4.8) / 4.8
        let beat = (1 - cos(t * .pi * 4)) * 0.5
        ZStack(alignment: .topLeading) {
          if time > 0 {
            path.trim(from: max(0, t - 0.16), to: t)
              .stroke(color.mix(with: .white, by: 0.73), style: StrokeStyle(lineWidth: 2, lineCap: .round))
              .shadow(color: color, radius: 5).opacity(sin(t * .pi))
          }
          Circle().stroke(color.opacity(0.64 - 0.5 * beat), lineWidth: 1.3)
            .frame(width: 14 + 13 * beat, height: 14 + 13 * beat)
            .background(Circle().fill(color.opacity(0.2)).blur(radius: 5)).position(point)
        }
      }
    }
  }
}
