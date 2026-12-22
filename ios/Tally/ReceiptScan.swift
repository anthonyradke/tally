import AVFoundation
import SwiftUI
import VisionKit

struct ReceiptScanFlow: View {
  var body: some View { ReceiptEditor(initial: nil, saved: { _ in }) }
}

struct ReceiptScanner: UIViewControllerRepresentable {
  static var available: Bool {
    #if targetEnvironment(simulator)
    // VisionKit can report support even when the simulator has no capture device.
    false
    #else
    VNDocumentCameraViewController.isSupported
    #endif
  }

  var finish: @MainActor (VNDocumentCameraScan?, Error?) -> Void

  func makeCoordinator() -> Delegate { Delegate(finish: finish) }
  func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
    let camera = VNDocumentCameraViewController()
    camera.delegate = context.coordinator
    return camera
  }
  func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

  @MainActor final class Delegate: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
    let finish: @MainActor (VNDocumentCameraScan?, Error?) -> Void
    init(finish: @escaping @MainActor (VNDocumentCameraScan?, Error?) -> Void) { self.finish = finish }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
      finish(nil, nil)
    }
    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
      finish(nil, error)
    }
    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
      finish(scan, nil)
    }
  }

  static func authorize() async throws {
    guard available else {
      throw Failure("Scanning isn’t available on this device. Choose Photos or Files instead.")
    }
    guard await AVCaptureDevice.requestAccess(for: .video) else {
      throw Failure("Allow camera access in Settings to scan, or choose Photos or Files.")
    }
  }
}

struct ReceiptDestination: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let select: (Entry) -> Void
  @State private var query = ""
  @State private var page: Page?
  @State private var loading = false
  @State private var errorMessage: String?
  @State private var retry = 0

  var body: some View {
    NavigationStack {
      List {
        if let page {
          ForEach(page.items) { entry in
            Button {
              select(entry)
              dismiss()
            } label: {
              VStack(alignment: .leading, spacing: 0) {
                EntryRow(entry: entry)
                if entry.receipt != nil {
                  Label("Already has a receipt", systemImage: "doc.fill")
                    .foregroundStyle(Color.muted).font(.footnote).padding(.bottom, 6)
                }
              }
            }.buttonStyle(Press())
          }
          if page.items.isEmpty {
            ContentUnavailableView("No transactions found", systemImage: "magnifyingglass",
              description: Text("Try another search or save a transaction first."))
          }
          if page.items.count < page.total && !loading {
            Button("Load More") { Task { await load(more: true) } }
          }
        }
        if loading { ProgressView("Looking up transactions…") }
        if let errorMessage {
          Text(errorMessage)
          Button("Retry") { retry += 1 }
        }
      }
      .navigationTitle("Choose Transaction").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "Merchant, date or amount")
      .toolbar { Close() }
      .task(id: "\(retry)/\(query)") { await load(more: false) }
    }.privacyCover()
  }

  private func load(more: Bool) async {
    let search = query
    let batch = retry
    if !more { page = nil }
    let previous = page?.items ?? []
    loading = true
    errorMessage = nil
    defer { if search == query && batch == retry && !Task.isCancelled { loading = false } }
    do {
      if !more && !search.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
      let results = try await store.client.get("transactions", Page.self,
        query: ["q": search, "limit": "60", "offset": "\(previous.count)"])
      guard !Task.isCancelled, search == query, batch == retry else { return }
      let seen = Set(previous.map(\.id))
      page = Page(items: previous + results.items.filter { !seen.contains($0.id) }, total: results.total)
    } catch {
      if !Task.isCancelled, search == query, batch == retry { errorMessage = error.localizedDescription }
    }
  }
}
