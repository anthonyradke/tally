import SwiftUI

/// A constant-speed pair of waves for work with no audio input.
struct AskWaitingWave: View {
  var interrupted = false
  @Environment(\.scenePhase) private var scene
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var frozen = Date.now

  var body: some View {
    let paused = interrupted || scene != .active || reduce
    TimelineView(.animation(minimumInterval: 1 / 30, paused: paused)) { clock in
      let time = (paused ? frozen : clock.date).timeIntervalSinceReferenceDate
      let phase = reduce ? 0 : time.truncatingRemainder(dividingBy: 3.6) * 2 * Double.pi / 3.6
      Canvas { context, size in
        let ink = GraphicsContext.Shading.linearGradient(
          Gradient(colors: [.ocean, .indigo, .purple, .cyan]),
          startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        for band in 0..<2 {
          var wave = Path()
          for i in 0...64 {
            let t = Double(i) / 64
            let y = sin(3 * .pi * t - phase + Double(band) * 1.6) * sin(.pi * t)
            let point = CGPoint(x: size.width * t, y: size.height / 2 + y * min(9, size.height / 3))
            if i == 0 { wave.move(to: point) } else { wave.addLine(to: point) }
          }
          context.opacity = band == 0 ? 1 : 0.38
          context.stroke(wave, with: ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        }
      }
    }.onChange(of: paused) { _, stopped in if stopped { frozen = .now } }
      .allowsHitTesting(false)
  }
}

struct AskVoiceOrb: View {
  let voice: VoiceInput
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityReduceTransparency) private var opaque

  var body: some View {
    TimelineView(.animation(minimumInterval: reduce ? 0.2 : 1 / 60, paused: !voice.listening)) { clock in
      let now = voice.frozenTime ?? clock.date.timeIntervalSinceReferenceDate
      let level = voice.meter.level(at: now - 0.035)
      let echo = voice.meter.level(at: now - 0.14)
      ZStack {
        Circle().fill(Color.ocean.opacity(opaque ? 1 : 0.06))
          .glassEffect(.regular, in: .circle)
        Circle().fill(
          RadialGradient(colors: [.white.opacity(0.7), .cyan.opacity(0.42), .indigo.opacity(0.52),
                                  .purple.opacity(0.25), .cyan.opacity(0.68)],
                         center: UnitPoint(x: 0.37, y: 0.29), startRadius: 0, endRadius: 88))
        ribbons(level: reduce ? 0.22 : level, echo: reduce ? 0.13 : echo)
          .clipShape(Circle()).opacity(0.6 + level * 0.4)
        Circle().strokeBorder(
          AngularGradient(colors: [.white.opacity(0.2), .cyan, .white, .purple.opacity(0.32), .white.opacity(0.2)],
                          center: .center), lineWidth: 1.4)
        Circle().inset(by: 6).trim(from: 0.56, to: 0.78)
          .stroke(.white.opacity(0.8), style: StrokeStyle(lineWidth: 3, lineCap: .round)).blur(radius: 1)
      }
      .aspectRatio(1, contentMode: .fit)
      .scaleEffect(reduce ? 0.8 : 0.67 + 0.22 * level + 0.1 * echo)
      .shadow(color: .cyan.opacity(0.18 + 0.25 * level), radius: 14, y: 5)
    }.accessibilityHidden(true).allowsHitTesting(false)
  }

  private func ribbons(level: Double, echo: Double) -> some View {
    Canvas { context, size in
      let ink = GraphicsContext.Shading.linearGradient(
        Gradient(colors: [.cyan, .white, .mint, .indigo]),
        startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height))
      for i in 0..<14 {
        let depth = Double(i) / 13
        let energy = level * (1 - depth) + echo * depth
        var line = Path()
        line.move(to: CGPoint(x: 0, y: size.height * (0.35 + 0.3 * depth)))
        line.addCurve(
          to: CGPoint(x: size.width, y: size.height * (0.65 - 0.3 * depth)),
          control1: CGPoint(x: size.width * 0.36, y: size.height * (1.1 - depth - energy)),
          control2: CGPoint(x: size.width * 0.64, y: size.height * (depth + energy)))
        context.opacity = 0.36 + depth * 0.52
        context.stroke(line, with: ink, lineWidth: 1.1)
      }
    }
  }
}
