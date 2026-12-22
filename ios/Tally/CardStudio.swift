import SwiftUI

struct CardLook: Codable, Equatable {
  enum Art: String, Codable, CaseIterable {
    case holo = "Hologram", dust = "Stardust", ripple = "Ripple"
    case halo = "Halo", silk = "Silk", prism = "Prism", orbit = "Orbit", peaks = "Dunes"
    case pixels = "Pixels", vinyl = "Vinyl", grid = "Grid", pure = "Lacquer"
  }
  enum Ink: String, Codable, CaseIterable {
    case round = "Round", classic = "Serif", technical = "Mono", clean = "Clean"
    var design: Font.Design {
      switch self {
      case .round: .rounded
      case .classic: .serif
      case .technical: .monospaced
      case .clean: .default
      }
    }
  }
  static let palettes: [(String, Double, Double)] = [
    ("Lagoon", 173, 244), ("Plasma", 266, 336), ("Tangerine", 352, 39),
    ("Ice", 201, 170), ("Rosé", 330, 12), ("Ultraviolet", 232, 281),
    ("Tennis", 74, 156), ("Honey", 32, 52), ("Orchid", 302, 206),
    ("Cherry", 348, 282), ("Sage", 137, 196), ("Solar", 14, 295),
  ]
  static let marks = ["", "bolt.fill", "sparkles", "moon.stars.fill", "sun.max.fill",
    "flame.fill", "crown.fill", "heart.fill", "pawprint.fill", "leaf.fill", "fish.fill",
    "mountain.2.fill", "airplane", "car.fill", "bicycle", "camera.fill", "house.fill",
    "gamecontroller.fill", "guitars.fill", "basket.fill", "fork.knife", "cup.and.saucer.fill",
    "graduationcap.fill", "gift.fill", "star.fill", "shield.fill", "diamond.fill", "globe.americas.fill"]
  var art = Art.halo
  var hue = 173.0
  var end = 244.0
  var density = 0.58
  var light = 0.78
  var shine = 0.52
  var speed = 0.55
  var rim = true
  var animate = true
  var tilt = true
  var glyph = ""
  var ink = Ink.round
  var institution = true
  var mask = true
  var balance = true
  var watermark = false
  var mirrored = false

  var first: Color { Color(hue: hue / 360, saturation: 0.82, brightness: 1) }
  var last: Color { Color(hue: end / 360, saturation: 0.83, brightness: 1) }

  mutating func remix() {
    art = Art.allCases.filter { $0 != art }.randomElement() ?? .halo
    hue = Double.random(in: 0...360)
    end = (hue + Double.random(in: 42...218)).truncatingRemainder(dividingBy: 360)
    density = Double.random(in: 0.2...0.95)
    light = Double.random(in: 0.45...1)
    mirrored.toggle()
  }
}

@MainActor @Observable final class CardBook {
  private let key: String
  private let defaults: UserDefaults
  private(set) var looks: [Int: CardLook]
  init(space: UUID, defaults: UserDefaults = .standard) {
    let name = "cardLooks.v1." + space.uuidString
    self.defaults = defaults
    key = name
    looks = defaults.data(forKey: name).flatMap { try? JSONDecoder().decode([Int: CardLook].self, from: $0) } ?? [:]
  }
  func set(_ look: CardLook?, for id: Int) {
    var next = looks
    next[id] = look
    replace(next)
  }
  func replace(_ items: [Int: CardLook]) {
    looks = items
    defaults.set(try? JSONEncoder().encode(looks), forKey: key)
  }
}

