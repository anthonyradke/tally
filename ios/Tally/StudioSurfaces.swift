import SwiftUI

struct StudioPanel: ViewModifier {
  let inset: CGFloat
  let radius: CGFloat
  @AppStorage("panelRadius") private var rounding = 26.0
  @AppStorage("panelStyle") private var style = 1
  @AppStorage("accent") private var accent = 0
  func body(content: Content) -> some View {
    let theme = TallyTheme.at(accent)
    let shape = RoundedRectangle(cornerRadius: min(radius * rounding / 26, 36), style: .continuous)
    let tint = theme.tint
    return content.padding(inset).background {
      shape.fill(style == 2 ? theme.canvas : theme.surface)
        .overlay {
          if style == 1 {
            shape.fill(LinearGradient(colors: [tint.opacity(0.13), .clear, tint.opacity(0.035)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
          }
        }
    }.overlay {
      shape.strokeBorder(LinearGradient(colors: [tint.opacity(style == 2 ? 0.6 : style == 0 ? 0.09 : 0.35),
        .hairline, tint.opacity(style == 2 ? 0.4 : 0.09)],
        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: style == 2 ? 1.2 : 0.8)
        .allowsHitTesting(false)
    }
  }
}

struct StudioSky: View {
  @AppStorage("studioBackdrop") private var style = 1
  @AppStorage("accent") private var accent = 0
  @AppStorage("studioMotion") private var motion = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.colorScheme) private var scheme
  @State private var open = false
  var body: some View {
    let theme = TallyTheme.at(accent)
    ZStack {
      theme.canvas
      if style != 0 {
        EllipticalGradient(colors: [theme.tint.opacity(scheme == .dark ? 0.23 : 0.14), .clear],
          center: UnitPoint(x: open ? 0.84 : 0.54, y: 0.02), endRadiusFraction: 0.54)
        if style == 2 {
          EllipticalGradient(colors: [Color.purple.opacity(0.18), .clear],
            center: UnitPoint(x: 0.04, y: open ? 0.3 : 0.5), endRadiusFraction: 0.43)
          EllipticalGradient(colors: [Color.mint.opacity(0.14), .clear],
            center: .bottomTrailing, endRadiusFraction: 0.49)
        }
      }
    }.ignoresSafeArea().allowsHitTesting(false)
      .onAppear { withAnimation(reduced || !motion ? nil : .easeOut(duration: 0.94)) { open = true } }
  }
}

struct MerchantHalo: View {
  let color: Color
  @AppStorage("detailHalo") private var enabled = true
  @AppStorage("studioMotion") private var motion = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var revealed = false
  var body: some View {
    if enabled {
      ZStack {
        Circle().fill(RadialGradient(colors: [color.opacity(0.55), .clear], center: .center,
                                     startRadius: 12, endRadius: 76)).frame(width: 152, height: 152)
        ForEach(0..<3) { i in
          Circle().trim(from: 0.09, to: 0.84)
            .stroke(AngularGradient(colors: [.clear, color, color.opacity(0.12), .clear], center: .center),
                    style: StrokeStyle(lineWidth: i == 0 ? 3 : 1.2, lineCap: .round))
            .frame(width: CGFloat(83 + i * 11), height: CGFloat(83 + i * 11))
            .rotationEffect(.degrees(Double(i * 123) + (revealed ? 160 : -65)))
            .scaleEffect(revealed ? 1 : 0.6)
        }
      }.allowsHitTesting(false).accessibilityHidden(true)
        .onAppear { withAnimation(reduced || !motion ? nil : .easeOut(duration: 0.86)) { revealed = true } }
    }
  }
}

struct UpcomingDates: View {
  let items: [Plan.Bill]
  @Binding var selection: String?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var highlight
  var body: some View {
    let byDay = Dictionary(grouping: items, by: \.date)
    let dates = byDay.keys.sorted().prefix(12)
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(dates, id: \.self) { key in
          let chosen = selection == key
          let date = key.day
          let count = byDay[key]?.count ?? 0
          Button {
            withAnimation(reduce ? nil : .spring(duration: 0.37, bounce: 0.16)) {
              selection = chosen ? nil : key
            }
          } label: {
            VStack(spacing: 3) {
              Text(date.label("MMM")).font(.caption.weight(.medium))
              Text(date.label("d")).font(.title3.bold().monospacedDigit())
              HStack(spacing: 2) {
                ForEach(0..<min(count, 4), id: \.self) { _ in
                  Circle().fill(.tint).frame(width: 4, height: 4)
                }
              }.frame(height: 6)
            }.foregroundStyle(.primary).frame(minWidth: 47, minHeight: 68)
              .background {
                if chosen {
                  RoundedRectangle(cornerRadius: 17).fill(Color.ocean.opacity(0.22))
                    .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color.ocean))
                    .matchedGeometryEffect(id: "day", in: highlight)
                } else { RoundedRectangle(cornerRadius: 17).fill(Color.elevated) }
              }
          }.buttonStyle(Press()).accessibilityLabel(date.label("MMMM d, yyyy") + ", \(count) bills")
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
      }
    }.scrollIndicators(.hidden).sensoryFeedback(.selection, trigger: selection)
  }
}
