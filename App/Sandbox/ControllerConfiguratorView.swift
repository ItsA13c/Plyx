import SwiftUI
import UIKit
import PlyxInputEngine
import PlyxProfiles

enum ConfiguratorTab: String, CaseIterable, Identifiable {
    case buttons
    case sticks
    case triggers
    case gyro
    case profile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .buttons: return "Buttons"
        case .sticks: return "Sticks"
        case .triggers: return "Triggers"
        case .gyro: return "Gyro"
        case .profile: return "Profile"
        }
    }

    var icon: String {
        switch self {
        case .buttons: return "square.grid.2x2"
        case .sticks: return "circle.circle"
        case .triggers: return "dial.low"
        case .gyro: return "gyroscope"
        case .profile: return "person.crop.square"
        }
    }
}

/// Rows of the Profile tab, built from what the current target allows.
private enum ProfileAction: Hashable {
    case rename
    case customizeForGame(String)
    case saveAsShared
    case reset
    case delete
    case export
}

private enum NamePrompt: Identifiable {
    case saveAsShared
    case rename
    var id: Int { self == .saveAsShared ? 0 : 1 }
}

/// Controller profile editor with full gamepad navigation:
/// LB/RB switch tabs, Up/Down move, Left/Right change values, A toggles/confirms,
/// X resets the selected button (Buttons tab), Y recalibrates gyro, B closes.
struct ControllerConfiguratorView: View {
    @Bindable var store: AppStore
    let target: ProfileEditTarget
    let origin: ConfiguratorOrigin

    @State private var selectedTab: ConfiguratorTab = .buttons
    @State private var focusedRow: Int = 0
    @State private var config: InputEngineConfig = .standard
    @State private var didLoad = false
    @State private var simulatorLT: Double = 0
    @State private var useSimulatorLT: Bool = false
    @State private var exportedJSONPreview: String?
    @State private var namePrompt: NamePrompt?
    @State private var nameDraft: String = ""
    @State private var confirmDelete = false

    private var showFocusRing: Bool {
        store.inputManager.isControllerNavigating
    }

    private func isRowFocused(_ row: Int) -> Bool {
        showFocusRing && focusedRow == row
    }

    private var originGameID: String? {
        if case .game(let id) = origin { return id }
        return nil
    }

    private var profileName: String { store.displayName(for: target) }

    var body: some View {
        let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)
        let accent = store.accentColor

