import SwiftUI

/// A frame clock only exists while the effect is visible. Changing the trigger
/// replaces the clock, so an old completion cannot cancel a newer gesture.
private struct Sweep: ViewModifier {
  var trigger: String
  @Environment(\.accessibilityReduceMotion) var reduce
  @State private var start: Date?
  func body(content: Content) -> some View {
    content.modifier(WaveFrame(start: reduce ? nil : start))
      .onChange(of: trigger) { _, _ in if !reduce { start = .now } }
  }
}

private struct WaveFrame: ViewModifier {
  let start: Date?
  func body(content: Content) -> some View {
    content.keyframeAnimator(initialValue: 1.0, trigger: start) { view, phase in
      view.visualEffect { layer, g in
        layer.distortionEffect(
          ShaderLibrary.refractionWave(.float2(g.size), .float(Float(phase))),
          maxSampleOffset: CGSize(width: 3, height: 2), isEnabled: phase < 1 && start != nil
        )
        .layerEffect(
          ShaderLibrary.ditherWave(.float2(g.size), .float(Float(phase))),
          maxSampleOffset: .zero, isEnabled: phase < 1 && start != nil)
      }
    } keyframes: { _ in
      MoveKeyframe(0)
      LinearKeyframe(1, duration: 0.64)
    }
  }
}

struct TouchEdgeGlow: ViewModifier {
  @Environment(\.accessibilityReduceMotion) var reduce
  var radius: CGFloat
  @GestureState var finger: CGPoint?
  @State var origin = CGPoint.zero
  @State var pulse = 0
  func body(content: Content) -> some View {
    let point = finger ?? origin
    content.overlay {
      if !reduce {
        RoundedRectangle(cornerRadius: radius).strokeBorder(.white, lineWidth: 2)
          .keyframeAnimator(initialValue: 1.0, trigger: pulse) { edge, phase in
            edge.colorEffect(ShaderLibrary.edgeGlow(.float2(point), .float(Float(phase))))
          } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: 0.55)
          }
          .opacity(finger != nil ? 1 : 0)
          .animation(.easeOut(duration: finger == nil ? 0.44 : 0.07), value: finger == nil)
          .allowsHitTesting(false)
      }
    }.simultaneousGesture(
      DragGesture(minimumDistance: 0).updating($finger) { v, s, _ in
        s = v.location
      }, isEnabled: !reduce
    )
    .onChange(of: finger) { old, new in
      if old == nil { pulse += 1 }
      if let new { origin = new }
    }
  }
}

extension View {
  func brushed(_ strength: Float, tilt: CGPoint = .zero) -> some View {
    visualEffect { v, g in
      v.colorEffect(ShaderLibrary.brushed(.float2(g.size), .float2(tilt), .float(strength)))
    }
  }
  func wave(_ trigger: String) -> some View { modifier(Sweep(trigger: trigger)) }
  func touchEdge(_ radius: CGFloat) -> some View { modifier(TouchEdgeGlow(radius: radius)) }
}

struct SyncPill: View {
  @Environment(Store.self) private var store
  var body: some View {
    if let label = store.syncLabel {
      Label(
        label,
        systemImage: label == "Syncing"
          ? "arrow.triangle.2.circlepath" : label == "Synced" ? "checkmark" : "wifi.exclamationmark"
      )
      .font(.caption.bold()).frame(width: 106, height: 34).glassEffect()
      .contentTransition(.opacity).padding(.top, 4).allowsHitTesting(false)
    }
  }
}

struct AgentRimModifier: ViewModifier {
  var active: Bool
  var subtle = false
  @Environment(\.accessibilityReduceMotion) var reduce
  func body(content: Content) -> some View {
    content.overlay {
      if active {
        TimelineView(.animation(paused: reduce)) { clock in
          let period = subtle ? 4.8 : 2.6
          let p =
            reduce
            ? 0
            : clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
              / period
          let light = AngularGradient(
            colors: [
              .cyan, .blue, .indigo, .purple, .pink.opacity(0.58), .clear, .clear, .indigo, .cyan,
            ],
            center: .center, angle: .degrees(p * 360))
          RoundedRectangle(cornerRadius: 28).strokeBorder(light, lineWidth: subtle ? 1.25 : 2)
            .shadow(color: .indigo.opacity(0.33), radius: 3)
        }.allowsHitTesting(false)
      }
    }
  }
}

private struct LiftStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) var reduce
  func makeBody(configuration c: Configuration) -> some View {
    let lift = c.isPressed && !reduce
    c.label.scaleEffect(lift ? 0.97 : 1).offset(y: lift ? -3 : 0)
      .shadow(
        color: Color.ocean.opacity(lift ? 0.34 : 0.12), radius: lift ? 12 : 4, y: lift ? 8 : 2
      )
      .animation(.spring(duration: 0.26, bounce: 0.24), value: lift)
  }
}

