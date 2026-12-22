import SwiftUI

struct CardStudio: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  let account: Account
  @State private var draft: CardLook
  @State private var section = 0
  @State private var previous: CardLook?
  @State private var reset = false
  @State private var shuffles = 0

  init(account: Account, initial: CardLook?) {
    self.account = account
    _draft = State(initialValue: initial ?? CardLook())
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          Card(account: account, focused: true, preview: draft)
            .animation(reduce ? nil : .easeInOut(duration: 0.26), value: draft.art)
            .modifier(SpringArrival(trigger: draft.art))
            .overlay { Sparks(trigger: shuffles) }
            .accessibilityIdentifier("studioPreview")
          HStack {
            Button("Remix", systemImage: "shuffle") {
              previous = draft
              draft.remix()
              shuffles += 1
            }.symbolEffect(.bounce, value: shuffles)
            Button("Undo", systemImage: "arrow.uturn.backward") {
              if let previous { draft = previous; self.previous = nil }
            }.disabled(previous == nil)
            Spacer()
            Menu("More", systemImage: "ellipsis.circle") {
              ForEach(store.ledger.accounts.filter { store.cards.looks[$0.id] != nil && $0.id != account.id }) { other in
                Button("Copy from " + other.name) {
                  guard var copy = store.cards.looks[other.id] else { return }
                  previous = draft
                  copy.balance = draft.balance
                  copy.mask = draft.mask
                  draft = copy
                }
              }
              Button("Restore original card", role: .destructive) { reset = true }
            }.labelStyle(.iconOnly)
          }.buttonStyle(.glass).controlSize(.large)
          Segments(["Art", "Color", "Light", "Details"], $section)
          Group {
            switch section {
            case 0: artwork
            case 1: colors
            case 2: lighting
            default: details
            }
          }.modifier(SpringArrival(trigger: section))
          Text("Saved on this device for " + account.name + ". Restore the original to show its saved picture or bank finish again.")
            .font(.footnote).foregroundStyle(Color.muted)
        }.padding(16)
      }.screen().navigationTitle("Card Studio").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") { store.cards.set(draft, for: account.id); dismiss() }
              .accessibilityIdentifier("saveCardLook")
          }
        }
        .confirmationDialog("Restore this card?", isPresented: $reset) {
          Button("Restore original card", role: .destructive) {
            store.cards.set(nil, for: account.id)
            dismiss()
          }
        }
        .sensoryFeedback(.selection, trigger: draft.art)
    }
  }

  private var artwork: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 14) {
      ForEach(CardLook.Art.allCases, id: \.self) { art in
        let selected = draft.art == art
        Button {
          draft.art = art
        } label: {
          VStack {
            CardPrint(look: sample(art)).frame(height: 57).clipShape(.rect(cornerRadius: 12))
              .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2))
            Text(art.rawValue).font(.caption.bold()).foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
          }
        }.buttonStyle(Press()).accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }

  private func sample(_ art: CardLook.Art) -> CardLook {
    var look = draft
    look.art = art
    return look
  }

  private var colors: some View {
    VStack(spacing: 15) {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 46))]) {
        ForEach(CardLook.palettes.indices, id: \.self) { i in
          let item = CardLook.palettes[i]
          let selected = draft.hue == item.1 && draft.end == item.2
          Button {
            draft.hue = item.1
            draft.end = item.2
          } label: {
            Circle().fill(LinearGradient(colors: [swatch(item.1), swatch(item.2)],
              startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 44, height: 44)
              .overlay { if selected { Image(systemName: "checkmark").bold().foregroundStyle(.white).shadow(radius: 2) } }
          }.buttonStyle(Press()).accessibilityLabel(item.0).accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      control("First hue", $draft.hue, limit: 360)
      control("Second hue", $draft.end, limit: 360)
      control("Brightness", $draft.light)
    }.surface()
  }
  private func swatch(_ hue: Double) -> Color { Color(hue: hue / 360, saturation: 0.85, brightness: 0.95) }

  private func control(_ title: String, _ value: Binding<Double>, limit: Double = 1) -> some View {
    VStack(spacing: 4) {
      LabeledContent(title, value: limit == 360 ? "\(Int(value.wrappedValue))°" : value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
        .font(.subheadline.monospacedDigit())
      Slider(value: value, in: 0...limit).accessibilityLabel(title)
        .tint(limit == 360 ? swatch(value.wrappedValue) : TallyTheme.current.tint)
    }
  }
  private var lighting: some View {
    VStack(spacing: 12) {
      control("Pattern density", $draft.density).disabled(draft.art == .pure)
      control("Reflection", $draft.shine)
      Toggle("Rainbow edge", isOn: $draft.rim)
      Toggle("Mirror pattern", isOn: $draft.mirrored)
      Toggle("Follow device tilt", isOn: $draft.tilt)
      Toggle("Animate when open", isOn: $draft.animate)
      if draft.animate { control("Speed", $draft.speed) }
      Text("Motion pauses in the stack and follows the app and system motion settings.")
        .font(.footnote).foregroundStyle(Color.muted)
    }.surface()
  }
  private var details: some View {
    VStack(spacing: 12) {
      Picker("Lettering", selection: $draft.ink) {
        ForEach(CardLook.Ink.allCases, id: \.self) { ink in
          Text(ink.rawValue).fontDesign(ink.design).tag(ink)
        }
      }.pickerStyle(.segmented)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
        ForEach(CardLook.marks, id: \.self) { icon in
          Button { draft.glyph = icon } label: {
            Image(systemName: icon.isEmpty ? "arrow.counterclockwise" : icon)
              .frame(width: 44, height: 44)
              .background(Color.ocean.opacity(draft.glyph == icon ? 0.25 : 0), in: Circle())
          }.buttonStyle(Press()).accessibilityLabel(icon.isEmpty ? "Account default" : icon.replacingOccurrences(of: ".fill", with: ""))
            .accessibilityAddTraits(icon == draft.glyph ? .isSelected : [])
        }
      }
      Toggle("Oversized emblem", isOn: $draft.watermark)
      Toggle("Bank name", isOn: $draft.institution)
      Toggle("Account suffix", isOn: $draft.mask)
      Toggle("Balance on face", isOn: $draft.balance)
    }.surface()
  }
}
