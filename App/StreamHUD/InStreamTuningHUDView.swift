import SwiftUI
import PlyxCellWarp
import PlyxInputEngine
import PlyxProfiles

/// Matte dark-gray slide-over tuning drawer summoned mid-stream via right-edge swipe or View+Menu chord.
/// Supports full gamepad navigation while open (intercepting controller inputs cleanly away from the stream).
struct InStreamTuningHUDView: View {
    @Bindable var store: AppStore
    let gameID: String
    let gameTitle: String
    let backendLabel: String
    let accentColor: Color
    @Binding var isPresented: Bool
    @Binding var showMiniStats: Bool
    var disconnectLabel: String = "End Session"
    /// Shows the "Show Keyboard" row when set (Moonlight and CellWarp only).
    var onShowKeyboard: (() -> Void)? = nil
    /// CellWarp only: shows the "Stream settings" submenu.
    var streamVideo: StreamVideoControls? = nil
    /// When set, the footer is "Leave" + `disconnectLabel` (Leave keeps the
    /// game running on the host); otherwise "Resume" + `disconnectLabel`.
    var onLeave: (() -> Void)? = nil
    let onDisconnect: () -> Void

    @State private var config: InputEngineConfig = InputEngineConfig()
    @State private var didRecalibrateFlash: Bool = false
    @State private var focusedRow: Int = 0
    @State private var footerCol: Int = 0 // 0 = Resume / Leave, 1 = Disconnect / End
    @State private var isStreamPageOpen = false
    @State private var streamDraft: CellWarpVideoMode?
    @State private var streamFocus: Int = 0
    @State private var streamToast: String?

    private var showFocusRing: Bool {
        store.inputManager.isControllerNavigating
    }

    private enum HUDRow: Int, Hashable {
        case streamSettings
        case gyroEnabled
        case recalibrate
        case outputMode
        case coordinateSpace
        case sensitivityX
        case sensitivityY
        case antiDeadzone
        case smoothing
        case softTrigger
        case fullTrigger
        case suppressSoftLT
        case haptics
        case invertX
        case invertY
        case miniStats
        case fillScreen
        case touchController
        case touchOpacity
        case trackpadEnabled
        case trackpadSensitivity
        case showKeyboard
        case fixGuideRouting
        case footerActions
    }

    private var controlsLabel: String {
        store.displayName(for: store.editTarget(forGameID: gameID))
    }

    private var controlsFootnote: String {
        let target = store.editTarget(forGameID: gameID)
        let count = store.usageCount(for: target)
        switch target {
        case .game: return "Changes save to this game's own profile."
        case .standard, .shared:
            return count > 1
                ? "Changes save to \(controlsLabel), used by \(count) games. Remap buttons from the game page."
                : "Changes save to \(controlsLabel). Remap buttons from the game page."
        }
    }

    private var isGFNSession: Bool {
        backendLabel.localizedCaseInsensitiveContains("GeForce")
    }

    private var showGuideRoutingFix: Bool {
        store.inputManager.isControllerConnected && store.inputManager.homeButtonRoutingStatus == .claimedBySystem
    }

    private var visibleRows: [HUDRow] {
        var rows: [HUDRow] = []
        if streamVideo != nil { rows.append(.streamSettings) }
        rows.append(.gyroEnabled)
        if config.gyroEnabled {
            rows.append(contentsOf: [.recalibrate, .outputMode, .coordinateSpace, .sensitivityX, .sensitivityY])
            if config.outputMode == .rightStick {
                rows.append(.antiDeadzone)
            }
            rows.append(.smoothing)
            if config.twoStageTrigger.enabled {
                rows.append(contentsOf: [.softTrigger, .fullTrigger, .suppressSoftLT, .haptics])
            }
            rows.append(contentsOf: [.invertX, .invertY])
        }
        rows.append(.miniStats)
        if isGFNSession {
            rows.append(.fillScreen)
        } else {
            rows.append(.touchController)
            if store.touchControllerMode != .off {
                rows.append(.touchOpacity)
            }
            rows.append(.trackpadEnabled)
            if store.moonlightTrackpadEnabled {
                rows.append(.trackpadSensitivity)
            }
        }
        if onShowKeyboard != nil && !isGFNSession {
            rows.append(.showKeyboard)
        }
        if showGuideRoutingFix {
            rows.append(.fixGuideRouting)
        }
        rows.append(.footerActions)
        return rows
    }

