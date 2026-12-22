import SwiftUI

struct TransferDial: View {
  @Binding var digits: DecimalPad
  @Binding var from: Int
  @Binding var to: Int
  let optional: Bool
  let shake: Int
  let dismissKeyboard: () -> Void
  let canSwap: Bool
  let swapAccounts: () -> Void
  @State private var flips = 0

  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var drag = DialDrag()
  @GestureState private var scrubbing = false
  @ScaledMetric private var amountSize: CGFloat = 48

  var body: some View {
    let preview = scrubbing ? drag.preview(for: digits) : nil
    let amount = preview ?? digits.cents
    VStack(spacing: -16) {
      AccountPicker(title: "From", id: $from, transferTint: flips.isMultiple(of: 2) ? .ocean : .gain)
        .padding(.trailing, 43)
        .padding(.horizontal, 9).padding(.bottom, 16)
        .background(Color.elevated, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 7)
      VStack(spacing: 0) {
        AccountPicker(title: "To", id: $to, optional: optional,
          transferTint: flips.isMultiple(of: 2) ? .gain : .ocean, excluding: from)
          .padding(.trailing, 43)
          .padding(.horizontal, 16)
        Text(preview.map { DecimalPad(cents: $0).display } ?? digits.display)
          .font(.system(size: min(amountSize, 64), weight: .semibold, design: .rounded))
          .monospacedDigit().lineLimit(1).minimumScaleFactor(0.32)
          .contentTransition(reduce ? .identity : .numericText(value: Double(amount)))
          .animation(reduce ? nil : .snappy(duration: 0.16), value: amount)
          .modifier(Shake(count: reduce ? 0 : CGFloat(shake)))
          .animation(reduce ? nil : .linear(duration: 0.32), value: shake)
          .padding(.horizontal, 12).onTapGesture(perform: dismissKeyboard)
          .accessibilityHidden(true)
        TransferScale(position: CGFloat(amount) / CGFloat(DialDrag.step))
          .animation(reduce ? nil : .smooth(duration: 0.11), value: preview)
          .frame(height: 68).contentShape(Rectangle())
          .simultaneousGesture(scrub)
          .onChange(of: scrubbing) { _, active in
            if !active { drag = DialDrag() }
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Transfer amount")
          .accessibilityIdentifier("transferDial")
          .accessibilityValue(money(amount))
          .accessibilityHint("Adjust by five dollars or use the keypad for an exact amount.")
          .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(by: 1)
            case .decrement: adjust(by: -1)
            @unknown default: break
            }
          }
          .sensoryFeedback(.selection, trigger: preview) { _, new in new != nil }
      }
      .background {
        RoundedRectangle(cornerRadius: 23).fill(Color.surface).brushed(0.23)
          .shadow(color: .black.opacity(0.12), radius: 6, y: -2)
      }
      .overlay(RoundedRectangle(cornerRadius: 23).strokeBorder(Color.hairline))
    }.overlay(alignment: .topTrailing) {
      Button {
        withAnimation(reduce ? nil : .spring(duration: 0.42, bounce: 0.19)) {
          swapAccounts()
          flips += 1
        }
      } label: {
        Image(systemName: canSwap ? "arrow.up.arrow.down" : "arrow.down")
          .rotationEffect(.degrees(reduce ? 0 : Double(flips) * 180))
          .font(.subheadline.bold()).frame(width: 44, height: 44)
          .background(.thinMaterial, in: Circle())
      }.buttonStyle(Press()).disabled(!canSwap).opacity(canSwap ? 1 : 0.38)
        .accessibilityLabel("Swap accounts").padding(.trailing, 10).padding(.top, 26)
        .sensoryFeedback(.selection, trigger: flips)
    }
  }

  private var scrub: some Gesture {
    DragGesture(minimumDistance: 12)
      .updating($scrubbing) { _, active, _ in active = true }
      .onChanged { value in drag.update(value.translation, digits: digits) }
      .onEnded { _ in
        // Only accept the last visible tick. Cancellation discards the gesture state.
        guard let amount = drag.preview(for: digits) else { return }
        digits = DecimalPad(cents: amount)
        dismissKeyboard()
      }
  }

  private func adjust(by steps: Int) {
    let amount = DialDrag.adjusted(digits.cents, by: steps)
    if amount != digits.cents { digits = DecimalPad(cents: amount) }
  }
}

struct DialDrag {
  static let maximum = 1_000_000_000_000
  static let step = 500
  static let spacing: CGFloat = 10
  private var origin: DecimalPad?
  private var cancelled = false
  private var ticks = 0

  mutating func update(_ translation: CGSize, digits: DecimalPad) {
    guard !cancelled else { return }
    let x = translation.width
    let y = abs(translation.height)
    if origin == nil {
      guard max(abs(x), y) >= 12 else { return }
      guard abs(x) > 2 * y else { cancelled = true; return }
      origin = digits
    }
    if y > max(24, abs(x)) || digits.text != origin?.text { cancelled = true }
    // Pulling the scale left brings larger values under the fixed index.
    let distance = max(0, abs(x) - 7)
    ticks = (x < 0 ? 1 : -1) * Int((distance / Self.spacing).rounded())
  }

  func preview(for digits: DecimalPad) -> Int? {
    guard !cancelled, let origin, origin.text == digits.text, ticks != 0 else { return nil }
    let value = Self.adjusted(origin.cents, by: ticks)
    return value == origin.cents ? nil : value
  }

  static func adjusted(_ cents: Int, by ticks: Int) -> Int {
    min(maximum, max(0, cents + ticks * step))
  }
}

private struct TransferScale: View, Animatable {
  nonisolated var position: CGFloat
  nonisolated var animatableData: CGFloat {
    get { position }
    set { position = newValue }
  }

  var body: some View {
    Canvas { context, size in
      let mid = size.width / 2
      let radius = max(240, mid * 1.8)
      let count = Int(mid / DialDrag.spacing) + 2
      let center = Int(position.rounded())
      let last = DialDrag.maximum / DialDrag.step
      for tick in max(0, center - count)...max(0, center + count) where tick <= last {
        let angle = (CGFloat(tick) - position) * DialDrag.spacing / radius
        let major = tick.isMultiple(of: 10)
        var mark = context
        mark.translateBy(x: mid, y: radius + 12)
        mark.rotate(by: .radians(Double(angle)))
        mark.translateBy(x: 0, y: -radius)
        mark.opacity = tick <= center ? 0.95 : 0.48
        let rect = CGRect(x: -0.8, y: 0, width: 1.6, height: major ? 20 : 11)
        mark.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(.primary))
        if major {
          let label = Text((tick * DialDrag.step / 100).formatted())
            .font(.system(size: 11, weight: .medium).monospacedDigit())
          mark.draw(label, at: CGPoint(x: 0, y: 33))
        }
      }
    }
    .mask(LinearGradient(
      colors: [.clear, .white, .white, .clear], startPoint: .leading, endPoint: .trailing))
    .overlay(alignment: .top) {
      Capsule().fill(Color.gain).frame(width: 3, height: 32).padding(.top, 4)
    }
  }
}
