import SwiftUI
import UIKit
import PlyxCellWarp
import PlyxInputEngine
import PlyxMoonlight
import AVFoundation

/// Full-screen CellWarp stream: video, status overlays, telemetry pill and
/// the shared tuning HUD. "End session" stops the game on the host; "Leave"
/// and any other exit (Back, app switch) keep it running there for resume.
struct CellWarpStreamView: View {
    @Bindable var store: AppStore
    let gameID: String
    let host: CellWarpHost
    /// Address picked on Play (nil = default, then the rest in order). Retry reuses it.
    let address: String?
    let appID: String
    let gameTitle: String

    @StateObject private var session = CellWarpStreamSession()
    @State private var isHUDPresented: Bool = false
    @State private var showMiniStats: Bool = true
    @State private var isKeyboardPresented: Bool = false
    @State private var didLeave: Bool = false
    @State private var isTouchControllerHidden: Bool = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CellWarpVideoView(decoder: session.videoDecoder)
                .ignoresSafeArea()

            // Whole-screen trackpad: drives a pointer inside the streamed session
            // (never the PC's desktop). Tap = click, which also re-focuses the game.
            MoonlightTrackpadOverlay(
                isEnabled: session.state == .streaming && !isHUDPresented && !isKeyboardPresented && store.moonlightTrackpadEnabled,
                sensitivity: store.moonlightTrackpadSensitivity,
                onMouseMove: { dx, dy in
                    session.sendMouseMove(dx: Int(dx), dy: Int(dy))
                },
                onMouseButton: { button, pressed in
                    let mapped: CellWarpStreamSession.MouseButton
                    switch button {
                    case .left: mapped = .left
                    case .right: mapped = .right
                    case .middle: mapped = .middle
                    }
                    session.sendMouseButton(mapped, pressed: pressed)
                },
                onMouseScroll: { deltaY, deltaX in
                    session.sendMouseScroll(dy: Int(deltaY), dx: Int(deltaX))
                }
            )
            .ignoresSafeArea()

            CellWarpCursorOverlay(
                cursor: session.cursor,
                visible: session.cursorVisible,
                videoSize: session.videoDecoder.videoSize
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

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

            switch session.state {
            case .connecting(let stage):
                statusOverlay(title: "Connecting to \(host.name)", subtitle: stage, isError: false)
            case .failed(let reason):
                statusOverlay(title: "Stream Disconnected", subtitle: reason, isError: true)
            case .ended(let reason):
                statusOverlay(title: "Session Ended", subtitle: reason, isError: true, canRetry: false)
            case .idle, .streaming:
                EmptyView()
            }

            if showMiniStats && !isHUDPresented {
                let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)
                VStack {
                    if pillAtBottom { Spacer() }
                    HStack {
                        if pillAtBottom { Spacer() }
                        MiniStreamTelemetryBar(
                            backendLabel: telemetryLabel,
                            accentColor: Color.cellwarpTeal,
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

            InStreamTuningHUDView(
                store: store,
                gameID: gameID,
                gameTitle: gameTitle,
                backendLabel: "CellWarp · \(host.name)",
                accentColor: Color.cellwarpTeal,
                isPresented: $isHUDPresented,
                showMiniStats: $showMiniStats,
                disconnectLabel: "End session",
                onShowKeyboard: {
                    isKeyboardPresented = true
                },
                streamVideo: StreamVideoControls(
                    current: session.videoMode,
                    hdrCapable: session.hdrCapable,
                    isApplying: session.isApplyingVideo,
                    apply: { [session] mode in try await session.applyVideo(mode) }
                ),
                onLeave: {
                    leave(endSession: false)
                },
                onDisconnect: {
                    leave(endSession: true)
                }
            )
        }
        .onAppear {
            beginStream()
            store.inputManager.onStreamKeyboardDismiss = { isKeyboardPresented = false }
        }
        .onDisappear {
            teardown(endSession: false)
            resetKeyboard()
        }
        .onChange(of: session.connectedAddress) { _, address in
            if let address { store.noteCellWarpAddressWorked(hostID: host.id, address: address) }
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
        let s = session.stats
        guard case .streaming = session.state, s.fps > 0 else { return "CellWarp · \(host.name)" }
        var parts = ["CW", "\(Int(s.fps.rounded()))fps"]
        if s.targetBitrateKbps > 0 {
            parts.append(String(format: "%.1fMbps", Double(s.targetBitrateKbps) / 1000))
        }
        if s.height > 0 { parts.append("\(s.height)p") }
        return parts.joined(separator: " · ")
    }

    private func statusOverlay(title: String, subtitle: String, isError: Bool, canRetry: Bool = true) -> some View {
        VStack(spacing: 10) {
            if !isError {
                ProgressView().tint(.white)
            } else {
                Image(systemName: canRetry ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(canRetry ? .orange : Color.cellwarpTeal)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            if isError {
                HStack(spacing: 12) {
                    if canRetry {
                        Button("Retry") { beginStream() }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Button("Back") { leave(endSession: false) }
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
        didLeave = false
        store.clearCellWarpLingering(hostID: host.id)
        let profile = store.resolvedProfile(forGameID: gameID)
        store.inputManager.engineConfig = profile.config
        store.inputManager.resetEngineState()
        store.inputManager.isStreamingActive = true

        store.inputManager.onProcessedInput = { [weak session] state, _ in
            session?.sendInput(state)
        }
        store.inputManager.onToggleStreamHUD = {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                isHUDPresented.toggle()
            }
        }

        session.start(
            host: store.cellwarpHost(withID: host.id) ?? host,
            address: address,
            appID: appID,
            settings: store.cellwarpSettings,
            deviceName: store.cellwarpDeviceName
        )
    }

    private func leave(endSession: Bool) {
        teardown(endSession: endSession)
        store.activeScreen = .gameDetail(gameID)
    }

    private func teardown(endSession: Bool) {
        guard !didLeave else { return }
        didLeave = true
        // Remember a game left running on the host so the game page offers Resume.
        var gameStillRunning = session.runningAppID != nil
        if case .ended = session.state { gameStillRunning = false }
        let lingerSecs = session.lingerSecs
        session.stop(endSession: endSession)
        if !endSession && gameStillRunning {
            store.markCellWarpLeft(gameID: gameID, hostID: host.id, lingerSecs: lingerSecs)
        } else {
            store.clearCellWarpLingering(hostID: host.id)
        }
        store.inputManager.isStreamingActive = false
        store.inputManager.onProcessedInput = nil
        store.inputManager.onToggleStreamHUD = nil
    }
}

/// Draws the session pointer over the video (aspect-fit, like the video layer).
private struct CellWarpCursorOverlay: View {
    let cursor: CGPoint
    let visible: Bool
    let videoSize: CGSize

    var body: some View {
        GeometryReader { geo in
            if visible, videoSize.width > 0, videoSize.height > 0 {
                let rect = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: geo.size))
                let x = rect.minX + cursor.x / videoSize.width * rect.width
                let y = rect.minY + cursor.y / videoSize.height * rect.height
                Image(systemName: "cursorarrow")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 1.5, x: 0, y: 1)
                    // The arrow's tip is its top-left corner.
                    .position(x: x + 7, y: y + 11)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: visible)
    }
}