struct LiftConfirmButton: View {
  let title: String
  let symbol: String
  var dim = false
  var finished: (() -> Void)?
  let action: @MainActor () async throws -> Void
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) var reduce
  @State private var busy = false
  @State private var marked = false
  @State private var pulse = 0
  @State private var press = 0
  @GestureState private var down = false
  var body: some View {
    let reduce = reduce
    Button {
      guard !busy else { return }
      busy = true
      Task {
        defer { busy = false }
        do {
          try await action()
          pulse += 1
          marked = true
          if finished != nil {
            if !reduce { try? await Task.sleep(for: .milliseconds(490)) }
            finished?()
          }
        } catch { store.notice(error.localizedDescription) }
      }
    } label: {
      ZStack {
        Label(title, systemImage: symbol).lineLimit(1).minimumScaleFactor(0.72)
          .opacity(marked ? 0 : 1).blur(radius: marked && !reduce ? 5 : 0)
          .scaleEffect(marked && !reduce ? 0.82 : 1)
        Path { p in
          p.move(to: .init(x: 2, y: 12))
          p.addLine(to: .init(x: 10, y: 20))
          p.addLine(to: .init(x: 26, y: 3))
        }.trim(from: 0, to: marked ? 1 : 0)
          .stroke(style: .init(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
          .frame(width: 28, height: 24).opacity(marked ? 1 : 0)
      }.font(.headline).foregroundStyle(Color.adaptive(0xffffff, 0x061422))
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(.tint, in: Capsule())
        .overlay {
          if !reduce {
            Capsule().trim(from: 0, to: 1)
              .stroke(.white.opacity(0.15), lineWidth: 1)
              .overlay {
                Capsule().strokeBorder(lineWidth: 2)
                  .keyframeAnimator(initialValue: 1.0, trigger: press) { view, t in
                    view.foregroundStyle(
                      AngularGradient(
                        colors: [.clear, .white, .clear, .clear, .clear], center: .center,
                        angle: .degrees(t * 360))
                    )
                    .opacity(1 - t)
                  } keyframes: { _ in
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: 0.6)
                  }
              }
          }
        }
        .animation(reduce ? nil : .easeOut(duration: 0.23), value: marked)
        .keyframeAnimator(initialValue: 1.0, trigger: pulse) { view, n in
          view.scaleEffect(reduce ? 1 : n)
        } keyframes: { _ in
          SpringKeyframe(1.04, duration: 0.16, spring: .snappy)
          SpringKeyframe(1, duration: 0.25, spring: .bouncy)
        }
    }.buttonStyle(LiftStyle()).opacity(dim ? 0.42 : 1).accessibilityLabel(title)
      .simultaneousGesture(DragGesture(minimumDistance: 0).updating($down) { _, s, _ in s = true })
      .onChange(of: down) { _, on in if on { press += 1 } }
      .sensoryFeedback(.impact(weight: .light), trigger: press)
      .sensoryFeedback(.success, trigger: pulse)
      .task(id: pulse) {
        guard pulse != 0 else { return }
        do { try await Task.sleep(for: .milliseconds(520)) } catch { return }
        marked = false
      }
  }
}

/// Keep effects on the containing screen after a List reuses the source cell.
struct Flight: Identifiable {
  let id = UUID()
  let start = Date.now
  let source: CGRect
  let target: CGPoint?
  let tint: Color
}
@MainActor @Observable final class Flights {
  var items: [Flight] = []
  var target = CGPoint.zero
  func launch(_ rect: CGRect, _ tint: Color, dust: Bool = false) {
    guard rect.width > 0, !UIAccessibility.isReduceMotionEnabled else { return }
    let event = Flight(source: rect, target: dust ? nil : target, tint: tint)
    items.append(event)
    Task {
      try? await Task.sleep(for: .milliseconds(640))
      items.removeAll { $0.id == event.id }
    }
  }
}

