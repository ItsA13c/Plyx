import SwiftUI
import UIKit
import PlyxGFN
import PlyxMoonlight
import PlyxCellWarp
import PlyxProfiles

enum SettingsCategory: String, CaseIterable, Identifiable {
    case library
    case sources
    case controls
    case streaming
    case appearance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return "Library"
        case .sources: return "Sources"
        case .controls: return "Controls"
        case .streaming: return "Streaming"
        case .appearance: return "Appearance"
        }
    }

    var icon: String {
        switch self {
        case .library: return "square.grid.2x2"
        case .sources: return "point.3.connected.trianglepath.dotted"
        case .controls: return "gamecontroller"
        case .streaming: return "tv"
        case .appearance: return "paintbrush"
        }
    }
}

private enum SettingsFocusZone {
    case sidebar
    case content
}

/// A controller-focusable row. Each category lists its rows in display order, so
/// navigation never depends on hard-coded positions.
private enum SettingsRow: Hashable {
    // Library
    case libraryFilter
    case artworkActions               // cols: Refresh, Clear
    // Sources
    case moonlightPaired(Int)         // cols: Sync, Remove
    case moonlightLAN(Int)
    case cellwarpPaired(Int)          // cols: Sync, Remove
    case gfnAccount                   // cols: Sign In, Add Games
    case gfnGame(Int)
    // Controls
    case guideRouting
    case touchLayout
    case standardProfile
    case sharedProfile(Int)
    case newProfile                   // cols: New, Import
    case gameControls(Int)            // cols: Edit, Use Standard
    // Streaming
    case moonlightNative, moonlightFPS, moonlightBitrate, moonlightHDR
    case cellwarpResolution, cellwarpFPS, cellwarpHDR, cellwarpAudio, cellwarpChooseAddress
    case gfnResolution, gfnFillScreen, gfnUserAgent, gfnCodec, gfnAutoPlay
    case rumbleFallback, touchController, touchOpacity, trackpadEnabled, trackpadSensitivity
    // Appearance
    case accentColor

    /// Number of horizontally-selectable buttons in the row (1 = whole row).
    var columnCount: Int {
        switch self {
        case .artworkActions, .moonlightPaired, .cellwarpPaired, .gfnAccount, .newProfile, .gameControls: return 2
        default: return 1
        }
    }
}

