import SwiftUI

enum DeckCollection: String, CaseIterable {
  case coast = "Pacific"
  case neon = "Nightlife"
  case citrus = "Sorbet"
  case gala = "Black tie"
  case arcade = "Arcade"
  case alpine = "Alpine"

  func design(_ index: Int) -> CardLook {
    let sequence: [(CardLook.Art, Int)]
    switch self {
    case .coast: sequence = [(.silk, 0), (.peaks, 3), (.halo, 5), (.orbit, 10)]
    case .neon: sequence = [(.halo, 1), (.silk, 9), (.prism, 8), (.vinyl, 0)]
    case .citrus: sequence = [(.peaks, 2), (.grid, 6), (.pure, 4), (.prism, 7)]
    case .gala: sequence = [(.holo, 7), (.ripple, 3), (.dust, 4), (.orbit, 11)]
    case .arcade: sequence = [(.pixels, 8), (.grid, 2), (.prism, 6), (.pixels, 9)]
    case .alpine: sequence = [(.peaks, 10), (.silk, 0), (.peaks, 5), (.silk, 6)]
    }
    let pair = sequence[index % sequence.count]
    let color = CardLook.palettes[pair.1]
    var look = CardLook()
    look.hue = color.1
    look.end = color.2
    look.art = pair.0
    look.mirrored = index % 2 == 1
    look.density = self == .arcade ? 0.24 : 0.62
    look.light = self == .gala ? 0.18 : 0.87
    look.rim = self != .gala && self != .alpine
    look.ink = self == .gala ? .classic : self == .arcade ? .technical : .round
    look.speed = self == .arcade ? 0.85 : 0.32
    return look
  }

  func applying(to accounts: [Int], over saved: [Int: CardLook]) -> [Int: CardLook] {
    var next = saved
    for (i, id) in accounts.enumerated() {
      var look = design(i)
      if let old = saved[id] {
        look.glyph = old.glyph
        look.balance = old.balance
        look.institution = old.institution
        look.mask = old.mask
        look.tilt = old.tilt
        look.animate = old.animate
        look.watermark = old.watermark
      }
      next[id] = look
    }
    return next
  }
}

struct DeckGallery: View {
  @Environment(Store.self) private var store
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var selection = DeckCollection.neon
  @State private var confirming = false
  @State private var original: [Int: CardLook]?
  @State private var includeEdited = false
  @State private var applied: DeckCollection?
  @State private var appliedIDs = Set<Int>()
  private var deck: [Account] {
    store.ledger.accounts.filter {
      $0.active && ["cash", "card"].contains($0.kind) &&
      store.cache.faces[String($0.id)]?.art == nil &&
      (includeEdited || appliedIDs.contains($0.id) || store.cards.looks[$0.id] == nil)
    }
  }

  var body: some View {
    let cards = deck
    let proposal = selection.applying(to: cards.map(\.id), over: store.cards.looks)
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 102))], spacing: 14) {
          ForEach(DeckCollection.allCases, id: \.self) { collection in
            Button {
              withAnimation(reduced ? nil : .snappy) { selection = collection }
            } label: {
              VStack {
                ZStack {
                  ForEach(0..<3) { n in
                    CardPrint(look: collection.design(n)).frame(width: 67, height: 43)
                      .clipShape(.rect(cornerRadius: 7))
                      .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.55)))
                      .rotationEffect(.degrees(Double(n - 1) * (collection == selection ? 22 : 10)), anchor: .bottom)
                      .offset(x: CGFloat(n - 1) * 8, y: collection == selection ? -4 : 0)
                  }
                }.frame(height: 64)
                Text(collection.rawValue).font(.caption.bold())
              }.frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(Color.elevated, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(collection == selection ? Color.ocean : .clear, lineWidth: 2))
            }.buttonStyle(Press()).accessibilityAddTraits(collection == selection ? .isSelected : [])
          }
        }.sensoryFeedback(.selection, trigger: selection)
        Toggle("Include my edited cards", isOn: $includeEdited)
        Text("Applies to active cash and credit cards on this device. Picture cards stay as they are.")
          .font(.footnote).foregroundStyle(Color.muted)
        if let applied {
          Label(applied.rawValue + " applied", systemImage: "checkmark.circle.fill")
            .font(.headline).foregroundStyle(Color.gain)
        } else if cards.isEmpty {
          Text("No eligible cards. Edited cards are optional and photos are always kept.").foregroundStyle(Color.muted)
        }
        ForEach(cards) { card in
          Card(account: card, preview: proposal[card.id])
        }
      }.padding()
    }.screen().navigationTitle("Deck collections").navigationBarTitleDisplayMode(.inline)
      .safeAreaInset(edge: .bottom) {
        HStack {
          if let original {
            Button("Undo") {
              store.cards.replace(original)
              self.original = nil
              applied = nil
              appliedIDs = []
            }.buttonStyle(.glass)
          }
          Button("Apply to \(cards.count) " + (cards.count == 1 ? "card" : "cards")) {
            confirming = true
          }.buttonStyle(.glassProminent).disabled(cards.isEmpty)
        }.controlSize(.large).padding(.bottom, 6)
      }
      .confirmationDialog("Apply \(selection.rawValue) to this wallet?", isPresented: $confirming) {
        Button("Apply collection") {
          original = store.cards.looks
          store.cards.replace(proposal)
          applied = selection
          appliedIDs = Set(cards.map(\.id))
        }
      }
  }
}
