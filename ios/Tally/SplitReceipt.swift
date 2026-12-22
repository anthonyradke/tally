import SwiftUI

private struct SplitLine: View {
  let label: String
  let cents: Int
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline) {
        Text(label).fixedSize(horizontal: true, vertical: false)
        Spacer()
        Text(money(cents)).fixedSize()
      }
      VStack(alignment: .leading) {
        Text(label)
        Text(money(cents))
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.monospacedDigit().accessibilityElement(children: .combine)
  }
}

struct SplitReview: View {
  let plan: SplitPlan
  let saving: Bool
  let valid: Bool
  let edit: () -> Void
  let save: @MainActor () async throws -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var open = false
  @State private var compact = false

  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        if compact {
          summary
        } else {
          breakdown
        }
        if !valid {
          Text("A person or category changed. Edit the split and review it again.").font(.callout)
        }
        Button {
          withAnimation(reduce ? nil : .spring(duration: 0.38, bounce: 0.12)) { compact.toggle() }
        } label: {
          Label(compact ? "Show Breakdown" : "Fold Receipt",
            systemImage: compact ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
        }.buttonStyle(.bordered).controlSize(.large)
        Button("Edit Split", action: edit).frame(minHeight: 44)
        ActionButton(title: "Save Split", disabled: !valid, action: save)
      }.padding().disabled(saving)
    }
    .overlay {
      if saving {
        Label("Saving split…", systemImage: "receipt").font(.headline)
          .padding().glassEffect().accessibilityAddTraits(.updatesFrequently)
      }
    }.onAppear { open = true }
  }

  private var summary: some View {
    VStack(spacing: 12) {
      Label("\(plan.shares.count) people", systemImage: "person.2.fill").font(.headline)
      if let owner = plan.shares.first {
        SplitLine(label: "Your share", cents: owner.cents)
        SplitLine(label: "Others owe", cents: plan.entry.amount - owner.cents)
      }
      Divider()
      SplitLine(label: "Total", cents: plan.entry.amount).font(.headline)
      Text(plan.category.name).font(.subheadline).foregroundStyle(Color.muted)
    }.padding(22).background(Color.popover, in: SplitPaper())
      .transition(reduce ? .identity : .scale(scale: 0.86, anchor: .top).combined(with: .opacity))
  }

  private var breakdown: some View {
    VStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 10) {
        Label("Purchase", systemImage: "bag").font(.caption.bold()).foregroundStyle(.tint)
        SplitLine(label: plan.entry.what.isEmpty ? "Spending" : plan.entry.what,
          cents: plan.entry.amount)
        Divider()
        SplitLine(label: "Subtotal", cents: plan.entry.amount).font(.headline)
      }.surface().modifier(FanCard(index: 0, open: open && !saving))
      VStack(spacing: 12) {
        ForEach(plan.shares) { share in
          HStack {
            SplitInitial(share: share)
            SplitLine(label: share.name, cents: share.cents)
          }
        }
        Divider()
        SplitLine(label: "Total", cents: plan.shares.reduce(0) { $0 + $1.cents }).font(.headline)
      }.surface().modifier(FanCard(index: 1, open: open && !saving))
      VStack(alignment: .leading, spacing: 10) {
        Label(plan.category.name, systemImage: "arrow.right.arrow.left").font(.headline)
        Text("Your share stays in spending. The other shares go to each person’s owes-me account. No money is sent.")
          .font(.subheadline).foregroundStyle(Color.muted)
      }.frame(maxWidth: .infinity, alignment: .leading)
        .surface().modifier(FanCard(index: 2, open: open && !saving))
    }.transition(reduce ? .identity : .scale(scale: 0.7, anchor: .top).combined(with: .opacity))
  }
}

private struct FanCard: ViewModifier {
  let index: Int
  let open: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce

  func body(content: Content) -> some View {
    let spread = open || reduce
    content
      .rotationEffect(.degrees(spread ? 0 : Double(index - 1) * 6), anchor: .bottomLeading)
      .scaleEffect(spread ? 1 : 0.78)
      .offset(y: spread ? 0 : CGFloat(1 - index) * 84)
      .opacity(spread ? 1 : 0)
      .animation(reduce ? nil : .spring(duration: 0.4, bounce: 0.16)
        .delay(open ? Double(index) * 0.055 : 0), value: open)
  }
}

private struct SplitPaper: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: rect.origin)
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    let teeth = max(1, Int(rect.width / 12))
    let step = rect.width / CGFloat(teeth)
    for i in 0..<teeth {
      let x = rect.maxX - CGFloat(i) * step
      path.addLine(to: CGPoint(x: x, y: rect.maxY - 6))
      path.addLine(to: CGPoint(x: x - step / 2, y: rect.maxY))
    }
    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - 6))
    path.closeSubpath()
    return path
  }
}

