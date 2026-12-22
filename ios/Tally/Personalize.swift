import SwiftUI

struct StudioLink: View {
  @AppStorage("accent") private var accent = 0
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    NavigationLink {
      Personalize()
    } label: {
      HStack(spacing: 15) {
        ZStack {
          ForEach(0..<3) { i in
            let hue = Double((i * 94 + 192 + accent * 29) % 360) / 360
            RoundedRectangle(cornerRadius: 7)
              .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.72, brightness: 1),
                                            Color(hue: hue, saturation: 1, brightness: 0.44)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
              .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.53)))
              .frame(width: 38, height: 49)
              .rotationEffect(.degrees(Double(i - 1) * (accent.isMultiple(of: 2) ? 17 : 23)), anchor: .bottom)
              .offset(x: CGFloat(i - 1) * 9)
          }
        }.frame(width: 80, height: 64).animation(reduce ? nil : .bouncy, value: accent).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("Personalize").font(.headline)
          Text("Cards, charts, motion & more").font(.footnote).foregroundStyle(Color.muted)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.caption.bold())
      }.contentShape(Rectangle())
    }.buttonStyle(Press()).accessibilityIdentifier("personalize")
  }
}

struct Personalize: View {
  @Environment(Store.self) private var store
  @State private var selected: Account?
  @AppStorage("studioMotion") private var motion = true
  @AppStorage("panelStyle") private var style = 1
  @AppStorage("panelRadius") private var corners = 26.0
  @AppStorage("numberFace") private var face = CardLook.Ink.round
  @AppStorage("fineCents") private var cents = true
  @AppStorage("walletExpanded") private var expanded = false
  @AppStorage("walletSummary") private var summary = true
  @AppStorage("stackGap") private var gap = 78.0
  @AppStorage("activitySpacing") private var spacing = 11.0
  @AppStorage("merchantStyle") private var logos = 0
  @AppStorage("budgetMeter") private var meter = 1
  @AppStorage("entryPaper") private var paper = 1
  @AppStorage("detailHalo") private var halo = true
  @AppStorage("latestCount") private var rows = 6
  @AppStorage("billCount") private var bills = 3
  @AppStorage("billDates") private var dates = true
  @AppStorage("startPeriod") private var period = 2
  @AppStorage("chartLine") private var line = 0
  @AppStorage("chartWeight") private var weight = 3.0
  @AppStorage("chartFill") private var fill = 0.23
  @AppStorage("chartPoints") private var points = false
  @AppStorage("startTab") private var tab = 0
  @AppStorage("minimizeBar") private var minimize = true
  @AppStorage("pressDepth") private var depth = 0.03
  @AppStorage("studioBackdrop") private var backdrop = 1
  @AppStorage("chartHaptics") private var haptics = true
  @AppStorage("accent") private var accent = 0
  @AppStorage("showIslandReview") private var island = false
  @State private var inspect: Int?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        cardShelf
        panel("Appearance", "paintbrush.fill") {
          ThemePicker(accent: $accent)
          picker("Background", ["Plain", "Glow", "Aurora"], $backdrop)
          picker("Panels", ["Solid", "Tinted", "Outline"], $style)
          slider("Corner radius", $corners, 10...34, step: 1)
          Picker("Numbers", selection: $face) {
            ForEach(CardLook.Ink.allCases, id: \.self) { ink in Text(ink.rawValue).tag(ink) }
          }.pickerStyle(.segmented)
          Amount(value: 123456, size: 38).frame(maxWidth: .infinity)
          Toggle("Small cents", isOn: $cents)
        }
        panel("Summary", "rectangle.grid.1x2.fill") {
          picker("Open Tally on", ["Summary", "Activity", "Insights", "Accounts"], $tab)
          picker("Starting period", ["Day", "Week", "Month", "Year"], $period)
          Stepper("Recent entries · \(rows)", value: $rows, in: 0...15)
          Stepper("Upcoming bills · \(bills)", value: $bills, in: 1...8)
          Toggle("Bill date strip", isOn: $dates)
          picker("Budget meters", ["Solid", "Ticks", "Blocks"], $meter)
          Toggle("Collapse tab bar on scroll", isOn: $minimize)
        }
        panel("Charts", "waveform.path.ecg") {
          Plot(values: [100,240,180,225,410,350,580], labels: ["M","T","W","T","F","S","S"], selected: $inspect)
            .frame(height: 120)
          picker("Line", ["Curve", "Straight", "Steps"], $line)
          slider("Stroke", $weight, 1.5...5, step: 0.5)
          slider("Shading", $fill, 0...0.55, step: 0.05)
          Toggle("Show data points", isOn: $points)
          Toggle("Haptic feedback while tracing", isOn: $haptics)
        }
        panel("Activity", "list.bullet") {
          picker("Merchant icons", ["Logo", "Category", "Initial"], $logos)
          slider("Row spacing", $spacing, 5...19, step: 1)
          picker("Transaction details", ["Panel", "Receipt"], $paper)
          Toggle("Light around merchant", isOn: $halo)
          if let e = store.posted.first { EntryRow(entry: e) }
        }
        panel("Interaction", "hand.tap.fill") {
          Toggle("Animated light and motion", isOn: $motion)
          slider("Button press depth", $depth, 0...0.08, step: 0.01)
          Text("Reduce Motion takes priority. Card reflections only follow tilt on an open card.")
            .font(.footnote).foregroundStyle(Color.muted)
          if Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true {
            Toggle("Check-In Live Activity", isOn: $island)
            Text("Show progress counts during a review. Names and amounts stay inside Tally.")
              .font(.footnote).foregroundStyle(Color.muted)
          }
        }
      }.padding(16)
    }.screen().navigationTitle("Personalize").navigationBarTitleDisplayMode(.inline)
      .sheet(item: $selected) { a in CardStudio(account: a, initial: store.cards.looks[a.id]).privacyCover() }
  }

  private var cardShelf: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Card Studio").font(.title2.bold())
      let accounts = store.ledger.accounts.filter(\.active)
      if !accounts.isEmpty {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 14) {
            ForEach(accounts) { account in
              Button { selected = account } label: {
                Card(account: account, compact: true).containerRelativeFrame(.horizontal) { n, _ in n * 0.93 }
              }.buttonStyle(Press()).accessibilityLabel("Customize " + account.name)
            }
          }.scrollTargetLayout().padding(.vertical, 10)
        }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
        Text("Tap a card to design it. Swipe to see the rest.").font(.footnote).foregroundStyle(Color.muted)
      }
      NavigationLink {
        DeckGallery()
      } label: {
        HStack {
          Label("Deck collections", systemImage: "rectangle.stack.fill")
          Spacer()
          Image(systemName: "chevron.right").font(.caption.bold())
        }.font(.headline).frame(minHeight: 44).contentShape(Rectangle())
      }.accessibilityIdentifier("deckGallery")
      Toggle("Show wallet summary", isOn: $summary)
      Toggle("Show full cards", isOn: $expanded)
      if !expanded { slider("Stack spacing", $gap, 78...128, step: 2) }
    }
  }

  private func panel<Content: View>(_ name: String, _ icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Label(name, systemImage: icon).font(.headline).foregroundStyle(.tint)
      content()
    }.surface(16)
  }

  private func picker(_ title: String, _ items: [String], _ value: Binding<Int>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.subheadline.weight(.medium))
      Picker(title, selection: value) {
        ForEach(items.indices, id: \.self) { index in Text(items[index]).tag(index) }
      }.pickerStyle(.segmented)
    }
  }
  private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double) -> some View {
    VStack(spacing: 3) {
      LabeledContent(title, value: value.wrappedValue.formatted(.number.precision(.fractionLength(0...2))))
        .font(.subheadline.monospacedDigit())
      Slider(value: value, in: range, step: step).accessibilityLabel(title)
    }
  }
}