        VStack(spacing: 0) {
            topTabBar(margins: margins)

            HStack(spacing: 0) {
                // Left bench: live controller diagram
                VStack(spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.inputManager.connectedControllerName ?? "Extended Gamepad")
                                .font(ConsoleType.display(17, weight: .bold))
                                .foregroundStyle(Color.matteInk)
                            Text(statusSubtitle)
                                .font(.caption)
                                .foregroundStyle(Color.matteMuted)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(store.inputManager.processedState.gyroActive ? accent : Color.matteMuted.opacity(0.35))
                                .frame(width: 7, height: 7)
                            Text(gyroStatusText)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.matteInk.opacity(0.85))
                        }
                    }
                    .padding(.leading, margins.leading)
                    .padding(.trailing, 18)
                    .padding(.top, 12)

                    GenericControllerDiagramView(
                        raw: store.inputManager.rawSnapshot,
                        processed: store.inputManager.processedState,
                        accent: accent,
                        onAccent: store.accentColorChoice.onAccentForeground,
                        onSelectRegion: { tab in
                            selectedTab = tab
                            focusedRow = 0
                        }
                    )
                    .padding(.leading, margins.leading - 12)
                    .padding(.trailing, 12)
                    .padding(.bottom, margins.bottom)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.deckBlack)

                // Right parameter bay
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            scopeBanner
                            inspectorContent
                        }
                        .padding(.leading, 18)
                        .padding(.trailing, margins.trailing)
                        .padding(.vertical, 16)
                    }
                    .onChange(of: focusedRow) { _, newRow in
                        withAnimation(.easeOut(duration: 0.15)) {
                            scrollProxy.scrollTo("cfg-\(selectedTab.rawValue)-\(newRow)", anchor: .center)
                        }
                    }
                }
                .frame(width: 312 + margins.trailing)
                .background(Color.deckSurface)
            }
        }
        .background(Color.deckBlack.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .environment(\.colorScheme, .dark)
        .onAppear {
            config = store.profile(for: target).config
            store.inputManager.engineConfig = config
            didLoad = true
        }
        .onDisappear {
            store.inputManager.simulatedLeftTrigger = nil
            store.inputManager.simulatedGyro2D = nil
        }
        .onChange(of: config) { _, newValue in
            guard didLoad else { return }
            store.saveConfig(newValue, to: target)
        }
        .onChange(of: selectedTab) { _, _ in
            focusedRow = 0
        }
        .onControllerNav(store.inputManager, isActive: exportedJSONPreview == nil && namePrompt == nil && !confirmDelete) { event in
            handleNav(event)
        }
        .alert(
            namePrompt == .rename ? "Rename Profile" : "New Shared Profile",
            isPresented: Binding(get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } }),
            presenting: namePrompt
        ) { prompt in
            TextField("Name", text: $nameDraft)
            Button("Cancel", role: .cancel) { namePrompt = nil }
            Button(prompt == .rename ? "Rename" : "Create") { commitNamePrompt(prompt) }
        } message: { prompt in
            Text(prompt == .rename
                 ? "Games linked to this profile keep using it."
                 : "Saves these settings as a profile any game can use.")
        }
        .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(deleteButtonLabel, role: .destructive) { performDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .sheet(isPresented: Binding(
            get: { exportedJSONPreview != nil },
            set: { if !$0 { exportedJSONPreview = nil } }
        )) {
            NavigationStack {
                ScrollView {
                    Text(exportedJSONPreview ?? "")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding()
                }
                .navigationTitle("Profile JSON")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Copy") {
                            UIPasteboard.general.string = exportedJSONPreview
                            store.showTemporaryBanner("Profile JSON copied")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { exportedJSONPreview = nil }
                    }
                }
            }
            .onControllerNav(store.inputManager) { event in
                if event == .back || event == .confirm || event == .menu {
                    exportedJSONPreview = nil
                }
                return true
            }
        }
    }

    // MARK: - Controller Navigation

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        let tabs = ConfiguratorTab.allCases
        switch event {
        case .back, .menu:
            store.closeConfigurator(origin: origin)
            return true
        case .filterPrev:
            if let idx = tabs.firstIndex(of: selectedTab) {
                selectedTab = tabs[(idx - 1 + tabs.count) % tabs.count]
            }
            return true
        case .filterNext:
            if let idx = tabs.firstIndex(of: selectedTab) {
                selectedTab = tabs[(idx + 1) % tabs.count]
            }
            return true
        case .tertiaryAction:
            if selectedTab == .buttons, focusedRow < PhysicalControl.allCases.count {
                let control = PhysicalControl.allCases[focusedRow]
                config.bindings.set(.control(control), for: control)
            }
            return true
        case .up:
            let count = currentRowCount()
            if count > 0 {
                focusedRow = (focusedRow - 1 + count) % count
            }
            return true
        case .down:
            let count = currentRowCount()
            if count > 0 {
                focusedRow = (focusedRow + 1) % count
            }
            return true
        case .left:
            adjustCurrentRow(delta: -1)
            return true
        case .right:
            adjustCurrentRow(delta: 1)
            return true
        case .confirm:
            confirmCurrentRow()
            return true
        case .secondaryAction:
            if config.gyroEnabled {
                store.inputManager.recalibrateZeroDrift()
                store.showTemporaryBanner("Gyro zero-drift calibrated")
            }
            return true
        }
    }

    private func currentRowCount() -> Int {
        switch selectedTab {
        case .buttons:
            return PhysicalControl.allCases.count
        case .sticks:
            return config.gyroEnabled ? 8 : 5
        case .triggers:
            return config.twoStageTrigger.enabled ? 6 : 1
        case .gyro:
            return config.gyroEnabled ? 9 : 1
        case .profile:
            return profileActions.count
        }
    }

    private func cycle<T: Equatable>(_ value: T, in all: [T], by delta: Int) -> T {
        guard let idx = all.firstIndex(of: value) else { return all.first ?? value }
        return all[(idx + delta + all.count) % all.count]
    }

    private func setBinding(_ newTarget: BindingTarget, for control: PhysicalControl) {
        config.bindings.set(newTarget, for: control)
        if newTarget.isGyroAction && !config.gyroEnabled {
            config.gyroEnabled = true
            store.showTemporaryBanner("Gyro turned on for this profile")
        }
    }

    private func adjustCurrentRow(delta: Int) {
        let d = Float(delta)
        switch selectedTab {
        case .buttons:
            guard focusedRow < PhysicalControl.allCases.count else { return }
            let control = PhysicalControl.allCases[focusedRow]
            setBinding(cycle(config.bindings.target(for: control), in: BindingTarget.allTargets, by: delta), for: control)
        case .sticks:
            switch focusedRow {
            case 0: config.sticks.swapSticks.toggle()
            case 1: config.sticks.invertLeftX.toggle()
            case 2: config.sticks.invertLeftY.toggle()
            case 3: config.sticks.invertRightX.toggle()
            case 4: config.sticks.invertRightY.toggle()
            case 5:
                config.shaping.antiDeadzoneShape = cycle(config.shaping.antiDeadzoneShape, in: AntiDeadzoneShape.allCases, by: delta)
            case 6:
                config.shaping.antiDeadzone = max(0, min(0.35, config.shaping.antiDeadzone + d * 0.02))
            case 7:
                config.shaping.responseCurveExponent = max(0.6, min(2.2, config.shaping.responseCurveExponent + d * 0.05))
            default: break
            }
        case .triggers:
            switch focusedRow {
            case 0: toggleSoftPullGyro()
            case 1: config.twoStageTrigger.trigger = config.twoStageTrigger.trigger == .left ? .right : .left
            case 2:
                let next = config.twoStageTrigger.softPullThreshold + d * 0.05
                config.twoStageTrigger.softPullThreshold = max(0.05, min(min(0.60, config.twoStageTrigger.fullPullThreshold - 0.10), next))
            case 3:
                let next = config.twoStageTrigger.fullPullThreshold + d * 0.05
                config.twoStageTrigger.fullPullThreshold = min(0.98, max(max(0.50, config.twoStageTrigger.softPullThreshold + 0.10), next))
            default: break
            }
        case .gyro:
            switch focusedRow {
            case 0: config.gyroEnabled.toggle()
            case 1: config.outputMode = cycle(config.outputMode, in: GyroOutputMode.allCases, by: delta)
            case 2: config.coordinateSpace = cycle(config.coordinateSpace, in: GyroCoordinateSpace.allCases, by: delta)
            case 3: config.shaping.sensitivityX = max(0.3, min(4.5, config.shaping.sensitivityX + d * 0.1))
            case 4: config.shaping.sensitivityY = max(0.3, min(4.5, config.shaping.sensitivityY + d * 0.1))
            case 5: config.shaping.steadyAimSmoothing = max(0, min(0.85, config.shaping.steadyAimSmoothing + d * 0.05))
            default: break
            }
        case .profile:
            break
        }
    }

    private func confirmCurrentRow() {
        switch selectedTab {
        case .buttons, .sticks:
            if selectedTab == .sticks && (focusedRow == 6 || focusedRow == 7) { return }
            adjustCurrentRow(delta: 1)
        case .triggers:
            switch focusedRow {
            case 0, 1: adjustCurrentRow(delta: 1)
            case 4: config.twoStageTrigger.suppressTriggerInSoftZone.toggle()
            case 5: config.twoStageTrigger.hapticsEnabled.toggle()
            default: break
            }
        case .gyro:
            switch focusedRow {
            case 0, 1, 2: adjustCurrentRow(delta: 1)
            case 6: config.shaping.invertX.toggle()
            case 7: config.shaping.invertY.toggle()
            case 8:
                store.inputManager.recalibrateZeroDrift()
                store.showTemporaryBanner("Gyro zero-drift calibrated")
            default: break
            }
        case .profile:
            let actions = profileActions
            if focusedRow < actions.count { perform(actions[focusedRow]) }
        }
    }

    private func toggleSoftPullGyro() {
        config.twoStageTrigger.enabled.toggle()
        if config.twoStageTrigger.enabled && !config.gyroEnabled {
            config.gyroEnabled = true
            store.showTemporaryBanner("Gyro turned on for this profile")
        }
    }

    // MARK: - Header

    private var statusSubtitle: String {
        let imu = store.inputManager.isMotionActive ? "CoreMotion 120Hz" : "Simulator Mode"
        if let gameID = originGameID, let title = store.game(withID: gameID)?.title {
            return "\(title) · \(imu)"
        }
        return imu
    }

    private var gyroStatusText: String {
        guard config.gyroEnabled else { return "Gyro Off" }
        return store.inputManager.processedState.gyroActive ? "Gyro Active" : "Gyro Idle"
    }

    private func topTabBar(margins: LandscapeMargins) -> some View {
        HStack(spacing: 6) {
            ForEach(ConfiguratorTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(active ? store.accentColor : Color.matteMuted)
                        Text(tab.title)
                            .font(.caption.weight(active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.matteInk : Color.matteMuted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(active ? Color.deckElevated : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            HStack(spacing: 12) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Editing")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.matteMuted)
                    Text(profileName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                        .lineLimit(1)
                }

                Button {
                    store.closeConfigurator(origin: origin)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.matteInk)
                        .frame(width: 32, height: 32)
                        .background(Color.deckElevated, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.trailing, margins.trailing)
        }
        .padding(.leading, margins.leading)
        .padding(.vertical, 8)
        .background(Color.deckSurface)
    }

    /// Makes it obvious when an edit reaches more than one game.
    @ViewBuilder
    private var scopeBanner: some View {
        switch target {
        case .game:
            EmptyView()
        case .standard, .shared:
            let count = store.usageCount(for: target)
            let isStandard = target == .standard
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(store.accentColor)
                    .padding(.top, 2)
                Text(isStandard
                     ? "Standard is the default. Changes apply to every game without its own profile (\(count))."
                     : "Shared profile. Changes apply to \(count) game\(count == 1 ? "" : "s").")
                    .font(.caption2)
                    .foregroundStyle(Color.matteMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.deckBlack.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch selectedTab {
        case .buttons: buttonsInspector
        case .sticks: sticksInspector
        case .triggers: triggersInspector
        case .gyro: gyroInspector
        case .profile: profileInspector
        }
    }

    // MARK: - Buttons

    private var buttonsInspector: some View {
        let changed = config.bindings.changedCount
        let pressed = store.inputManager.rawSnapshot

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle(changed == 0 ? "All buttons standard" : "\(changed) changed")
                Spacer()
                if changed > 0 {
                    Button("Reset All") {
                        config.bindings = .standard
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.matteMuted)
                    .buttonStyle(.plain)
                }
            }

            ForEach(Array(PhysicalControl.allCases.enumerated()), id: \.element) { idx, control in
                bindingRow(control, row: idx, isPressed: control.isPressed(in: pressed))
            }

            Text("←/→ or A changes the selected button · X resets it")
                .font(.caption2)
                .foregroundStyle(Color.matteMuted.opacity(0.8))
                .padding(.top, 4)
        }
    }

    private func bindingRow(_ control: PhysicalControl, row: Int, isPressed: Bool) -> some View {
        let current = config.bindings.target(for: control)
        let changed = config.bindings.isChanged(control)
        let focused = isRowFocused(row)

        return HStack(spacing: 10) {
            Text(control.shortName)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(isPressed ? store.accentColorChoice.onAccentForeground : Color.matteInk)
                .frame(minWidth: 38)
                .padding(.vertical, 4)
                .background(isPressed ? store.accentColor : Color.deckElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.matteMuted)

            Menu {
                Section("Controller") {
                    ForEach(PhysicalControl.allCases) { output in
                        Button(output.displayName) { setBinding(.control(output), for: control) }
                    }
                }
                Button("Nothing") { setBinding(.none, for: control) }
                Section("Gyro") {
                    Button(BindingTarget.gyroHold.displayName) { setBinding(.gyroHold, for: control) }
                    Button(BindingTarget.gyroToggle.displayName) { setBinding(.gyroToggle, for: control) }
                    Button(BindingTarget.gyroOffWhileHeld.displayName) { setBinding(.gyroOffWhileHeld, for: control) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(current.displayName)
                        .font(.caption.weight(changed ? .semibold : .regular))
                        .foregroundStyle(changed ? store.accentColor : Color.matteInk.opacity(0.85))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.matteMuted)
                }
                .contentShape(Rectangle())
            }

            if changed {
                Button {
                    config.bindings.set(.control(control), for: control)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.matteMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset \(control.displayName)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            focused ? Color.deckElevated : Color.deckBlack.opacity(0.35),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if changed {
                RoundedRectangle(cornerRadius: 2).fill(store.accentColor).frame(width: 3).padding(.vertical, 6)
            }
        }
        .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
        .id("cfg-buttons-\(row)")
    }

    // MARK: - Sticks

    private var sticksInspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Sticks")
            configToggle("Swap Left & Right Sticks", rowID: "cfg-sticks-0", isFocused: isRowFocused(0), isOn: $config.sticks.swapSticks)
            configToggle("Invert Left Stick X", rowID: "cfg-sticks-1", isFocused: isRowFocused(1), isOn: $config.sticks.invertLeftX)
            configToggle("Invert Left Stick Y", rowID: "cfg-sticks-2", isFocused: isRowFocused(2), isOn: $config.sticks.invertLeftY)
            configToggle("Invert Right Stick X", rowID: "cfg-sticks-3", isFocused: isRowFocused(3), isOn: $config.sticks.invertRightX)
            configToggle("Invert Right Stick Y", rowID: "cfg-sticks-4", isFocused: isRowFocused(4), isOn: $config.sticks.invertRightY)

            if config.gyroEnabled {
                sectionTitle("Gyro → Right Stick")
                    .padding(.top, 6)

                StickReticleCanvas(
                    rawGyro: store.inputManager.processedState.shapedGyroStickDelta,
                    mixedRightStick: store.inputManager.processedState.rightStick,
                    antiDeadzone: config.shaping.antiDeadzone,
                    shape: config.shaping.antiDeadzoneShape,
                    onDragSimulatedGyro: { vec in
                        store.inputManager.simulatedGyro2D = vec
                    }
                )
                .frame(height: 126)

                segmented(AntiDeadzoneShape.allCases, selection: $config.shaping.antiDeadzoneShape, row: 5, rowID: "cfg-sticks-5") { $0.displayName }

                labeledSlider(
                    "Anti-Deadzone",
                    rowID: "cfg-sticks-6",
                    isFocused: isRowFocused(6),
                    value: Binding(
                        get: { Double(config.shaping.antiDeadzone) },
                        set: { config.shaping.antiDeadzone = Float($0) }
                    ),
                    range: 0...0.35,
                    format: { "\(Int($0 * 100))%" }
                )

                labeledSlider(
                    "Response Curve",
                    rowID: "cfg-sticks-7",
                    isFocused: isRowFocused(7),
                    value: Binding(
                        get: { Double(config.shaping.responseCurveExponent) },
                        set: { config.shaping.responseCurveExponent = Float($0) }
                    ),
                    range: 0.6...2.2,
                    format: { String(format: "%.2f", $0) }
                )
            }
        }
    }

    // MARK: - Triggers

    private var triggersInspector: some View {
        let state = store.inputManager.processedState
        let side = config.twoStageTrigger.trigger
        let sideName = side == .left ? "LT" : "RT"
        let raw = side == .left ? store.inputManager.rawSnapshot.leftTrigger : store.inputManager.rawSnapshot.rightTrigger
        let host = side == .left ? state.leftTrigger : state.rightTrigger

        return VStack(alignment: .leading, spacing: 12) {
            configToggle(
                "Gyro on Trigger Soft-Pull",
                rowID: "cfg-triggers-0",
                isFocused: isRowFocused(0),
                isOn: Binding(get: { config.twoStageTrigger.enabled }, set: { if $0 != config.twoStageTrigger.enabled { toggleSoftPullGyro() } })
            )

            if !config.twoStageTrigger.enabled {
                Text("Triggers pass straight through. Turn this on to aim with gyro while lightly pulling a trigger, like aiming down sights.")
                    .font(.caption2)
                    .foregroundStyle(Color.matteMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                segmented([TriggerSide.left, .right], selection: $config.twoStageTrigger.trigger, row: 1, rowID: "cfg-triggers-1") {
                    $0 == .left ? "LT" : "RT"
                }

                HStack {
                    sectionTitle("\(sideName) Pull")
                    Spacer()
                    Text(state.triggerStage.rawValue.uppercased())
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(state.triggerStage == .fullPull ? store.accentColorChoice.onAccentForeground : Color.matteInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(stageBadgeColor(state.triggerStage), in: Capsule())
                }

                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geo in
                        let w = geo.size.width
                        let softX = w * CGFloat(config.twoStageTrigger.softPullThreshold)
                        let fullX = w * CGFloat(config.twoStageTrigger.fullPullThreshold)
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 8).fill(Color.deckBlack.opacity(0.6))
                            Rectangle()
                                .fill(store.accentColor.opacity(0.24))
                                .frame(width: max(0, fullX - softX))
                                .offset(x: softX)
                            RoundedRectangle(cornerRadius: 8)
                                .fill(stageBadgeColor(state.triggerStage))
                                .frame(width: w * CGFloat(raw))
                        }
                    }
                    .frame(height: 18)

                    HStack {
                        Text("Raw \(sideName): \(Int(raw * 100))%")
                        Spacer()
                        Text(String(format: "Sent: %.2f", host))
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.matteInk)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color.matteMuted)
                }

                if side == .left {
                    Toggle("Touch-Simulate LT Pull", isOn: $useSimulatorLT)
                        .font(.caption)
                        .foregroundStyle(Color.matteMuted)
                        .tint(store.accentColor)
                        .onChange(of: useSimulatorLT) { _, active in
                            store.inputManager.simulatedLeftTrigger = active ? Float(simulatorLT) : nil
                        }

                    if useSimulatorLT {
                        Slider(value: $simulatorLT, in: 0...1)
                            .tint(store.accentColor)
                            .onChange(of: simulatorLT) { _, v in
                                store.inputManager.simulatedLeftTrigger = Float(v)
                            }
                    }
                }

                labeledSlider(
                    "Soft-Pull (gyro on)",
                    rowID: "cfg-triggers-2",
                    isFocused: isRowFocused(2),
                    value: Binding(
                        get: { Double(config.twoStageTrigger.softPullThreshold) },
                        set: { config.twoStageTrigger.softPullThreshold = min(Float($0), config.twoStageTrigger.fullPullThreshold - 0.10) }
                    ),
                    range: 0.05...0.60,
                    format: { "\(Int($0 * 100))%" }
                )

                labeledSlider(
                    "Full-Pull",
                    rowID: "cfg-triggers-3",
                    isFocused: isRowFocused(3),
                    value: Binding(
                        get: { Double(config.twoStageTrigger.fullPullThreshold) },
                        set: { config.twoStageTrigger.fullPullThreshold = max(Float($0), config.twoStageTrigger.softPullThreshold + 0.10) }
                    ),
                    range: 0.50...0.98,
                    format: { "\(Int($0 * 100))%" }
                )

                configToggle("Hold \(sideName) at 0 until Full-Pull", rowID: "cfg-triggers-4", isFocused: isRowFocused(4), isOn: $config.twoStageTrigger.suppressTriggerInSoftZone)
                configToggle("Taptic Click Detents", rowID: "cfg-triggers-5", isFocused: isRowFocused(5), isOn: $config.twoStageTrigger.hapticsEnabled)
            }
        }
    }

    // MARK: - Gyro

    private var gyroActivationSummary: String {
        var on: [String] = []
        if config.twoStageTrigger.enabled {
            on.append("soft-pulling \(config.twoStageTrigger.trigger == .left ? "LT" : "RT")")
        }
        on += config.bindings.controls(boundTo: .gyroHold).map { "holding \($0.shortName)" }
        on += config.bindings.controls(boundTo: .gyroToggle).map { "after pressing \($0.shortName)" }
        let off = config.bindings.controls(boundTo: .gyroOffWhileHeld).map(\.shortName)
        var text = on.isEmpty ? "Always on" : "On while " + on.joined(separator: ", or ")
        if !off.isEmpty { text += "; paused while holding " + off.joined(separator: "/") }
        return text + "."
    }

    private var gyroInspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            configToggle("Gyro Aiming", rowID: "cfg-gyro-0", isFocused: isRowFocused(0), isOn: $config.gyroEnabled)

            if !config.gyroEnabled {
                Text("Off: this profile is a plain controller. Turn gyro on here, or bind a gyro action to a button in Buttons.")
                    .font(.caption2)
                    .foregroundStyle(Color.matteMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(gyroActivationSummary)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.matteInk.opacity(0.9))
                    Text("Change when it's on in Buttons (gyro actions) or Triggers (soft-pull).")
                        .font(.caption2)
                        .foregroundStyle(Color.matteMuted)
                }
                .fixedSize(horizontal: false, vertical: true)

                sectionTitle("Output & Coordinate Space")
                    .padding(.top, 4)
                segmented(GyroOutputMode.allCases, selection: $config.outputMode, row: 1, rowID: "cfg-gyro-1") { $0.displayName }
                segmented(GyroCoordinateSpace.allCases, selection: $config.coordinateSpace, row: 2, rowID: "cfg-gyro-2") { $0.displayName }

                labeledSlider(
                    "Sensitivity X",
                    rowID: "cfg-gyro-3",
                    isFocused: isRowFocused(3),
                    value: Binding(
                        get: { Double(config.shaping.sensitivityX) },
                        set: { config.shaping.sensitivityX = Float($0) }
                    ),
                    range: 0.3...4.5,
                    format: { String(format: "%.1fx", $0) }
                )

                labeledSlider(
                    "Sensitivity Y",
                    rowID: "cfg-gyro-4",
                    isFocused: isRowFocused(4),
                    value: Binding(
                        get: { Double(config.shaping.sensitivityY) },
                        set: { config.shaping.sensitivityY = Float($0) }
                    ),
                    range: 0.3...4.5,
                    format: { String(format: "%.1fx", $0) }
                )

                labeledSlider(
                    "Steady-Aim Smoothing",
                    rowID: "cfg-gyro-5",
                    isFocused: isRowFocused(5),
                    value: Binding(
                        get: { Double(config.shaping.steadyAimSmoothing) },
                        set: { config.shaping.steadyAimSmoothing = Float($0) }
                    ),
                    range: 0...0.85,
                    format: { "\(Int($0 * 100))%" }
                )

                configToggle("Invert X", rowID: "cfg-gyro-6", isFocused: isRowFocused(6), isOn: $config.shaping.invertX)
                configToggle("Invert Y", rowID: "cfg-gyro-7", isFocused: isRowFocused(7), isOn: $config.shaping.invertY)

                actionButton("Recalibrate Zero-Drift Now", icon: "scope", row: 8, rowID: "cfg-gyro-8") {
                    store.inputManager.recalibrateZeroDrift()
                    store.showTemporaryBanner("Gyro zero-drift calibrated")
                }
            }
        }
    }

    // MARK: - Profile

    private var profileActions: [ProfileAction] {
        var actions: [ProfileAction] = []
        if case .shared = target { actions.append(.rename) }
        if let gameID = originGameID, target != .game(gameID) { actions.append(.customizeForGame(gameID)) }
        actions.append(.saveAsShared)
        actions.append(.reset)
        if target != .standard { actions.append(.delete) }
        actions.append(.export)
        return actions
    }

    private func label(for action: ProfileAction) -> (title: String, icon: String, destructive: Bool) {
        switch action {
        case .rename: return ("Rename", "pencil", false)
        case .customizeForGame(let gameID):
            return ("Give \(store.game(withID: gameID)?.title ?? "this game") its own copy", "square.on.square", false)
        case .saveAsShared: return ("Save as New Shared Profile…", "plus.square.on.square", false)
        case .reset:
            return (target == .standard ? "Reset Standard to Stock" : "Reset to Plain Controller", "arrow.uturn.backward", false)
        case .delete:
            if case .game = target { return ("Remove Game Profile (use Standard)", "trash", true) }
            return ("Delete Profile", "trash", true)
        case .export: return ("View / Copy Profile JSON", "curlybraces", false)
        }
    }

    private var profileInspector: some View {
        let profile = store.profile(for: target)

        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(profileName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
                Text(kindDescription)
                    .font(.caption2)
                    .foregroundStyle(Color.matteMuted)
                Text(profile.changeSummary)
                    .font(.caption2)
                    .foregroundStyle(Color.matteMuted.opacity(0.85))
            }
            .padding(.bottom, 4)

            ForEach(Array(profileActions.enumerated()), id: \.element) { idx, action in
                let info = label(for: action)
                actionButton(info.title, icon: info.icon, row: idx, rowID: "cfg-profile-\(idx)", destructive: info.destructive) {
                    perform(action)
                }
            }
        }
    }

    private var kindDescription: String {
        switch target {
        case .standard: return "Default profile"
        case .shared:
            let count = store.usageCount(for: target)
            return "Shared profile · used by \(count) game\(count == 1 ? "" : "s")"
        case .game: return "This game only"
        }
    }

    private func perform(_ action: ProfileAction) {
        switch action {
        case .rename:
            nameDraft = store.profile(for: target).name
            namePrompt = .rename
        case .customizeForGame(let gameID):
            let newTarget = store.customizeForGame(gameID)
            store.openConfigurator(newTarget, origin: origin)
        case .saveAsShared:
            nameDraft = ""
            namePrompt = .saveAsShared
        case .reset:
            store.resetProfile(target)
            config = store.profile(for: target).config
            store.showTemporaryBanner(target == .standard ? "Standard reset to stock" : "Reset to plain controller")
        case .delete:
            confirmDelete = true
        case .export:
            let profile = store.profile(for: target)
            if let data = try? store.profileStore.exportJSON(for: profile),
               let str = String(data: data, encoding: .utf8) {
                exportedJSONPreview = str
            }
        }
    }

    private func commitNamePrompt(_ prompt: NamePrompt) {
        switch prompt {
        case .rename:
            store.renameProfile(target, to: nameDraft)
        case .saveAsShared:
            let newTarget = store.createSharedProfile(named: nameDraft, config: config)
            if let gameID = originGameID, case .shared(let id) = newTarget {
                store.assignProfile(id, toGameID: gameID)
            }
            store.showTemporaryBanner("Created \(store.displayName(for: newTarget))")
            store.openConfigurator(newTarget, origin: origin)
        }
        namePrompt = nil
    }

    private var deleteTitle: String {
        if case .game = target { return "Remove this game's profile?" }
        return "Delete \(profileName)?"
    }

    private var deleteButtonLabel: String {
        if case .game = target { return "Remove" }
        return "Delete"
    }

    private var deleteMessage: String {
        switch target {
        case .game: return "The game goes back to using Standard."
        case .shared:
            let count = store.usageCount(for: target)
            return count == 0 ? "No games use it." : "\(count) game\(count == 1 ? "" : "s") will go back to Standard."
        case .standard: return ""
        }
    }

    private func performDelete() {
        store.deleteProfile(target)
        store.closeConfigurator(origin: origin)
    }

    // MARK: - Building blocks

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.matteMuted)
    }

    private func segmented<T: Hashable>(
        _ options: [T],
        selection: Binding<T>,
        row: Int,
        rowID: String,
        title: @escaping (T) -> String
    ) -> some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                let selected = selection.wrappedValue == option
                Button {
                    selection.wrappedValue = option
                } label: {
                    Text(title(option))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selected ? Color.matteInk : Color.matteMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(selected ? Color.deckElevated : Color.deckBlack.opacity(0.45), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .controllerFocusRing(isRowFocused(row) && selected, accent: store.accentColor, cornerRadius: 9)
                }
                .buttonStyle(.plain)
            }
        }
        .id(rowID)
    }

    private func actionButton(
        _ title: String,
        icon: String,
        row: Int,
        rowID: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(destructive ? Color(hex: "#F06454") : Color.matteInk)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .controllerFocusRing(isRowFocused(row), accent: store.accentColor, cornerRadius: 11)
        }
        .buttonStyle(.plain)
        .id(rowID)
    }

    private func labeledSlider(
        _ title: String,
        rowID: String,
        isFocused: Bool,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: (Double) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.matteInk.opacity(0.9))
                Spacer()
                Text(format(value.wrappedValue))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isFocused ? store.accentColor : Color.matteMuted)
            }
            Slider(value: value, in: range)
                .tint(store.accentColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isFocused ? Color.deckElevated.opacity(0.75) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .controllerFocusRing(isFocused, accent: store.accentColor, cornerRadius: 10)
        .id(rowID)
    }

    private func configToggle(_ title: String, rowID: String, isFocused: Bool, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.caption)
            .foregroundStyle(Color.matteInk.opacity(0.9))
            .tint(store.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isFocused ? Color.deckElevated.opacity(0.75) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .controllerFocusRing(isFocused, accent: store.accentColor, cornerRadius: 10)
            .id(rowID)
    }

    private func stageBadgeColor(_ stage: TriggerStage) -> Color {
        switch stage {
        case .idle: return Color.deckElevated
        case .softPull: return store.accentColor.opacity(0.75)
        case .fullPull: return store.accentColor
        }
    }
}