// Artwork is generated at the card's actual size. Only the selected card runs a clock.
struct CardPrint: View {
  private static func engrave(_ path: inout Path, center: CGPoint, edge: Double, depth: Int) {
    for i in 0..<4 {
      let radius = edge * (0.55 - Double(i) * 0.023)
      for k in 0...2 {
        let a = Double(k) * 2 * .pi / 3 - .pi / 2
        let point = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
        if k == 0 { path.move(to: point) } else { path.addLine(to: point) }
      }
      path.closeSubpath()
    }
    if depth > 0 {
      for k in 0...2 {
        let a = Double(k) * 2 * .pi / 3 - .pi / 2
        let mid = CGPoint(x: center.x + cos(a) * edge * 0.275, y: center.y + sin(a) * edge * 0.275)
        engrave(&path, center: mid, edge: edge / 2, depth: depth - 1)
      }
    }
  }
  let look: CardLook
  var phase = 0.0
  var tilt = CGPoint.zero
  var body: some View {
    let a = look.first, b = look.last
    let x = 0.66 + 0.16 * sin(phase) + tilt.x * 0.22
    let y = 0.49 + 0.16 * cos(phase) + tilt.y * 0.15
    ZStack {
      LinearGradient(colors: [b, a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
        .brightness(-0.12).overlay(Color.black.opacity(0.85 - 0.51 * look.light))
      EllipticalGradient(colors: [a.opacity(0.85), .clear], center: UnitPoint(x: x, y: y),
                         endRadiusFraction: 0.68)
      Canvas { c, size in
        let w = size.width, h = size.height
        let n = 12 + Int(look.density * 42)
        let center = CGPoint(x: w * x, y: h * y)
        let iridescent = GraphicsContext.Shading.linearGradient(
          Gradient(colors: [a, .white, b, a, .white]), startPoint: .zero, endPoint: CGPoint(x: w, y: h))
        switch look.art {
        case .holo, .ripple:
          c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.76)))
          let foil = GraphicsContext.Shading.conicGradient(
            Gradient(colors: LightSpectrum.tinted(a, b)), center: center,
            angle: .radians(phase + tilt.x))
          var lines = Path()
          if look.art == .holo {
            let edge = h * 0.9
            for row in -1...1 {
              for column in -1...1 {
                let origin = CGPoint(x: w * 0.47 + edge * Double(column) + tilt.x * 12,
                                     y: h * 0.48 + edge * Double(row) + tilt.y * 12)
                Self.engrave(&lines, center: origin, edge: edge, depth: look.density > 0.65 ? 3 : 2)
              }
            }
          } else {
            for i in 1...n * 2 {
              let r = w * Double(i) / Double(n * 2)
              let deflection = sin(Double(i) * 0.25 + phase) * 0.12
              let radius = r * (0.65 + deflection)
              lines.addEllipse(in: CGRect(x: center.x - r, y: center.y - radius,
                                          width: r * 2, height: radius * 2))
            }
          }
          c.stroke(lines, with: foil, lineWidth: 0.7 + look.shine * 0.65)
          c.opacity = 0.56 * look.shine
          c.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(colors: [.white, a.opacity(0.45), .clear]), center: center, startRadius: 0, endRadius: h * 0.68))
        case .dust:
          let opening = pow((1 - cos(phase)) * 0.5, 3)
          var dust = Path()
          for i in 1...(n * 18) {
            let angle = Double(i) * 2.399963
            let unit = Double((i * 71) % 137) / 137
            let petal = 0.32 + 0.68 * pow(abs(cos(2 * angle)), 5)
            let r = petal * (0.5 + unit * 0.5) * h * 0.5
            let sx = w * Double((i * 89) % 431) / 431
            let sy = h * Double((i * 53) % 367) / 367
            let dx = (center.x + r * cos(angle)) * (1 - opening) + sx * opening
            let dy = (center.y + r * sin(angle)) * (1 - opening) + sy * opening
            let d = 0.8 + unit * 1.4
            dust.addEllipse(in: CGRect(x: dx, y: dy, width: d, height: d))
          }
          c.fill(dust, with: .color(.white.opacity(0.8)))
        case .halo, .orbit, .vinyl:
          for i in 0..<n {
            let p = Double(i) / Double(n)
            let radius = h * (look.art == .vinyl ? 0.07 + p * 0.84 : 0.25 + p * 0.38)
            var layer = c
            layer.translateBy(x: center.x, y: center.y)
            layer.rotate(by: .radians(phase * 0.4 + p * (look.art == .orbit ? .pi : 1.5)))
            let v = look.art == .vinyl ? radius : radius * (look.art == .orbit ? 0.31 : 0.68)
            let r = CGRect(x: -radius, y: -v, width: radius * 2, height: v * 2)
            layer.opacity = 0.32 + 0.54 * pow(cos(p * 6 + phase), 2)
            layer.stroke(Path(ellipseIn: r), with: iridescent, lineWidth: i % 7 == 0 ? 1.9 : 0.65)
          }
        case .silk, .peaks:
          for i in 0..<n {
            let p = Double(i) / Double(n)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h * (0.24 + p)))
            let ripple = sin(phase + p * 3) * 0.27
            path.addCurve(to: CGPoint(x: w, y: h * (p - 0.22)),
              control1: CGPoint(x: w * 0.34, y: h * (1.1 - p + ripple)),
              control2: CGPoint(x: w * x, y: h * (p + y - 0.35)))
            if look.art == .peaks {
              path.addLine(to: CGPoint(x: w, y: h))
              path.addLine(to: CGPoint(x: 0, y: h))
              c.fill(path, with: .color(a.mix(with: b, by: p)))
            }
            c.opacity = 0.55
            c.stroke(path, with: iridescent, lineWidth: 0.9)
          }
        case .prism:
          for i in 0..<n {
            let p = Double(i) / Double(n)
            let angle = phase * 0.25 + p * 2 * .pi
            var wedge = Path()
            wedge.move(to: center)
            for t in [angle, angle + 5 / Double(n)] {
              wedge.addLine(to: CGPoint(x: center.x + w * cos(t), y: center.y + w * sin(t)))
            }
            c.opacity = 0.42 * pow(sin(phase + p * 11), 2)
            c.fill(wedge, with: iridescent)
          }
        case .pixels, .grid:
          let step = max(6, w / Double(n))
          for i in 0...n {
            for j in 0...Int(h / step) {
              let wave = sin(Double(i) * 0.43 + phase) * cos(Double(j) * 0.37 - phase)
              let d = step * (0.49 + wave * 0.46)
              let r = CGRect(x: Double(i) * step - d/2, y: Double(j) * step - d/2, width: d, height: d)
              c.opacity = 0.28 + 0.25 * wave
              c.fill(look.art == .grid ? Path(ellipseIn: r) : Path(r), with: iridescent)
            }
          }
        case .pure: break
        }
      }
      LinearGradient(colors: [.clear, .white.opacity(look.shine * 0.52), .clear],
        startPoint: UnitPoint(x: x - 0.43, y: 0.35), endPoint: UnitPoint(x: x + 0.13, y: 0.65))
        .blendMode(.plusLighter)
    }.scaleEffect(x: look.mirrored ? -1 : 1, y: 1)
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

