import SwiftUI
import GameController
import UIKit

@main
struct PlyxApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootContainerView(store: store)
                .background(ControllerEventIsolationOverlay())
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    store.inputManager.start()
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = false
                    store.inputManager.stop()
                }
                .task {
                    await store.syncAllPairedMoonlightHostsOnLaunch()
                    // CellWarp apps sync on pairing / Settings → Sync only: a
                    // connection takes over the host session (and would kick a
                    // device that is streaming), so don't connect on every launch.
                    await store.enrichLibrary(forceRefresh: false)
                }
        }
    }
}

struct RootContainerView: View {
    @Bindable var store: AppStore

    private var isHomeActive: Bool {
        switch store.activeScreen {
        case .home:
            return true
        case .gameDetail(let gameID):
            return store.game(withID: gameID) == nil
        case .moonlightStream(_, let hostID, _):
            return store.moonlightHost(withID: hostID) == nil
        case .cellwarpStream(_, let hostID, _, _):
            return store.cellwarpHost(withID: hostID) == nil
        case .configurator, .gfnStream, .onboarding:
            return false
        }
    }

    var body: some View {
        ZStack {
            // Keep Home mounted so its horizontal poster shelf preserves exact scroll
            // offset when returning from Game Detail, Configurator, or a stream.
            ConsoleHomeView(store: store)
                .allowsHitTesting(isHomeActive)
                .accessibilityHidden(!isHomeActive)
                .zIndex(0)

            Group {
                switch store.activeScreen {
                case .home:
                    EmptyView()
                case .gameDetail(let gameID):
                    if let game = store.game(withID: gameID) {
                        GameDetailCardView(store: store, game: game)
                            .transition(.opacity)
                    }
                case .configurator(let target, let origin):
                    ControllerConfiguratorView(store: store, target: target, origin: origin)
                        .id(target)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                case .gfnStream(let gameID, let gfnGameID):
                    GFNStreamView(
                        store: store,
                        gameID: gameID,
                        gfnGameID: gfnGameID,
                        gameTitle: store.game(withID: gameID)?.title ?? "GeForce NOW"
                    )
                    .transition(.opacity)
                case .moonlightStream(let gameID, let hostID, let appID):
                    if let host = store.moonlightHost(withID: hostID) {
                        MoonlightStreamView(
                            store: store,
                            gameID: gameID,
                            host: host,
                            appID: appID,
                            gameTitle: store.game(withID: gameID)?.title ?? "Moonlight"
                        )
                        .transition(.opacity)
                    }
                case .cellwarpStream(let gameID, let hostID, let appID, let address):
                    if let host = store.cellwarpHost(withID: hostID) {
                        CellWarpStreamView(
                            store: store,
                            gameID: gameID,
                            host: host,
                            address: address,
                            appID: appID,
                            gameTitle: store.game(withID: gameID)?.title ?? "CellWarp"
                        )
                        .transition(.opacity)
                    }
                case .onboarding:
                    OnboardingWizardView(store: store)
                        .transition(.opacity)
                }
            }
            .zIndex(1)

            if let banner = store.statusBanner {
                VStack {
                    HStack(spacing: 8) {
                        Circle().fill(store.accentColor).frame(width: 7, height: 7)
                        Text(banner)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.deckSurface, in: Capsule())
                    .padding(.top, 14)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(2)
            }
        }
        .animation(.easeOut(duration: 0.22), value: store.activeScreen)
        .animation(.easeOut(duration: 0.2), value: store.statusBanner)
        .sheet(isPresented: $store.showGFNSignInSheet) {
            GFNSignInSheet(store: store)
        }
        .sheet(isPresented: $store.showGFNCatalogSheet) {
            GFNCatalogSearchSheet(store: store)
        }
        .fullScreenCover(isPresented: $store.showSettingsSheet) {
            SettingsSheetView(store: store)
        }
    }
}

/// Attaches `GCEventInteraction` (iOS 18+) at the root window so `GCSupportsControllerUserInteraction = YES`
/// routes physical gamepad inputs exclusively through `GCController` without UIKit focus-system double-triggers.
private struct ControllerEventIsolationOverlay: UIViewRepresentable {
    func makeUIView(context: Context) -> ControllerEventIsolationHostView {
        ControllerEventIsolationHostView()
    }

    func updateUIView(_ uiView: ControllerEventIsolationHostView, context: Context) {}
}

private final class ControllerEventIsolationHostView: UIView {
    private weak var attachedWindow: UIWindow?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard #available(iOS 18.0, *), let window, window !== attachedWindow else { return }
        attachedWindow = window
        guard !window.interactions.contains(where: { $0 is GCEventInteraction }) else { return }
        let interaction = GCEventInteraction()
        interaction.handledEventTypes = .gamepad
        if #available(iOS 26.0, *) {
            interaction.receivesEventsInView = false
        }
        window.addInteraction(interaction)
    }
}
