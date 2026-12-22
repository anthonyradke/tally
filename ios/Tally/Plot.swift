import SwiftUI

/// One stable drawing surface for balance history, stacked columns and the
/// two cumulative curves. Selection is a data index, independent of width.
struct Plot: View {
  var values: [Int]
  var previous: [Int] = []
  var labels: [String]
  var columns = false
  var stacks: [[Share]] = []
  var average = false
  var minimumZero = true
  @Binding var selected: Int?
  var pick: ((Int) -> Void)?
  var page: ((Int) -> Void)?
  @Environment(\.colorScheme) var scheme
  @AppStorage("accent") var accent = 0
  var body: some View {
    let count = max(values.count, labels.count, previous.count, 1)
    let color = Color.accents[accent]
    GeometryReader { geo in
      Canvas { ctx, size in
        let w = size.width - 14
        let h = size.height - 33
        let list = values + previous
        let hi = Double(list.max() ?? 0)
        let lo = Double(min(minimumZero ? 0 : Int.max, list.min() ?? 0))
        let span = max(1, hi - lo)
        let top = hi + span * 0.06
        let bottom = lo - (minimumZero ? 0 : span * 0.07)
        let step = w / CGFloat(max(1, columns ? count : count - 1))
        func x(_ i: Int) -> CGFloat { 7 + step * (CGFloat(i) + (columns ? 0.5 : 0)) }
        func y(_ v: Int) -> CGFloat { 6 + h * (top - Double(v)) / max(1, top - bottom) }
        func rule(_ a: CGPoint, _ b: CGPoint, _ c: Color, _ dash: [CGFloat] = []) {
          var p = Path()
          p.move(to: a)
          p.addLine(to: b)
          ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: 1, dash: dash))
        }
        for j in 0...3 {
          let yy = 6 + h * Double(j) / 3
          rule(.init(x: 7, y: yy), .init(x: w + 7, y: yy), .hairline, j == 3 ? [] : [3, 4])
        }
        for (i, label) in labels.enumerated() where !label.isEmpty {
          let anchor: UnitPoint =
            columns ? .center : i == 0 ? .leading : i == count - 1 ? .trailing : .center
          let title = Text(label).font(.caption2.weight(.medium)).foregroundStyle(Color.muted)
          if columns && label.count > 2 {
            let width = max(1, step - 4)
            let measured = ctx.resolve(title).measure(in: CGSize(width: 1000, height: 30))
            let scale = max(0.78, min(1, width / max(1, measured.width)))
            var axis = ctx
            axis.translateBy(x: x(i), y: size.height - 12)
            axis.scaleBy(x: scale, y: scale)
            if measured.width * scale <= width + 0.01 {
              axis.draw(title, at: .zero, anchor: .center)
            } else {
              axis.draw(title, in: CGRect(x: -width / scale / 2, y: -10 / scale,
                                          width: width / scale, height: 22 / scale))
            }
          } else {
            ctx.draw(title, at: .init(x: x(i), y: size.height - 9), anchor: anchor)
          }
        }
        func dots(_ i: Int, _ v: Int, _ c: Color) {
          let pt = CGPoint(x: x(i), y: y(v))
          for (r, fill) in [(6.0, Color.surface), (4.1, c)] {
            ctx.fill(
              Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
              with: .color(fill))
          }
        }
        func curve(_ series: [Int], _ prior: Bool) {
          guard !series.isEmpty else { return }
          var p = Path()
          for (i, v) in series.enumerated() {
            let pt = CGPoint(x: x(i), y: y(v))
            if i == 0 {
              p.move(to: pt)
            } else {
              let mid = pt.x - step * 0.5
              p.addCurve(
                to: pt, control1: .init(x: mid, y: y(series[i - 1])),
                control2: .init(x: mid, y: pt.y))
            }
          }
          if !prior {
            var area = p
            area.addLine(to: .init(x: x(series.count - 1), y: h + 6))
            area.addLine(to: .init(x: x(0), y: h + 6))
            area.closeSubpath()
            ctx.fill(
              area,
              with: .linearGradient(
                Gradient(colors: [color.opacity(0.21), color.opacity(0)]), startPoint: .zero,
                endPoint: .init(x: 0, y: h + 6)))
          }
          ctx.stroke(
            p, with: .color(prior ? .secondary.opacity(0.75) : color),
            style: StrokeStyle(
              lineWidth: prior ? 1.7 : 3, lineCap: .round, lineJoin: .round,
              dash: prior ? [4, 5] : []))
        }
        if columns {
          let width = min(38, step * 0.66)
          for (i, v) in values.enumerated() {
            let rect = CGRect(
              x: x(i) - width / 2, y: min(y(v), y(0)), width: width,
              height: max(2, abs(y(0) - y(v))))
            let shape = Path(roundedRect: rect, cornerRadius: min(width * 0.28, 6))
            var layer = ctx
            layer.clip(to: shape)
            layer.opacity = selected == nil || selected == i ? 1 : 0.38
            layer.fill(shape, with: .color(v == 0 ? .secondary.opacity(0.22) : color))
            if stacks.indices.contains(i) {
              var total = 0
              for s in stacks[i] where s.value > 0 {
                let a = y(total)
                total += s.value
                layer.fill(
                  Path(CGRect(x: rect.minX, y: y(total), width: width, height: a - y(total))),
                  with: .color(s.category.pigment.color))
              }
            }
          }
          if average {
            let pos = y(values.mean)
            rule(.init(x: 0, y: pos), .init(x: w + 14, y: pos), .primary.opacity(0.66), [5, 4])
          }
        } else {
          curve(previous, true)
          curve(values, false)
          if let i = selected {
            rule(.init(x: x(i), y: 0), .init(x: x(i), y: h + 6), .secondary)
            if previous.indices.contains(i) { dots(i, previous[i], .secondary) }
          }
          let i = selected ?? (values.count - 1)
          if values.indices.contains(i) { dots(i, values[i], color) }
        }
      }.contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { event in
            let f = (event.location.x - 7) / max(1, geo.size.width - 14)
            let i = columns ? Int(f * CGFloat(count)) : Int((f * CGFloat(count - 1)).rounded())
            selected = min(max(i, 0), max(0, values.count - 1))
          }.onEnded { event in
            if let page, abs(event.translation.width) > 65, abs(event.velocity.width) > 240 {
              page(event.translation.width < 0 ? 1 : -1)
              selected = nil
            } else if let selected {
              pick?(selected)
            }
          })
    }.sensoryFeedback(.selection, trigger: selected)
      .accessibilityElement().accessibilityLabel("Chart")
      .accessibilityValue(
        money(
          selected.flatMap { values.indices.contains($0) ? values[$0] : nil } ?? values.last ?? 0)
      )
      .accessibilityAdjustableAction { dir in
        selected = max(
          0, min(values.count - 1, (selected ?? values.count - 1) + (dir == .increment ? 1 : -1)))
      }
  }
}

