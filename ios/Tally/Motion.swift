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
          maxSampleOffset: CGSize(width: 8, height: 4), isEnabled: phase < 1 && start != nil
        )
        .layerEffect(
          ShaderLibrary.ditherWave(.float2(g.size), .float(Float(phase))),
          maxSampleOffset: CGSize(width: 3, height: 0), isEnabled: phase < 1 && start != nil)
      }
    } keyframes: { _ in
      MoveKeyframe(0)
      LinearKeyframe(1, duration: 0.82)
    }
  }
}

private struct TouchEdgeGlow: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduce
  let radius: CGFloat
  let finger: CGPoint?
  @State private var origin = CGPoint.zero

  func body(content: Content) -> some View {
    let point = finger ?? origin
    let edge = RoundedRectangle(cornerRadius: radius)
    content.overlay {
      if !reduce {
        edge.strokeBorder(.white, lineWidth: 2)
          .keyframeAnimator(initialValue: 1.0, trigger: finger != nil) { view, phase in
            view.colorEffect(ShaderLibrary.edgeGlow(.float2(point), .float(Float(phase))))
          } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: 0.52)
          }
          .shadow(color: .cyan, radius: 4)
          .background {
            RadialGradient(
              colors: [.cyan.opacity(0.38), .blue.opacity(0.16), .clear],
              center: .center, startRadius: 0, endRadius: 106
            ).frame(width: 212, height: 212).position(point)
              .clipShape(edge)
          }
          .opacity(finger == nil ? 0 : 1)
          .animation(.easeOut(duration: finger == nil ? 0.38 : 0.08), value: finger == nil)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .onChange(of: finger) { _, new in if let new { origin = new } }
  }
}

