import SwiftUI

enum ConcentricRadius {
  static func inner(
    _ radius: CGFloat, padding: CGFloat, border: CGFloat = 0, natural: CGFloat? = nil
  ) -> CGFloat {
    guard radius > 0 else { return 0 }
    let inset = max(0, padding + border)
    let t = min(1, max(0, (inset / radius - 0.5) * 2))
    let r = max(radius / 2, radius - inset)
    return r + ((natural ?? radius) - r) * t * t * (3 - 2 * t)
  }
}
extension Color {
  init(rgb: Int) {
    self.init(
      red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
  static func adaptive(_ light: Int, _ dark: Int) -> Color {
    Color(
      uiColor: UIColor { trait in
        UIColor(Color(rgb: trait.userInterfaceStyle == .dark ? dark : light))
      })
  }
  static var canvas: Color { TallyTheme.current.canvas }
  static var surface: Color { TallyTheme.current.surface }
  static var elevated: Color { TallyTheme.current.elevated }
  static let popover = adaptive(0xFFFFFF, 0x252C36)
  static let hairline = adaptive(0, 0xFFFFFF).opacity(0.08)
  static let muted = adaptive(0x596271, 0xA6AFBE)
  static let gain = adaptive(0x087960, 0x62DBB2)
  static let ocean = adaptive(0x205CBE, 0x86B7FF)
  static let accents: [Color] = [
    .ocean, .gain, .adaptive(0x7047B8, 0xBEA4FF), .adaptive(0xAA4933, 0xFFA58E),
  ]
}
struct Pigment {
  let r, g, b: Double
  // OKLCH → linear sRGB, clipped to the display gamut before measuring contrast.
  init(hue: Double, lightness: Double = 0.755, chroma: Double = 0.137) {
    let a = chroma * cos(hue * .pi / 180)
    let b = chroma * sin(hue * .pi / 180)
    let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
    let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
    let s = pow(lightness - 0.0894841775 * a - 1.291485548 * b, 3)
    func clip(_ x: Double) -> Double { min(1, max(0, x)) }
    r = clip(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s)
    g = clip(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s)
    self.b = clip(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s)
  }
  var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
  var contrast: Double { max((luminance + 0.05) / 0.05, 1.05 / (luminance + 0.05)) }
  var ink: Color { luminance > 0.179 ? .black : .white }
  var color: Color { Color(.sRGBLinear, red: r, green: g, blue: b) }
}
extension Category {
  var pigment: Pigment {
    let hues: [Double] = [254, 164, 44, 304, 196, 84, 348, 135, 277, 20, 221, 105]
    return Pigment(hue: hues[(Int(id.magnitude % UInt(hues.count)) + 9) % hues.count])
  }
  var symbol: String {
    let names = [
      ("rent", "house.fill"), ("grocer", "basket.fill"), ("din", "fork.knife"),
      ("gas", "fuelpump.fill"), ("subscr", "play.rectangle.fill"), ("shop", "bag.fill"),
      ("insurance", "shield.fill"), ("auto & maintenance", "wrench.and.screwdriver.fill"),
      ("util", "bolt.fill"), ("health", "cross.fill"), ("travel", "airplane"),
      ("card payment", "creditcard.fill"), ("car ", "car.fill"), ("pay", "banknote.fill"),
      ("transport", "car.fill"), ("entertainment", "popcorn.fill"), ("service", "wrench.fill"),
      ("fees", "receipt.fill"), ("gift", "gift.fill"), ("interest", "percent"),
      ("coffee", "cup.and.saucer.fill"), ("food", "fork.knife"), ("pet", "pawprint.fill"),
    ]
    return names.first { name.localizedCaseInsensitiveContains($0.0) }?.1
      ?? ["tag.fill", "arrow.down.left", "arrow.left.arrow.right"][flow]
  }
}
extension View {
  func surface(_ inset: CGFloat = 18, radius: CGFloat = 26) -> some View {
    modifier(StudioPanel(inset: inset, radius: radius))
  }
  func screen() -> some View {
    scrollContentBackground(.hidden).background { StudioSky() }
  }
  func page(_ title: String) -> some View { modifier(PageChrome(title: title)) }
  func feedback() -> some View { modifier(Banner()) }
  func cleanRow() -> some View {
    listRowBackground(Color.clear).listRowInsets(
      .init(top: 0, leading: 20, bottom: 0, trailing: 20))
  }
}
/// The system menu tracks a continuous press-slide-release and cancels off target.
struct QuickEntryButton: View {
  @Environment(Store.self) private var store
  var body: some View {
    Menu {
      Button("Expense", systemImage: "minus.circle") { store.panel = .edit(nil) }
      Button("Income", systemImage: "plus.circle") { store.panel = .newFlow(1) }
      Button("Transfer", systemImage: "arrow.left.arrow.right") { store.panel = .newFlow(2) }
      Divider()
      Button("Scan Receipt", systemImage: "doc.viewfinder") { store.panel = .scanReceipt }
    } label: {
      Label("Add", systemImage: "plus")
    } primaryAction: {
      store.panel = .edit(nil)
    }
    .menuOrder(.fixed)
    .menuIndicator(.hidden)
    .accessibilityIdentifier("newEntry")
    .accessibilityHint("Tap for an expense, or hold for income, transfer and receipt scanning.")
  }
}
struct PageChrome: ViewModifier {
  @Environment(Store.self) var store
  var title: String
  func body(content: Content) -> some View {
    content.modifier(SpringArrival(trigger: store.tab)).screen().navigationTitle(title).navigationBarTitleDisplayMode(.large)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Settings", systemImage: "gearshape") { store.panel = .settings }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("Ask", systemImage: "bubble.left.and.text.bubble.right") {
            store.panel = .ask([], "")
          }
          QuickEntryButton()
        }
      }
  }
}
struct Banner: ViewModifier {
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(Store.self) var store
  func body(content: Content) -> some View {
    content.overlay(alignment: .bottom) {
      if let n = store.toast, store.panel == nil || n.panel == store.panel?.id {
        HStack(spacing: 14) {
          Text(n.title).font(.subheadline.weight(.medium)).lineLimit(4)
          if let undo = n.undo {
            Button("Undo") {
              store.toast = nil
              undo()
            }.bold()
          }
          Button("Dismiss", systemImage: "xmark") { store.toast = nil }.labelStyle(.iconOnly).font(
            .footnote)
        }.padding(.horizontal, 20).padding(.vertical, 14).glassEffect(in: Capsule())
          .padding().padding(.bottom, store.panel == nil ? 64 : store.panel?.id == "edit" ? 68 : 0)
          .transition(.move(edge: .bottom).combined(with: .opacity)).id(n.id)
      }
    }.animation(reduce ? nil : .spring(duration: 0.42, bounce: 0.22), value: store.toast?.id)
  }
}
struct Amount: View {
  @AppStorage("numberFace") private var face = CardLook.Ink.round
  @AppStorage("fineCents") private var small = true
  var value: Int
  @Environment(\.dynamicTypeSize) private var textSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var size: CGFloat = 48
  var plus = false
  var body: some View {
    let size = self.size * (textSize.isAccessibilitySize ? 1.25 : textSize >= .xxLarge ? 1.1 : 1)
    let s = money(value, plus: plus)
    var string = AttributedString(s)
    if small, size >= 30, let range = string.range(of: String(s.suffix(3)), options: .backwards) {
      string[range].font = .system(size: size * 0.66, weight: .semibold, design: face.design)
        .monospacedDigit()
      string[range].foregroundColor = .muted
    }
    return Text(string).font(
      .system(size: size, weight: size >= 30 ? .bold : .semibold, design: face.design)
    )
    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
    .contentTransition(.numericText(value: Double(value))).animation(
      .snappy(duration: 0.28), value: value
    )
    .accessibilityLabel(s)
  }
}
struct Segments: View {
  var titles: [String]
  @Binding var selected: Int
  @State private var leading = 0.0
  @State private var trailing = 1.0
  @Environment(\.accessibilityReduceMotion) private var reduce
  @AppStorage("studioMotion") private var motion = true
  init(_ titles: [String], _ selected: Binding<Int>) {
    self.titles = titles
    _selected = selected
  }
  var body: some View {
    HStack(spacing: 0) {
      ForEach(titles.indices, id: \.self) { i in
        Button {
          selected = i
        } label: {
          Text(titles[i]).font(
            (titles.first == "All" ? Font.caption : Font.subheadline).weight(.semibold)
          ).lineLimit(1).minimumScaleFactor(0.68)
            .foregroundStyle(i == selected ? Color.primary : Color.muted)
            .frame(maxWidth: .infinity, minHeight: 34)
            .contentShape(Rectangle())
        }.buttonStyle(Press(scale: 0.93)).accessibilityAddTraits(i == selected ? .isSelected : [])
      }
    }.frame(height: 34)
      .background {
        GeometryReader { geo in
          let w = geo.size.width / CGFloat(max(1, titles.count))
          Capsule().fill(Color.popover)
            .overlay(Capsule().strokeBorder(Color.ocean.opacity(0.27)))
            .shadow(color: .ocean.opacity(0.23), radius: 6, y: 1)
            .overlay { Sparks(trigger: selected) }
            .frame(width: max(34, (trailing - leading) * w))
            .offset(x: leading * w)
        }
      }.padding(3).background(Color.elevated, in: Capsule())
      .onChange(of: selected, initial: true) { old, new in
        let fast: Animation? = reduce || !motion || old == new ? nil : .spring(duration: 0.29, bounce: 0.11)
        let slow: Animation? = reduce || !motion || old == new ? nil : .spring(duration: 0.48, bounce: 0.19)
        withAnimation(new < old ? fast : slow) { leading = Double(new) }
        withAnimation(new > old ? fast : slow) { trailing = Double(new + 1) }
      }
      .sensoryFeedback(.selection, trigger: selected)
  }
}
struct Press: ButtonStyle {
  @AppStorage("pressDepth") private var depth = 0.03
  var scale: CGFloat = 0.97
  @Environment(\.accessibilityReduceMotion) var reduce
  @AppStorage("studioMotion") private var motion = true
  func makeBody(configuration: Configuration) -> some View {
    let down = configuration.isPressed
    let compression = down && !reduce && motion ? (scale == 0.97 ? depth : 1 - scale) : 0
    configuration.label
      .scaleEffect(x: 1 - compression * 0.70, y: 1 - compression * 1.45)
      .brightness(down ? 0.052 : 0)
      .animation(reduce || !motion ? nil : down ? .smooth(duration: 0.105) : .spring(duration: 0.39, bounce: 0.33),
                 value: down)
  }
}
struct ActionButton: View {
  var title: String
  var symbol = "checkmark"
  var disabled = false
  var action: @MainActor () async throws -> Void
  @Environment(Store.self) var store
  @State private var phase = 0
  @State private var successes = 0
  var body: some View {
    Button {
      phase = 1
      Task {
        do {
          try await action()
          phase = 2
          successes += 1
          try? await Task.sleep(for: .milliseconds(360))
        } catch { store.notice(error.localizedDescription) }
        phase = 0
      }
    } label: {
      HStack {
        Image(systemName: phase == 2 ? "checkmark.circle.fill" : phase == 1 ? "clock" : symbol)
          .contentTransition(.symbolEffect(.replace)).frame(width: 24)
        Text(title).lineLimit(1).minimumScaleFactor(0.77)
      }.font(.headline).frame(maxWidth: .infinity, minHeight: 52)
        .background(.tint, in: Capsule()).foregroundStyle(Color.adaptive(0xFFFFFF, 0x071322))
        .overlay { Sparks(trigger: successes) }.scaleEffect(phase == 2 ? 1.03 : 1).animation(.snappy, value: phase)
    }.buttonStyle(Press()).disabled(disabled || phase != 0).opacity(disabled ? 0.5 : 1)
  }
}
struct Badge: View {
  let category: Category?
  var size: CGFloat = 38
  var fill: CGFloat = 1
  var body: some View {
    let paint = category?.pigment ?? Pigment(hue: 245, chroma: 0.04)
    Image(systemName: category?.symbol ?? "creditcard.fill").font(
      .system(size: size * 0.42, weight: .semibold)
    )
    .foregroundStyle(paint.ink)
    .mask(alignment: .bottom) { Rectangle().scaleEffect(x: 1, y: fill, anchor: .bottom) }
    .frame(width: size, height: size).background(
      paint.color, in: Circle())
  }
}

