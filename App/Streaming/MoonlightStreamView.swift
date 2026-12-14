import SwiftUI
import UIKit
import PlyxInputEngine
import PlyxMoonlight

struct MoonlightStreamView: View {
    @Bindable var store: AppStore
    let gameID: String
    let host: MoonlightHost
    let appID: Int
    let gameTitle: String

    @StateObject private var session = MoonlightStreamSession()
    @State private var isHUDPresented: Bool = false
    @State private var showMiniStats: Bool = true
    @State private var isKeyboardPresented: Bool = false
    @State private var launchError: String?
    @State private var didTerminateSession: Bool = false
    @State private var isTouchControllerHidden: Bool = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MoonlightVideoView(decoder: session.videoDecoder)
                .ignoresSafeArea()

            // Whole-Screen Trackpad Mouse Overlay (Moonlight only)
            MoonlightTrackpadOverlay(
                isEnabled: session.state == .streaming && !isHUDPresented && !isKeyboardPresented && store.moonlightTrackpadEnabled,
                sensitivity: store.moonlightTrackpadSensitivity,
                onMouseMove: { dx, dy in
                    session.sendMouseMove(dx: dx, dy: dy)
                },
                onMouseButton: { button, pressed in
                    session.sendMouseButton(button, pressed: pressed)
                },
                onMouseScroll: { deltaY, deltaX in
                    session.sendMouseScroll(deltaY: deltaY, deltaX: deltaX)
                }
            )
            .ignoresSafeArea()

            StreamTouchControllerLayer(
                store: store,
                isActive: session.state == .streaming && !isHUDPresented && !isKeyboardPresented,
                isHidden: $isTouchControllerHidden
            )