extension View {
  func brushed(_ strength: Float, tilt: CGPoint = .zero) -> some View {
    visualEffect { v, g in
      v.colorEffect(ShaderLibrary.brushed(.float2(g.size), .float2(tilt), .float(strength)))
    }
  }
  func wave(_ trigger: String) -> some View { modifier(Sweep(trigger: trigger)) }
  fileprivate func touchEdge(_ radius: CGFloat, at finger: CGPoint?) -> some View {
    modifier(TouchEdgeGlow(radius: radius, finger: finger))
  }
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

private struct SpectrumRim: View {
  var radius: CGFloat
  var subtle = false
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30, paused: reduce)) { clock in
      let period = subtle ? 6.0 : 3.2
      let phase = clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
      let light = AngularGradient(
        colors: [
          .cyan, .white, .blue, .indigo, .purple, .pink, .orange, .pink, .indigo, .blue, .cyan,
        ], center: .center, angle: .degrees(reduce ? 0 : phase * 360 / period))
      let shape = RoundedRectangle(cornerRadius: radius)
      shape.strokeBorder(light, lineWidth: subtle ? 1.2 : 2)
        .background {
          shape.strokeBorder(light, lineWidth: subtle ? 3 : 6)
            .blur(radius: subtle ? 4 : 8).opacity(subtle ? 0.35 : 0.74)
        }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct AgentRimModifier: ViewModifier {
  var active: Bool
  var subtle = false
  func body(content: Content) -> some View {
    content.overlay {
      if active { SpectrumRim(radius: 28, subtle: subtle) }
    }
  }
}

private struct LiftDrag {
  let start: CGPoint
  let point: CGPoint
  var rise: CGFloat { max(0, start.y - point.y) }
  var progress: CGFloat { min(1, rise / 68) }
  var ready: Bool { rise >= 68 && abs(point.x - start.x) < 50 }
}

/// The light and thumb sit above sheet and List clipping, only in the touched window.
@MainActor @Observable private final class LiftAura {
  var drag: LiftDrag
  init(_ drag: LiftDrag) { self.drag = drag }
}

private struct LiftLight: View {
  let aura: LiftAura

  var body: some View {
    GeometryReader { proxy in
      let drag = aura.drag
      let p = drag.progress
      let radius = min(58, max(24, proxy.size.width * 0.13))
      let diameter = 150 + 460 * p
      let edge = RoundedRectangle(cornerRadius: radius, style: .continuous)
      ZStack {
        edge.strokeBorder(
          LinearGradient(
            colors: [.white, .purple, .blue, .cyan, .white], startPoint: .top, endPoint: .bottom),
          lineWidth: 4 + 9 * p
        ).blur(radius: 8).opacity(p * 0.92)
        edge.strokeBorder(
          LinearGradient(colors: [.purple, .blue, .cyan], startPoint: .top, endPoint: .bottom),
          lineWidth: 2.5
        ).opacity(p)
        RadialGradient(
          colors: [.cyan.opacity(0.54), .blue.opacity(0.3), .indigo.opacity(0.12), .clear],
          center: .center, startRadius: 8, endRadius: diameter / 2
        ).frame(width: diameter, height: diameter)
          .position(x: drag.point.x, y: drag.start.y)
        ZStack {
          Circle().fill(.white)
          Circle().inset(by: 3).trim(from: 0, to: p)
            .stroke(.cyan, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
          Image(systemName: "arrow.up").font(.title3.bold()).foregroundStyle(Color(rgb: 0x1243A3))
        }
        .frame(width: 46, height: 46).scaleEffect(drag.ready ? 1.17 : 1)
        .shadow(color: .cyan.opacity(0.85), radius: 12, y: 5)
        .animation(.spring(duration: 0.22, bounce: 0.32), value: drag.ready)
        .position(x: drag.point.x, y: drag.point.y - 26)
      }
    }.ignoresSafeArea()
  }
}

/// A scroll can win until the finger rests. Once the hold wins, even an
/// abandoned lift consumes the tap. Only the final release can confirm.
private struct LiftInput: UIViewRepresentable {
  let reduce: Bool
  let track: @MainActor (LiftDrag?) -> Void
  let confirm: @MainActor (CGPoint?) -> Void

  func makeUIView(context: Context) -> Pad { Pad(self) }
  func updateUIView(_ pad: Pad, context: Context) {
    pad.input = self
    pad.isUserInteractionEnabled = context.environment.isEnabled
    if !pad.isUserInteractionEnabled { pad.cancelLift() }
    else if reduce { pad.hideLight() }
  }

  final class Pad: UIView {
    var input: LiftInput
    private var start: CGPoint?
    private var aura: LiftAura?
    private var light: UIView?

    init(_ input: LiftInput) {
      self.input = input
      super.init(frame: .zero)
      let hold = UILongPressGestureRecognizer(target: self, action: #selector(lift))
      hold.minimumPressDuration = 0.26
      hold.allowableMovement = 8
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
      tap.require(toFail: hold)
      addGestureRecognizer(hold)
      addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { return nil }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
      let point = tap.location(in: self)
      if bounds.contains(point) && isUserInteractionEnabled { input.confirm(point) }
    }

    @objc private func lift(_ hold: UILongPressGestureRecognizer) {
      guard let window else { return }
      let point = hold.location(in: window)
      if hold.state == .began { start = point }
      guard let start else { return }
      let drag = LiftDrag(start: start, point: point)
      switch hold.state {
      case .began, .changed:
        input.track(LiftDrag(start: convert(start, from: window), point: convert(point, from: window)))
        if !input.reduce {
          if hold.state == .began {
            let aura = LiftAura(drag)
            self.aura = aura
            let view = UIHostingConfiguration { LiftLight(aura: aura) }.margins(.all, 0)
              .makeContentView()
            view.frame = window.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.alpha = 0
            window.addSubview(view)
            light = view
            UIView.animate(withDuration: 0.16) { view.alpha = 1 }
          }
          aura?.drag = drag
        }
      default:
        self.start = nil
        hideLight()
        input.track(nil)
        if hold.state == .ended && drag.ready && isUserInteractionEnabled { input.confirm(nil) }
      }
    }

    func hideLight() {
      guard let light else { return }
      self.light = nil
      aura = nil
      UIView.animate(withDuration: input.reduce ? 0 : 0.24, animations: {
        light.alpha = 0
      }) { _ in light.removeFromSuperview() }
    }

    func cancelLift() {
      start = nil
      hideLight()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      super.willMove(toWindow: newWindow)
      if newWindow == nil { cancelLift() }
    }
  }
}

private struct LiftStyle: PrimitiveButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.isEnabled) private var enabled
  @Binding var drag: LiftDrag?
  @Binding var tap: CGPoint?

  func makeBody(configuration: Configuration) -> some View {
    let ready = drag?.ready == true
    let p = drag?.progress ?? 0
    let origin = drag.map { CGPoint(x: $0.point.x, y: max(0, $0.point.y)) } ?? tap
    configuration.label
      .opacity(drag == nil ? 1 : 0)
      .overlay {
        if drag != nil {
          Text(ready ? "Release to confirm" : "Lift to confirm")
            .font(.headline).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white)
        }
      }
      .background {
        Capsule().fill(.tint)
          .overlay { if drag != nil { Capsule().fill(Color(rgb: 0x051639)) } }
          .touchEdge(100, at: origin)
          .shadow(color: .blue.opacity(0.24), radius: 6, y: 3)
      }
      .overlay {
        if drag != nil { SpectrumRim(radius: 100) }
      }
      .offset(y: reduce ? 0 : -12 * p)
      .animation(reduce ? nil : .spring(duration: 0.3, bounce: 0.18), value: drag == nil)
      .overlay {
        LiftInput(reduce: reduce, track: { drag = $0 }) { point in
          guard enabled else { return }
          tap = point
          configuration.trigger()
        }.accessibilityHidden(true)
      }
      .onChange(of: enabled) { _, active in if !active { drag = nil } }
      .sensoryFeedback(.impact(weight: .light), trigger: drag != nil) { _, held in held }
      .sensoryFeedback(.selection, trigger: ready) { _, armed in armed }
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { if enabled { configuration.trigger() } }
  }
}

