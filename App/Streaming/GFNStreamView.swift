import SwiftUI
import PlyxGFN
import PlyxInputEngine

struct GFNStreamView: View {
    @Bindable var store: AppStore
    let gameID: String
    let gfnGameID: String
    let gameTitle: String

    @StateObject private var webController = GFNWebViewController()
    @State private var isHUDPresented: Bool = false
    @State private var showMiniStats: Bool = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GFNWebView(controller: webController)
                .ignoresSafeArea()

            if webController.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("Connecting to GeForce NOW…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
            }

            // Top-Left Collapsible Mini Telemetry Bar (clears Dynamic Island in both landscape orientations)
            if showMiniStats && !isHUDPresented {
                let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)
                VStack {
                    HStack {
                        MiniStreamTelemetryBar(
                            backendLabel: telemetryLabel,
                            accentColor: .gfnGreen,
                            outputMode: store.inputManager.engineConfig.outputMode,
                            gyroEnabled: store.inputManager.engineConfig.gyroEnabled,
                            gyroActive: store.inputManager.isGyroActive,
                            onToggleHUD: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    isHUDPresented = true
                                }
                            }
                        )
                        .padding(.leading, margins.leading)
                        .padding(.top, 12)
                        Spacer()
                    }
                    Spacer()
                }
                .ignoresSafeArea(.container, edges: .horizontal)
            }

            // Slide-Over Gyro Tuning HUD
            InStreamTuningHUDView(
                store: store,
                gameID: gameID,
                gameTitle: gameTitle,
                backendLabel: "GeForce NOW",
                accentColor: .gfnGreen,
                isPresented: $isHUDPresented,
                showMiniStats: $showMiniStats,
                onDisconnect: {
                    endSession()
                }
            )
        }
        .onAppear {
            startSession()
        }
        .onDisappear {
            cleanupSession()
        }
        .onChange(of: store.gfnFillScreen) { _, fill in
            webController.setFillScreen(fill)
        }
        .onChange(of: store.gfnCodecPreference) { _, pref in
            webController.setCodecPreference(pref)
        }
    }

    private var telemetryLabel: String {
        let s = webController.streamStats
        let fps = Int(s.fps.rounded())
        if fps > 0 || !s.codec.isEmpty {
            var parts = ["GFN"]
            if !s.codec.isEmpty { parts.append(s.codec) }
            if s.height > 0 { parts.append("\(s.height)p") }
            if fps > 0 { parts.append("\(fps)fps") }
            if s.rttMs > 0 { parts.append("\(s.rttMs)ms") }
            return parts.joined(separator: " · ")
        }
        return "GFN · WebRTC"
    }

    private func startSession() {
        let profile = store.resolvedProfile(forGameID: gameID)
        store.inputManager.engineConfig = profile.config
        store.inputManager.resetEngineState()
        store.inputManager.isStreamingActive = true

        webController.onLibraryEntriesDiscovered = { [weak store] entries in
            store?.ingestGFNLibraryEntries(entries)
        }

        store.inputManager.onProcessedInput = { [weak webController, weak store] state, connected in
            guard let webController, let store else { return }
            webController.pushInput(
                state,
                outputMode: store.inputManager.engineConfig.outputMode,
                controllerConnected: connected
            )
        }

        store.inputManager.onToggleStreamHUD = {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                isHUDPresented.toggle()
            }
        }

        webController.applyBrowserProfile(
            store.gfnBrowserProfile,
            displayPreset: store.gfnDisplayPreset,
            codecPreference: store.gfnCodecPreference
        )
        let launchConfig = GFNLaunchConfiguration(
            gameId: gfnGameID,
            autoClickPlay: store.gfnAutoClickPlay,
            customUserAgent: store.gfnBrowserProfile.userAgent,
            displayPreset: store.gfnDisplayPreset,
            fillScreen: store.gfnFillScreen,
            codecPreference: store.gfnCodecPreference
        )
        webController.loadGame(launchConfig)
    }

    private func endSession() {
        cleanupSession()
        store.activeScreen = .gameDetail(gameID)
    }

    private func cleanupSession() {
        store.inputManager.isStreamingActive = false
        store.inputManager.onProcessedInput = nil
        store.inputManager.onToggleStreamHUD = nil
    }
}