            // Software keyboard: tap the stream (or press B) to hide it.
            StreamKeyboardTapCatcher(isPresented: $isKeyboardPresented)
            StreamKeyboardHost(
                isPresented: $isKeyboardPresented,
                accent: UIColor(store.accentColor),
                onText: { session.sendText($0) },
                onKey: { key in
                    switch key {
                    case .backspace: session.sendKey(.backspace)
                    case .enter: session.sendKey(.enter)
                    case .tab: session.sendKey(.tab)
                    case .escape: session.sendKey(.escape)
                    }
                }
            )
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)

            // Connection / Error Status Overlay
            if case let .connecting(stage) = session.state {
                statusOverlay(title: "Connecting to \(host.name)", subtitle: stage, isError: false)
            } else if case let .failed(reason) = session.state {
                statusOverlay(title: "Stream Disconnected", subtitle: reason, isError: true)
            } else if let launchError {
                statusOverlay(title: "Launch Failed", subtitle: launchError, isError: true)
            }

            // Top-Left Collapsible Telemetry Bar (clears Dynamic Island in both landscape orientations)
            if showMiniStats && !isHUDPresented {
                let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)
                VStack {
                    if pillAtBottom { Spacer() }
                    HStack {
                        if pillAtBottom { Spacer() }
                        MiniStreamTelemetryBar(
                            backendLabel: telemetryLabel,
                            accentColor: Color(white: 0.78),
                            outputMode: store.inputManager.engineConfig.outputMode,
                            gyroEnabled: store.inputManager.engineConfig.gyroEnabled,
                            gyroActive: store.inputManager.isGyroActive,
                            onToggleHUD: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    isHUDPresented = true
                                }
                            }
                        )
                        .padding(.leading, pillAtBottom ? 0 : margins.leading)
                        .padding(.top, pillAtBottom ? 0 : 12)
                        .padding(.bottom, pillAtBottom ? 6 : 0)
                        Spacer()
                    }
                    if !pillAtBottom { Spacer() }
                }
                // With the on-screen controller up, the pill sits bottom-centre, clear of LT/LB.
                .ignoresSafeArea(.container, edges: pillAtBottom ? [.horizontal, .bottom] : .horizontal)
            }

            // Slide-Over Gyro Tuning HUD
            InStreamTuningHUDView(
                store: store,
                gameID: gameID,
                gameTitle: gameTitle,
                backendLabel: "Moonlight · \(host.name)",
                accentColor: Color(white: 0.78),
                isPresented: $isHUDPresented,
                showMiniStats: $showMiniStats,
                disconnectLabel: "Quit & End",
                onShowKeyboard: {
                    isKeyboardPresented = true
                },
                onDisconnect: {
                    endSession(cancelHostApp: true)
                }
            )
        }
        .onAppear {
            beginStream()
            store.inputManager.onStreamKeyboardDismiss = { isKeyboardPresented = false }
        }
        .onDisappear {
            cleanupSession(cancelHostApp: true)
            resetKeyboard()
        }
        .onChange(of: isKeyboardPresented) { _, shown in
            store.inputManager.isStreamKeyboardActive = shown
        }
        .onChange(of: isHUDPresented) { _, presented in
            if presented { isKeyboardPresented = false }
        }
    }

    /// The on-screen controller is up (it owns the top-left corner).
    private var pillAtBottom: Bool {
        session.state == .streaming && store.touchControllerWanted && !isTouchControllerHidden
    }

    private func resetKeyboard() {
        isKeyboardPresented = false
        store.inputManager.isStreamKeyboardActive = false
        store.inputManager.onStreamKeyboardDismiss = nil
    }

    private var telemetryLabel: String {
        let fps = Int(session.stats.fps.rounded())
        let rtt = session.stats.rttMs
        if fps > 0 {
            return "ML · \(session.stats.codecName) · \(fps)fps · \(rtt)ms"
        }
        return "Moonlight · \(host.name)"
    }

    private func statusOverlay(title: String, subtitle: String, isError: Bool) -> some View {
        VStack(spacing: 10) {
            if !isError {
                ProgressView().tint(.white)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            if isError {
                HStack(spacing: 12) {
                    Button("Retry") {
                        launchError = nil
                        beginStream()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))

                    Button("Back") {
                        endSession(cancelHostApp: true)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(.top, 4)
            }
        }
        .padding(20)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
    }

    private func beginStream() {
        let profile = store.resolvedProfile(forGameID: gameID)
        store.inputManager.engineConfig = profile.config
        store.inputManager.resetEngineState()
        store.inputManager.isStreamingActive = true

        store.inputManager.onProcessedInput = { [weak session, weak store] state, _ in
            guard let session, let store else { return }
            session.sendInput(state, outputMode: store.inputManager.engineConfig.outputMode)
        }

        store.inputManager.onToggleStreamHUD = {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                isHUDPresented.toggle()
            }
        }

        session.onRumble = { [weak store] lowFreq, highFreq in
            Task { @MainActor in
                store?.inputManager.triggerHostRumble(
                    lowFrequencyMotor: lowFreq,
                    highFrequencyMotor: highFreq,
                    tapticFallbackEnabled: store?.moonlightTapticRumbleFallback ?? true
                )
            }
        }

        Task {
            do {
                let effectiveSettings = resolvedStreamSettings()
                let serverInfo = try? await store.moonlightHTTPClient.fetchServerInfo(host: host)
                let shouldResume = (serverInfo?.currentGame ?? 0) == appID
                let launchResult = try await store.moonlightHTTPClient.launchApp(
                    host: host,
                    appId: appID,
                    settings: effectiveSettings,
                    resume: shouldResume
                )
                session.start(
                    host: host,
                    launchResult: launchResult,
                    settings: effectiveSettings,
                    serverInfo: serverInfo
                )
            } catch {
                launchError = error.localizedDescription
            }
        }
    }

    private func resolvedStreamSettings() -> MoonlightStreamSettings {
        var settings = store.moonlightSettings
        if settings.matchDeviceNativeDisplay {
            let bounds = UIScreen.main.nativeBounds
            let longSide = Int(max(bounds.width, bounds.height))
            let shortSide = Int(min(bounds.width, bounds.height))
            // VideoToolbox/Sunshine require even pixel dimensions
            settings.width = longSide - (longSide % 2)
            settings.height = shortSide - (shortSide % 2)
        }
        return settings
    }

    private func endSession(cancelHostApp: Bool) {
        cleanupSession(cancelHostApp: cancelHostApp)
        store.activeScreen = .gameDetail(gameID)
    }

    private func cleanupSession(cancelHostApp: Bool) {
        guard !didTerminateSession else { return }
        didTerminateSession = true
        session.stop()
        if cancelHostApp {
            store.terminateMoonlightSession(host: host)
        }
        store.inputManager.isStreamingActive = false
        store.inputManager.onProcessedInput = nil
        store.inputManager.onToggleStreamHUD = nil
    }
}