// Integrate elapsed time instead of multiplying the system clock by a changing speed.
struct CardPhase {
  private var base = 0.0
  private var start = Date.distantPast
  private var speed = 0.0
  func angle(at now: Date) -> Double {
    base + max(0, now.timeIntervalSince(start)) * speed
  }
  mutating func setRate(_ next: Double, at now: Date) {
    base = angle(at: now)
    start = now
    speed = next
  }
}

struct LivePrint: View {
  @State private var phase = CardPhase()
  let look: CardLook
  let focused: Bool
  let preview: Bool
  @State private var sensor = WalletTilt()
  @State private var visible = false
  @Environment(\.scenePhase) private var scene
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(Store.self) private var store
  @AppStorage("studioMotion") private var motion = true
  var body: some View {
    let active = focused && visible && scene == .active && !reduce && motion &&
      (preview || (store.tab == 3 && store.panel == nil))
    let running = active && look.animate
    let rim = look.rim ? LightSpectrum.tinted(look.first, look.last) : []
    TimelineView(.animation(minimumInterval: 1 / 30, paused: !running)) { clock in
      let angle = phase.angle(at: clock.date)
      CardPrint(look: look, phase: angle, tilt: active && look.tilt ? sensor.point : .zero)
        .overlay {
          if !rim.isEmpty {
            RoundedRectangle(cornerRadius: 24)
              .strokeBorder(AngularGradient(colors: rim, center: .center, angle: .radians(angle * 0.65)),
                            lineWidth: 2.6)
          }
        }
    }
    .onChange(of: running ? 0.2 + look.speed * 1.2 : 0, initial: true) { _, rate in
      phase.setRate(rate, at: .now)
    }
    .onGeometryChange(for: Bool.self) { proxy in
      if preview { return true }
      guard let frame = proxy.bounds(of: .named("walletViewport")) else { return false }
      let overlap = frame.intersection(CGRect(origin: .zero, size: proxy.size))
      return overlap.height > proxy.size.height / 2 && overlap.width > proxy.size.width / 2
    } action: { visible = $0 }
    .onChange(of: active && look.tilt, initial: true) { _, enabled in sensor.enable(enabled) }
    .onDisappear { phase.setRate(0, at: .now); sensor.enable(false) }
  }
}