struct LiftConfirmButton: View {
  let title: String
  let symbol: String
  var dim = false
  var finished: (() -> Void)?
  let action: @MainActor () async throws -> Void
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.isEnabled) private var enabled
  @State private var busy = false
  @State private var marked = false
  @State private var drag: LiftDrag?
  @State private var tap: CGPoint?

  var body: some View {
    Button(action: confirm) {
      ZStack {
        Label(title, systemImage: symbol).lineLimit(1).minimumScaleFactor(0.72)
          .padding(.horizontal, 36)
          .frame(maxWidth: .infinity)
          .overlay(alignment: .trailing) {
            Image(systemName: "chevron.up.2").font(.caption.bold())
              .opacity(0.72).padding(.trailing, 18)
          }
          .opacity(busy ? 0 : 1)
        if busy && !marked {
          Text("Working…").lineLimit(1).minimumScaleFactor(0.72)
        }
        Path { path in
          path.move(to: CGPoint(x: 2, y: 12))
          path.addLine(to: CGPoint(x: 10, y: 20))
          path.addLine(to: CGPoint(x: 26, y: 3))
        }
        .trim(from: 0, to: marked ? 1 : 0)
        .stroke(style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        .frame(width: 28, height: 24)
        .opacity(marked ? 1 : 0)
        .animation(marked && !reduce ? .easeOut(duration: 0.26) : nil, value: marked)
      }
      .font(.headline).foregroundStyle(Color.adaptive(0xffffff, 0x061422))
      .frame(maxWidth: .infinity, minHeight: 52)
    }
    .buttonStyle(LiftStyle(drag: $drag, tap: $tap))
    .overlay { if busy && !reduce { SpectrumRim(radius: 100) } }
    .opacity(dim ? 0.42 : 1)
    .disabled(busy)
    .accessibilityLabel(title)
    .accessibilityValue(marked ? "Confirmed" : busy ? "In progress" : "")
    .sensoryFeedback(.success, trigger: marked) { _, success in success }
    .task(id: tap) {
      guard tap != nil else { return }
      do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
      tap = nil
    }
    .onDisappear { drag = nil; tap = nil }
  }

  private func confirm() {
    guard enabled, !busy else { return }
    busy = true
    Task { @MainActor in
      do {
        try await action()
        marked = true
        try? await Task.sleep(for: .milliseconds(reduce ? 240 : 620))
        // Terminal actions dismiss or advance. Keep the check and lock through that transition.
        if let finished { finished(); return }
        marked = false
      } catch {
        store.notice(error.localizedDescription)
      }
      busy = false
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
  let row: UIImage?
}
@MainActor @Observable final class Flights {
  var items: [Flight] = []
  var target = CGPoint.zero
  func launch(_ rect: CGRect, _ tint: Color, dust: Bool = false, row: UIImage? = nil) {
    guard rect.width > 0, !UIAccessibility.isReduceMotionEnabled else { return }
    let event = Flight(source: rect, target: dust ? nil : target, tint: tint, row: row)
    items.append(event)
    Task {
      try? await Task.sleep(for: .milliseconds(830))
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
              let t = max(0, time.date.timeIntervalSince(event.start)) / 0.73
              Canvas { ctx, _ in
                let a = CGPoint(x: source.midX, y: source.midY)
                let b = CGPoint(x: dest.x - frame.minX, y: dest.y - frame.minY)
                let bend = min(144, abs(a.y - b.y) * 0.65)
                for i in 0..<38 {
                  let u = t * 1.3 - Double(i) * 0.008
                  guard (0...1).contains(u) else { continue }
                  let x = a.x + (b.x - a.x) * u + sin(.pi * u) * bend
                  let y = a.y + (b.y - a.y) * u * u + sin(u * 22 + Double(i)) * (1 - u) * Double(i % 9)
                  let r = 4.8 * (1 - Double(i) / 39)
                  ctx.opacity = r / 5
                  ctx.fill(
                    Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                    with: .color(i < 4 ? .white : [event.tint, .cyan, .mint, .indigo][i % 4]))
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
      let t = max(0, clock.date.timeIntervalSince(appeared)) / 0.76
      if let row = event.row {
        Image(uiImage: row).resizable().frame(width: source.width, height: source.height)
          .layerEffect(ShaderLibrary.scatterRow(.float2(source.size), .float(Float(t))),
                       maxSampleOffset: CGSize(width: 68, height: 72))
          .position(x: source.midX, y: source.midY).accessibilityHidden(true)
      }
      Canvas { ctx, _ in
        let palette: [Color] = [event.tint, .surface, .muted, event.tint, .elevated]
        for i in 0..<(event.row == nil ? 545 : 300) {
          let x = Double(i * 137 % 509) / 509
          let y = Double(i * 211 % 541) / 541
          let age = (t - (1 - x) * 0.47) / 0.53
          guard age > 0, age < 1 else { continue }
          let noise = sin(Double(i) * 37.51)
          let px = source.minX + source.width * x - age * (26 + 52 * noise)
          let py = source.minY + source.height * y - age * (44 + 53 * cos(Double(i) * 1.88))
          let r = (3.4 + noise * 2.1) * (1 - age * age)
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
        }.scaleEffect(reduce ? 1 : 1 + 0.32 * sin(p * .pi * 2) * (1 - p))
          .rotationEffect(.degrees(reduce ? 0 : -19 * sin(p * .pi * 2) * (1 - p)))
          .background {
            if !reduce && p < 1 {
              Burst(tint: category?.pigment.color ?? .gain, progress: p, count: 38, spread: size * 1.3)
                .frame(width: size * 2.4, height: size * 2.4)
            }
          }
      } keyframes: { _ in
        MoveKeyframe(0)
        LinearKeyframe(1, duration: 0.65)
      }
  }
}

struct Burst: View {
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

private struct PixelSky: View {
  let moon: Bool
  let selected: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    let ink = moon ? Color(rgb: 0xE4F4FF) : Color(rgb: 0x884000)
    Canvas { context, size in
      let unit = min(size.width, size.height) / 13
      for y in -6...6 {
        for x in -6...6 {
          let r = x*x + y*y
          let star = (x == 4 && abs(y+3) <= 1) || (y == -3 && abs(x-4) <= 1)
          let ray = r >= 22 && r <= 36 && (x == 0 || y == 0 || abs(x) == abs(y))
          guard moon ? (r <= 27 && (x-2)*(x-2) + (y+2)*(y+2) > 20) || star : r <= 11 || ray else { continue }
          let box = CGRect(x: CGFloat(x+6)*unit, y: CGFloat(y+6)*unit, width: unit, height: unit)
          context.fill(Path(box), with: .color(selected ? ink : .muted))
        }
      }
    }.frame(width: 22, height: 22)
      .shadow(color: (moon ? Color.cyan : .orange).opacity(selected ? 0.68 : 0), radius: 5)
      .rotationEffect(.degrees(reduce || selected ? 0 : moon ? 24 : -45))
      .scaleEffect(reduce || selected ? 1 : 0.8)
      .accessibilityHidden(true)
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
              PixelSky(moon: option == 2, selected: selected)
              Text(option == 1 ? "Light" : "Dark").font(.subheadline.bold())
            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Capsule())
          }.buttonStyle(.plain).accessibilityAddTraits(look == option ? .isSelected : [])
        }
      }.background {
        GeometryReader { geo in
          Capsule().fill(LinearGradient(
            colors: dark ? [Color(rgb: 0x395CA8), Color(rgb: 0x1B2151)]
                         : [Color(rgb: 0xFFF6BC), Color(rgb: 0xFFBC70)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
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
      .onTapGesture { if !reduce { burst += 1 } }
      .accessibilityHidden(true)
  }
  static var backdrop: some View {
    RadialGradient(
      colors: [Color(rgb: 0x125947), Color(rgb: 0x09251F), Color(rgb: 0x070B0E)],
      center: .top, startRadius: 0, endRadius: 510
    ).ignoresSafeArea()
  }
}
