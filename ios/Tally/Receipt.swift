import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct Receipt: View {
  let entry: Entry
  let saved: (Entry) -> Void
  var body: some View {
    NavigationStack { ReceiptEditor(initial: entry, saved: saved) }
  }
}

struct ReceiptEditor: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduce
  let initial: Entry?
  let saved: (Entry) -> Void
  @State private var destination: Entry?
  @State private var draft = ReceiptDraft()
  @State private var inspecting: ReceiptFrame?
  @State private var viewingOriginal = false
  @State private var photos: [PhotosPickerItem] = []
  @State private var importing = false
  @State private var scanning = false
  @State private var pendingScan: VNDocumentCameraScan?
  @State private var started = false
  @State private var choosing = false
  @State private var preparing = false
  @State private var saving = false
  @State private var failure: String?
  @State private var review = false
  @State private var prompt: Prompt?
  private enum Prompt: String, Identifiable {
    case discard, remove, attach, replace
    var id: String { rawValue }
  }
  private var target: Entry? { destination ?? initial }
  private var busy: Bool { saving || preparing }
  private var hasDraft: Bool { !draft.frames.isEmpty || draft.canUndo }
  private var pages: Int { draft.frames.reduce(0) { $0 + $1.pages } }
  private var motion: Animation? { reduce ? nil : .snappy(duration: 0.3) }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        if let entry = target {
          VStack(spacing: 4) {
            EntryRow(entry: entry)
            if initial == nil { Button("Change Transaction") { choosing = true } }
          }.surface(12)
          if let file = entry.receipt { original(file) }
        } else if draft.frames.isEmpty {
          Button("Choose Transaction", systemImage: "list.bullet.rectangle") { choosing = true }
            .controlSize(.large).buttonStyle(.bordered)
        }
        if !draft.frames.isEmpty || preparing {
          VStack(alignment: .leading, spacing: 10) {
            Text(pages == 0 ? "Preparing…" : pages == 1 ? "1 page" : "\(pages) pages")
              .font(.headline).contentTransition(.numericText())
            ReceiptFilm(draft: $draft, preparing: preparing) { inspecting = $0 }
          }
        } else if target?.receipt == nil {
          ContentUnavailableView("Add a receipt", systemImage: "doc.viewfinder",
            description: Text("Choose photos or PDFs. Multiple pages save together as one PDF up to 12 MB."))
        }
        if draft.canUndo {
          Button("Undo Remove", systemImage: "arrow.uturn.backward") {
            withAnimation(motion) { draft.undo() }
          }
        }
        if let failure {
          VStack {
            Label(failure, systemImage: "exclamationmark.circle").font(.callout)
            if review { Button("Review Updated Transaction") { refreshTarget() } }
          }.surface()
        }
        sources
        if !draft.frames.isEmpty && target?.receipt != nil {
          Text("Saving this draft will replace the entire existing receipt.")
            .font(.footnote).foregroundStyle(Color.muted)
        }
      }.padding().disabled(busy)
    }
    .background(Color.canvas)
    .safeAreaInset(edge: .bottom) { saveBar }
    .navigationTitle(initial == nil ? "Scan Receipt" : "Receipt")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Close", systemImage: "xmark") {
          if hasDraft { prompt = .discard } else { dismiss() }
        }.disabled(busy)
      }
    }
    .interactiveDismissDisabled(busy || hasDraft)
    .alert(item: $prompt) { action in confirmation(action) }
    .sheet(isPresented: $choosing) {
      ReceiptDestination { selected in
        destination = selected
        review = false
        failure = nil
      }
    }
    .sheet(isPresented: $viewingOriginal) {
      if let file = target?.receipt {
        NavigationStack {
          ReceiptOriginal(file: file).navigationTitle("Saved Receipt").navigationBarTitleDisplayMode(.inline)
            .toolbar { Close() }
        }.privacyCover()
      }
    }
    .sheet(item: $inspecting) { item in
      NavigationStack {
        VStack {
          if let document = try? ReceiptFrame.document(item.data) {
            ReceiptPreview(document: document)
          } else {
            ContentUnavailableView("Can’t preview this frame", systemImage: "doc.badge.ellipsis")
          }
          Button("Remove", systemImage: "trash", role: .destructive) {
            inspecting = nil
            withAnimation(motion) { draft.remove(item.id) }
          }.padding()
        }.navigationTitle("Draft").navigationBarTitleDisplayMode(.inline).toolbar { Close() }
      }.privacyCover()
    }
    .fullScreenCover(isPresented: $scanning, onDismiss: importScan) {
      ReceiptScanner { scan, error in
        pendingScan = scan
        scanning = false
        if let error { failure = error.localizedDescription }
      }.ignoresSafeArea().privacyCover()
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
      do {
        let urls = try result.get()
        prepare(count: urls.count) { index in
          try await Task.detached(priority: .userInitiated) { try ReceiptFrame.read(urls[index]) }.value
        }
      } catch { failure = error.localizedDescription }
    }
    .onChange(of: photos) { _, items in
      guard !items.isEmpty else { return }
      photos = []
      prepare(count: items.count) { index in
        guard let data = try await items[index].loadTransferable(type: Data.self) else {
          throw Failure("Couldn’t open that photo.")
        }
        return try await Task.detached(priority: .userInitiated) { try ReceiptFrame.prepare(data) }.value
      }
    }
    .task {
      guard initial == nil, !started, ReceiptScanner.available else { return }
      started = true
      startScan()
    }
  }

  @ViewBuilder private func original(_ file: String) -> some View {
    if draft.frames.isEmpty {
      ReceiptOriginal(file: file).id(file).frame(height: 320)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
    Button("View Saved Receipt", systemImage: "arrow.up.left.and.arrow.down.right") { viewingOriginal = true }
    if !hasDraft, !review, initial != nil {
      Button("Remove Saved Receipt", role: .destructive) { prompt = .remove }
    }
  }

  private var sources: some View {
    ViewThatFits(in: .horizontal) {
      HStack { choices }
      VStack { choices }
    }.buttonStyle(.bordered).controlSize(.large)
  }

  @ViewBuilder private var choices: some View {
    if ReceiptScanner.available {
      Button("Scan", systemImage: "doc.viewfinder") { startScan() }
    }
    PhotosPicker(selection: $photos, selectionBehavior: .ordered, matching: .images) {
      Label("Photos", systemImage: "photo")
    }
    Button("Files", systemImage: "folder") { importing = true }
  }

  @ViewBuilder private var saveBar: some View {
    if saving {
      ProgressView("Updating receipt…").padding().background(.regularMaterial, in: Capsule())
    } else if !draft.frames.isEmpty {
      Button {
        if target == nil { choosing = true }
        else { prompt = target?.receipt == nil ? .attach : .replace }
      } label: {
        Text(target == nil ? "Choose Transaction" : target?.receipt == nil ? "Attach Receipt" : "Replace Receipt")
          .frame(maxWidth: .infinity)
      }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy || review)
        .padding().background(.regularMaterial)
    }
  }

  private func confirmation(_ action: Prompt) -> Alert {
    if action == .discard {
      return Alert(title: Text("Discard this draft?"), message: Text("Unsaved pages will be lost."),
        primaryButton: .destructive(Text("Discard")) { dismiss() }, secondaryButton: .cancel())
    }
    guard let entry = target else { return Alert(title: Text("Choose a transaction first.")) }
    let title = entry.what.isEmpty ? "Transaction" : entry.what
    let detail = "\(title) · \(entry.date.day.label("MMM d, yyyy")) · \(money(entry.amount))"
    let count = pages == 1 ? "1 page" : "\(pages) pages"
    switch action {
    case .remove:
      return Alert(title: Text("Remove the saved receipt?"), message: Text(detail),
        primaryButton: .destructive(Text("Remove")) { save(entry, remove: true) }, secondaryButton: .cancel())
    case .replace:
      return Alert(title: Text("Replace the saved receipt with \(count)?"),
        message: Text("\(detail)\nThe previous receipt will be deleted."),
        primaryButton: .destructive(Text("Replace")) { save(entry) }, secondaryButton: .cancel())
    default:
      return Alert(title: Text("Attach \(count)?"), message: Text(detail),
        primaryButton: .default(Text("Attach")) { save(entry) }, secondaryButton: .cancel())
    }
  }

  private func startScan() {
    guard !busy else { return }
    preparing = true
    Task {
      defer { preparing = false }
      do {
        try await ReceiptScanner.authorize()
        scanning = true
      } catch { failure = error.localizedDescription }
    }
  }

  private func importScan() {
    guard let scan = pendingScan else { return }
    pendingScan = nil
    prepare(count: scan.pageCount) { index in
      let image = scan.imageOfPage(at: index)
      return try await Task.detached(priority: .userInitiated) {
        guard let data = image.jpegData(compressionQuality: 0.95) else {
          throw Failure("Can’t read the scanned page.")
        }
        return try ReceiptFrame.prepare(data)
      }.value
    }
  }

  private func prepare(count: Int, load: @escaping @MainActor (Int) async throws -> ReceiptFrame) {
    guard !busy, count > 0 else { return }
    preparing = true
    if !review { failure = nil }
    Task {
      defer { preparing = false }
      var missed: [String] = []
      var reason = ""
      for index in 0..<count {
        do {
          let item = try await load(index)
          withAnimation(motion) { draft.frames.append(item) }
        } catch {
          missed.append(String(index + 1))
          reason = error.localizedDescription
        }
      }
      if !missed.isEmpty {
        failure = "Couldn’t import \(missed.joined(separator: ", ")) from this selection. \(reason)"
      }
    }
  }

  private func refreshTarget() {
    guard let entry = target, !busy else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        let current = try await store.client.get("transactions/\(entry.id)", Entry.self)
        destination = current
        if initial != nil { saved(current) }
        review = false
        failure = nil
      } catch { failure = error.localizedDescription }
    }
  }

  private func save(_ entry: Entry, remove: Bool = false) {
    guard !busy, !review else { return }
    saving = true
    let frames = draft.frames
    Task {
      defer { saving = false }
      do {
        let file: Data? = remove ? nil : try await Task.detached(priority: .userInitiated) {
          try ReceiptFrame.pack(frames)
        }.value
        let current = try await store.client.changeReceipt(for: entry, file: file)
        saved(current)
        dismiss()
        await store.refresh()
      } catch {
        failure = error.localizedDescription
        review = (error as? Failure)?.status == 409
      }
    }
  }
}

private struct ReceiptOriginal: View {
  @Environment(Store.self) private var store
  let file: String
  @State private var document: PDFDocument?
  @State private var failure: String?
  @State private var retry = 0

  var body: some View {
    Group {
      if let document {
        ReceiptPreview(document: document)
      } else if let failure {
        ContentUnavailableView {
          Label("Receipt unavailable", systemImage: "doc.badge.ellipsis")
        } description: {
          Text(failure)
        } actions: {
          Button("Retry") { retry += 1 }
        }
      } else { ProgressView("Loading receipt…") }
    }
    .task(id: retry) {
      failure = nil
      do {
        let data = try await store.client.send(store.client.request("receipts/" + file))
        try Task.checkCancellation()
        document = try ReceiptFrame.document(data)
      } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
  }
}
