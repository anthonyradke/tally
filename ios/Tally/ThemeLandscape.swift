import SwiftUI

struct ThemeLandscape: View {
  let look: Int
  let tint: Color
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let dark = look == 2 || (look == 0 && scheme == .dark)
    Hillside(dusk: dark ? 1 : 0, tint: tint)
      .frame(height: 86)
      .clipShape(RoundedRectangle(cornerRadius: 17))
      .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color.hairline))
      .animation(reduce ? nil : .easeInOut(duration: 0.82), value: dark)
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

// Interpolate the sky independently of the app's color scheme. The sun and moon
// pass behind the same ridgeline, so reversing the selection retraces their paths.
private struct Hillside: View, Animatable {
  nonisolated var dusk: Double
  let tint: Color
  nonisolated var animatableData: Double {
    get { dusk }
    set { dusk = newValue }
  }

  var body: some View {
    Canvas { context, size in
      let w = size.width, h = size.height
      let t = CGFloat(dusk)
      func shade(_ day: Int, _ night: Int) -> Color {
        Color(rgb: day).mix(with: Color(rgb: night), by: dusk)
      }
      let sky = Gradient(colors: [
        shade(0x61c7ef, 0x101637), shade(0xffefbd, 0x57548f), shade(0xffc478, 0xf28d89),
      ])
      context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
        sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))

      let sun = CGPoint(x: w * (0.23 + 0.22 * t), y: 26 + 58 * t * t)
      context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
        Gradient(colors: [Color(rgb: 0xffdf77).opacity(1 - dusk), .clear]),
        center: sun, startRadius: 10, endRadius: 75))
      context.fill(Path(ellipseIn: CGRect(x: sun.x - 13, y: sun.y - 13, width: 26, height: 26)),
                   with: .color(Color(rgb: 0xfffadc)))
      var stars = context
      stars.opacity = dusk * dusk
      for i in 0..<22 {
        let x = CGFloat((i * 37 + 5) % 101) / 101 * w
        let y = CGFloat((i * i * 7 + 3) % 31 + 5)
        let r: CGFloat = i.isMultiple(of: 5) ? 1.5 : 0.8
        stars.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                   with: .color(.white))
      }
      let moon = Image(systemName: "moon.fill").resizable().renderingMode(.template)
      var crescent = context.resolve(moon)
      crescent.shading = .color(Color(rgb: 0xfff3cf))
      let rise = 1 - t
      context.draw(crescent, in: CGRect(x: w * (0.56 + 0.2 * t), y: 11 + 72 * rise * rise,
                                        width: 24, height: 24))

      func ridge(_ left: CGFloat, _ peak: CGFloat, _ right: CGFloat, _ color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: left))
        path.addCurve(to: CGPoint(x: w, y: right),
                      control1: CGPoint(x: 0.34 * w, y: peak),
                      control2: CGPoint(x: 0.62 * w, y: peak))
        path.addLine(to: CGPoint(x: w, y: h))
        path.addLine(to: CGPoint(x: 0, y: h))
        path.closeSubpath()
        context.fill(path, with: .color(color))
      }
      ridge(64, 26, 60, shade(0x91c6a1, 0x49467d))
      ridge(34, 87, 41, shade(0x4dada0, 0x29345b))
      let trees = shade(0x165e64, 0x101a37)
      for (x, height) in [(0.07, 40), (0.12, 29), (0.17, 21), (0.79, 22), (0.88, 35), (0.92, 46)] {
        let base = CGFloat(x) * w
        var pine = Path()
        pine.move(to: CGPoint(x: base, y: 72 - CGFloat(height)))
        pine.addLine(to: CGPoint(x: base + 10, y: 72))
        pine.addLine(to: CGPoint(x: base - 10, y: 72))
        pine.closeSubpath()
        context.fill(pine, with: .color(trees))
      }
      let x = w * 0.67
      context.fill(Path(CGRect(x: x - 12, y: 52, width: 24, height: 19)),
                   with: .color(shade(0xffecd0, 0x7674a2)))
      var roof = Path()
      roof.move(to: CGPoint(x: x - 16, y: 54))
      roof.addLine(to: CGPoint(x: x, y: 41))
      roof.addLine(to: CGPoint(x: x + 16, y: 54))
      roof.closeSubpath()
      context.fill(roof, with: .color(tint))
      for dx in [-8, 2] {
        context.fill(Path(CGRect(x: x + CGFloat(dx), y: 57, width: 6, height: 6)),
                     with: .color(shade(0x594353, 0xffdc7e)))
      }
      ridge(58, 78, 51, trees)
      ridge(73, 94, 61, shade(0x104654, 0x090e27))
    }
  }
}
