import SwiftUI

/// Drawing, taps and scrubbing use the same domain, including empty calendar slots.
struct PlotAxis {
  let count: Int
  let columns: Bool
  let width: CGFloat

  var step: CGFloat { max(1, width - 14) / CGFloat(max(1, columns ? count : count - 1)) }
  func x(_ i: Int) -> CGFloat { 7 + step * (CGFloat(i) + (columns ? 0.5 : 0)) }
  func index(_ x: CGFloat) -> Int {
    let position = (x - 7) / step
    return min(count - 1, max(0, Int(columns ? floor(position) : position.rounded())))
  }
}

extension Category {
  func chartColor(_ scheme: ColorScheme) -> Color {
    scheme == .light ? pigment.color.mix(with: .black, by: 0.28) : pigment.color
  }
}

private struct Inspection: Equatable {
  var horizontal: Bool?
  var index: Int?
}

struct Plot: View {
  @AppStorage("chartLine") private var lineStyle = 0
  @AppStorage("chartWeight") private var weight = 3.0
  @AppStorage("chartFill") private var shading = 0.23
  @AppStorage("chartPoints") private var dots = false
  @AppStorage("chartHaptics") private var haptics = true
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
  var metric = "Balance"
  var pointLabels: [String] = []
  var firstIndex = 0
  var reference: Int?
  var priorLabel = "Previous period"
  var interactive = true
  var illuminated = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @AppStorage("accent") var accent = 0
  @GestureState private var inspection = Inspection()

  private var count: Int { max(values.count, labels.count, previous.count, 1) }
  private var gutter: CGFloat { minimumZero && !columns ? 54 : 0 }
  private var mean: Int? { reference ?? (average && !values.isEmpty ? values.mean : nil) }
  private func valid(_ i: Int) -> Bool { i >= firstIndex && values.indices.contains(i) }

