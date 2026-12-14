import Foundation
import Observation
import SwiftUI
import PlyxGFN
import PlyxInputEngine
import PlyxMetadata
import PlyxMoonlight
import PlyxCellWarp
import UIKit
import PlyxProfiles

enum LibrarySourceFilter: String, CaseIterable, Identifiable {
    case all
    case geforceNow
    case moonlight
    case cellwarp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All Games"
        case .geforceNow: return "GeForce NOW"
        case .moonlight: return "Moonlight"
        case .cellwarp: return "CellWarp"
        }
    }
}

/// Which profile the controller editor is editing.
enum ProfileEditTarget: Hashable {
    case standard
    case shared(String)
    /// The game's own profile.
    case game(String)
}

/// Where the controller editor returns to when closed.
enum ConfiguratorOrigin: Hashable {
    case home
    case game(String)
    case settings
}

enum AppScreen: Equatable {
    case home
    case gameDetail(String) // UnifiedGame.id
    case configurator(ProfileEditTarget, origin: ConfiguratorOrigin)
    case gfnStream(gameID: String, gfnGameID: String)
    case moonlightStream(gameID: String, hostID: String, appID: Int)
    /// `address`: the host address picked on Play (nil = default, then the rest in order).
    case cellwarpStream(gameID: String, hostID: String, appID: String, address: String?)
    case onboarding
}

@Observable
@MainActor
final class AppStore {
    var games: [UnifiedGame] = SampleGameCatalog.phase1DemoGames
    var selectedFilter: LibrarySourceFilter = .all
    var focusedIndex: Int = 0
    var activeScreen: AppScreen = .home
    var statusBanner: String?
    var isEnrichingLibrary: Bool = false

    var showGFNSignInSheet: Bool = false
    var showGFNCatalogSheet: Bool = false
    var showSettingsSheet: Bool = false
    /// Category the settings sheet opens on next time it is presented.
    var settingsInitialCategory: SettingsCategory?
    /// Bumped on every profile mutation so views reading `ProfileStore` refresh.
    private(set) var profileRevision: Int = 0

    var steamGridDBAPIKey: String {
        didSet { UserDefaults.standard.set(steamGridDBAPIKey, forKey: "plyx.sgdb.apiKey") }
    }

