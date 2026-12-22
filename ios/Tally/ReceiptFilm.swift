import SwiftUI

struct ReceiptDraft {
  var frames: [ReceiptFrame] = []
  private var removed: [(frame: ReceiptFrame, index: Int)] = []
  var canUndo: Bool { !removed.isEmpty }

  mutating func move(_ id: UUID, to destination: Int) {
    guard frames.indices.contains(destination), let index = frames.firstIndex(where: { $0.id == id }),
      index != destination else { return }
    let frame = frames.remove(at: index)
    frames.insert(frame, at: destination)
  }

  mutating func remove(_ id: UUID) {
    guard let index = frames.firstIndex(where: { $0.id == id }) else { return }
    removed.append((frames.remove(at: index), index))
  }

  mutating func undo() {
    guard let removed = removed.popLast() else { return }
    frames.insert(removed.frame, at: min(removed.index, frames.count))
  }
}

struct ReceiptFilm: View {
  @Binding var draft: ReceiptDraft
  let preparing: Bool
  var inspect: (ReceiptFrame) -> Void
  @State private var hover: UUID?
  @State private var nearBin = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var motion: Animation? { reduce ? nil : .snappy(duration: 0.28) }

  var body: some View {
    VStack(spacing: 10) {
      ScrollViewReader { scroller in
        ScrollView(.horizontal) {
          HStack(alignment: .top, spacing: 10) {
            ForEach(Array(draft.frames.enumerated()), id: \.element.id) { index, item in
              frame(item, at: index).id(item.id)
                .transition(reduce ? .identity : .move(edge: .trailing).combined(with: .opacity))
            }
            if preparing {
              ReceiptLanding().frame(width: 100, height: 134).id("landing")
            }
          }.padding(.horizontal, 12).padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
        .background(Color(rgb: 0x191E28), in: RoundedRectangle(cornerRadius: 18))
        .overlay(alignment: .top) { perforations }
        .overlay(alignment: .bottom) { perforations }
        .onChange(of: draft.frames.count) { before, after in
          if after > before, let last = draft.frames.last {
            withAnimation(motion) { scroller.scrollTo(last.id, anchor: .trailing) }
          }
        }
        .onChange(of: preparing) { _, active in
          if active { withAnimation(motion) { scroller.scrollTo("landing", anchor: .trailing) } }
        }
      }
      if !draft.frames.isEmpty {
        HStack(spacing: 12) {
          Text("Tap to inspect. Hold and drag to reorder or drop in the bin.")
            .font(.footnote).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
          bin
        }
      }
    }
  }

  private var perforations: some View {
    Canvas { context, size in
      for x in stride(from: CGFloat(14), to: size.width - 12, by: 16) {
        context.fill(Path(roundedRect: CGRect(x: x, y: 4, width: 8, height: 5), cornerRadius: 1.5),
                     with: .color(.white.opacity(0.45)))
      }
    }.frame(height: 13).allowsHitTesting(false).accessibilityHidden(true)
  }

  private func frame(_ item: ReceiptFrame, at index: Int) -> some View {
    VStack(spacing: 0) {
      Button { inspect(item) } label: {
        Image(uiImage: item.thumbnail).resizable().scaledToFit()
          .frame(width: 100, height: 134).background(.white)
          .clipShape(RoundedRectangle(cornerRadius: 8))
          .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(hover == item.id ? Color.orange : .clear, lineWidth: 4)
          }
          .overlay(alignment: .bottomLeading) {
            Text(item.pages == 1 ? "\(index + 1)" : "\(index + 1) · \(item.pages) pp")
              .font(.caption.bold().monospacedDigit()).foregroundStyle(.white)
              .padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.8), in: Capsule())
              .padding(5)
          }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Inspect frame \(index + 1) of \(draft.frames.count), \(item.pages) pages")
      .accessibilityAdjustableAction { direction in
        withAnimation(motion) { draft.move(item.id, to: index + (direction == .increment ? 1 : -1)) }
      }
      .draggable(item.id.uuidString) {
        Image(uiImage: item.thumbnail).resizable().scaledToFit().frame(width: 84, height: 112)
          .background(.white, in: RoundedRectangle(cornerRadius: 7)).privacySensitive()
      }
      .dropDestination(for: String.self) { values, _ in
        guard let id = localFrame(values), id != item.id else { return false }
        withAnimation(motion) { draft.move(id, to: index) }
        return true
      } isTargeted: { active in
        if active { hover = item.id } else if hover == item.id { hover = nil }
      }
      Menu {
        Button("Move Earlier", systemImage: "arrow.left") {
          withAnimation(motion) { draft.move(item.id, to: index - 1) }
        }.disabled(index == 0)
        Button("Move Later", systemImage: "arrow.right") {
          withAnimation(motion) { draft.move(item.id, to: index + 1) }
        }.disabled(index == draft.frames.count - 1)
        Button("Remove", systemImage: "trash", role: .destructive) {
          withAnimation(motion) { draft.remove(item.id) }
        }
      } label: {
        Image(systemName: "ellipsis").frame(width: 100, height: 44).contentShape(Rectangle())
      }.foregroundStyle(.white).accessibilityLabel("Frame \(index + 1) options")
    }
  }

  // Transfer only a random draft identifier. No receipt data leaves the app when dragged.
  private func localFrame(_ values: [String]) -> UUID? {
    guard values.count == 1, let id = UUID(uuidString: values[0]),
      draft.frames.contains(where: { $0.id == id }) else { return nil }
    return id
  }

  private var bin: some View {
    VStack(spacing: 2) {
      Capsule().frame(width: 25, height: 3)
        .rotationEffect(.degrees(nearBin && !reduce ? -32 : 0), anchor: .leading)
      Image(systemName: nearBin ? "trash.fill" : "trash").font(.title2)
    }
    .foregroundStyle(nearBin ? Color.red : Color.muted)
    .frame(width: 80, height: 64)
    .background(nearBin ? Color.red.opacity(0.15) : Color.surface, in: RoundedRectangle(cornerRadius: 18))
    .scaleEffect(nearBin && !reduce ? 1.09 : 1)
    .animation(motion, value: nearBin)
    .contentShape(Rectangle())
    .dropDestination(for: String.self) { values, _ in
      guard let id = localFrame(values) else { return false }
      withAnimation(motion) { draft.remove(id) }
      return true
    } isTargeted: { nearBin = $0 }
    .sensoryFeedback(.selection, trigger: nearBin)
    .accessibilityLabel("Drop here to remove a draft frame")
  }
}

private struct ReceiptLanding: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var landed = false
  var body: some View {
    Image(systemName: "doc.viewfinder").font(.largeTitle).foregroundStyle(.white)
      .offset(y: landed || reduce ? 0 : -34)
      .onAppear { withAnimation(reduce ? nil : .spring(duration: 0.44, bounce: 0.32)) { landed = true } }
      .accessibilityLabel("Preparing receipt")
  }
}