struct StepperTitle: View {
  var title: String
  var back = true
  var next: Bool
  var move: (Int) -> Void
  var body: some View {
    HStack {
      Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
      Spacer()
      ForEach([-1, 1], id: \.self) { n in
        Button(n < 0 ? "Previous" : "Next", systemImage: n < 0 ? "chevron.left" : "chevron.right") {
          move(n)
        }
        .labelStyle(.iconOnly).font(.subheadline.bold()).frame(width: 36, height: 36)
        .disabled(n < 0 ? !back : !next)
      }
    }
  }
}

struct CurvedArcScrubber: View {
  let count: Int
  @Binding var selection: Int?
  var body: some View {
    GeometryReader { geo in
      Canvas { ctx, size in
        for i in 0..<count {
          let u = Double(i) / Double(max(1, count - 1))
          let x = 6 + u * (size.width - 12)
          let y = 13 - 6 * sin(u * .pi)
          let active = i == selection
          let h = active ? 11.0 : i % 5 == 0 ? 7.0 : 4.0
          var tick = Path()
          tick.move(to: CGPoint(x: x, y: y))
          tick.addLine(to: CGPoint(x: x + (u - 0.5) * h * 0.55, y: y + h))
          ctx.stroke(
            tick, with: .color(active ? .ocean : .muted.opacity(0.52)),
            style: .init(lineWidth: active ? 3 : 1.5, lineCap: .round))
        }
      }.contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { drag in
            guard count > 0 else { return }
            let fraction = (drag.location.x - 6) / max(1, geo.size.width - 12)
            selection = max(0, min(count - 1, Int((fraction * CGFloat(count - 1)).rounded())))
          })
    }.frame(height: 27).accessibilityHidden(true)
  }
}