private struct PaperFeed: GeometryEffect {
  var progress: CGFloat
  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }
  func effectValue(size: CGSize) -> ProjectionTransform {
    ProjectionTransform(CGAffineTransform(translationX: 0, y: (progress - 1) * size.height))
  }
}

struct SplitReceipt: View {
  let plan: SplitPlan
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var textSize
  @State private var printed = false
  @State private var preview = false
  @State private var ready = false

  var body: some View {
    ScrollView {
      VStack(spacing: -6) {
        Capsule().fill(Color.adaptive(0x222631, 0x05080C).gradient).frame(height: 12)
          .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 2))
          .accessibilityHidden(true)
        paper
          .padding(.horizontal, 12).padding(.bottom, 16)
          .modifier(PaperFeed(progress: printed || reduce ? 1 : 0))
          .clipped()
          .overlay(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom)
              .frame(height: 12).padding(.horizontal, 12).allowsHitTesting(false)
          }
      }.frame(maxWidth: 352).padding()
        .frame(maxWidth: .infinity)
      if textSize.isAccessibilitySize { shareHandle }
    }
    .scrollBounceBehavior(.always)
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.contentOffset.y + geometry.contentInsets.top < -58
    } action: { _, pulled in ready = pulled }
    .onScrollPhaseChange { old, new, context in
      let g = context.geometry
      if old == .interacting && new != .interacting && g.contentOffset.y + g.contentInsets.top < -58 {
        preview = true
      }
    }
    .safeAreaInset(edge: .bottom) { if !textSize.isAccessibilitySize { shareHandle } }
    .sensoryFeedback(.success, trigger: printed)
    .onAppear {
      withAnimation(reduce ? nil : .timingCurve(0.24, 0.62, 0.23, 1, duration: 0.78)) { printed = true }
    }
    .sheet(isPresented: $preview) {
      RedactedSplit(amounts: plan.shares.map(\.cents)).privacyCover()
    }
  }

  private var paper: some View {
    VStack(spacing: 14) {
      Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(Color.gain)
        .accessibilityHidden(true)
      Text("SPLIT RECEIPT").font(.headline.monospaced()).tracking(2)
      if !plan.entry.what.isEmpty { Text(plan.entry.what).font(.headline).multilineTextAlignment(.center) }
      perforation
      ForEach(plan.shares) { share in
        HStack {
          SplitInitial(share: share, size: 32)
          SplitLine(label: share.name, cents: share.cents)
        }
      }
      perforation
      SplitLine(label: "TOTAL", cents: plan.entry.amount).font(.title3.bold().monospaced())
    }
    .font(.subheadline.monospaced()).padding(18).padding(.vertical, 12)
    .background(Color.popover, in: SplitPaper())
    .shadow(color: .black.opacity(0.13), radius: 8, y: 5)
  }

  private var perforation: some View {
    Rectangle().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
      .foregroundStyle(Color.muted.opacity(0.55)).frame(height: 1).accessibilityHidden(true)
  }

  private var shareHandle: some View {
    Button { preview = true } label: {
      VStack(spacing: 5) {
        Image(systemName: ready ? "square.and.arrow.up" : "chevron.down")
          .accessibilityHidden(true)
        Text(ready ? "Release to preview" : "Preview for Sharing").font(.headline)
        Text("Pull down or tap for amounts only").font(.footnote).foregroundStyle(Color.muted)
      }.padding().frame(maxWidth: .infinity)
        .background(.tint.opacity(ready ? 0.18 : 0.06), in: RoundedRectangle(cornerRadius: 24))
        .contentShape(Rectangle())
    }.buttonStyle(Press()).padding(.horizontal).padding(.bottom, 6)
      .accessibilityLabel("Preview redacted receipt for sharing")
      .sensoryFeedback(.selection, trigger: ready) { _, armed in armed }
  }
}

// Only integer amounts cross into the share preview. The system receives the exact text shown here.
private struct RedactedSplit: View {
  let amounts: [Int]
  private var copy: String {
    let lines = amounts.enumerated().map { "Share \($0.offset + 1)  \(money($0.element))" }
    return (["Split receipt"] + lines + ["Total  \(money(amounts.reduce(0, +)))"]).joined(separator: "\n")
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 20) {
          Text(copy).font(.body.monospaced()).frame(maxWidth: .infinity, alignment: .leading).surface()
          Text("Only these amounts will be shared. Names, initials, merchant, accounts and attachments stay private.")
            .font(.footnote).foregroundStyle(Color.muted)
          ShareLink(item: copy) { Label("Share Redacted Copy", systemImage: "square.and.arrow.up") }
            .buttonStyle(.glassProminent).controlSize(.large)
        }.padding()
      }.screen().navigationTitle("Share preview").navigationBarTitleDisplayMode(.inline).toolbar { Close() }
    }.presentationDetents([.medium, .large])
  }
}