struct RemoteImage<Fallback: View>: View {
  @Environment(Store.self) var store
  let path: String
  var query: [String: String] = [:]
  var fit = false
  @ViewBuilder var fallback: () -> Fallback
  @State private var loaded: (key: String, image: UIImage)?
  var body: some View {
    let key = path + query.sorted { $0.key < $1.key }.description
    Group {
      if let image = loaded?.key == key ? loaded?.image : store.images.object(forKey: key as NSString) {
        Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
      } else {
        fallback()
      }
    }.task(id: key) {
      if let cached = store.images.object(forKey: key as NSString) {
        loaded = (key, cached)
        return
      }
      loaded = nil
      guard let result = await store.image(key, path: path, query: query), !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.18)) { loaded = (key, result) }
    }
  }
}
enum BillSymbol {
  static func icon(_ name: String) -> String? {
    let words = Set(name.lowercased().split { !$0.isLetter }.map(String.init))
    for (terms, symbol) in [
      (["rent", "mortgage"], "house.fill"), (["insurance", "ins"], "shield.fill"),
      (["electric", "electricity", "utilities", "power"], "bolt.fill"),
      (["water", "sewer"], "drop.fill"), (["wifi", "internet"], "wifi"),
      (["cellular", "phone", "mobile"], "iphone"), (["card"], "creditcard.fill"),
      (["lease", "car", "auto"], "car.fill"), (["tuition"], "graduationcap.fill"),
      (["gym", "fitness"], "dumbbell.fill"), (["subscription", "streaming"], "play.rectangle.fill")
    ] where !words.isDisjoint(with: terms) { return symbol }
    return nil
  }
}