/// Matte dark-gray Settings hub with full two-zone gamepad navigation:
/// Sidebar <-> Content pane, LB/RB category switching, Up/Down row selection,
/// Left/Right picker & slider adjustment, A confirm/toggle, B back/close.
struct SettingsSheetView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: SettingsCategory = .library
    @State private var focusZone: SettingsFocusZone = .sidebar
    @State private var sidebarIndex: Int = 0 // categories, then Setup
    @State private var contentRow: Int = 0
    @State private var contentCol: Int = 0

    @State private var manualHostAddress: String = ""
    @State private var manualHostName: String = ""
    @State private var activePairingHost: MoonlightHost?
    @State private var activePairingPIN: String?
    @State private var pairingStatusMessage: String?
    @State private var isPairing: Bool = false

    @State private var cellwarpAddress: String = ""
    @State private var cellwarpName: String = ""
    @State private var cellwarpPIN: String?
    @State private var cellwarpStatus: String?
    /// Host whose address list is expanded in "CellWarp PCs".
    @State private var expandedCellWarpHostID: String?
    @State private var newCellWarpHostAddress: String = ""
    @State private var cellwarpAddressError: String?
    @State private var isPairingCellWarp: Bool = false

    @State private var showNewProfilePrompt = false
    @State private var showTouchLayoutEditor = false
    @State private var newProfileName = ""

    private var showFocusRing: Bool {
        store.inputManager.isControllerNavigating
    }

    private var unpairedLANHosts: [MoonlightHost] {
        store.discoveredMoonlightHosts.filter { disc in
            !store.pairedMoonlightHosts.contains(where: { $0.address == disc.address })
        }
    }

    // MARK: - Row model

    private func rows(for category: SettingsCategory) -> [SettingsRow] {
        switch category {
        case .library:
            return [.libraryFilter, .artworkActions]
        case .sources:
            var rows: [SettingsRow] = []
            rows += store.pairedMoonlightHosts.indices.map { .moonlightPaired($0) }
            rows += unpairedLANHosts.indices.map { .moonlightLAN($0) }
            rows += store.pairedCellWarpHosts.indices.map { .cellwarpPaired($0) }
            rows.append(.gfnAccount)
            rows += store.rawGFNGames.indices.map { .gfnGame($0) }
            return rows
        case .controls:
            var rows: [SettingsRow] = []
            if store.inputManager.isControllerConnected { rows.append(.guideRouting) }
            rows.append(.touchLayout)
            rows.append(.standardProfile)
            rows += store.sharedProfiles.indices.map { .sharedProfile($0) }
            rows.append(.newProfile)
            rows += store.gamesWithCustomControls.indices.map { .gameControls($0) }
            return rows
        case .streaming:
            return [
                .moonlightNative, .moonlightFPS, .moonlightBitrate, .moonlightHDR,
                .cellwarpResolution, .cellwarpFPS, .cellwarpHDR, .cellwarpAudio, .cellwarpChooseAddress,
                .gfnResolution, .gfnFillScreen, .gfnUserAgent, .gfnCodec, .gfnAutoPlay,
                .rumbleFallback, .touchController, .touchOpacity, .trackpadEnabled, .trackpadSensitivity
            ]
        case .appearance:
            return [.accentColor]
        }
    }

    private var currentRows: [SettingsRow] { rows(for: selectedCategory) }

    private var focusedRowValue: SettingsRow? {
        let rows = currentRows
        return rows.indices.contains(contentRow) ? rows[contentRow] : nil
    }

    private func isFocused(_ row: SettingsRow, col: Int? = nil) -> Bool {
        guard showFocusRing, focusZone == .content, focusedRowValue == row else { return false }
        return col.map { $0 == contentCol } ?? true
    }

    private func rowID(_ row: SettingsRow) -> String {
        "settings-row-\(row)"
    }

    private func clampContentRow() {
        contentRow = max(0, min(contentRow, currentRows.count - 1))
        contentCol = 0
    }

    var body: some View {
        let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)

        HStack(spacing: 0) {
            // Left Matte Dark-Gray Sidebar
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Home")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(Color.matteMuted)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.leading, margins.leading)
                .padding(.top, 16)
                .padding(.bottom, 10)

                Text("Settings")
                    .font(ConsoleType.display(24, weight: .bold))
                    .foregroundStyle(Color.matteInk)
                    .padding(.leading, margins.leading)
                    .padding(.bottom, 16)

                VStack(spacing: 4) {
                    ForEach(Array(SettingsCategory.allCases.enumerated()), id: \.element.id) { idx, category in
                        let isSelected = selectedCategory == category
                        let isSidebarFocused = showFocusRing && focusZone == .sidebar && sidebarIndex == idx
                        Button {
                            selectedCategory = category
                            sidebarIndex = idx
                            contentRow = 0
                            contentCol = 0
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: category.icon)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(isSelected ? store.accentColor : Color.matteMuted)
                                    .frame(width: 18)
                                Text(category.title)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                                Spacer()
                                if isSelected {
                                    Circle()
                                        .fill(store.accentColor)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                isSelected ? Color.deckElevated : Color.clear,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                            .controllerFocusRing(isSidebarFocused, accent: store.accentColor, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, margins.leading - 12)
                .padding(.trailing, 14)

                Spacer()

                HStack {
                    Text("\(store.games.count) games")
                        .font(.caption)
                        .foregroundStyle(Color.matteMuted.opacity(0.75))
                    Spacer()
                    let setupFocused = showFocusRing && focusZone == .sidebar && sidebarIndex == SettingsCategory.allCases.count
                    Button("Setup") {
                        dismiss()
                        store.activeScreen = .onboarding
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(setupFocused ? Color.matteInk : Color.matteMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(setupFocused ? Color.deckElevated : Color.clear, in: Capsule())
                    .controllerCapsuleFocusRing(setupFocused, accent: store.accentColor)
                    .buttonStyle(.plain)
                }
                .padding(.leading, margins.leading)
                .padding(.trailing, 14)
                .padding(.bottom, max(16, margins.bottom + 4))
            }
            .frame(width: 208 + margins.leading)
            .background(Color.deckSurface)

            // Right Matte Charcoal Content Pane
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    Text(selectedCategory.title)
                        .font(ConsoleType.display(20, weight: .bold))
                        .foregroundStyle(Color.matteInk)
                    Spacer()
                    Button("Done") {
                        dismiss()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Color.deckElevated, in: Capsule())
                    .buttonStyle(.plain)
                }
                .padding(.leading, 24)
                .padding(.trailing, margins.trailing)
                .padding(.top, 16)
                .padding(.bottom, 12)

                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            categoryContent
                        }
                        .padding(.leading, 24)
                        .padding(.trailing, margins.trailing)
                        .padding(.top, 6)
                        .padding(.bottom, max(24, margins.bottom + 12))
                    }
                    .onChange(of: contentRow) { _, newRow in
                        if focusZone == .content {
                            withAnimation(.easeOut(duration: 0.16)) {
                                if let row = focusedRowValue {
                                    scrollProxy.scrollTo(rowID(row), anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.deckBlack)
        }
        .background(Color.deckBlack.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .preferredColorScheme(.dark)
        .onAppear {
            if let initial = store.settingsInitialCategory {
                selectedCategory = initial
                sidebarIndex = SettingsCategory.allCases.firstIndex(of: initial) ?? 0
                store.settingsInitialCategory = nil
            }
            store.startMoonlightDiscovery()
        }
        .onDisappear {
            store.stopMoonlightDiscovery()
        }
        .onControllerNav(store.inputManager, isActive: !showNewProfilePrompt) { event in
            handleNav(event)
        }
        .alert("New Shared Profile", isPresented: $showNewProfilePrompt) {
            TextField("Name (e.g. FPS)", text: $newProfileName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { createProfile() }
        } message: {
            Text("Starts as a plain controller. Point any number of games at it.")
        }
    }

    // MARK: - Controller Navigation State Machine

    private func selectCategory(at index: Int) {
        let categories = SettingsCategory.allCases
        selectedCategory = categories[index]
        sidebarIndex = index
        contentRow = 0
        contentCol = 0
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        let categories = SettingsCategory.allCases
        switch event {
        case .menu:
            dismiss()
            return true

        case .filterPrev, .filterNext:
            if let idx = categories.firstIndex(of: selectedCategory) {
                let delta = event == .filterNext ? 1 : -1
                selectCategory(at: (idx + delta + categories.count) % categories.count)
            }
            return true

        case .back:
            if focusZone == .content {
                focusZone = .sidebar
            } else {
                dismiss()
            }
            return true

        case .up, .down:
            let delta = event == .down ? 1 : -1
            if focusZone == .sidebar {
                let total = categories.count + 1 // + Setup
                sidebarIndex = (sidebarIndex + delta + total) % total
                if sidebarIndex < categories.count {
                    selectCategory(at: sidebarIndex)
                }
            } else {
                let total = currentRows.count
                if total > 0 {
                    contentRow = max(0, min(total - 1, contentRow + delta))
                    contentCol = 0
                }
            }
            return true

        case .right:
            if focusZone == .sidebar {
                if sidebarIndex < categories.count, !currentRows.isEmpty {
                    focusZone = .content
                    contentRow = 0
                    contentCol = 0
                }
            } else {
                handleContentHorizontal(delta: 1)
            }
            return true

        case .left:
            if focusZone == .content {
                if !handleContentHorizontal(delta: -1) {
                    focusZone = .sidebar
                }
            }
            return true

        case .confirm:
            if focusZone == .sidebar {
                if sidebarIndex == categories.count {
                    dismiss()
                    store.activeScreen = .onboarding
                } else if !currentRows.isEmpty {
                    focusZone = .content
                    contentRow = 0
                    contentCol = 0
                }
            } else {
                handleContentConfirm()
            }
            return true

        case .secondaryAction, .tertiaryAction:
            return true
        }
    }

    /// Steps through `all` by `delta`. Returns `false` when stepping left past the first option (go to sidebar).
    private func step<T: Equatable>(_ current: T, in all: [T], by delta: Int, set: (T) -> Void) -> Bool {
        guard let idx = all.firstIndex(of: current) else { return false }
        let next = idx + delta
        if next < 0 { return false }
        if next < all.count { set(all[next]) }
        return true
    }

    /// Returns `true` if handled horizontally inside the row, `false` to move back to sidebar on Left.
    @discardableResult
    private func handleContentHorizontal(delta: Int) -> Bool {
        guard let row = focusedRowValue else { return false }

        if row.columnCount > 1 {
            let next = contentCol + delta
            if next < 0 { return false }
            contentCol = min(row.columnCount - 1, next)
            return true
        }

        switch row {
        case .libraryFilter:
            return step(store.selectedFilter, in: LibrarySourceFilter.allCases, by: delta) {
                store.selectedFilter = $0
                store.focusedIndex = 0
                store.syncEngineConfigToFocusedGame()
            }
        case .gfnResolution:
            return step(store.gfnDisplayPreset, in: GFNDisplayPreset.allCases, by: delta) { store.gfnDisplayPreset = $0 }
        case .gfnUserAgent:
            return step(store.gfnBrowserProfile, in: GFNBrowserProfile.allCases, by: delta) { store.gfnBrowserProfile = $0 }
        case .gfnCodec:
            return step(store.gfnCodecPreference, in: GFNVideoCodecPreference.allCases, by: delta) { store.gfnCodecPreference = $0 }
        case .moonlightFPS:
            return step(store.moonlightSettings.fps, in: [60, 120], by: delta) { store.moonlightSettings.fps = $0 }
        case .moonlightBitrate:
            if delta < 0 && store.moonlightSettings.bitrateKbps <= 10_000 { return false }
            store.moonlightSettings.bitrateKbps = min(100_000, max(10_000, store.moonlightSettings.bitrateKbps + delta * 5_000))
            return true
        case .cellwarpResolution:
            let heights = [720, 864, 1080]
            return step(store.cellwarpSettings.streamHeight, in: heights, by: delta) { store.cellwarpSettings.streamHeight = $0 }
                || (delta > 0)
        case .cellwarpFPS:
            return step(store.cellwarpSettings.fps, in: [60, 120], by: delta) { store.cellwarpSettings.fps = $0 }
        case .touchController:
            return step(store.touchControllerMode, in: TouchControllerMode.allCases, by: delta) { store.touchControllerMode = $0 }
        case .touchOpacity:
            if delta < 0 && store.touchControllerOpacity <= 0.21 { return false }
            store.touchControllerOpacity = min(1.0, max(0.2, store.touchControllerOpacity + Double(delta) * 0.1))
            return true
        case .trackpadSensitivity:
            if delta < 0 && store.moonlightTrackpadSensitivity <= 0.51 { return false }
            store.moonlightTrackpadSensitivity = min(4.0, max(0.5, store.moonlightTrackpadSensitivity + Double(delta) * 0.2))
            return true
        case .accentColor:
            return step(store.accentColorChoice, in: AppAccentColor.allCases, by: delta) { store.accentColorChoice = $0 }
        default:
            return delta > 0
        }
    }

    private func cycle<T: Equatable>(_ current: T, in all: [T]) -> T {
        guard let idx = all.firstIndex(of: current) else { return all[0] }
        return all[(idx + 1) % all.count]
    }

    private func handleContentConfirm() {
        guard let row = focusedRowValue else { return }
        switch row {
        case .libraryFilter:
            store.cycleFilter(by: 1)
        case .artworkActions:
            if contentCol == 0 {
                if !store.isEnrichingLibrary {
                    Task {
                        await store.enrichLibrary(forceRefresh: true)
                        store.showTemporaryBanner("Refreshed metadata & artwork")
                    }
                }
            } else {
                ArtworkImageCache.shared.clearAll()
                store.showTemporaryBanner("Cleared artwork cache")
            }

        case .moonlightPaired(let index):
            guard store.pairedMoonlightHosts.indices.contains(index) else { return }
            if contentCol == 0 {
                let host = store.pairedMoonlightHosts[index]
                Task { await store.syncMoonlightApps(from: host) }
            } else {
                store.removeMoonlightHosts(at: IndexSet(integer: index))
                clampContentRow()
            }
        case .moonlightLAN(let index):
            let lan = unpairedLANHosts
            if lan.indices.contains(index), !isPairing {
                startPairing(host: lan[index])
            }
        case .cellwarpPaired(let index):
            guard store.pairedCellWarpHosts.indices.contains(index) else { return }
            if contentCol == 0 {
                let host = store.pairedCellWarpHosts[index]
                Task { await store.syncCellWarpApps(from: host) }
            } else {
                store.removeCellWarpHosts(at: IndexSet(integer: index))
                clampContentRow()
            }
        case .gfnAccount:
            dismiss()
            if contentCol == 0 {
                store.showGFNSignInSheet = true
            } else {
                store.showGFNCatalogSheet = true
            }
        case .gfnGame(let index):
            guard store.rawGFNGames.indices.contains(index) else { return }
            let g = store.rawGFNGames[index]
            store.removeGFNGame(id: g.gameId, title: g.title)
            clampContentRow()

        case .guideRouting:
            store.inputManager.openHomeButtonSettings()
        case .touchLayout:
            showTouchLayoutEditor = true
        case .standardProfile:
            store.openConfigurator(.standard, origin: .settings)
        case .sharedProfile(let index):
            let shared = store.sharedProfiles
            if shared.indices.contains(index) {
                store.openConfigurator(.shared(shared[index].id), origin: .settings)
            }
        case .newProfile:
            if contentCol == 0 {
                newProfileName = ""
                showNewProfilePrompt = true
            } else {
                importProfileFromClipboard()
            }
        case .gameControls(let index):
            let entries = store.gamesWithCustomControls
            guard entries.indices.contains(index) else { return }
            let gameID = entries[index].game.id
            if contentCol == 0 {
                store.openConfigurator(store.editTarget(forGameID: gameID), origin: .settings)
            } else {
                store.assignProfile(nil, toGameID: gameID)
                clampContentRow()
            }

        case .moonlightNative: store.moonlightSettings.matchDeviceNativeDisplay.toggle()
        case .moonlightFPS: store.moonlightSettings.fps = store.moonlightSettings.fps == 60 ? 120 : 60
        case .moonlightBitrate:
            let next = store.moonlightSettings.bitrateKbps + 10_000
            store.moonlightSettings.bitrateKbps = next > 100_000 ? 10_000 : next
        case .moonlightHDR: store.moonlightSettings.enableHDR.toggle()
        case .cellwarpResolution:
            store.cellwarpSettings.streamHeight = cycle(store.cellwarpSettings.streamHeight, in: [720, 864, 1080])
        case .cellwarpFPS: store.cellwarpSettings.fps = store.cellwarpSettings.fps == 60 ? 120 : 60
        case .cellwarpHDR: store.cellwarpSettings.hdr.toggle()
        case .cellwarpChooseAddress: store.cellwarpSettings.chooseAddressOnPlay.toggle()
        case .cellwarpAudio: store.cellwarpSettings.audioEnabled.toggle()
        case .gfnResolution: store.gfnDisplayPreset = cycle(store.gfnDisplayPreset, in: GFNDisplayPreset.allCases)
        case .gfnFillScreen: store.gfnFillScreen.toggle()
        case .gfnUserAgent: store.gfnBrowserProfile = cycle(store.gfnBrowserProfile, in: GFNBrowserProfile.allCases)
        case .gfnCodec: store.gfnCodecPreference = cycle(store.gfnCodecPreference, in: GFNVideoCodecPreference.allCases)
        case .gfnAutoPlay: store.gfnAutoClickPlay.toggle()
        case .rumbleFallback: store.moonlightTapticRumbleFallback.toggle()
        case .trackpadEnabled: store.moonlightTrackpadEnabled.toggle()
        case .trackpadSensitivity: break
        case .touchController: store.touchControllerMode = store.touchControllerMode.next()
        case .touchOpacity: break
        case .accentColor: store.accentColorChoice = cycle(store.accentColorChoice, in: AppAccentColor.allCases)
        }
    }

    @ViewBuilder
    private var categoryContent: some View {
        switch selectedCategory {
        case .library: librarySection
        case .sources: sourcesSection
        case .controls: controlsSection
        case .streaming: streamingSection
        case .appearance: appearanceSection
        }
    }

    // MARK: - Library

    private var librarySection: some View {
        let hasKey = !store.steamGridDBAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 16) {
            matteGroup(title: "Home Library Filter") {
                HStack(spacing: 8) {
                    ForEach(LibrarySourceFilter.allCases) { filter in
                        let isSelected = store.selectedFilter == filter
                        Button {
                            store.selectedFilter = filter
                            store.focusedIndex = 0
                            store.syncEngineConfigToFocusedGame()
                        } label: {
                            HStack(spacing: 6) {
                                if isSelected {
                                    Circle().fill(store.accentColor).frame(width: 6, height: 6)
                                }
                                Text(filter.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                in: Capsule()
                            )
                            .controllerCapsuleFocusRing(isFocused(.libraryFilter) && isSelected, accent: store.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .id(rowID(.libraryFilter))

            matteGroup(title: "SteamGridDB Artwork") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Optional. Artwork caches on disk and refreshes automatically whenever a new game is added.")
                        .font(.caption)
                        .foregroundStyle(Color.matteMuted)

                    SecureField("Bearer API Key", text: $store.steamGridDBAPIKey)
                        .textFieldStyle(.plain)
                        .font(ConsoleType.mono(12))
                        .foregroundStyle(Color.matteInk)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    HStack(spacing: 8) {
                        Circle()
                            .fill(hasKey ? store.accentColor : Color.matteMuted.opacity(0.5))
                            .frame(width: 7, height: 7)
                        Text(hasKey ? "API key active · Grids, heroes & logos cached on disk" : "No key set · Non-Moonlight artwork stays clean matte gray")
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task {
                                await store.enrichLibrary(forceRefresh: true)
                                store.showTemporaryBanner("Refreshed metadata & artwork")
                            }
                        } label: {
                            HStack(spacing: 7) {
                                if store.isEnrichingLibrary {
                                    ProgressView().controlSize(.small).tint(Color.matteInk)
                                }
                                Text("Refresh Artwork")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color.matteInk)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 9)
                            .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .controllerFocusRing(isFocused(.artworkActions, col: 0), accent: store.accentColor, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isEnrichingLibrary)

                        Button("Clear Cache") {
                            ArtworkImageCache.shared.clearAll()
                            store.showTemporaryBanner("Cleared artwork cache")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.matteMuted)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 9)
                        .background(Color.deckBlack.opacity(0.45), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .controllerFocusRing(isFocused(.artworkActions, col: 1), accent: store.accentColor, cornerRadius: 11)
                        .buttonStyle(.plain)
                    }
                    .id(rowID(.artworkActions))
                }
            }
        }
    }

    // MARK: - Sources

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            moonlightHostsSection
            cellwarpHostsSection
            matteGroup(title: "GeForce NOW") {
                    HStack(spacing: 10) {
                        Button {
                            dismiss()
                            store.showGFNSignInSheet = true
                        } label: {
                            Text(store.syncedGFNCount > 0 ? "Sign In / Sync (\(store.syncedGFNCount))" : "Sign In to GFN")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color(hex: "#121510"))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Color.gfnGreen, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(isFocused(.gfnAccount, col: 0) ? Color.white : Color.clear, lineWidth: isFocused(.gfnAccount, col: 0) ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            dismiss()
                            store.showGFNCatalogSheet = true
                        } label: {
                            Text("Add / Pin GFN Games")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteInk)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .controllerFocusRing(isFocused(.gfnAccount, col: 1), accent: store.accentColor, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)
                    }
                    .id(rowID(.gfnAccount))
            }

            if !store.rawGFNGames.isEmpty {
                matteGroup(title: "Added GFN Games (\(store.rawGFNGames.count))") {
                    VStack(spacing: 8) {
                        ForEach(Array(store.rawGFNGames.enumerated()), id: \.element.gameId) { idx, game in
                            let row = SettingsRow.gfnGame(idx)
                            HStack(spacing: 12) {
                                Circle().fill(Color.gfnGreen).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(game.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(Color.matteInk)
                                        .lineLimit(1)
                                    if !game.storefronts.isEmpty {
                                        Text(game.storefronts.joined(separator: " · "))
                                            .font(.caption2)
                                            .foregroundStyle(Color.matteMuted)
                                    }
                                }
                                Spacer()
                                Button("Remove") {
                                    store.removeGFNGame(id: game.gameId, title: game.title)
                                    clampContentRow()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(hex: "#F06454"))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    isFocused(row) ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                    in: Capsule()
                                )
                                .controllerCapsuleFocusRing(isFocused(row), accent: store.accentColor)
                                .buttonStyle(.plain)
                            }
                            .id(rowID(row))
                        }
                    }
                }
            }
        }
    }

    private var moonlightHostsSection: some View {
        let unpairedLAN = unpairedLANHosts

        return VStack(alignment: .leading, spacing: 16) {
            if !store.pairedMoonlightHosts.isEmpty {
                matteGroup(title: "Moonlight PCs · Auto-Synced on Launch") {
                    VStack(spacing: 10) {
                        ForEach(Array(store.pairedMoonlightHosts.enumerated()), id: \.element.id) { index, host in
                            HStack(spacing: 12) {
                                Circle().fill(Color.gfnGreen).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.matteInk)
                                    Text(host.address)
                                        .font(ConsoleType.mono(11))
                                        .foregroundStyle(Color.matteMuted)
                                }
                                Spacer()
                                Button("Sync") {
                                    Task { await store.syncMoonlightApps(from: host) }
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteInk)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(Color.deckElevated, in: Capsule())
                                .controllerCapsuleFocusRing(isFocused(.moonlightPaired(index), col: 0), accent: store.accentColor)
                                .buttonStyle(.plain)

                                Button("Remove") {
                                    store.removeMoonlightHosts(at: IndexSet(integer: index))
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(hex: "#F06454"))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isFocused(.moonlightPaired(index), col: 1) ? Color.deckElevated : Color.clear, in: Capsule())
                                .controllerCapsuleFocusRing(isFocused(.moonlightPaired(index), col: 1), accent: store.accentColor)
                                .buttonStyle(.plain)
                            }
                            .id(rowID(.moonlightPaired(index)))
                        }
                    }
                }
            }

            matteGroup(title: unpairedLAN.isEmpty ? "Moonlight · Local Network Discovery" : "Moonlight · Found on LAN (\(unpairedLAN.count))") {
                if unpairedLAN.isEmpty {
                    Text("Listening for Sunshine / Apollo over mDNS (_nvstream._tcp).")
                        .font(.caption)
                        .foregroundStyle(Color.matteMuted)
                } else {
                    VStack(spacing: 10) {
                        ForEach(Array(unpairedLAN.enumerated()), id: \.element.id) { idx, host in
                            let row = SettingsRow.moonlightLAN(idx)
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.matteInk)
                                    Text("\(host.address) · LAN")
                                        .font(ConsoleType.mono(11))
                                        .foregroundStyle(Color.matteMuted)
                                }
                                Spacer()
                                Button("Pair") {
                                    startPairing(host: host)
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(store.accentColorChoice.onAccentForeground)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(store.accentColor, in: Capsule())
                                .controllerCapsuleFocusRing(isFocused(row), accent: .white)
                                .buttonStyle(.plain)
                                .disabled(isPairing)
                            }
                            .id(rowID(row))
                        }
                    }
                }
            }

            matteGroup(title: "Moonlight · Manual or Tailscale IP") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("100.x.y.z or hostname", text: $manualHostAddress)
                            .textFieldStyle(.plain)
                            .font(ConsoleType.mono(12))
                            .foregroundStyle(Color.matteInk)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                        TextField("Label", text: $manualHostName)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(Color.matteInk)
                            .frame(width: 110)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                        Button("Pair") {
                            let trimmed = manualHostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            let host = MoonlightHost(
                                name: manualHostName.isEmpty ? trimmed : manualHostName,
                                address: trimmed
                            )
                            startPairing(host: host)
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.matteInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .buttonStyle(.plain)
                        .disabled(manualHostAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPairing)
                    }

                    if let pin = activePairingPIN, let target = activePairingHost {
                        HStack(spacing: 12) {
                            Circle().fill(store.accentColor).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("PIN \(pin) — Enter in Sunshine on \(target.name)")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(store.accentColor)
                                Text("Waiting up to 5 minutes for approval.")
                                    .font(.caption2)
                                    .foregroundStyle(Color.matteMuted)
                            }
                            Spacer()
                            ProgressView().controlSize(.small).tint(store.accentColor)
                        }
                        .padding(12)
                        .background(Color.deckBlack.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if let pairingStatusMessage {
                        Text(pairingStatusMessage)
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                    }
                }
            }
        }
    }

    private func cellwarpHostSubtitle(_ host: CellWarpHost) -> String {
        let apps = store.rawCellWarpGames.filter { $0.hostId == host.id }.count
        let addresses = host.addresses.count > 1 ? "\(host.addresses.count) addresses" : host.address
        return "\(addresses) · \(apps) apps"
    }

    /// The host's addresses (★ = default) plus an add field.
    private func cellwarpAddressEditor(_ host: CellWarpHost) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(host.addresses, id: \.self) { address in
                let isLast = address == host.lastAddress
                let isDefault = address == host.effectiveDefaultAddress
                HStack(spacing: 8) {
                    Button {
                        store.setCellWarpDefaultAddress(hostID: host.id, address: address)
                    } label: {
                        Image(systemName: isDefault ? "star.fill" : "star")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isDefault ? Color.cellwarpTeal : Color.matteMuted)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isDefault ? "\(address), default address" : "Make \(address) the default address")
                    Text(address)
                        .font(ConsoleType.mono(12))
                        .foregroundStyle(Color.matteInk)
                        .lineLimit(1)
                    let tags = [CellWarpAddress.kind(of: address).label, isDefault ? "default" : nil, isLast ? "last used" : nil].compactMap { $0 }
                    if !tags.isEmpty {
                        Text(tags.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(Color.matteMuted)
                    }
                    Spacer()
                    if host.addresses.count > 1 {
                        Button {
                            store.removeCellWarpHostAddress(hostID: host.id, address: address)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.matteMuted)
                                .frame(width: 24, height: 24)
                                .background(Color.deckBlack.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(address)")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.deckBlack.opacity(0.35), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            HStack(spacing: 8) {
                TextField("Add address (e.g. Tailscale 100.x.y.z)", text: $newCellWarpHostAddress)
                    .textFieldStyle(.plain)
                    .font(ConsoleType.mono(12))
                    .foregroundStyle(Color.matteInk)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit { addCellWarpAddress(to: host) }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button("Add") { addCellWarpAddress(to: host) }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(Color.deckElevated, in: Capsule())
                    .buttonStyle(.plain)
                    .disabled(newCellWarpHostAddress.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(cellwarpAddressError ?? "★ marks the default: it's preselected on Play, and tried first when \"Choose Address on Play\" is off.")
                .font(.caption2)
                .foregroundStyle(cellwarpAddressError == nil ? Color.matteMuted : Color(hex: "#F06454"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 20)
    }

    private func addCellWarpAddress(to host: CellWarpHost) {
        if let error = store.addCellWarpHostAddress(hostID: host.id, address: newCellWarpHostAddress) {
            cellwarpAddressError = error
        } else {
            cellwarpAddressError = nil
            newCellWarpHostAddress = ""
        }
    }

    private var cellwarpHostsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !store.pairedCellWarpHosts.isEmpty {
                matteGroup(title: "CellWarp PCs") {
                    VStack(spacing: 10) {
                        ForEach(Array(store.pairedCellWarpHosts.enumerated()), id: \.element.id) { index, host in
                            let syncing = store.syncingCellWarpHostIDs.contains(host.id)
                            let expanded = expandedCellWarpHostID == host.id
                            VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Button {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        expandedCellWarpHostID = expanded ? nil : host.id
                                        newCellWarpHostAddress = ""
                                        cellwarpAddressError = nil
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Circle().fill(Color.cellwarpTeal).frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(host.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(Color.matteInk)
                                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(Color.matteMuted)
                                            }
                                            Text(cellwarpHostSubtitle(host))
                                                .font(ConsoleType.mono(11))
                                                .foregroundStyle(Color.matteMuted)
                                                .lineLimit(1)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Button(syncing ? "Syncing…" : "Sync") {
                                    Task { await store.syncCellWarpApps(from: host) }
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteInk)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(Color.deckElevated, in: Capsule())
                                .controllerCapsuleFocusRing(isFocused(.cellwarpPaired(index), col: 0), accent: store.accentColor)
                                .buttonStyle(.plain)
                                .disabled(syncing)

                                Button("Remove") {
                                    store.removeCellWarpHosts(at: IndexSet(integer: index))
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(hex: "#F06454"))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isFocused(.cellwarpPaired(index), col: 1) ? Color.deckElevated : Color.clear, in: Capsule())
                                .controllerCapsuleFocusRing(isFocused(.cellwarpPaired(index), col: 1), accent: store.accentColor)
                                .buttonStyle(.plain)
                            }
                            if expanded {
                                cellwarpAddressEditor(host)
                            }
                            }
                            .id(rowID(.cellwarpPaired(index)))
                        }
                        Text("Sync connects to the PC and takes over its session, so do it when nothing is streaming.")
                            .font(.caption2)
                            .foregroundStyle(Color.matteMuted)
                    }
                }
            }

            matteGroup(title: "CellWarp · Pair a PC") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("192.168.x.y, 100.x.y.z or hostname", text: $cellwarpAddress)
                            .textFieldStyle(.plain)
                            .font(ConsoleType.mono(12))
                            .foregroundStyle(Color.matteInk)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                        TextField("Name", text: $cellwarpName)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(Color.matteInk)
                            .frame(width: 110)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                        Button("Pair") { startCellWarpPairing() }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color(hex: "#0B1A1D"))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.cellwarpTeal, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .buttonStyle(.plain)
                            .disabled(cellwarpAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPairingCellWarp)
                    }

                    if let pin = cellwarpPIN {
                        HStack(spacing: 12) {
                            Circle().fill(Color.cellwarpTeal).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("PIN \(String(pin.prefix(3))) \(String(pin.suffix(3)))")
                                    .font(ConsoleType.mono(18))
                                    .foregroundStyle(Color.cellwarpTeal)
                                Text("On the PC open CellWarp's web UI → PIN (https://<pc>:47991) and enter this PIN. Waiting up to 2½ minutes.")
                                    .font(.caption2)
                                    .foregroundStyle(Color.matteMuted)
                            }
                            Spacer()
                            ProgressView().controlSize(.small).tint(Color.cellwarpTeal)
                        }
                        .padding(12)
                        .background(Color.deckBlack.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if let cellwarpStatus {
                        Text(cellwarpStatus)
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                    } else {
                        Text("CellWarp streams over UDP 47990 (QUIC). Use the PC's LAN address at home, or its Tailscale address on cellular.")
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                    }
                }
            }
        }
    }

    private func settingsValueRow(
        title: String,
        detail: String,
        value: String,
        focused: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(Color.matteMuted)
                }
                Spacer()
                Text(value)
                    .font(ConsoleType.mono(12))
                    .foregroundStyle(Color.matteInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.deckElevated, in: Capsule())
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
    }

    private func startCellWarpPairing() {
        let address = cellwarpAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !isPairingCellWarp else { return }
        let pin = CellWarpClient.generatePIN()
        cellwarpPIN = pin
        cellwarpStatus = nil
        isPairingCellWarp = true
        let name = cellwarpName
        Task {
            defer {
                isPairingCellWarp = false
                cellwarpPIN = nil
            }
            do {
                try await store.pairCellWarpHost(address: address, name: name, pin: pin)
                cellwarpStatus = "Paired and synced apps."
                cellwarpAddress = ""
                cellwarpName = ""
            } catch {
                cellwarpStatus = error.localizedDescription
            }
        }
    }

    // MARK: - Controls

    private func profileRowLabel(title: String, detail: String, focused: Bool, trailing: String = "Edit") -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(Color.matteMuted)
                    .lineLimit(1)
            }
            Spacer()
            Text(trailing)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.matteInk)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Color.deckElevated, in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(focused ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
        .contentShape(Rectangle())
    }

    private var controlsSection: some View {
        let standard = store.standardProfile
        let shared = store.sharedProfiles
        let games = store.gamesWithCustomControls
        let standardCount = store.usageCount(for: .standard)

        return VStack(alignment: .leading, spacing: 16) {
            matteGroup(title: "Controller") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(store.inputManager.isControllerConnected ? store.accentColor : Color.matteMuted.opacity(0.4))
                            .frame(width: 8, height: 8)
                        Text(store.inputManager.connectedControllerName ?? "No Controller Connected")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                        Spacer()
                    }

                    if store.inputManager.isControllerConnected {
                        let routing = store.inputManager.homeButtonRoutingStatus
                        HStack(spacing: 12) {
                            Circle()
                                .fill(routing == .claimedBySystem ? Color.orange : store.accentColor)
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Xbox / Guide Button")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.matteInk)
                                Text(routing.summaryText)
                                    .font(.caption2)
                                    .foregroundStyle(Color.matteMuted)
                            }
                            Spacer()
                            Button(routing == .claimedBySystem ? "Allow in iOS Settings" : "iOS Settings") {
                                store.inputManager.openHomeButtonSettings()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(routing == .claimedBySystem ? store.accentColorChoice.onAccentForeground : Color.matteInk)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(
                                routing == .claimedBySystem ? store.accentColor : Color.deckElevated,
                                in: Capsule()
                            )
                            .controllerCapsuleFocusRing(isFocused(.guideRouting), accent: store.accentColor)
                            .buttonStyle(.plain)
                        }
                        .id(rowID(.guideRouting))
                    }

                    HStack(spacing: 12) {
                        Image(systemName: "hand.tap")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(store.accentColor)
                            .frame(width: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("On-Screen Controller Layout")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteInk)
                            Text(store.touchControllerLayout.isStandard
                                 ? "Standard placement"
                                 : "Custom placement · \(Int((store.touchControllerLayout.scale * 100).rounded()))% size")
                                .font(.caption2)
                                .foregroundStyle(Color.matteMuted)
                        }
                        Spacer()
                        Button("Rearrange") {
                            showTouchLayoutEditor = true
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(Color.deckElevated, in: Capsule())
                        .controllerCapsuleFocusRing(isFocused(.touchLayout), accent: store.accentColor)
                        .buttonStyle(.plain)
                    }
                    .id(rowID(.touchLayout))
                }
            }
            .fullScreenCover(isPresented: $showTouchLayoutEditor) {
                TouchControllerLayoutEditor(store: store)
            }

            matteGroup(title: "Default") {
                Button {
                    store.openConfigurator(.standard, origin: .settings)
                } label: {
                    profileRowLabel(
                        title: standard.name,
                        detail: "\(standard.changeSummary) · \(standardCount) game\(standardCount == 1 ? "" : "s")",
                        focused: isFocused(.standardProfile)
                    )
                }
                .buttonStyle(.plain)
                .id(rowID(.standardProfile))
            }

            matteGroup(title: shared.isEmpty ? "Shared Profiles" : "Shared Profiles (\(shared.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    if shared.isEmpty {
                        Text("Make a profile like \"FPS\" and point many games at it from each game's Controls button.")
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                            .padding(.horizontal, 10)
                    }
                    ForEach(Array(shared.enumerated()), id: \.element.id) { idx, profile in
                        let count = store.usageCount(for: .shared(profile.id))
                        Button {
                            store.openConfigurator(.shared(profile.id), origin: .settings)
                        } label: {
                            profileRowLabel(
                                title: profile.name,
                                detail: "\(count) game\(count == 1 ? "" : "s") · \(profile.changeSummary)",
                                focused: isFocused(.sharedProfile(idx))
                            )
                        }
                        .buttonStyle(.plain)
                        .id(rowID(.sharedProfile(idx)))
                    }

                    HStack(spacing: 10) {
                        Button {
                            newProfileName = ""
                            showNewProfilePrompt = true
                        } label: {
                            Label("New Profile", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteInk)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 9)
                                .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .controllerFocusRing(isFocused(.newProfile, col: 0), accent: store.accentColor, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)

                        Button {
                            importProfileFromClipboard()
                        } label: {
                            Label("Import from Clipboard", systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteMuted)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 9)
                                .background(Color.deckBlack.opacity(0.45), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .controllerFocusRing(isFocused(.newProfile, col: 1), accent: store.accentColor, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                    .id(rowID(.newProfile))
                }
            }

            matteGroup(title: games.isEmpty ? "Game Profiles" : "Game Profiles (\(games.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    if games.isEmpty {
                        Text("Every game uses Standard. Use the Controls button on a game's page to give it its own profile or a shared one.")
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                            .padding(.horizontal, 10)
                    }
                    ForEach(Array(games.enumerated()), id: \.element.game.id) { idx, entry in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.game.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.matteInk)
                                    .lineLimit(1)
                                Text(gameControlsDetail(entry.assignment))
                                    .font(.caption2)
                                    .foregroundStyle(Color.matteMuted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("Edit") {
                                store.openConfigurator(store.editTarget(forGameID: entry.game.id), origin: .settings)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(Color.deckElevated, in: Capsule())
                            .controllerCapsuleFocusRing(isFocused(.gameControls(idx), col: 0), accent: store.accentColor)
                            .buttonStyle(.plain)

                            Button("Use Standard") {
                                store.assignProfile(nil, toGameID: entry.game.id)
                                clampContentRow()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.matteMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isFocused(.gameControls(idx), col: 1) ? Color.deckElevated : Color.clear, in: Capsule())
                            .controllerCapsuleFocusRing(isFocused(.gameControls(idx), col: 1), accent: store.accentColor)
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .id(rowID(.gameControls(idx)))
                    }
                }
            }
        }
    }

    private func gameControlsDetail(_ assignment: GameProfileAssignment) -> String {
        switch assignment {
        case .own(let profile): return "Own profile · \(profile.changeSummary)"
        case .linked(let id):
            return "Uses \(store.profileLibrary.first { $0.id == id }?.name ?? "a deleted profile")"
        }
    }

    private func createProfile() {
        let target = store.createSharedProfile(named: newProfileName)
        store.showTemporaryBanner("Created \(store.displayName(for: target))")
        store.openConfigurator(target, origin: .settings)
    }

    private func importProfileFromClipboard() {
        guard let text = UIPasteboard.general.string, let data = text.data(using: .utf8),
              let target = store.importProfile(from: data) else {
            store.showTemporaryBanner("Clipboard doesn't contain a profile")
            return
        }
        store.showTemporaryBanner("Imported \(store.displayName(for: target))")
    }

    // MARK: - Streaming

    private var streamingSection: some View {
        let size = store.cellwarpSettings.resolvedSize(nativeSize: UIScreen.main.nativeBounds.size)

        return VStack(alignment: .leading, spacing: 16) {
            matteGroup(title: "Moonlight") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Match iPhone Native Display (Apollo / VDD)", isOn: $store.moonlightSettings.matchDeviceNativeDisplay)
                        .font(.subheadline)
                        .foregroundStyle(Color.matteInk)
                        .tint(store.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isFocused(.moonlightNative) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .controllerFocusRing(isFocused(.moonlightNative), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.moonlightNative))

                    if !store.moonlightSettings.matchDeviceNativeDisplay {
                        HStack {
                            Text("Custom Resolution")
                                .font(.subheadline)
                                .foregroundStyle(Color.matteInk)
                            Spacer()
                            TextField("W", value: $store.moonlightSettings.width, format: .number)
                                .textFieldStyle(.plain)
                                .font(ConsoleType.mono(12, weight: .semibold))
                                .foregroundStyle(Color.matteInk)
                                .frame(width: 68)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 7)
                                .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text("×").foregroundStyle(Color.matteMuted)
                            TextField("H", value: $store.moonlightSettings.height, format: .number)
                                .textFieldStyle(.plain)
                                .font(ConsoleType.mono(12, weight: .semibold))
                                .foregroundStyle(Color.matteInk)
                                .frame(width: 68)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 7)
                                .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .padding(.horizontal, 10)
                    }

                    HStack {
                        Text("Frame Rate")
                            .font(.subheadline)
                            .foregroundStyle(Color.matteInk)
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach([60, 120], id: \.self) { fps in
                                let selected = store.moonlightSettings.fps == fps
                                Button {
                                    store.moonlightSettings.fps = fps
                                } label: {
                                    Text("\(fps) FPS")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? Color.matteInk : Color.matteMuted)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(
                                            selected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                            in: Capsule()
                                        )
                                        .controllerCapsuleFocusRing(isFocused(.moonlightFPS) && selected, accent: store.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .id(rowID(.moonlightFPS))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Video Bitrate")
                                .font(.subheadline)
                                .foregroundStyle(Color.matteInk)
                            Spacer()
                            Text("\(store.moonlightSettings.bitrateKbps / 1000) Mbps")
                                .font(ConsoleType.mono(12, weight: .semibold))
                                .foregroundStyle(store.accentColor)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(store.moonlightSettings.bitrateKbps) },
                                set: { store.moonlightSettings.bitrateKbps = Int($0) }
                            ),
                            in: 10_000...100_000,
                            step: 5_000
                        )
                        .tint(store.accentColor)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isFocused(.moonlightBitrate) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .controllerFocusRing(isFocused(.moonlightBitrate), accent: store.accentColor, cornerRadius: 10)
                    .id(rowID(.moonlightBitrate))

                    Toggle("HDR10 / EDR (HEVC Main10)", isOn: $store.moonlightSettings.enableHDR)
                        .font(.subheadline)
                        .foregroundStyle(Color.matteInk)
                        .tint(store.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isFocused(.moonlightHDR) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .controllerFocusRing(isFocused(.moonlightHDR), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.moonlightHDR))

                }
            }

            matteGroup(title: "CellWarp") {
                VStack(alignment: .leading, spacing: 12) {
                    settingsValueRow(
                        title: "Resolution",
                        detail: "Matches this iPhone's shape · \(size.width) × \(size.height)",
                        value: "\(store.cellwarpSettings.streamHeight)p",
                        focused: isFocused(.cellwarpResolution)
                    ) {
                        let heights = [720, 864, 1080]
                        let idx = heights.firstIndex(of: store.cellwarpSettings.streamHeight) ?? 0
                        store.cellwarpSettings.streamHeight = heights[(idx + 1) % heights.count]
                    }
                    .id(rowID(.cellwarpResolution))

                    settingsValueRow(
                        title: "Frame Rate",
                        detail: "The host lowers it automatically on weak connections.",
                        value: "\(store.cellwarpSettings.fps) fps",
                        focused: isFocused(.cellwarpFPS)
                    ) {
                        store.cellwarpSettings.fps = store.cellwarpSettings.fps == 60 ? 120 : 60
                    }
                    .id(rowID(.cellwarpFPS))

                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("HDR10 / EDR (HEVC Main10)", isOn: $store.cellwarpSettings.hdr)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                            .tint(Color.cellwarpTeal)
                        Text("Used when the PC supports it; otherwise the stream stays SDR. You can also switch it mid-stream.")
                            .font(.caption2)
                            .foregroundStyle(Color.matteMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .controllerFocusRing(isFocused(.cellwarpHDR), accent: store.accentColor, cornerRadius: 10)
                    .id(rowID(.cellwarpHDR))

                    Toggle("Stream Audio", isOn: $store.cellwarpSettings.audioEnabled)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                        .tint(Color.cellwarpTeal)
                        .padding(.vertical, 2)
                        .controllerFocusRing(isFocused(.cellwarpAudio), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.cellwarpAudio))

                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Choose Address on Play", isOn: $store.cellwarpSettings.chooseAddressOnPlay)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                            .tint(Color.cellwarpTeal)
                        Text(store.cellwarpSettings.chooseAddressOnPlay
                            ? "For PCs with several addresses, Play asks which one to use."
                            : "Play tries the default address, then the others in order until one connects.")
                            .font(.caption2)
                            .foregroundStyle(Color.matteMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .controllerFocusRing(isFocused(.cellwarpChooseAddress), accent: store.accentColor, cornerRadius: 10)
                    .id(rowID(.cellwarpChooseAddress))
                }
            }

            matteGroup(title: "GeForce NOW") {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Stream Resolution & Aspect")
                            .font(.subheadline)
                            .foregroundStyle(Color.matteInk)
                        ScrollViewReader { presetProxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(GFNDisplayPreset.allCases) { preset in
                                        let isSelected = store.gfnDisplayPreset == preset
                                        Button {
                                            store.gfnDisplayPreset = preset
                                        } label: {
                                            HStack(spacing: 6) {
                                                if isSelected {
                                                    Circle().fill(store.accentColor).frame(width: 6, height: 6)
                                                }
                                                Text(preset.displayName)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(
                                                isSelected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                                in: Capsule()
                                            )
                                            .controllerCapsuleFocusRing(isFocused(.gfnResolution) && isSelected, accent: store.accentColor)
                                        }
                                        .buttonStyle(.plain)
                                        .id(preset.id)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .onChange(of: store.gfnDisplayPreset) { _, next in
                                withAnimation(.easeOut(duration: 0.14)) {
                                    presetProxy.scrollTo(next.id, anchor: .center)
                                }
                            }
                        }
                    }
                    .id(rowID(.gfnResolution))

                    Toggle("Fill Screen (Crop Black Bars)", isOn: $store.gfnFillScreen)
                        .font(.subheadline)
                        .foregroundStyle(Color.matteInk)
                        .tint(store.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isFocused(.gfnFillScreen) ? Color.deckElevated.opacity(0.6) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .controllerFocusRing(isFocused(.gfnFillScreen), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.gfnFillScreen))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("WebKit User-Agent")
                            .font(.subheadline)
                            .foregroundStyle(Color.matteInk)
                        HStack(spacing: 8) {
                            ForEach(GFNBrowserProfile.allCases) { profile in
                                let isSelected = store.gfnBrowserProfile == profile
                                Button {
                                    store.gfnBrowserProfile = profile
                                } label: {
                                    HStack(spacing: 6) {
                                        if isSelected {
                                            Circle().fill(store.accentColor).frame(width: 6, height: 6)
                                        }
                                        Text(profile.displayName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                                    }
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                        in: Capsule()
                                    )
                                    .controllerCapsuleFocusRing(isFocused(.gfnUserAgent) && isSelected, accent: store.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .id(rowID(.gfnUserAgent))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("WebRTC Video Codec")
                            .font(.subheadline)
                            .foregroundStyle(Color.matteInk)
                        HStack(spacing: 8) {
                            ForEach(GFNVideoCodecPreference.allCases) { pref in
                                let isSelected = store.gfnCodecPreference == pref
                                Button {
                                    store.gfnCodecPreference = pref
                                } label: {
                                    HStack(spacing: 6) {
                                        if isSelected {
                                            Circle().fill(store.accentColor).frame(width: 6, height: 6)
                                        }
                                        Text(pref.displayName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                                    }
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? Color.deckElevated : Color.deckBlack.opacity(0.45),
                                        in: Capsule()
                                    )
                                    .controllerCapsuleFocusRing(isFocused(.gfnCodec) && isSelected, accent: store.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .id(rowID(.gfnCodec))

                    Toggle("Auto-Click Play on Launch", isOn: $store.gfnAutoClickPlay)
                        .font(.subheadline)
                        .foregroundStyle(Color.matteInk)
                        .tint(store.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isFocused(.gfnAutoPlay) ? Color.deckElevated.opacity(0.6) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .controllerFocusRing(isFocused(.gfnAutoPlay), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.gfnAutoPlay))

                }
            }

            matteGroup(title: "Touch & Rumble · Moonlight and CellWarp") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Taptic Engine Rumble Fallback", isOn: $store.moonlightTapticRumbleFallback)
                        .font(.subheadline)
                        .foregroundStyle(Color.matteInk)
                        .tint(store.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isFocused(.rumbleFallback) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .controllerFocusRing(isFocused(.rumbleFallback), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.rumbleFallback))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("On-Screen Controller")
                                .font(.subheadline)
                                .foregroundStyle(Color.matteInk)
                            Spacer()
                            Picker("On-Screen Controller", selection: $store.touchControllerMode) {
                                ForEach(TouchControllerMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 220)
                        }
                        Text("Steam Link-style touch controls. Auto shows them only when no controller is connected. Double-tap a stick to click it; tap the eye to hide them.")
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isFocused(.touchController) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .controllerFocusRing(isFocused(.touchController), accent: store.accentColor, cornerRadius: 10)
                    .id(rowID(.touchController))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("On-Screen Controller Opacity")
                                .font(.subheadline)
                                .foregroundStyle(Color.matteInk)
                            Spacer()
                            Text("\(Int((store.touchControllerOpacity * 100).rounded()))%")
                                .font(ConsoleType.mono(12, weight: .semibold))
                                .foregroundStyle(store.accentColor)
                        }
                        Slider(value: $store.touchControllerOpacity, in: 0.2...1.0, step: 0.05)
                            .tint(store.accentColor)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isFocused(.touchOpacity) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .controllerFocusRing(isFocused(.touchOpacity), accent: store.accentColor, cornerRadius: 10)
                    .id(rowID(.touchOpacity))

                    Toggle("Whole-Screen Trackpad Mouse", isOn: $store.moonlightTrackpadEnabled)
                        .font(.subheadline)
                        .foregroundStyle(Color.matteInk)
                        .tint(store.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isFocused(.trackpadEnabled) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .controllerFocusRing(isFocused(.trackpadEnabled), accent: store.accentColor, cornerRadius: 10)
                        .id(rowID(.trackpadEnabled))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Trackpad Sensitivity")
                                .font(.subheadline)
                                .foregroundStyle(Color.matteInk)
                            Spacer()
                            Text(String(format: "%.1fx", store.moonlightTrackpadSensitivity))
                                .font(ConsoleType.mono(12, weight: .semibold))
                                .foregroundStyle(store.accentColor)
                        }
                        Slider(
                            value: $store.moonlightTrackpadSensitivity,
                            in: 0.5...4.0,
                            step: 0.1
                        )
                        .tint(store.accentColor)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isFocused(.trackpadSensitivity) ? Color.deckElevated.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .controllerFocusRing(isFocused(.trackpadSensitivity), accent: store.accentColor, cornerRadius: 10)
                    .id(rowID(.trackpadSensitivity))
                }
            }
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            matteGroup(title: "Accent Color") {
                HStack(spacing: 10) {
                    ForEach(AppAccentColor.allCases) { option in
                        let isSelected = store.accentColorChoice == option
                        Button {
                            store.accentColorChoice = option
                        } label: {
                            VStack(spacing: 6) {
                                Circle()
                                    .fill(option.color)
                                    .frame(width: 26, height: 26)
                                    .overlay {
                                        if isSelected {
                                            Circle()
                                                .strokeBorder(Color.matteInk, lineWidth: 2)
                                                .padding(-3)
                                        }
                                    }
                                Text(option.name)
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color.deckElevated : Color.clear,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                            .controllerFocusRing(isFocused(.accentColor) && isSelected, accent: option.color, cornerRadius: 11)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .id(rowID(.accentColor))
            }
        }
    }

    private func matteGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.matteMuted)
                .padding(.leading, 4)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.deckSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func startPairing(host: MoonlightHost) {
        let pin = MoonlightPairingClient.generateRandomPIN()
        activePairingHost = host
        activePairingPIN = pin
        pairingStatusMessage = nil
        isPairing = true

        // Sunshine holds /pair?phrase=getservercert open until the PIN is typed, often in
        // Safari on this same phone. Without a background task iOS suspends Plyx a few
        // seconds after switching away and the socket is reset. Sunshine then keeps the
        // abandoned attempt, and every retry from this client gets 409 for ~5 minutes.
        // This keeps the request alive for iOS's background allowance (about 30 s).
        let keepAlive = BackgroundKeepAlive(name: "Moonlight pairing")

        Task {
            defer {
                isPairing = false
                activePairingPIN = nil
                activePairingHost = nil
                keepAlive.end()
            }
            do {
                try await store.pairMoonlightHost(host, pin: pin)
                pairingStatusMessage = "Paired with \(host.name) and synced apps."
                manualHostAddress = ""
                manualHostName = ""
            } catch MoonlightError.httpError(409) {
                pairingStatusMessage = "Pairing failed: \(host.name) still has an earlier pairing attempt from this device open. Wait about 5 minutes or restart Sunshine, then try again."
            } catch {
                pairingStatusMessage = "Pairing failed: \(error.localizedDescription)"
            }
        }
    }
}

/// Asks iOS for background execution time (about 30 s) so an in-flight request
/// survives the user switching apps. Ended explicitly or when iOS's allowance runs out.
@MainActor
private final class BackgroundKeepAlive {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