private struct StickReticleCanvas: View {
    let rawGyro: Vec2
    let mixedRightStick: Vec2
    let antiDeadzone: Float
    let shape: AntiDeadzoneShape
    let onDragSimulatedGyro: (Vec2?) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = size * 0.45

            Canvas { ctx, _ in
                let outer = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                ctx.stroke(Path(ellipseIn: outer), with: .color(.white.opacity(0.22)), lineWidth: 1.5)

                let adzR = radius * CGFloat(antiDeadzone)
                let adzRect = CGRect(x: center.x - adzR, y: center.y - adzR, width: adzR * 2, height: adzR * 2)
                let adzPath = shape == .circular ? Path(ellipseIn: adzRect) : Path(adzRect)
                ctx.stroke(adzPath, with: .color(.orange.opacity(0.75)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))

                var axes = Path()
                axes.move(to: CGPoint(x: center.x - radius, y: center.y))
                axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                axes.move(to: CGPoint(x: center.x, y: center.y - radius))
                axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                ctx.stroke(axes, with: .color(.white.opacity(0.10)), lineWidth: 1)

                let target = CGPoint(
                    x: center.x + CGFloat(mixedRightStick.x) * radius,
                    y: center.y - CGFloat(mixedRightStick.y) * radius
                )
                var vec = Path()
                vec.move(to: center)
                vec.addLine(to: target)
                ctx.stroke(vec, with: .color(Color.gfnGreen), lineWidth: 2)
                ctx.fill(Path(ellipseIn: CGRect(x: target.x - 5, y: target.y - 5, width: 10, height: 10)), with: .color(Color.gfnGreen))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dx = Float((value.location.x - center.x) / radius)
                        let dy = Float(-(value.location.y - center.y) / radius)
                        onDragSimulatedGyro(Vec2(x: max(-1, min(1, dx)), y: max(-1, min(1, dy))))
                    }
                    .onEnded { _ in
                        onDragSimulatedGyro(nil)
                    }
            )
        }
    }
}