struct Logo: View {
  @AppStorage("merchantStyle") private var logos = 0
  @Environment(Store.self) var store
  var name: String
  var category: Category?
  var account: Int?
  var size: CGFloat = 40
  @ViewBuilder private var placeholder: some View {
    if (category == nil || logos == 2), account == nil, let initial = name.first {
      let hue = name.lowercased().utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
      let paint = Pigment(hue: Double(hue))
      Group {
        if logos != 2, let icon = BillSymbol.icon(name) {
          Image(systemName: icon).font(.system(size: size * 0.47, weight: .semibold))
        } else {
          Text(String(initial).uppercased()).font(.system(size: size * 0.49, weight: .bold, design: .rounded))
        }
      }
        .foregroundStyle(paint.ink).frame(width: size, height: size)
        .background(paint.color.gradient).accessibilityHidden(true)
    } else {
      Badge(category: category, size: size)
    }
  }
  var body: some View {
    Group {
      if store.hiddenLogos.contains(name) || (account == nil && logos != 0) {
        placeholder
      } else {
        let useSlug =
          account == nil && !name.isEmpty && !name.contains("/")
          && !["color", "show", ".", ".."].contains(name)
        let query = account.map { ["account": String($0)] } ?? (useSlug ? [:] : ["name": name])
        RemoteImage(path: useSlug ? "logo/" + name : "logo", query: query, fit: true) {
          placeholder
        }
      }
    }.frame(width: size, height: size).background(.white).clipShape(Circle()).overlay(
      Circle().strokeBorder(Color.hairline))
  }
}
struct Close: ToolbarContent {
  @Environment(\.dismiss) private var dismiss
  var body: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Close", systemImage: "xmark") { dismiss() }
    }
  }
}
