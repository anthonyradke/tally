import SwiftUI

@main struct TallyApp: App {
  @State private var store = Store(.saved)
  @AppStorage("look") private var look = 0
  @AppStorage("accent") private var accent = 0
  var body: some Scene {
    WindowGroup {
      Root().environment(store).id(ObjectIdentifier(store))
        .preferredColorScheme(look == 0 ? nil : look == 1 ? .light : .dark)
        .tint(Color.accents[accent])
        .onAppear { store.switchServer = { next in store = Store(next) } }
    }
  }
}
struct Root: View {
  @Environment(Store.self) var store
  @Environment(\.scenePhase) var phase
  @Environment(\.accessibilityReduceMotion) var reduced
  var body: some View {
    @Bindable var s = store
    Group {
      if store.lock.locked {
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
        }.tabBarMinimizeBehavior(.onScrollDown)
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
      .task { await store.monitor() }
      .task(id: phase) {
        switch phase {
        case .background: store.lock.leave(at: .now)
        case .active:
          store.lock.resume(at: .now)
          if store.lock.locked {
            store.panel = nil
            if !store.unlockFailed { await store.unlock() }
          }
          if !store.lock.locked {
            await store.flush()
            await store.refresh()
          }
        default: break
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