    var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "plyx.onboarding.done") }
    }

    var gfnAutoClickPlay: Bool {
        didSet { UserDefaults.standard.set(gfnAutoClickPlay, forKey: "plyx.gfn.autoPlay") }
    }

    var gfnBrowserProfile: GFNBrowserProfile {
        didSet { UserDefaults.standard.set(gfnBrowserProfile.rawValue, forKey: "plyx.gfn.browserProfile") }
    }

    var gfnDisplayPreset: GFNDisplayPreset {
        didSet { UserDefaults.standard.set(gfnDisplayPreset.rawValue, forKey: "plyx.gfn.displayPreset") }
    }

    var gfnFillScreen: Bool {
        didSet { UserDefaults.standard.set(gfnFillScreen, forKey: "plyx.gfn.fillScreen") }
    }

    var gfnCodecPreference: GFNVideoCodecPreference {
        didSet { UserDefaults.standard.set(gfnCodecPreference.rawValue, forKey: "plyx.gfn.codecPreference") }
    }

    var moonlightSettings: MoonlightStreamSettings {
        didSet { persistMoonlightSettings() }
    }

    var moonlightTapticRumbleFallback: Bool {
        didSet { UserDefaults.standard.set(moonlightTapticRumbleFallback, forKey: "plyx.moonlight.tapticRumble") }
    }

    var moonlightTrackpadEnabled: Bool {
        didSet { UserDefaults.standard.set(moonlightTrackpadEnabled, forKey: "plyx.moonlight.trackpadEnabled") }
    }

    var moonlightTrackpadSensitivity: Double {
        didSet { UserDefaults.standard.set(moonlightTrackpadSensitivity, forKey: "plyx.moonlight.trackpadSensitivity") }
    }

    /// On-screen controller (Steam Link style): Auto = only without a hardware pad.
    var touchControllerMode: TouchControllerMode {
        didSet { UserDefaults.standard.set(touchControllerMode.rawValue, forKey: "plyx.touchController.mode") }
    }

    var touchControllerOpacity: Double {
        didSet { UserDefaults.standard.set(touchControllerOpacity, forKey: "plyx.touchController.opacity") }
    }

    /// Where the user has moved the on-screen controls (Settings → Controls).
    var touchControllerLayout: TouchLayoutCustomization {
        didSet {
            if let data = try? JSONEncoder().encode(touchControllerLayout) {
                UserDefaults.standard.set(data, forKey: "plyx.touchController.layout")
            }
        }
    }

    var cellwarpSettings: CellWarpStreamSettings {
        didSet {
            if let data = try? JSONEncoder().encode(cellwarpSettings) {
                UserDefaults.standard.set(data, forKey: "plyx.cellwarp.settings")
            }
        }
    }

    var accentColorChoice: AppAccentColor {
        didSet { UserDefaults.standard.set(accentColorChoice.rawValue, forKey: "plyx.ui.accentColor") }
    }

    var accentColor: Color { accentColorChoice.color }

    private(set) var pairedMoonlightHosts: [MoonlightHost] = []
    private(set) var discoveredMoonlightHosts: [MoonlightHost] = []
    private(set) var rawGFNGames: [RawGFNGame] = []
    private(set) var rawMoonlightGames: [RawMoonlightGame] = []
    private(set) var pairedCellWarpHosts: [CellWarpHost] = []
    private(set) var rawCellWarpGames: [RawCellWarpGame] = []
    private(set) var syncingCellWarpHostIDs: Set<String> = []
    private var removedGFNKeys: Set<String> = []

    var syncedGFNCount: Int { rawGFNGames.count }
    var syncedMoonlightCount: Int { rawMoonlightGames.count }
    var syncedCellWarpCount: Int { rawCellWarpGames.count }

    let profileStore: ProfileStore
    let inputManager: HardwareInputManager
    let moonlightCertificateStore: MoonlightCertificateStore
    let moonlightHTTPClient: MoonlightHTTPClient
    let moonlightPairingClient: MoonlightPairingClient

    private let metadataEnricher = MetadataEnricher()
    private let hostDiscovery = MoonlightHostDiscovery()

    init() {
        self.steamGridDBAPIKey = UserDefaults.standard.string(forKey: "plyx.sgdb.apiKey") ?? ""
        self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "plyx.onboarding.done")
        if UserDefaults.standard.object(forKey: "plyx.gfn.autoPlay") == nil {
            self.gfnAutoClickPlay = true
        } else {
            self.gfnAutoClickPlay = UserDefaults.standard.bool(forKey: "plyx.gfn.autoPlay")
        }
        if !UserDefaults.standard.bool(forKey: "plyx.gfn.migratedToDesktopChrome") {
            UserDefaults.standard.set(true, forKey: "plyx.gfn.migratedToDesktopChrome")
            UserDefaults.standard.set(GFNBrowserProfile.desktopChrome.rawValue, forKey: "plyx.gfn.browserProfile")
            self.gfnBrowserProfile = .desktopChrome
        } else {
            self.gfnBrowserProfile = UserDefaults.standard.string(forKey: "plyx.gfn.browserProfile")
                .flatMap(GFNBrowserProfile.init(rawValue:)) ?? .desktopChrome
        }
        self.gfnDisplayPreset = UserDefaults.standard.string(forKey: "plyx.gfn.displayPreset")
            .flatMap(GFNDisplayPreset.init(rawValue:)) ?? .p1080
        self.gfnFillScreen = UserDefaults.standard.bool(forKey: "plyx.gfn.fillScreen")
        self.gfnCodecPreference = UserDefaults.standard.string(forKey: "plyx.gfn.codecPreference")
            .flatMap(GFNVideoCodecPreference.init(rawValue:)) ?? .auto
        self.accentColorChoice = UserDefaults.standard.string(forKey: "plyx.ui.accentColor")
            .flatMap(AppAccentColor.init(rawValue:)) ?? .amber
        if UserDefaults.standard.object(forKey: "plyx.moonlight.tapticRumble") == nil {
            self.moonlightTapticRumbleFallback = true
        } else {
            self.moonlightTapticRumbleFallback = UserDefaults.standard.bool(forKey: "plyx.moonlight.tapticRumble")
        }
        if UserDefaults.standard.object(forKey: "plyx.moonlight.trackpadEnabled") == nil {
            self.moonlightTrackpadEnabled = true
        } else {
            self.moonlightTrackpadEnabled = UserDefaults.standard.bool(forKey: "plyx.moonlight.trackpadEnabled")
        }
        let savedTrackpadSens = UserDefaults.standard.double(forKey: "plyx.moonlight.trackpadSensitivity")
        self.moonlightTrackpadSensitivity = savedTrackpadSens > 0 ? savedTrackpadSens : 1.8
        self.touchControllerMode = UserDefaults.standard.string(forKey: "plyx.touchController.mode")
            .flatMap(TouchControllerMode.init(rawValue:)) ?? .auto
        let savedTouchOpacity = UserDefaults.standard.double(forKey: "plyx.touchController.opacity")
        self.touchControllerOpacity = savedTouchOpacity > 0 ? savedTouchOpacity : 0.6
        self.touchControllerLayout = UserDefaults.standard.data(forKey: "plyx.touchController.layout")
            .flatMap { try? JSONDecoder().decode(TouchLayoutCustomization.self, from: $0) } ?? .standard

        if let data = UserDefaults.standard.data(forKey: "plyx.moonlight.settings"),
           let decoded = try? JSONDecoder().decode(MoonlightStreamSettings.self, from: data) {
            self.moonlightSettings = decoded
        } else {
            self.moonlightSettings = MoonlightStreamSettings()
        }

        if let data = UserDefaults.standard.data(forKey: "plyx.cellwarp.settings"),
           let decoded = try? JSONDecoder().decode(CellWarpStreamSettings.self, from: data) {
            self.cellwarpSettings = decoded
        } else {
            self.cellwarpSettings = CellWarpStreamSettings()
        }

        self.profileStore = ProfileStore()
        self.inputManager = HardwareInputManager()

        let certStore = (try? MoonlightCertificateStore())
            ?? (try! MoonlightCertificateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("PlyxMoonlightFallback", isDirectory: true)))
        self.moonlightCertificateStore = certStore
        self.moonlightHTTPClient = MoonlightHTTPClient(certificateStore: certStore)
        self.moonlightPairingClient = MoonlightPairingClient(
            certificateStore: certStore,
            httpClient: self.moonlightHTTPClient
        )

        if let removed = UserDefaults.standard.stringArray(forKey: "plyx.gfn.removedKeys") {
            self.removedGFNKeys = Set(removed)
        }

        loadPersistedMoonlightHosts()
        loadPersistedCellWarpHosts()
        loadPersistedLibrarySources()
        if !rawGFNGames.isEmpty || !rawMoonlightGames.isEmpty || !rawCellWarpGames.isEmpty {
            rebuildMergedLibrary()
        }

        if !hasCompletedOnboarding {
            activeScreen = .onboarding
        }

        applyLaunchArgumentsIfPresent()
        bindControllerNavigation()
        syncEngineConfigToFocusedGame()
    }

    private func applyLaunchArgumentsIfPresent() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--skip-onboarding") {
            hasCompletedOnboarding = true
            activeScreen = .home
        }
        if let screenArg = args.first(where: { $0.hasPrefix("--screen=") }) {
            let value = String(screenArg.dropFirst("--screen=".count))
            switch value {
            case "home":
                activeScreen = .home
            case "detail":
                if let first = games.first { activeScreen = .gameDetail(first.id) }
            case "configurator":
                if let first = games.first { openConfigurator(forGameID: first.id) }
            case "onboarding":
                activeScreen = .onboarding
            case "settings":
                activeScreen = .home
                showSettingsSheet = true
            default:
                break
            }
        }
    }

    var filteredGames: [UnifiedGame] {
        switch selectedFilter {
        case .all:
            return games
        case .geforceNow:
            return games.filter(\.hasGeForceNow)
        case .moonlight:
            return games.filter(\.hasMoonlight)
        case .cellwarp:
            return games.filter(\.hasCellWarp)
        }
    }

    var focusedGame: UnifiedGame? {
        let list = filteredGames
        guard !list.isEmpty else { return nil }
        let safeIndex = max(0, min(focusedIndex, list.count - 1))
        return list[safeIndex]
    }

    func game(withID id: String) -> UnifiedGame? {
        games.first { $0.id == id }
    }

    func moonlightHost(withID id: String) -> MoonlightHost? {
        pairedMoonlightHosts.first { $0.id == id }
    }

    // MARK: - Moonlight Discovery, Pairing & App Sync

    func startMoonlightDiscovery() {
        hostDiscovery.onHostsUpdated = { [weak self] hosts in
            Task { @MainActor in
                self?.discoveredMoonlightHosts = hosts
            }
        }
        hostDiscovery.start()
    }

    func stopMoonlightDiscovery() {
        hostDiscovery.stop()
    }

    func pairMoonlightHost(_ host: MoonlightHost, pin: String) async throws {
        _ = try await moonlightPairingClient.pair(host: host, pin: pin)
        var paired = host
        paired.isPaired = true
        if let serverInfo = try? await moonlightHTTPClient.fetchServerInfo(host: paired), !serverInfo.hostname.isEmpty {
            paired.name = serverInfo.hostname
        }
        if let idx = pairedMoonlightHosts.firstIndex(where: { $0.address == paired.address || $0.id == paired.id }) {
            pairedMoonlightHosts[idx] = paired
        } else {
            pairedMoonlightHosts.append(paired)
        }
        persistMoonlightHosts()
        await syncMoonlightApps(from: paired)
    }

    /// Queries every paired Sunshine/Apollo host on app startup, diffs its live `/applist`
    /// against the cached list (adding new apps, removing deleted ones, updating titles),
    /// and automatically refreshes metadata & artwork for any newly added games.
    func syncAllPairedMoonlightHostsOnLaunch() async {
        guard !pairedMoonlightHosts.isEmpty else { return }
        for host in pairedMoonlightHosts {
            await syncMoonlightApps(from: host, showBanner: false)
        }
    }

    func syncMoonlightApps(from host: MoonlightHost, showBanner: Bool = true) async {
        do {
            let liveApps = try await moonlightHTTPClient.fetchAppList(host: host)
            let previousForHost = rawMoonlightGames.filter { $0.hostId == host.id }
            let previousByAppID = Dictionary(uniqueKeysWithValues: previousForHost.map { ($0.appId, $0) })
            let liveAppIDs = Set(liveApps.map(\.id))
            let previousAppIDs = Set(previousByAppID.keys)

            let addedIDs = liveAppIDs.subtracting(previousAppIDs)
            let removedIDs = previousAppIDs.subtracting(liveAppIDs)
            let titleChanged = liveApps.contains { app in
                previousByAppID[app.id]?.title != app.title
            }
            let didChange = !addedIDs.isEmpty || !removedIDs.isEmpty || titleChanged || previousForHost.isEmpty

            guard didChange else { return }

            let priorUnifiedIDs = Set(games.map(\.id))
            var rebuiltForHost: [RawMoonlightGame] = []
            rebuiltForHost.reserveCapacity(liveApps.count)

            for app in liveApps {
                let existingAsset = previousByAppID[app.id]?.assetData
                let assetData: Data?
                if let existingAsset {
                    assetData = existingAsset
                } else {
                    assetData = try? await moonlightHTTPClient.fetchAppAsset(host: host, appId: app.id)
                }
                rebuiltForHost.append(
                    RawMoonlightGame(
                        hostId: host.id,
                        hostName: host.name,
                        appId: app.id,
                        title: app.title,
                        assetData: assetData
                    )
                )
            }

            rawMoonlightGames = rawMoonlightGames.filter { $0.hostId != host.id } + rebuiltForHost
            persistLibrarySources()
            rebuildMergedLibrary()

            let newlyAddedUnifiedIDs = Set(games.map(\.id)).subtracting(priorUnifiedIDs)
            if showBanner {
                showTemporaryBanner("Synced \(liveApps.count) apps from \(host.name)")
            } else if !addedIDs.isEmpty || !removedIDs.isEmpty {
                showTemporaryBanner("Updated \(host.name): +\(addedIDs.count) / -\(removedIDs.count) apps")
            }

            if !newlyAddedUnifiedIDs.isEmpty {
                await enrichGames(withIDs: newlyAddedUnifiedIDs, forceRefresh: true)
            } else {
                await enrichLibrary(forceRefresh: false)
            }
        } catch {
            if showBanner {
                showTemporaryBanner("Failed to sync \(host.name): \(error.localizedDescription)")
            }
        }
    }

    func removeMoonlightHosts(at offsets: IndexSet) {
        let removedIDs = Set(offsets.map { pairedMoonlightHosts[$0].id })
        pairedMoonlightHosts.remove(atOffsets: offsets)
        persistMoonlightHosts()
        rawMoonlightGames.removeAll { removedIDs.contains($0.hostId) }
        persistLibrarySources()
        rebuildMergedLibrary()
    }

    // MARK: - CellWarp Hosts, Pairing & App Sync

    func cellwarpHost(withID id: String) -> CellWarpHost? {
        pairedCellWarpHosts.first { $0.id == id }
    }

    /// Name this device shows on the host's PIN page and device list.
    var cellwarpDeviceName: String {
        "Plyx · \(UIDevice.current.name)"
    }

    /// Pair with a CellWarp host. Show `pin` to the user; they type it on the
    /// host (web UI PIN page or `cellwarp-host pair`). Returns once the host
    /// accepted, then pulls the app list and covers.
    func pairCellWarpHost(address: String, name: String, pin: String) async throws {
        let identity = try await Task.detached { try CellWarpIdentityStore.loadOrCreate() }.value
        let fingerprint = try await CellWarpClient.pair(
            address: address,
            deviceName: cellwarpDeviceName,
            pin: pin,
            identity: identity
        )
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = CellWarpHost(
            name: trimmedName.isEmpty ? "CellWarp PC" : trimmedName,
            address: trimmedAddress,
            fingerprint: fingerprint
        )
        host.lastAddress = trimmedAddress
        if let idx = pairedCellWarpHosts.firstIndex(where: { $0.fingerprint == fingerprint }) {
            // Re-pairing keeps the host's other addresses.
            host.addresses += pairedCellWarpHosts[idx].addresses.filter { $0 != trimmedAddress }
            pairedCellWarpHosts[idx] = host
        } else {
            pairedCellWarpHosts.append(host)
        }
        persistCellWarpHosts()
        await syncCellWarpApps(from: host)
    }

    /// Add another way to reach a host (e.g. its Tailscale IP next to the LAN one).
    /// Returns an error message, or nil when added.
    @discardableResult
    func addCellWarpHostAddress(hostID: String, address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Enter an IP address or hostname." }
        guard !trimmed.contains(" ") else { return "\"\(trimmed)\" isn't a valid address." }
        guard let idx = pairedCellWarpHosts.firstIndex(where: { $0.id == hostID }) else { return nil }
        guard !pairedCellWarpHosts[idx].addresses.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return "That address is already in the list."
        }
        pairedCellWarpHosts[idx].addresses.append(trimmed)
        persistCellWarpHosts()
        return nil
    }

    /// Remove an address (a host always keeps at least one).
    func removeCellWarpHostAddress(hostID: String, address: String) {
        guard let idx = pairedCellWarpHosts.firstIndex(where: { $0.id == hostID }),
              pairedCellWarpHosts[idx].addresses.count > 1 else { return }
        pairedCellWarpHosts[idx].addresses.removeAll { $0 == address }
        if pairedCellWarpHosts[idx].lastAddress == address { pairedCellWarpHosts[idx].lastAddress = nil }
        if pairedCellWarpHosts[idx].defaultAddress == address { pairedCellWarpHosts[idx].defaultAddress = nil }
        persistCellWarpHosts()
    }

    /// Make `address` the one tried first and preselected on Play.
    func setCellWarpDefaultAddress(hostID: String, address: String) {
        guard let idx = pairedCellWarpHosts.firstIndex(where: { $0.id == hostID }),
              pairedCellWarpHosts[idx].addresses.contains(address) else { return }
        pairedCellWarpHosts[idx].defaultAddress = address
        persistCellWarpHosts()
    }

    /// Remember the address that just worked (shown as "last used" in Settings).
    func noteCellWarpAddressWorked(hostID: String, address: String) {
        guard let idx = pairedCellWarpHosts.firstIndex(where: { $0.id == hostID }),
              pairedCellWarpHosts[idx].lastAddress != address,
              pairedCellWarpHosts[idx].addresses.contains(address) else { return }
        pairedCellWarpHosts[idx].lastAddress = address
        persistCellWarpHosts()
    }

    /// Pull the host's app catalog and any new/changed covers. Connecting takes
    /// over the host session, so this runs on pairing and on demand only.
    func syncCellWarpApps(from host: CellWarpHost, showBanner: Bool = true) async {
        guard !syncingCellWarpHostIDs.contains(host.id) else { return }
        syncingCellWarpHostIDs.insert(host.id)
        defer { syncingCellWarpHostIDs.remove(host.id) }

        let previous = Dictionary(
            rawCellWarpGames.filter { $0.hostId == host.id }.map { ($0.appId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        do {
            let identity = try await Task.detached { try CellWarpIdentityStore.loadOrCreate() }.value
            let (connection, address) = try await CellWarpClient.connect(
                host: host,
                deviceName: cellwarpDeviceName,
                identity: identity,
                video: CellWarpVideoRequest(width: 1280, height: 720, fps: 30, bitrateKbps: 1000)
            )
            noteCellWarpAddressWorked(hostID: host.id, address: address)
            let rebuilt: [RawCellWarpGame] = try await Task.detached {
                defer { connection.disconnect() }
                let apps = try connection.listApps()
                return apps.map { app in
                    var cover = previous[app.id]?.coverData
                    if app.coverEtag == 0 {
                        cover = nil
                    } else if previous[app.id]?.coverEtag != app.coverEtag || cover == nil {
                        cover = (try? connection.cover(appID: app.id)) ?? cover
                    }
                    return RawCellWarpGame(
                        hostId: host.id,
                        hostName: host.name,
                        appId: app.id,
                        title: app.name,
                        coverEtag: app.coverEtag,
                        coverData: cover
                    )
                }
            }.value

            let priorUnifiedIDs = Set(games.map(\.id))
            rawCellWarpGames = rawCellWarpGames.filter { $0.hostId != host.id } + rebuilt
            persistLibrarySources()
            rebuildMergedLibrary()
            if showBanner {
                showTemporaryBanner("Synced \(rebuilt.count) apps from \(host.name)")
            }
            let newlyAdded = Set(games.map(\.id)).subtracting(priorUnifiedIDs)
            if !newlyAdded.isEmpty {
                await enrichGames(withIDs: newlyAdded, forceRefresh: true)
            }
        } catch {
            if showBanner {
                showTemporaryBanner("Couldn't sync \(host.name): \(error.localizedDescription)")
            }
        }
    }

    func removeCellWarpHosts(at offsets: IndexSet) {
        let removedIDs = Set(offsets.map { pairedCellWarpHosts[$0].id })
        pairedCellWarpHosts.remove(atOffsets: offsets)
        persistCellWarpHosts()
        rawCellWarpGames.removeAll { removedIDs.contains($0.hostId) }
        persistLibrarySources()
        rebuildMergedLibrary()
    }

    // MARK: - GFN Library Sync & Pinning

    func ingestGFNLibraryEntries(_ entries: [GFNCatalogEntry], allowPreviouslyRemoved: Bool = false) {
        guard !entries.isEmpty else { return }
        var updated = rawGFNGames
        var didChange = false

        for entry in entries {
            let normalized = TitleNormalizer.normalize(entry.title)
            if allowPreviouslyRemoved {
                removedGFNKeys.remove(entry.id)
                removedGFNKeys.remove(normalized)
                persistRemovedGFNKeys()
            } else if removedGFNKeys.contains(entry.id) || removedGFNKeys.contains(normalized) {
                continue
            }

            let raw = RawGFNGame(
                gameId: entry.id,
                title: entry.title,
                storefronts: entry.storefronts,
                steamAppId: entry.steamAppId
            )
            if let idx = updated.firstIndex(where: { $0.gameId == raw.gameId || TitleNormalizer.normalize($0.title) == normalized }) {
                if updated[idx] != raw {
                    updated[idx] = raw
                    didChange = true
                }
            } else {
                updated.append(raw)
                didChange = true
            }
        }

        if didChange {
            let priorUnifiedIDs = Set(games.map(\.id))
            rawGFNGames = updated
            persistLibrarySources()
            rebuildMergedLibrary()
            let newlyAddedUnifiedIDs = Set(games.map(\.id)).subtracting(priorUnifiedIDs)
            Task {
                if !newlyAddedUnifiedIDs.isEmpty {
                    await enrichGames(withIDs: newlyAddedUnifiedIDs, forceRefresh: true)
                } else {
                    await enrichLibrary(forceRefresh: false)
                }
            }
        }
    }

    func pinGFNCatalogEntry(_ entry: GFNCatalogEntry) {
        ingestGFNLibraryEntries([entry], allowPreviouslyRemoved: true)
        showTemporaryBanner("Pinned \(entry.title) to Library")
    }

    func removeGFNGame(id: String, title: String) {
        let normalized = TitleNormalizer.normalize(title)
        removedGFNKeys.insert(id)
        if !normalized.isEmpty {
            removedGFNKeys.insert(normalized)
        }
        persistRemovedGFNKeys()

        let hadRawMatch = rawGFNGames.contains {
            $0.gameId == id || TitleNormalizer.normalize($0.title) == normalized
        }
        rawGFNGames.removeAll {
            $0.gameId == id || TitleNormalizer.normalize($0.title) == normalized
        }
        persistLibrarySources()

        if !rawGFNGames.isEmpty || !rawMoonlightGames.isEmpty || !rawCellWarpGames.isEmpty || hadRawMatch {
            games = UnifiedLibraryMerger.merge(
                gfnGames: rawGFNGames,
                moonlightGames: rawMoonlightGames,
                cellwarpGames: rawCellWarpGames,
                existingGames: games
            )
        } else {
            // Still in demo catalog mode: strip the GFN target from the matching game
            games = games.compactMap { game in
                let matches = TitleNormalizer.normalize(game.title) == normalized || {
                    if case let .geforceNow(gid, _) = game.geforceNowTarget { return gid == id }
                    return false
                }()
                guard matches else { return game }
                var copy = game
                copy.targets.removeAll {
                    if case .geforceNow = $0 { return true }
                    return false
                }
                return copy.targets.isEmpty ? nil : copy
            }
        }

        focusedIndex = min(focusedIndex, max(0, filteredGames.count - 1))
        if case let .gameDetail(currentID) = activeScreen, game(withID: currentID) == nil {
            activeScreen = .home
        }
        syncEngineConfigToFocusedGame()
        showTemporaryBanner("Removed \(title) from GFN")
    }

    func hasGFNGame(id: String, title: String) -> Bool {
        let key = TitleNormalizer.normalize(title)
        if !rawGFNGames.isEmpty || !rawMoonlightGames.isEmpty || !rawCellWarpGames.isEmpty {
            return rawGFNGames.contains { $0.gameId == id || TitleNormalizer.normalize($0.title) == key }
        }
        return games.contains {
            guard $0.hasGeForceNow else { return false }
            if case let .geforceNow(gid, _) = $0.geforceNowTarget, gid == id { return true }
            return TitleNormalizer.normalize($0.title) == key
        }
    }

    private func persistRemovedGFNKeys() {
        UserDefaults.standard.set(Array(removedGFNKeys), forKey: "plyx.gfn.removedKeys")
    }

    // MARK: - Metadata & SteamGridDB Enrichment

    /// Refreshes metadata and artwork specifically for newly added game IDs (without stalling the whole library).
    func enrichGames(withIDs targetIDs: Set<String>, forceRefresh: Bool = true) async {
        guard !targetIDs.isEmpty else { return }
        let key = steamGridDBAPIKey
        let targets = games.filter { targetIDs.contains($0.id) }
        var artworkURLsToPrefetch: [URL] = []

        for game in targets {
            let enriched = await metadataEnricher.enrich(
                game,
                steamGridDBAPIKey: key,
                forceRefresh: forceRefresh
            )
            if let idx = games.firstIndex(where: { $0.id == enriched.id }) {
                games[idx] = enriched
            }
            if let grid = enriched.artwork.gridURL { artworkURLsToPrefetch.append(grid) }
            if let hero = enriched.artwork.heroURL { artworkURLsToPrefetch.append(hero) }
            if let logo = enriched.artwork.logoURL { artworkURLsToPrefetch.append(logo) }
            artworkURLsToPrefetch.append(contentsOf: enriched.metadata.screenshotURLs.prefix(3))
        }
        ArtworkImageCache.shared.prefetch(artworkURLsToPrefetch)
    }

    func enrichLibrary(forceRefresh: Bool = false) async {
        guard !isEnrichingLibrary else { return }
        isEnrichingLibrary = true
        defer { isEnrichingLibrary = false }

        if forceRefresh {
            ArtworkImageCache.shared.clearAll()
        }

        let key = steamGridDBAPIKey
        let snapshot = games
        var artworkURLsToPrefetch: [URL] = []
        for game in snapshot {
            let enriched = await metadataEnricher.enrich(
                game,
                steamGridDBAPIKey: key,
                forceRefresh: forceRefresh
            )
            if let idx = games.firstIndex(where: { $0.id == enriched.id }) {
                games[idx] = enriched
            }
            if let grid = enriched.artwork.gridURL { artworkURLsToPrefetch.append(grid) }
            if let hero = enriched.artwork.heroURL { artworkURLsToPrefetch.append(hero) }
            if let logo = enriched.artwork.logoURL { artworkURLsToPrefetch.append(logo) }
            artworkURLsToPrefetch.append(contentsOf: enriched.metadata.screenshotURLs.prefix(3))
        }
        ArtworkImageCache.shared.prefetch(artworkURLsToPrefetch)
    }

    // MARK: - Launching

    func launchGeForceNow(game: UnifiedGame) {
        guard case let .geforceNow(gfnGameID, _) = game.geforceNowTarget else { return }
        markLastPlayed(gameID: game.id)
        activeScreen = .gfnStream(gameID: game.id, gfnGameID: gfnGameID)
    }

    func launchMoonlight(game: UnifiedGame) {
        guard case let .moonlight(hostID, _, appID) = game.moonlightTarget else { return }
        guard moonlightHost(withID: hostID) != nil else {
            showTemporaryBanner("Pair your Sunshine/Apollo PC in Settings to stream \(game.title)")
            showSettingsSheet = true
            return
        }
        markLastPlayed(gameID: game.id)
        activeScreen = .moonlightStream(gameID: game.id, hostID: hostID, appID: appID)
    }

    // MARK: - CellWarp games left running ("Leave")

    /// A CellWarp game the user left (not ended): the host keeps it running
    /// until `until` (nil = until it's ended). Not persisted; a later Play
    /// resumes it anyway, this only drives the "Resume" label.
    struct CellWarpLingeringSession: Equatable {
        var hostID: String
        var until: Date?
    }

    /// Keyed by game ID. A host runs one session, so at most one entry per host.
    var cellwarpLingering: [String: CellWarpLingeringSession] = [:]

    func markCellWarpLeft(gameID: String, hostID: String, lingerSecs: UInt32) {
        clearCellWarpLingering(hostID: hostID)
        guard lingerSecs > 0 else { return }
        let until: Date? = lingerSecs == UInt32.max ? nil : Date().addingTimeInterval(TimeInterval(lingerSecs))
        cellwarpLingering[gameID] = CellWarpLingeringSession(hostID: hostID, until: until)
    }

    func clearCellWarpLingering(hostID: String) {
        cellwarpLingering = cellwarpLingering.filter { $0.value.hostID != hostID }
    }

    /// The lingering session for `gameID` if it hasn't expired at `now`.
    func cellwarpLingering(forGameID gameID: String, at now: Date = Date()) -> CellWarpLingeringSession? {
        guard let entry = cellwarpLingering[gameID] else { return nil }
        if let until = entry.until, until <= now { return nil }
        return entry
    }

    func launchCellWarp(game: UnifiedGame, address: String? = nil) {
        guard case let .cellwarp(hostID, _, appID) = game.cellwarpTarget else { return }
        guard cellwarpHost(withID: hostID) != nil else {
            showTemporaryBanner("Pair your CellWarp PC in Settings to stream \(game.title)")
            showSettingsSheet = true
            return
        }
        markLastPlayed(gameID: game.id)
        activeScreen = .cellwarpStream(gameID: game.id, hostID: hostID, appID: appID, address: address)
    }

    /// Tells Sunshine/Apollo via HTTPS `/cancel` to terminate the active stream session and quit the running app.
    func terminateMoonlightSession(host: MoonlightHost) {
        Task { [moonlightHTTPClient] in
            try? await moonlightHTTPClient.cancelSession(host: host)
        }
    }

    func showTemporaryBanner(_ text: String) {
        statusBanner = text
        Task {
            try? await Task.sleep(for: .seconds(3.0))
            if self.statusBanner == text {
                self.statusBanner = nil
            }
        }
    }

    private func markLastPlayed(gameID: String) {
        if let idx = games.firstIndex(where: { $0.id == gameID }) {
            games[idx].lastPlayedAt = Date()
        }
    }

    // MARK: - Profiles

    func resolvedProfile(forGameID gameID: String?) -> InputProfile {
        _ = profileRevision
        guard let gameID else { return profileStore.standard }
        return profileStore.resolvedProfile(forGameID: gameID)
    }

    var standardProfile: InputProfile {
        _ = profileRevision
        return profileStore.standard
    }

    var sharedProfiles: [InputProfile] {
        _ = profileRevision
        return profileStore.customProfiles
    }

    /// Every profile a game can link to: Standard first, then shared profiles.
    var profileLibrary: [InputProfile] {
        _ = profileRevision
        return profileStore.library
    }

    func assignment(forGameID gameID: String) -> GameProfileAssignment? {
        _ = profileRevision
        return profileStore.assignment(forGameID: gameID)
    }

    /// Games that have their own profile or link to a shared one, sorted by title.
    var gamesWithCustomControls: [(game: UnifiedGame, assignment: GameProfileAssignment)] {
        _ = profileRevision
        return games.compactMap { game in
            profileStore.assignment(forGameID: game.id).map { (game, $0) }
        }
        .sorted { $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending }
    }

    /// The editor target for whatever profile this game uses right now.
    func editTarget(forGameID gameID: String) -> ProfileEditTarget {
        switch assignment(forGameID: gameID) {
        case .own: return .game(gameID)
        case .linked(let id): return id == InputProfile.standardID ? .standard : .shared(id)
        case nil: return .standard
        }
    }

    func profile(for target: ProfileEditTarget) -> InputProfile {
        _ = profileRevision
        switch target {
        case .standard: return profileStore.standard
        case .shared(let id): return profileStore.profile(withID: id) ?? profileStore.standard
        case .game(let gameID): return profileStore.resolvedProfile(forGameID: gameID)
        }
    }

    /// Display name for a profile; a game's own profile is shown by the game's title.
    func displayName(for target: ProfileEditTarget) -> String {
        switch target {
        case .game(let gameID): return game(withID: gameID)?.title ?? profile(for: target).name
        default: return profile(for: target).name
        }
    }

    /// Number of library games that will feel an edit to this target.
    func usageCount(for target: ProfileEditTarget) -> Int {
        _ = profileRevision
        switch target {
        case .game: return 1
        case .standard:
            return profileStore.gameIDs(usingSharedProfile: InputProfile.standardID, among: games.map(\.id)).count
        case .shared(let id):
            return profileStore.gameIDs(usingSharedProfile: id, among: games.map(\.id)).count
        }
    }

    func saveConfig(_ config: InputEngineConfig, to target: ProfileEditTarget) {
        var profile = self.profile(for: target)
        guard profile.config != config else { return }
        profile.config = config
        profile.updatedAt = Date()
        switch target {
        case .standard: try? profileStore.saveStandard(profile)
        case .shared: try? profileStore.saveCustomProfile(profile)
        case .game(let gameID): try? profileStore.assign(.own(profile), toGameID: gameID)
        }
        profileRevision += 1
        inputManager.engineConfig = config
    }

    /// Saves edits made from inside a stream to whatever profile the game is using.
    func updateConfig(_ config: InputEngineConfig, forGameID gameID: String?) {
        let target = gameID.map { editTarget(forGameID: $0) } ?? .standard
        saveConfig(config, to: target)
    }

    func renameProfile(_ target: ProfileEditTarget, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, case .shared = target else { return }
        var profile = self.profile(for: target)
        profile.name = trimmed
        try? profileStore.saveCustomProfile(profile)
        profileRevision += 1
    }

    /// Gives a game its own copy of whatever it currently uses, and returns the editor target.
    @discardableResult
    func customizeForGame(_ gameID: String) -> ProfileEditTarget {
        if case .own = assignment(forGameID: gameID) { return .game(gameID) }
        var copy = resolvedProfile(forGameID: gameID)
        copy.name = game(withID: gameID)?.title ?? copy.name
        copy.summary = ""
        try? profileStore.assign(.own(copy), toGameID: gameID)
        profileRevision += 1
        return .game(gameID)
    }

    /// `nil` or Standard → back to the default.
    func assignProfile(_ profileID: String?, toGameID gameID: String) {
        let assignment = profileID.map { GameProfileAssignment.linked(profileID: $0) }
        try? profileStore.assign(assignment, toGameID: gameID)
        profileRevision += 1
        syncEngineConfigToFocusedGame()
    }

    /// Creates a shared profile from a config and returns its target.
    @discardableResult
    func createSharedProfile(named name: String, config: InputEngineConfig = .standard) -> ProfileEditTarget {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = InputProfile(name: trimmed.isEmpty ? "New Profile" : trimmed, config: config)
        try? profileStore.saveCustomProfile(profile)
        profileRevision += 1
        return .shared(profile.id)
    }

    /// Standard → stock. Shared or game profile → plain controller (keeps its name).
    func resetProfile(_ target: ProfileEditTarget) {
        switch target {
        case .standard:
            try? profileStore.resetStandard()
            profileRevision += 1
            inputManager.engineConfig = profileStore.standard.config
        case .shared, .game:
            saveConfig(.standard, to: target)
        }
    }

    /// Deletes a shared profile (its games fall back to Standard) or removes a game's own profile.
    func deleteProfile(_ target: ProfileEditTarget) {
        switch target {
        case .standard: return
        case .shared(let id): try? profileStore.deleteCustomProfile(id: id)
        case .game(let gameID): try? profileStore.assign(nil, toGameID: gameID)
        }
        profileRevision += 1
        syncEngineConfigToFocusedGame()
    }

    func importProfile(from data: Data) -> ProfileEditTarget? {
        guard let profile = try? profileStore.importJSON(data) else { return nil }
        try? profileStore.saveCustomProfile(profile)
        profileRevision += 1
        return .shared(profile.id)
    }

    func syncEngineConfigToFocusedGame() {
        let profile = resolvedProfile(forGameID: focusedGame?.id)
        inputManager.engineConfig = profile.config
    }

    // MARK: - Navigation

    func moveFocus(by delta: Int) {
        let count = filteredGames.count
        guard count > 0 else { return }
        focusedIndex = (focusedIndex + delta + count) % count
        syncEngineConfigToFocusedGame()
    }

    func cycleFilter(by delta: Int) {
        let all = LibrarySourceFilter.allCases
        guard let idx = all.firstIndex(of: selectedFilter) else { return }
        selectedFilter = all[(idx + delta + all.count) % all.count]
        focusedIndex = 0
        syncEngineConfigToFocusedGame()
    }

    func openFocusedGame() {
        guard let game = focusedGame else { return }
        activeScreen = .gameDetail(game.id)
    }

    /// Opens the editor on the profile this game uses (or Standard with no game).
    func openConfigurator(forGameID gameID: String?) {
        let target = gameID.map { editTarget(forGameID: $0) } ?? .standard
        openConfigurator(target, origin: gameID.map { .game($0) } ?? .home)
    }

    func openConfigurator(_ target: ProfileEditTarget, origin: ConfiguratorOrigin) {
        showSettingsSheet = false
        inputManager.engineConfig = profile(for: target).config
        activeScreen = .configurator(target, origin: origin)
    }

    func closeConfigurator(origin: ConfiguratorOrigin) {
        switch origin {
        case .home:
            activeScreen = .home
        case .game(let gameID):
            activeScreen = .gameDetail(gameID)
        case .settings:
            activeScreen = .home
            settingsInitialCategory = .controls
            showSettingsSheet = true
        }
        syncEngineConfigToFocusedGame()
    }

    private func bindControllerNavigation() {
        inputManager.onNavEvent = { [weak self] event in
            guard let self else { return }
            // Fallback only if no active view/sheet consumed the event via `.onControllerNav`
            guard !self.showSettingsSheet, !self.showGFNSignInSheet, !self.showGFNCatalogSheet else { return }
            switch self.activeScreen {
            case .home:
                switch event {
                case .left: self.moveFocus(by: -1)
                case .right: self.moveFocus(by: 1)
                case .filterPrev: self.cycleFilter(by: -1)
                case .filterNext: self.cycleFilter(by: 1)
                case .confirm: self.openFocusedGame()
                case .secondaryAction: self.openConfigurator(forGameID: self.focusedGame?.id)
                case .menu: self.showSettingsSheet = true
                default: break
                }
            case .gameDetail(let id):
                if event == .back {
                    self.activeScreen = .home
                } else if event == .secondaryAction {
                    self.openConfigurator(forGameID: id)
                }
            case .configurator(_, let origin):
                if event == .back {
                    self.closeConfigurator(origin: origin)
                }
            case .gfnStream, .moonlightStream, .cellwarpStream, .onboarding:
                break
            }
        }
    }

    // MARK: - Persistence Helpers

    private var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Plyx", isDirectory: true)
    }

    private var librarySourcesURL: URL {
        appSupportDirectory.appendingPathComponent("library_sources.json", isDirectory: false)
    }

    private var cellwarpHostsURL: URL {
        appSupportDirectory.appendingPathComponent("cellwarp_hosts.json", isDirectory: false)
    }

    private var moonlightHostsURL: URL {
        appSupportDirectory.appendingPathComponent("moonlight_hosts.json", isDirectory: false)
    }

    private struct PersistedSources: Codable {
        var gfn: [RawGFNGame]
        var moonlight: [RawMoonlightGame]
        var cellwarp: [RawCellWarpGame]?
    }

    private func persistLibrarySources() {
        let payload = PersistedSources(gfn: rawGFNGames, moonlight: rawMoonlightGames, cellwarp: rawCellWarpGames)
        do {
            try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: librarySourcesURL, options: .atomic)
        } catch {}
    }

    private func loadPersistedLibrarySources() {
        guard let data = try? Data(contentsOf: librarySourcesURL),
              let decoded = try? JSONDecoder().decode(PersistedSources.self, from: data) else {
            return
        }
        rawGFNGames = decoded.gfn
        rawMoonlightGames = decoded.moonlight
        rawCellWarpGames = decoded.cellwarp ?? []
    }

    private func persistCellWarpHosts() {
        do {
            try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(pairedCellWarpHosts)
            try data.write(to: cellwarpHostsURL, options: .atomic)
        } catch {}
    }

    private func loadPersistedCellWarpHosts() {
        guard let data = try? Data(contentsOf: cellwarpHostsURL),
              let decoded = try? JSONDecoder().decode([CellWarpHost].self, from: data) else {
            return
        }
        pairedCellWarpHosts = decoded
    }

    private func persistMoonlightHosts() {
        do {
            try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(pairedMoonlightHosts)
            try data.write(to: moonlightHostsURL, options: .atomic)
        } catch {}
    }

    private func loadPersistedMoonlightHosts() {
        guard let data = try? Data(contentsOf: moonlightHostsURL),
              let decoded = try? JSONDecoder().decode([MoonlightHost].self, from: data) else {
            return
        }
        pairedMoonlightHosts = decoded
    }

    private func persistMoonlightSettings() {
        if let data = try? JSONEncoder().encode(moonlightSettings) {
            UserDefaults.standard.set(data, forKey: "plyx.moonlight.settings")
        }
    }

    private func rebuildMergedLibrary() {
        let merged = UnifiedLibraryMerger.merge(
            gfnGames: rawGFNGames,
            moonlightGames: rawMoonlightGames,
            cellwarpGames: rawCellWarpGames,
            existingGames: games
        )
        if !merged.isEmpty {
            games = merged
            focusedIndex = min(focusedIndex, max(0, filteredGames.count - 1))
        }
    }
}
