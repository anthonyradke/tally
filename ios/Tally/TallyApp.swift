import SwiftUI

@main struct TallyApp: App {
  init() { Export.purge() }
  @State private var store = Store(.saved)
  @AppStorage("look") private var look = 0
  @AppStorage("accent") private var accent = 0
  var body: some Scene {
    WindowGroup {
      Root().environment(store).id(ObjectIdentifier(store))
        .preferredColorScheme(look == 0 ? nil : look == 1 ? .light : .dark)
        .tint(TallyTheme.at(accent).tint)
        .onAppear { store.switchServer = { next in store = Store(next) } }
    }
  }
}
struct Root: View {
  @Environment(Store.self) var store
  @Environment(\.scenePhase) var phase
  @Environment(\.accessibilityReduceMotion) var reduced
  @AppStorage("minimizeBar") private var minimize = true
  @State private var hasOpened = false
  @State private var curtain = SceneCurtain()
  @State private var pendingLink: URL?
  private var ready: Bool {
    phase == .active && !store.lock.locked && store.loaded && !store.showSetup && store.panel == nil
  }
  private func route() {
    guard ready, let url = pendingLink else { return }
    pendingLink = nil
    switch url.host?.lowercased() {
    case "add":
      let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "amount" }?.value
      store.panel = .quickAdd(max(0, raw.flatMap(parseCents) ?? 0))
    case "activity": store.tab = 1
    case "accounts": store.tab = 3
    case "insights": store.tab = 2
    case "settings": store.panel = .settings
    case "checkin": store.panel = .check
    default: break
    }
  }
  var body: some View {
    @Bindable var s = store
    Group {
      if store.lock.locked && !hasOpened {
        Color.canvas.ignoresSafeArea().overlay {
          if store.unlockFailed {
            Button("Unlock Tally") {
              Task {
                await store.unlock()
                await store.flush()
                await store.refresh()
              }
            }.buttonStyle(.glassProminent)
          }
        }
      } else if store.client.server.address.isEmpty {
        Onboarding()
      } else if !store.loaded {
        if store.offline {
          Onboarding()
        } else {
          Color.canvas.ignoresSafeArea().overlay { ProgressView() }
        }
      } else if store.showSetup {
        Onboarding(initialStep: 2)
      } else {
        TabView(selection: $s.tab) {
          Tab("Summary", systemImage: "chart.xyaxis.line", value: 0) {
            NavigationStack { Summary() }
          }
          Tab("Activity", systemImage: "list.bullet", value: 1) { NavigationStack { Activity() } }
          Tab("Insights", systemImage: "chart.pie.fill", value: 2) {
            NavigationStack { Insights() }
          }
          Tab("Accounts", systemImage: "wallet.bifold.fill", value: 3) {
            NavigationStack { Wallet() }
          }
        }.tabBarMinimizeBehavior(minimize ? .onScrollDown : .never)
          .safeAreaInset(edge: .top, spacing: 0) {
            if store.offline || !store.waiting.isEmpty {
              Button {
                store.panel = .settings
              } label: {
                Label(
                  store.waiting.isEmpty
                    ? "Offline, showing saved activity" : "\(store.waiting.count) waiting to send",
                  systemImage: "icloud.slash"
                )
                .font(.caption.weight(.medium)).padding(5)
              }
            }
          }
          .sheet(item: $s.panel) { panel in
            NavigationStack {
              switch panel {
              case .settings: SettingsView()
              case .edit(let e): Editor(entry: e)
              case .quickAdd(let cents): Editor(entry: nil, initialCents: cents)
              case .newFlow(let flow): Editor(initialFlow: flow)
              case .scanReceipt: ReceiptScanFlow()
              case .check: CheckIn()
              case .banks: BanksView()
              case .detail(let e): Detail(entry: e).toolbar { Close() }
              case .ask(let entries, let prompt): Ask(entries: entries, prompt: prompt)
              case .server: Connection()
              }
            }.feedback().presentationCornerRadius(36).privacyCover()
          }
      }
    }.feedback().privacyCover()
      .transaction {
        if reduced {
          $0.disablesAnimations = true
          $0.animation = nil
        }
      }
      .onOpenURL { url in
        guard url.scheme?.lowercased() == "tally" else { return }
        pendingLink = url
        route()
      }
      .onChange(of: ready) { _, _ in route() }
      .onChange(of: store.lock.locked, initial: true) { _, locked in
        if !locked {
          hasOpened = true
          if phase == .active { curtain.hide() }
        }
      }
      .onDisappear { curtain.hide() }
      .task { await store.monitor() }
      .task(id: phase) {
        switch phase {
        case .background:
          curtain.show(store)
          store.lock.leave(at: .now)
        case .active:
          store.lock.resume(at: .now)
          if store.lock.locked {
            if hasOpened { curtain.show(store) } else { curtain.hide() }
            if !store.unlockFailed { await store.unlock() }
          }
          if !store.lock.locked {
            curtain.hide()
            await store.flush()
            await store.refresh()
          }
        case .inactive: curtain.show(store)
        @unknown default: break
        }
      }
  }
}
private struct PrivacyCover: ViewModifier {
  @Environment(\.scenePhase) var phase
  func body(content: Content) -> some View {
    content.overlay {
      if phase != .active {
        Color.canvas.ignoresSafeArea().transition(.identity)
      }
    }
  }
}
extension View { func privacyCover() -> some View { modifier(PrivacyCover()) } }


// One opaque window protects presented sheets as well as the underlying tab.
// Keep the existing presentation alive so resuming does not discard a draft.
@MainActor private final class SceneCurtain {
  private var window: UIWindow?
  func show(_ store: Store) {
    guard window == nil,
      let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.windows.contains(where: { $0.isKeyWindow }) }) else { return }
    let cover = UIWindow(windowScene: scene)
    cover.windowLevel = .alert + 1
    cover.rootViewController = UIHostingController(rootView: CurtainContent(store: store))
    cover.backgroundColor = UIColor(Color.canvas)
    cover.isHidden = false
    window = cover
  }
  func hide() {
    window?.isHidden = true
    window = nil
  }
}
private struct CurtainContent: View {
  let store: Store
  var body: some View {
    Color.canvas.ignoresSafeArea().overlay {
      if store.lock.locked && store.unlockFailed {
        Button("Unlock Tally") {
          Task {
            await store.unlock()
            await store.flush()
            await store.refresh()
          }
        }.buttonStyle(.glassProminent)
      }
    }
  }
}