    private var activeRow: HUDRow? {
        let rows = visibleRows
        guard !rows.isEmpty else { return nil }
        return rows[min(focusedRow, rows.count - 1)]
    }

    private func isRowFocused(_ row: HUDRow) -> Bool {
        showFocusRing && activeRow == row
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // Subtle tap-to-dismiss scrim when open
            if isPresented {
                Color.black.opacity(0.38)
                    .ignoresSafeArea()
                    .onTapGesture {
                        closeHUD()
                    }
            }

            // Right-edge swipe trigger zone when closed
            if !isPresented {
                Color.clear
                    .frame(width: 24)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 16)
                            .onEnded { value in
                                if value.translation.width < -24 {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                        isPresented = true
                                    }
                                }
                            }
                    )
            }

            // Slide-Over Matte Dark-Gray Drawer
            if isPresented {
                VStack(spacing: 0) {
                    if isStreamPageOpen, let streamVideo {
                        streamSettingsPage(streamVideo)
                    } else {
                        // Header
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(gameTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.matteInk)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Circle().fill(accentColor).frame(width: 6, height: 6)
                                    Text("\(backendLabel) · Controls: \(controlsLabel)")
                                        .font(.caption2)
                                        .foregroundStyle(Color.matteMuted)
                                }
                            }
                            Spacer()
                            if config.gyroEnabled {
                            Button {
                                triggerRecalibrate()
                            } label: {
                                Text(didRecalibrateFlash ? "Zeroed" : "Recalibrate")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(didRecalibrateFlash ? store.accentColorChoice.onAccentForeground : Color.matteInk)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        didRecalibrateFlash ? store.accentColor : Color.deckElevated,
                                        in: Capsule()
                                    )
                                    .controllerCapsuleFocusRing(isRowFocused(.recalibrate), accent: store.accentColor)
                            }
                            .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 12)

                        ScrollViewReader { scrollProxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 12) {
                                    if let streamVideo {
                                        streamSettingsRow(streamVideo)
                                    }

                                    hudToggle("Gyro Aiming", row: .gyroEnabled, isOn: $config.gyroEnabled)

                                    Text(controlsFootnote)
                                        .font(.caption2)
                                        .foregroundStyle(Color.matteMuted)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if config.gyroEnabled {
                                    // Output Mode
                                    VStack(alignment: .leading, spacing: 6) {
                                        labelHeader("Output Mode")
                                        HStack(spacing: 6) {
                                            ForEach(GyroOutputMode.allCases) { mode in
                                                let selected = config.outputMode == mode
                                                Button {
                                                    config.outputMode = mode
                                                } label: {
                                                    Text(mode.displayName)
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(selected ? Color.matteInk : Color.matteMuted)
                                                        .frame(maxWidth: .infinity)
                                                        .padding(.vertical, 7)
                                                        .background(
                                                            selected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                        )
                                                        .controllerFocusRing(isRowFocused(.outputMode) && selected, accent: store.accentColor, cornerRadius: 9)
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                    }
                                    .id(HUDRow.outputMode)

                                    // Coordinate Space
                                    VStack(alignment: .leading, spacing: 6) {
                                        labelHeader("Coordinate Space")
                                        HStack(spacing: 6) {
                                            ForEach(GyroCoordinateSpace.allCases) { space in
                                                let selected = config.coordinateSpace == space
                                                Button {
                                                    config.coordinateSpace = space
                                                } label: {
                                                    Text(space.displayName)
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(selected ? Color.matteInk : Color.matteMuted)
                                                        .frame(maxWidth: .infinity)
                                                        .padding(.vertical, 7)
                                                        .background(
                                                            selected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                        )
                                                        .controllerFocusRing(isRowFocused(.coordinateSpace) && selected, accent: store.accentColor, cornerRadius: 9)
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                    }
                                    .id(HUDRow.coordinateSpace)

                                    // Sliders
                                    hudSlider(
                                        "Sensitivity X",
                                        row: .sensitivityX,
                                        value: Binding(
                                            get: { Double(config.shaping.sensitivityX) },
                                            set: { config.shaping.sensitivityX = Float($0) }
                                        ),
                                        range: 0.3...4.5,
                                        formatted: { String(format: "%.1fx", $0) }
                                    )

                                    hudSlider(
                                        "Sensitivity Y",
                                        row: .sensitivityY,
                                        value: Binding(
                                            get: { Double(config.shaping.sensitivityY) },
                                            set: { config.shaping.sensitivityY = Float($0) }
                                        ),
                                        range: 0.3...4.5,
                                        formatted: { String(format: "%.1fx", $0) }
                                    )

                                    if config.outputMode == .rightStick {
                                        hudSlider(
                                            "Anti-Deadzone",
                                            row: .antiDeadzone,
                                            value: Binding(
                                                get: { Double(config.shaping.antiDeadzone) },
                                                set: { config.shaping.antiDeadzone = Float($0) }
                                            ),
                                            range: 0...0.35,
                                            formatted: { "\(Int($0 * 100))%" }
                                        )
                                    }

                                    hudSlider(
                                        "Steady-Aim Smoothing",
                                        row: .smoothing,
                                        value: Binding(
                                            get: { Double(config.shaping.steadyAimSmoothing) },
                                            set: { config.shaping.steadyAimSmoothing = Float($0) }
                                        ),
                                        range: 0...0.85,
                                        formatted: { "\(Int($0 * 100))%" }
                                    )

                                    if config.twoStageTrigger.enabled {
                                    hudSlider(
                                        "Soft Pull Threshold",
                                        row: .softTrigger,
                                        value: Binding(
                                            get: { Double(config.twoStageTrigger.softPullThreshold) },
                                            set: { config.twoStageTrigger.softPullThreshold = min(Float($0), config.twoStageTrigger.fullPullThreshold - 0.1) }
                                        ),
                                        range: 0.05...0.60,
                                        formatted: { "\(Int($0 * 100))%" }
                                    )

                                    hudSlider(
                                        "Full Pull Threshold",
                                        row: .fullTrigger,
                                        value: Binding(
                                            get: { Double(config.twoStageTrigger.fullPullThreshold) },
                                            set: { config.twoStageTrigger.fullPullThreshold = max(Float($0), config.twoStageTrigger.softPullThreshold + 0.1) }
                                        ),
                                        range: 0.50...0.98,
                                        formatted: { "\(Int($0 * 100))%" }
                                    )

                                    VStack(spacing: 6) {
                                        hudToggle("Hold Trigger at 0 until Full-Pull", row: .suppressSoftLT, isOn: $config.twoStageTrigger.suppressTriggerInSoftZone)
                                        hudToggle("Taptic Click Detents", row: .haptics, isOn: $config.twoStageTrigger.hapticsEnabled)
                                    }
                                    }

                                    VStack(spacing: 6) {
                                        hudToggle("Invert Gyro X", row: .invertX, isOn: $config.shaping.invertX)
                                        hudToggle("Invert Gyro Y", row: .invertY, isOn: $config.shaping.invertY)
                                    }
                                    }

                                    // Quick Toggles
                                    VStack(spacing: 6) {
                                        hudToggle("Mini Telemetry Bar", row: .miniStats, isOn: $showMiniStats)
                                        if isGFNSession {
                                            hudToggle("Fill Screen (Crop Bars)", row: .fillScreen, isOn: $store.gfnFillScreen)
                                        } else {
                                            touchControllerRow
                                            if store.touchControllerMode != .off {
                                                hudSlider(
                                                    "On-Screen Controller Opacity",
                                                    row: .touchOpacity,
                                                    value: $store.touchControllerOpacity,
                                                    range: 0.2...1.0,
                                                    formatted: { "\(Int(($0 * 100).rounded()))%" }
                                                )
                                            }
                                            hudToggle("Screen Trackpad Mouse", row: .trackpadEnabled, isOn: $store.moonlightTrackpadEnabled)
                                            if store.moonlightTrackpadEnabled {
                                                hudSlider(
                                                    "Trackpad Sensitivity",
                                                    row: .trackpadSensitivity,
                                                    value: $store.moonlightTrackpadSensitivity,
                                                    range: 0.5...4.0,
                                                    formatted: { String(format: "%.1fx", $0) }
                                                )
                                            }
                                        }
                                        if onShowKeyboard != nil && !isGFNSession {
                                            Button {
                                                showKeyboard()
                                            } label: {
                                                HStack {
                                                    Image(systemName: "keyboard")
                                                        .font(.system(size: 12, weight: .semibold))
                                                    Text("Show Keyboard")
                                                        .font(.caption.weight(.semibold))
                                                    Spacer()
                                                }
                                                .foregroundStyle(Color.matteInk)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 8)
                                                .background(Color.deckBlack.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .controllerFocusRing(isRowFocused(.showKeyboard), accent: store.accentColor, cornerRadius: 10)
                                            }
                                            .buttonStyle(.plain)
                                            .id(HUDRow.showKeyboard)
                                        }
                                        if showGuideRoutingFix {
                                            Button {
                                                store.inputManager.openHomeButtonSettings()
                                            } label: {
                                                HStack {
                                                    Image(systemName: "gearshape")
                                                        .font(.system(size: 12, weight: .semibold))
                                                        .foregroundStyle(store.accentColor)
                                                    Text("Allow Guide Button in iOS Settings")
                                                        .font(.caption.weight(.semibold))
                                                        .foregroundStyle(Color.matteInk)
                                                    Spacer()
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 8)
                                                .background(Color.deckElevated.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .controllerFocusRing(isRowFocused(.fixGuideRouting), accent: store.accentColor, cornerRadius: 10)
                                            }
                                            .buttonStyle(.plain)
                                            .id(HUDRow.fixGuideRouting)
                                        }
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                            .onChange(of: focusedRow) { _, _ in
                                if let active = activeRow, active != .recalibrate, active != .footerActions {
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        scrollProxy.scrollTo(active, anchor: .center)
                                    }
                                }
                            }
                        }

                        // Footer Actions
                        HStack(spacing: 10) {
                            Button {
                                if let onLeave {
                                    store.inputManager.isOverlayMenuActive = false
                                    onLeave()
                                } else {
                                    closeHUD()
                                }
                            } label: {
                                Text(onLeave == nil ? "Resume" : "Leave")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.matteInk)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .controllerFocusRing(isRowFocused(.footerActions) && footerCol == 0, accent: store.accentColor, cornerRadius: 11)
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.inputManager.isOverlayMenuActive = false
                                onDisconnect()
                            } label: {
                                Text(disconnectLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color(hex: "#F06454"))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.deckBlack.opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .controllerFocusRing(isRowFocused(.footerActions) && footerCol == 1, accent: Color(hex: "#F06454"), cornerRadius: 11)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                    }
                }
                .frame(width: 316)
                .background(Color.deckSurface.opacity(0.97))
                .ignoresSafeArea(edges: .vertical)
                .transition(.move(edge: .trailing))
            }
        }
        .overlay(alignment: .topLeading) {
            if let streamToast {
                Text(streamToast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(16)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            config = store.resolvedProfile(forGameID: gameID).config
            store.inputManager.isOverlayMenuActive = isPresented
        }
        .onDisappear {
            store.inputManager.isOverlayMenuActive = false
        }
        .onChange(of: isPresented) { _, presented in
            store.inputManager.isOverlayMenuActive = presented
            if presented {
                focusedRow = 0
                footerCol = 0
            } else {
                isStreamPageOpen = false
            }
        }
        .onChange(of: config) { _, updated in
            store.updateConfig(updated, forGameID: gameID)
        }
        .onControllerNav(store.inputManager, isActive: isPresented) { event in
            handleNav(event)
        }
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        if isStreamPageOpen {
            return handleStreamNav(event)
        }
        let rows = visibleRows
        guard !rows.isEmpty else { return false }

        switch event {
        case .back, .menu:
            closeHUD()
            return true
        case .up:
            focusedRow = (focusedRow - 1 + rows.count) % rows.count
            return true
        case .down:
            focusedRow = (focusedRow + 1) % rows.count
            return true
        case .left:
            adjustActiveRow(delta: -1)
            return true
        case .right:
            adjustActiveRow(delta: 1)
            return true
        case .confirm:
            confirmActiveRow()
            return true
        case .secondaryAction:
            triggerRecalibrate()
            return true
        case .filterPrev, .filterNext, .tertiaryAction:
            return true
        }
    }

    private func adjustActiveRow(delta: Int) {
        guard let row = activeRow else { return }
        let d = Float(delta)
        switch row {
        case .outputMode:
            let all = GyroOutputMode.allCases
            if let idx = all.firstIndex(of: config.outputMode) {
                config.outputMode = all[(idx + delta + all.count) % all.count]
            }
        case .coordinateSpace:
            let all = GyroCoordinateSpace.allCases
            if let idx = all.firstIndex(of: config.coordinateSpace) {
                config.coordinateSpace = all[(idx + delta + all.count) % all.count]
            }
        case .sensitivityX:
            config.shaping.sensitivityX = max(0.3, min(4.5, config.shaping.sensitivityX + d * 0.1))
        case .sensitivityY:
            config.shaping.sensitivityY = max(0.3, min(4.5, config.shaping.sensitivityY + d * 0.1))
        case .antiDeadzone:
            config.shaping.antiDeadzone = max(0.0, min(0.35, config.shaping.antiDeadzone + d * 0.02))
        case .smoothing:
            config.shaping.steadyAimSmoothing = max(0.0, min(0.85, config.shaping.steadyAimSmoothing + d * 0.05))
        case .softTrigger:
            let next = config.twoStageTrigger.softPullThreshold + d * 0.05
            config.twoStageTrigger.softPullThreshold = max(0.05, min(min(0.60, config.twoStageTrigger.fullPullThreshold - 0.1), next))
        case .fullTrigger:
            let next = config.twoStageTrigger.fullPullThreshold + d * 0.05
            config.twoStageTrigger.fullPullThreshold = min(0.98, max(max(0.50, config.twoStageTrigger.softPullThreshold + 0.1), next))
        case .trackpadSensitivity:
            store.moonlightTrackpadSensitivity = max(0.5, min(4.0, store.moonlightTrackpadSensitivity + Double(d) * 0.2))
        case .touchController:
            let all = TouchControllerMode.allCases
            if let idx = all.firstIndex(of: store.touchControllerMode) {
                store.touchControllerMode = all[(idx + delta + all.count) % all.count]
            }
        case .touchOpacity:
            store.touchControllerOpacity = max(0.2, min(1.0, store.touchControllerOpacity + Double(d) * 0.1))
        case .footerActions:
            footerCol = (footerCol + delta + 2) % 2
        default:
            break
        }
    }

    private func confirmActiveRow() {
        guard let row = activeRow else { return }
        switch row {
        case .gyroEnabled: config.gyroEnabled.toggle()
        case .recalibrate: triggerRecalibrate()
        case .outputMode: adjustActiveRow(delta: 1)
        case .coordinateSpace: adjustActiveRow(delta: 1)
        case .suppressSoftLT: config.twoStageTrigger.suppressTriggerInSoftZone.toggle()
        case .haptics: config.twoStageTrigger.hapticsEnabled.toggle()
        case .invertX: config.shaping.invertX.toggle()
        case .invertY: config.shaping.invertY.toggle()
        case .miniStats: showMiniStats.toggle()
        case .fillScreen: store.gfnFillScreen.toggle()
        case .trackpadEnabled: store.moonlightTrackpadEnabled.toggle()
        case .touchController: store.touchControllerMode = store.touchControllerMode.next()
        case .showKeyboard:
            showKeyboard()
        case .fixGuideRouting:
            store.inputManager.openHomeButtonSettings()
        case .streamSettings:
            openStreamPage()
        case .footerActions:
            if footerCol == 0 {
                if let onLeave {
                    store.inputManager.isOverlayMenuActive = false
                    onLeave()
                } else {
                    closeHUD()
                }
            } else {
                store.inputManager.isOverlayMenuActive = false
                onDisconnect()
            }
        default:
            break
        }
    }

    private func showKeyboard() {
        closeHUD()
        onShowKeyboard?()
    }

    private func closeHUD() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isPresented = false
        }
    }

    private func triggerRecalibrate() {
        store.inputManager.recalibrateZeroDrift()
        didRecalibrateFlash = true
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            didRecalibrateFlash = false
        }
    }

    private func labelHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.matteMuted)
    }

    private func hudSlider(
        _ title: String,
        row: HUDRow,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        formatted: (Double) -> String
    ) -> some View {
        let focused = isRowFocused(row)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Color.matteInk.opacity(0.9))
                Spacer()
                Text(formatted(value.wrappedValue))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(focused ? store.accentColor : Color.matteInk)
            }
            Slider(value: value, in: range)
                .tint(store.accentColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(focused ? Color.deckElevated.opacity(0.7) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
        .id(row)
    }

    /// On-screen controller mode: Auto (no pad connected) / Always / Off.
    private var touchControllerRow: some View {
        let focused = isRowFocused(.touchController)
        return HStack(spacing: 8) {
            Text("On-Screen Controller")
                .font(.caption)
                .foregroundStyle(Color.matteInk.opacity(0.9))
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                ForEach(TouchControllerMode.allCases) { mode in
                    let selected = store.touchControllerMode == mode
                    Button {
                        store.touchControllerMode = mode
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(selected ? Color.black : Color.matteInk.opacity(0.8))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(selected ? store.accentColor : Color.deckElevated.opacity(0.6), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(focused ? Color.deckElevated.opacity(0.7) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
        .id(HUDRow.touchController)
    }

    private func hudToggle(_ title: String, row: HUDRow, isOn: Binding<Bool>) -> some View {
        let focused = isRowFocused(row)
        return Toggle(title, isOn: isOn)
            .font(.caption)
            .foregroundStyle(Color.matteInk.opacity(0.9))
            .tint(store.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(focused ? Color.deckElevated.opacity(0.7) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
            .id(row)
    }
}

/// Collapsible corner mini telemetry pill (matte dark gray).
struct MiniStreamTelemetryBar: View {
    let backendLabel: String
    let accentColor: Color
    let outputMode: GyroOutputMode
    var gyroEnabled: Bool = true
    let gyroActive: Bool
    let onToggleHUD: () -> Void

    var body: some View {
        Button(action: onToggleHUD) {
            HStack(spacing: 8) {
                Circle().fill(accentColor).frame(width: 6, height: 6)
                Text(backendLabel)
                    .fontWeight(.semibold)
                Text("·").opacity(0.45)
                HStack(spacing: 4) {
                    Circle()
                        .fill(gyroActive ? accentColor : Color.matteMuted.opacity(0.4))
                        .frame(width: 5, height: 5)
                    Text(gyroEnabled ? outputMode.displayName : "Gyro Off")
                }
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.75)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.matteInk)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.deckSurface.opacity(0.88), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Stream settings submenu (CellWarp)

/// What the HUD needs to show and change the running video stream.
struct StreamVideoControls {
    /// The host's accepted config (nil until the stream is up).
    var current: CellWarpVideoMode?
    var hdrCapable: Bool
    var isApplying: Bool
    /// Re-offer the video; returns what the host accepted.
    var apply: (CellWarpVideoMode) async throws -> CellWarpVideoMode
}

private enum StreamSettingsRow: Hashable {
    case resolution, fps, bitrate, hdr, apply
}

private enum StreamVideoOptions {
    static let heights = [720, 864, 1080]
    static let fps = [30, 60, 120]
    static let bitratesKbps = [3_000, 6_000, 10_000, 15_000, 20_000, 30_000, 40_000, 50_000]

    static func heights(including current: Int) -> [Int] {
        Array(Set(heights + [current])).sorted()
    }

    /// Next bitrate step from `kbps` in `delta`'s direction (values between steps snap).
    static func stepBitrate(_ kbps: Int, by delta: Int) -> Int {
        if delta > 0 {
            return bitratesKbps.first { $0 > kbps } ?? bitratesKbps.last!
        }
        return bitratesKbps.last { $0 < kbps } ?? bitratesKbps.first!
    }

    static func bitrateLabel(_ kbps: Int) -> String {
        let mbps = Double(kbps) / 1000
        return mbps == mbps.rounded() ? "\(Int(mbps)) Mbps" : String(format: "%.1f Mbps", mbps)
    }

    /// Same aspect ratio as the current stream at a new height (even sizes).
    static func mode(_ mode: CellWarpVideoMode, height: Int) -> CellWarpVideoMode {
        var m = mode
        let aspect = mode.height > 0 ? Double(mode.width) / Double(mode.height) : 16.0 / 9.0
        let w = Int((Double(height) * aspect).rounded())
        m.width = max(2, w - w % 2)
        m.height = height
        return m
    }
}

extension InStreamTuningHUDView {
    private var streamRows: [StreamSettingsRow] {
        var rows: [StreamSettingsRow] = [.resolution, .fps, .bitrate]
        if streamVideo?.hdrCapable == true { rows.append(.hdr) }
        rows.append(.apply)
        return rows
    }

    private var activeStreamRow: StreamSettingsRow {
        let rows = streamRows
        return rows[min(streamFocus, rows.count - 1)]
    }

    private func isStreamRowFocused(_ row: StreamSettingsRow) -> Bool {
        showFocusRing && activeStreamRow == row
    }

    private var hasStreamChanges: Bool {
        guard let draft = streamDraft, let current = streamVideo?.current else { return false }
        return draft.height != current.height || draft.fps != current.fps
            || draft.bitrateKbps != current.bitrateKbps || draft.hdr != current.hdr
    }

    func streamSettingsRow(_ controls: StreamVideoControls) -> some View {
        let focused = isRowFocused(.streamSettings)
        return Button {
            openStreamPage()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stream settings")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                    Text(controls.current?.summary ?? "Connecting…")
                        .font(.caption2)
                        .foregroundStyle(Color.matteMuted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.matteMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(focused ? Color.deckElevated : Color.deckBlack.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
        }
        .buttonStyle(.plain)
        .disabled(controls.current == nil)
        .id(HUDRow.streamSettings)
    }

    func openStreamPage() {
        guard let current = streamVideo?.current else { return }
        streamDraft = current
        streamFocus = 0
        withAnimation(.easeOut(duration: 0.18)) { isStreamPageOpen = true }
    }

    private func closeStreamPage() {
        withAnimation(.easeOut(duration: 0.18)) { isStreamPageOpen = false }
    }

    func streamSettingsPage(_ controls: StreamVideoControls) -> some View {
        let draft = streamDraft ?? controls.current
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                closeStreamPage()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(store.accentColor)
                    Text("Stream settings")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)

            if let draft {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        streamSegment(
                            "Resolution",
                            row: .resolution,
                            options: StreamVideoOptions.heights(including: draft.height),
                            selected: draft.height,
                            label: { "\($0)p" },
                            select: { streamDraft = StreamVideoOptions.mode(draft, height: $0) }
                        )
                        streamSegment(
                            "Frame rate",
                            row: .fps,
                            options: StreamVideoOptions.fps,
                            selected: draft.fps,
                            label: { "\($0)" },
                            select: { streamDraft?.fps = $0 }
                        )
                        streamBitrateRow(draft)
                        if controls.hdrCapable {
                            Toggle("HDR", isOn: Binding(
                                get: { streamDraft?.hdr ?? false },
                                set: { streamDraft?.hdr = $0 }
                            ))
                            .font(.caption)
                            .foregroundStyle(Color.matteInk.opacity(0.9))
                            .tint(store.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(isStreamRowFocused(.hdr) ? Color.deckElevated.opacity(0.7) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .controllerFocusRing(isStreamRowFocused(.hdr), accent: store.accentColor, cornerRadius: 10)
                        }

                        let canApply = hasStreamChanges && !controls.isApplying
                        Button {
                            applyStreamDraft()
                        } label: {
                            HStack(spacing: 8) {
                                if controls.isApplying {
                                    ProgressView().tint(Color(hex: "#06181C")).controlSize(.small)
                                }
                                Text(controls.isApplying ? "Applying…" : "Apply")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(Color(hex: "#06181C"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(store.accentColor.opacity(canApply || controls.isApplying ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .controllerFocusRing(isStreamRowFocused(.apply), accent: Color.white, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canApply)

                        Text("The picture freezes briefly while it applies. Switching HDR takes about a second.")
                            .font(.caption2)
                            .foregroundStyle(Color.matteMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            } else {
                Spacer()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func streamSegment(
        _ title: String,
        row: StreamSettingsRow,
        options: [Int],
        selected: Int,
        label: @escaping (Int) -> String,
        select: @escaping (Int) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            labelHeader(title)
            HStack(spacing: 6) {
                ForEach(options, id: \.self) { option in
                    let isSelected = option == selected
                    Button {
                        select(option)
                    } label: {
                        Text(label(option))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .controllerFocusRing(isStreamRowFocused(row) && isSelected, accent: store.accentColor, cornerRadius: 9)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func streamBitrateRow(_ draft: CellWarpVideoMode) -> some View {
        let focused = isStreamRowFocused(.bitrate)
        return HStack {
            Text("Bitrate")
                .font(.caption)
                .foregroundStyle(Color.matteInk.opacity(0.9))
            Spacer()
            stepButton("minus") { streamDraft?.bitrateKbps = StreamVideoOptions.stepBitrate(draft.bitrateKbps, by: -1) }
            Text(StreamVideoOptions.bitrateLabel(draft.bitrateKbps))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(focused ? store.accentColor : Color.matteInk)
                .frame(minWidth: 64)
            stepButton("plus") { streamDraft?.bitrateKbps = StreamVideoOptions.stepBitrate(draft.bitrateKbps, by: 1) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(focused ? Color.deckElevated.opacity(0.7) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.matteInk)
                .frame(width: 26, height: 26)
                .background(Color.deckBlack.opacity(0.55), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func applyStreamDraft() {
        guard let controls = streamVideo, let requested = streamDraft, hasStreamChanges, !controls.isApplying else { return }
        Task { @MainActor in
            do {
                let accepted = try await controls.apply(requested)
                streamDraft = accepted
                let adjusted = accepted.height != requested.height || accepted.fps != requested.fps
                    || accepted.bitrateKbps != requested.bitrateKbps || accepted.hdr != requested.hdr
                showStreamToast((adjusted ? "Host adjusted · " : "Applied · ") + accepted.summary)
            } catch {
                showStreamToast("Couldn't apply: \(error.localizedDescription)")
            }
        }
    }

    private func showStreamToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { streamToast = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if streamToast == text {
                withAnimation(.easeOut(duration: 0.3)) { streamToast = nil }
            }
        }
    }

    func handleStreamNav(_ event: ControllerNavEvent) -> Bool {
        let rows = streamRows
        switch event {
        case .back:
            closeStreamPage()
        case .menu:
            closeHUD()
        case .up:
            streamFocus = (streamFocus - 1 + rows.count) % rows.count
        case .down:
            streamFocus = (streamFocus + 1) % rows.count
        case .left:
            adjustStreamRow(delta: -1)
        case .right:
            adjustStreamRow(delta: 1)
        case .confirm:
            switch activeStreamRow {
            case .hdr: streamDraft?.hdr.toggle()
            case .apply: applyStreamDraft()
            default: adjustStreamRow(delta: 1)
            }
        case .secondaryAction, .filterPrev, .filterNext, .tertiaryAction:
            break
        }
        return true
    }

    private func adjustStreamRow(delta: Int) {
        guard let draft = streamDraft else { return }
        func cycle(_ options: [Int], _ value: Int) -> Int {
            let idx = options.firstIndex(of: value) ?? 0
            return options[(idx + delta + options.count) % options.count]
        }
        switch activeStreamRow {
        case .resolution:
            let h = cycle(StreamVideoOptions.heights(including: draft.height), draft.height)
            streamDraft = StreamVideoOptions.mode(draft, height: h)
        case .fps:
            streamDraft?.fps = cycle(StreamVideoOptions.fps, draft.fps)
        case .bitrate:
            streamDraft?.bitrateKbps = StreamVideoOptions.stepBitrate(draft.bitrateKbps, by: delta)
        case .hdr:
            streamDraft?.hdr.toggle()
        case .apply:
            break
        }
    }
}