struct MetricTrailOverlay: View {
  let flights: Flights
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    GeometryReader { geo in
      if !reduce {
        ForEach(flights.items) { event in
          let frame = geo.frame(in: .global)
          let source = event.source.offsetBy(dx: -frame.minX, dy: -frame.minY)
          if let dest = event.target {
            TimelineView(.animation) { time in
              let t = time.date.timeIntervalSince(event.start) / 0.56
              Canvas { ctx, _ in
                let a = CGPoint(x: source.midX, y: source.midY)
                let b = CGPoint(x: dest.x - frame.minX, y: dest.y - frame.minY)
                let bend = min(144, abs(a.y - b.y) * 0.65)
                for i in 0..<38 {
                  let u = t * 1.3 - Double(i) * 0.008
                  guard (0...1).contains(u) else { continue }
                  let x = a.x + (b.x - a.x) * u + sin(.pi * u) * bend
                  let y = a.y + (b.y - a.y) * u * u
                  let r = 4.8 * (1 - Double(i) / 39)
                  ctx.opacity = r / 5
                  ctx.fill(
                    Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                    with: .color(i < 4 ? .white : event.tint))
                }
              }.shadow(color: event.tint, radius: 4)
            }
          } else {
            DustDissolve(event: event, source: source)
          }
        }
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct DustDissolve: View {
  let event: Flight
  let source: CGRect
  @State private var appeared = Date.now
  var body: some View {
    TimelineView(.animation) { clock in
      let t = max(0, clock.date.timeIntervalSince(appeared)) / 0.48
      Canvas { ctx, _ in
        let palette: [Color] = [event.tint, .surface, .muted, event.tint, .elevated]
        for i in 0..<(source.height > 120 ? 1060 : 545) {
          let x = Double(i * 137 % 509) / 509
          let y = Double(i * 211 % 541) / 541
          let age = max(0, (t - (1 - x) * 0.37) / 0.63)
          guard age < 1 else { continue }
          let noise = sin(Double(i) * 37.51)
          let px = source.minX + source.width * x - age * (26 + 52 * noise)
          let py = source.minY + source.height * y - age * (44 + 53 * cos(Double(i) * 1.88))
          let r = (4.1 + noise * 2.2) * (1 - age * age)
          ctx.opacity = (1 - age) * 0.95
          ctx.fill(
            Path(ellipseIn: CGRect(x: px, y: py, width: r, height: r)), with: .color(palette[i % 5])
          )
        }
      }
    }
  }
}

struct IconBloom: View {
  let category: Category?
  var size: CGFloat = 38
  var trigger: Int
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    let reduce = reduce
    Color.clear.frame(width: size, height: size)
      .keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, p in
        view.overlay {
          Badge(category: category, size: size, fill: reduce ? 1 : min(1, 0.14 + p * 2.2))
        }.scaleEffect(reduce ? 1 : 1 + 0.17 * sin(p * .pi * 2) * (1 - p))
          .background {
            if !reduce && p < 1 {
              Burst(tint: category?.pigment.color ?? .gain, progress: p, count: 23, spread: size)
                .frame(width: size * 2.4, height: size * 2.4)
            }
          }
      } keyframes: { _ in
        MoveKeyframe(0)
        LinearKeyframe(1, duration: 0.48)
      }
  }
}

private struct Burst: View {
  let tint: Color
  let progress: Double
  let count: Int
  let spread: Double
  var body: some View {
    Canvas { ctx, size in
      for i in 0..<count {
        let angle = Double(i) * 2.39996
        let distance = spread * (0.3 + 0.8 * sqrt(progress)) * (0.72 + 0.25 * cos(Double(i) * 37))
        let r = (2 + Double(i % 4)) * (1 - progress)
        let x = size.width / 2 + cos(angle) * distance
        let y = size.height / 2 + sin(angle) * distance
        ctx.fill(
          Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
          with: .color(i % 4 == 0 ? .white : tint))
      }
    }.allowsHitTesting(false)
  }
}

struct HoldToDelete: View {
  let title: String
  let action: () -> Void
  @State private var progress = 0.0
  @State private var confirm = false
  @GestureState private var pressing = false
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    Label("Hold to " + title, systemImage: "trash")
      .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 46)
      .foregroundStyle(!reduce && progress > 0.65 ? Color.white : Color.red)
      .background(alignment: .leading) {
        GeometryReader { g in
          Color.red.frame(width: reduce ? 0 : max(0, g.size.width * progress))
        }
      }.background(.red.opacity(0.11), in: Capsule()).clipShape(Capsule()).contentShape(Capsule())
      .gesture(
        DragGesture(minimumDistance: 0).updating($pressing) { v, state, _ in
          state = hypot(v.translation.width, v.translation.height) < 22
        }
      )
      .task(id: pressing) {
        guard pressing else {
          progress = 0
          return
        }
        let generator = UIImpactFeedbackGenerator(style: .medium)
        for step in 1...12 {
          do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
          guard pressing else { return }
          withAnimation(reduce ? nil : .linear(duration: 0.09)) { progress = Double(step) / 12 }
          if [1, 5, 8, 10, 11, 12].contains(step) { generator.impactOccurred(intensity: progress) }
        }
        action()
      }
      .accessibilityAddTraits(.isButton).accessibilityAction { confirm = true }
      .confirmationDialog(title + "?", isPresented: $confirm) {
        Button(title, role: .destructive, action: action)
      }
  }
}