  var body: some View {
    GeometryReader { geo in
      let axis = PlotAxis(count: count, columns: columns, width: geo.size.width - gutter)
      Canvas { context, size in
        draw(&context, size, axis)
      }
      .overlay {
        if illuminated, !columns, let last = values.indices.last, valid(last) {
          let scale = verticalScale(geo.size)
          let line = trace(values, start: firstIndex, axis: axis, y: scale.y)
          let point = CGPoint(x: axis.x(last), y: scale.y(values[last]))
          TraceLight(path: line, point: point, color: TallyTheme.at(accent).tint, inspecting: selected != nil)
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { point in
        let i = axis.index(point.x)
        guard interactive, point.x <= axis.width, valid(i) else { return }
        selected = i
        pick?(i)
      }
      .simultaneousGesture(
        DragGesture(minimumDistance: 14).updating($inspection) { event, state, _ in
          if state.horizontal == nil {
            state.horizontal = abs(event.translation.width) > 1.25 * abs(event.translation.height)
          }
          if state.horizontal == true { state.index = axis.index(event.location.x) }
        }
      )
      .onChange(of: inspection.index) { _, index in
        guard interactive, let index, valid(index) else { return }
        selected = index
      }
    }
    .allowsHitTesting(interactive)
    .sensoryFeedback(.selection, trigger: selected) { _, _ in haptics }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(metric)
    .accessibilityValue(readout)
    .accessibilityAdjustableAction { direction in
      let next = (selected ?? values.count - 1) + (direction == .increment ? 1 : -1)
      if interactive && valid(next) { selected = next }
    }
    .accessibilityHidden(!interactive || values.count <= firstIndex)
  }

  private var readout: String {
    let i = selected ?? values.count - 1
    guard valid(i) else { return "No data" }
    let label = pointLabels.indices.contains(i) ? pointLabels[i] : labels.indices.contains(i) ? labels[i] : ""
    var parts = [label, money(values[i]), "\(i - firstIndex + 1) of \(values.count - firstIndex)"]
    if stacks.indices.contains(i) {
      let refunds = stacks[i].reduce(0) { $0 - min(0, $1.value) }
      if refunds > 0 {
        parts.append(money(values[i] + refunds) + " purchases, " + money(refunds) + " refunds")
      }
    }
    if previous.indices.contains(i) { parts.append(priorLabel + " " + money(previous[i])) }
    if let mean { parts.append("Average " + money(mean)) }
    return parts.joined(separator: ", ")
  }

  private func verticalScale(_ size: CGSize) -> (bounds: (Int, Int, Double, Double), y: (Int) -> CGFloat) {
    let height = max(1, size.height - 38)
    var bounds = values + previous
    if let mean { bounds.append(mean) }
    for stack in stacks {
      bounds.append(stack.reduce(0) { $0 + max(0, $1.value) })
      bounds.append(stack.reduce(0) { $0 + min(0, $1.value) })
    }
    if minimumZero { bounds.append(0) }
    let peak = bounds.max() ?? 0
    let trough = bounds.min() ?? 0
    let high = Double(peak)
    let low = Double(trough)
    let padding = minimumZero ? 0.0 : max(1, (high - low) * 0.07)
    let top = high + padding + (high == low && minimumZero ? 1 : 0)
    let bottom = low - padding
    return ((peak, trough, top, bottom), { value in
      10 + height * (top - Double(value)) / (top - bottom)
    })
  }

  private func trace(_ series: [Int], start: Int, axis: PlotAxis, y: (Int) -> CGFloat) -> Path {
    func x(_ i: Int) -> CGFloat { axis.x(i) }
    var p = Path()
    p.move(to: CGPoint(x: x(start), y: y(series[start])))
    for i in (start + 1)..<series.count {
      if lineStyle != 0 {
        if lineStyle == 2 { p.addLine(to: .init(x: x(i), y: y(series[i - 1]))) }
        p.addLine(to: .init(x: x(i), y: y(series[i])))
        continue
      }
      let mid = x(i) - axis.step * 0.5
      p.addCurve(to: CGPoint(x: x(i), y: y(series[i])),
                 control1: .init(x: mid, y: y(series[i - 1])), control2: .init(x: mid, y: y(series[i])))
    }
    return p
  }

  private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ axis: PlotAxis) {
    let color = TallyTheme.at(accent).tint
    let height = max(1, size.height - 38)
    let right = max(7, axis.width - 7)
    let scale = verticalScale(size)
    let (peak, trough, top, bottom) = scale.bounds
    func y(_ value: Int) -> CGFloat { scale.y(value) }
    func x(_ i: Int) -> CGFloat { axis.x(i) }
    func rule(_ a: CGPoint, _ b: CGPoint, _ c: Color, _ dash: [CGFloat] = []) {
      var p = Path()
      p.move(to: a)
      p.addLine(to: b)
      ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: 1, dash: dash))
    }
    let grid = contrast == .increased ? Color.muted.opacity(0.55) : Color.hairline
    for j in 0...2 {
      let yy = 10 + height * CGFloat(j) / 2
      rule(.init(x: 7, y: yy), .init(x: right, y: yy), grid, [3, 4])
    }
    if bottom <= 0, top >= 0 {
      rule(.init(x: 7, y: y(0)), .init(x: right, y: y(0)), .muted)
    }
    if gutter > 0 {
      for (index, value) in [0, peak, trough].enumerated() where index == 0 || abs(y(value) - y(0)) > 18 {
        let dollars = abs(Double(value)) / 100
        let label = dollars < 1 && dollars != 0 ? money(value)
          : (value < 0 ? "−$" : "$") + dollars.formatted(.number.notation(.compactName).precision(.fractionLength(0)))
        let title = Text(label).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.muted)
        ctx.draw(title, at: .init(x: size.width, y: y(value)), anchor: .trailing)
      }
    }
    var lastEdge: CGFloat = -1
    for (i, label) in labels.enumerated() where !label.isEmpty {
      let title = Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
      let width = ctx.resolve(title).measure(in: CGSize(width: 1000, height: 24)).width
      let center = max(width / 2, min(axis.width - width / 2, x(i)))
      guard center - width / 2 >= lastEdge else { continue }
      ctx.draw(title, at: .init(x: center, y: size.height - 10))
      lastEdge = center + width / 2 + 4
    }
    func dot(_ i: Int, _ v: Int, _ c: Color) {
      for (r, fill) in [(6.0, Color.surface), (4.0, c)] {
        let frame = CGRect(x: x(i) - r, y: y(v) - r, width: 2 * r, height: 2 * r)
        ctx.fill(Path(ellipseIn: frame), with: .color(fill))
      }
    }
    func curve(_ series: [Int], prior: Bool) {
      let start = prior ? 0 : firstIndex
      guard series.indices.contains(start) else { return }
      let p = trace(series, start: start, axis: axis, y: y)
      if !prior {
        let base = minimumZero ? y(0) : height + 10
        var area = p
        area.addLine(to: .init(x: x(series.count - 1), y: base))
        area.addLine(to: .init(x: x(start), y: base))
        area.closeSubpath()
        ctx.fill(area, with: .linearGradient(
          Gradient(colors: [color.opacity(shading), color.opacity(shading * 0.12)]),
          startPoint: .zero, endPoint: .init(x: 0, y: height + 10)))
      }
      if !prior && dots {
        for i in start..<series.count {
          ctx.fill(Path(ellipseIn: CGRect(x: x(i)-3, y: y(series[i])-3, width: 6, height: 6)), with: .color(color))
        }
      }
      ctx.stroke(p, with: .color(prior ? .muted : color),
                 style: StrokeStyle(lineWidth: prior ? 1.8 : weight, lineCap: .round, lineJoin: .round, dash: prior ? [4, 5] : []))
    }
    if columns {
      let width = min(40, axis.step * 0.66)
      for (i, v) in values.enumerated() where valid(i) {
        let stack = stacks.indices.contains(i) ? stacks[i] : []
        let selectedHere = selected == i
        let opacity = selected == nil || selectedHere ? 1.0 : 0.55
        func bar(_ a: Int, _ b: Int, _ fill: Color) {
          guard a != b else { return }
          let rect = CGRect(x: x(i) - width / 2, y: min(y(a), y(b)), width: width, height: abs(y(a) - y(b)))
          let radius = stack.count > 1 ? 0 : min(5, width / 4, rect.height / 2)
          ctx.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(fill.opacity(opacity)))
        }
        if stack.isEmpty {
          bar(0, v, color)
        } else {
          var positive = 0, negative = 0
          for share in stack {
            let a = share.value > 0 ? positive : negative
            bar(a, a + share.value, share.category.chartColor(scheme))
            if share.value > 0 { positive += share.value } else { negative += share.value }
          }
        }
        if selectedHere || v == 0 {
          let r: CGFloat = selectedHere ? 4 : 2
          let marker = CGRect(x: x(i) - r, y: y(v) - r, width: 2 * r, height: 2 * r)
          ctx.fill(Path(ellipseIn: marker), with: .color(selectedHere ? .primary : .muted))
          if selectedHere { ctx.stroke(Path(ellipseIn: marker), with: .color(.surface), lineWidth: 1.5) }
        }
      }
      if let mean {
        rule(.init(x: 7, y: y(mean)), .init(x: right, y: y(mean)), .primary.opacity(0.8), [5, 4])
      }
    } else {
      curve(previous, prior: true)
      curve(values, prior: false)
      if minimumZero, values.count < count, let last = values.indices.last, valid(last) {
        rule(.init(x: x(last), y: 6), .init(x: x(last), y: height + 10), color.opacity(0.6), [2, 4])
        if selected != nil { dot(last, values[last], color) }
      }
      if let i = selected, valid(i) {
        rule(.init(x: x(i), y: 6), .init(x: x(i), y: height + 10), .muted)
        if previous.indices.contains(i) { dot(i, previous[i], .muted) }
      }
      let i = selected ?? (values.count - 1)
      if valid(i) { dot(i, values[i], color) }
    }
  }
}

struct StepperTitle: View {
  var title: String
  var back = true
  var next: Bool
  var today: (() -> Void)?
  var move: (Int) -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: 0) {
        if let today {
          Button("Today", action: today).font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
        }
        ForEach([-1, 1], id: \.self) { n in
          Button { move(n) } label: {
            Image(systemName: n < 0 ? "chevron.left" : "chevron.right")
              .font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }.accessibilityLabel(n < 0 ? "Previous" : "Next")
            .disabled(n < 0 ? !back : !next)
        }
      }
    }
  }
}