struct CelestialThemeToggle: View {
  @Binding var look: Int
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    let dark = look == 2 || (look == 0 && scheme == .dark)
    HStack(spacing: 12) {
      HStack(spacing: 0) {
        ForEach(1...2, id: \.self) { option in
          let selected = dark == (option == 2)
          Button {
            look = option
          } label: {
            HStack(spacing: 5) {
              Image(systemName: option == 1 ? "sun.max.fill" : "moon.stars.fill")
                .foregroundStyle(
                  selected ? (dark ? Color(rgb: 0xCCDBFF) : Color(rgb: 0xB26000)) : .muted)
              Text(option == 1 ? "Light" : "Dark").font(.subheadline.bold())
            }.frame(maxWidth: .infinity, minHeight: 40).contentShape(Capsule())
          }.buttonStyle(.plain).accessibilityAddTraits(look == option ? .isSelected : [])
        }
      }.background {
        GeometryReader { geo in
          Capsule().fill(dark ? Color(rgb: 0x263B70) : Color(rgb: 0xFFEAC1))
            .overlay {
              Capsule().strokeBorder(.white.opacity(0.36))
            }.shadow(color: (dark ? Color.blue : Color.orange).opacity(0.36), radius: 6)
            .frame(width: max(0, geo.size.width / 2))
            .offset(x: dark ? geo.size.width / 2 : 0)
        }
      }.padding(3).background(Color.elevated, in: Capsule())
      Button("Auto") { look = 0 }.font(.subheadline.bold()).buttonStyle(.bordered)
        .tint(look == 0 ? .ocean : .muted).accessibilityLabel("Follow system appearance")
        .accessibilityAddTraits(look == 0 ? .isSelected : [])
    }.animation(reduce ? nil : .spring(duration: 0.45, bounce: 0.23), value: dark)
      .sensoryFeedback(.selection, trigger: look)
  }
}

struct MilestoneBadgeStack: View {
  var symbol: String
  var celebrate: Bool
  @State private var ready = false
  @State private var burst = 0
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    ZStack {
      ForEach(-1...1, id: \.self) { i in
        let front = i == 0
        let metal =
          i == -1 ? Color(rgb: 0x9AB8DB) : front ? Color(rgb: 0x4FF0B4) : Color(rgb: 0xFED697)
        let shades = [Color.white, metal, metal.mix(with: .black, by: 0.68), metal, .white, metal]
        ZStack {
          Circle().fill(metal.mix(with: .black, by: 0.56)).offset(y: 7)
          Circle().fill(AngularGradient(colors: shades, center: .center)).brushed(0.5)
          Circle().fill(
            LinearGradient(
              colors: [metal, .black.opacity(0.93)], startPoint: .topLeading,
              endPoint: .bottomTrailing)
          )
          .overlay(Circle().strokeBorder(.white.opacity(0.67), lineWidth: 1.4)).padding(8)
          Image(systemName: front ? symbol : i < 0 ? "chart.line.uptrend.xyaxis" : "star.fill")
            .font(.system(size: front ? 54 : 34, weight: .bold)).foregroundStyle(.white.gradient)
            .shadow(color: .black.opacity(0.5), radius: 1, y: 3)
        }.frame(width: front ? 136 : 100, height: front ? 136 : 100)
          .shadow(color: .black.opacity(0.5), radius: 12, y: 14)
          .rotation3DEffect(
            .degrees(!ready && !reduce ? 68 : Double(i) * 28 - 9), axis: (x: 0.4, y: 1, z: 0.35)
          )
          .offset(x: ready || reduce ? CGFloat(i) * 89 : 0, y: front ? -14 : 14)
          .scaleEffect(ready || reduce ? 1 : 0.55)
          .zIndex(front ? 1 : 0)
          .animation(
            reduce ? nil : .spring(duration: 0.74, bounce: 0.32).delay(front ? 0 : 0.08),
            value: ready)
      }
    }.frame(maxWidth: .infinity, minHeight: 190)
      .background {
        if !reduce {
          Color.clear.keyframeAnimator(initialValue: 1.0, trigger: burst) { v, p in
            v.overlay { if p < 1 { Burst(tint: .gain, progress: p, count: 112, spread: 245) } }
          } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: 1.05)
          }
        }
      }
      .onAppear { ready = true }
      .onChange(of: celebrate, initial: true) { _, on in if on { burst += 1 } }
      .onTapGesture { if celebrate { burst += 1 } }
      .accessibilityHidden(true)
  }
  static var backdrop: some View {
    RadialGradient(
      colors: [Color(rgb: 0x125947), Color(rgb: 0x09251F), Color(rgb: 0x070B0E)],
      center: .top, startRadius: 0, endRadius: 510
    ).ignoresSafeArea()
  }
}
