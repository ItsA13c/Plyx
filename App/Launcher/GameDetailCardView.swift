import SwiftUI
import PlyxCellWarp
import PlyxMetadata
import PlyxProfiles

private enum DetailDockAction: Hashable {
    case play
    case controls
    case info
}

/// A place this game can be streamed from.
private enum PlaySource: String, Hashable {
    case gfn
    case moonlight
    case cellwarp
}

/// One row of the Controls menu on the game page.
private enum ControlsMenuItem: Hashable {
    case editCurrent
    case customize
    case use(profileID: String)
}

/// Unobstructed hero-first Game View inspired by Clean Gameview:
/// matte dark-gray canvas, full-bleed hero artwork, soft circular back button,
/// floating logo/title lockup, and a sleek floating rounded bottom dock with full gamepad navigation.
struct GameDetailCardView: View {
    @Bindable var store: AppStore
    let game: UnifiedGame

    @State private var showInfoDrawer: Bool = false
    @State private var focusedDockIndex: Int = 0
    @State private var isBackFocused: Bool = false
    @State private var selectedSource: PlaySource?
    @State private var showControlsMenu: Bool = false
    @State private var controlsMenuIndex: Int = 0
    /// CellWarp host whose address picker is showing (Play on a multi-address host).
    @State private var addressPickerHost: CellWarpHost?

    private var dockActions: [DetailDockAction] {
        sources.isEmpty ? [.controls, .info] : [.play, .controls, .info]
    }

    private var sources: [PlaySource] {
        var list: [PlaySource] = []
        if game.hasGeForceNow { list.append(.gfn) }
        if case .moonlight = game.moonlightTarget { list.append(.moonlight) }
        if case .cellwarp = game.cellwarpTarget { list.append(.cellwarp) }
        return list
    }

    private var lastSourceKey: String { "plyx.lastPlaySource.\(game.id)" }

    private var currentSource: PlaySource? {
        if let selectedSource, sources.contains(selectedSource) { return selectedSource }
        if let saved = UserDefaults.standard.string(forKey: lastSourceKey).flatMap(PlaySource.init(rawValue:)),
           sources.contains(saved) {
            return saved
        }
        return sources.first
    }

    private var focusedAction: DetailDockAction? {
        guard !isBackFocused, !dockActions.isEmpty else { return nil }
        return dockActions[min(focusedDockIndex, dockActions.count - 1)]
    }

    private var showFocusRing: Bool {
        store.inputManager.isControllerNavigating
    }

    private var isDetailNavActive: Bool {
        !store.showSettingsSheet && !store.showGFNSignInSheet && !store.showGFNCatalogSheet && !showControlsMenu
            && addressPickerHost == nil
    }

    var body: some View {
        let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)

        ZStack {
            // 1. Full-bleed hero art on flat matte charcoal (zero gradient filler when art is absent)
            HeroBackdropView(game: game)
                .ignoresSafeArea()

            if game.artwork.heroURL != nil {
                VStack(spacing: 0) {
                    Spacer()
                    LinearGradient(
                        colors: [
                            .clear,
                            Color.deckBlack.opacity(0.55),
                            Color.deckBlack.opacity(0.92)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 190)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            // 2. Main Foreground Layer
            VStack(spacing: 0) {
                // Soft circular top-left back button
                HStack {
                    Button {
                        goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isBackFocused ? store.accentColor : Color.matteInk)
                            .frame(width: 38, height: 38)
                            .background(
                                isBackFocused ? Color.deckElevated : Color.deckSurface.opacity(0.88),
                                in: Circle()
                            )
                            .controllerCircleFocusRing(isBackFocused && showFocusRing, accent: store.accentColor)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to Home")

                    Spacer()
                }
                .padding(.leading, margins.leading)
                .padding(.trailing, margins.trailing)
                .padding(.top, 14)

                Spacer()

                // Floating Transparent Logo or clean title lockup above dock
                if !showInfoDrawer {
                    HStack {
                        FloatingHeroLogoView(game: game)
                        Spacer()
                    }
                    .padding(.leading, margins.leading)
                    .padding(.trailing, margins.trailing)
                    .padding(.bottom, 16)
                    .transition(.opacity)
                }

                // Expandable On-Demand Info & Screenshots Drawer
                if showInfoDrawer {
                    infoDrawer(margins: margins)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // Floating Soft-Rounded Matte Dark-Gray Bottom Dock
                if showControlsMenu {
                    HStack {
                        Spacer()
                        controlsMenu
                    }
                    .padding(.trailing, margins.trailing)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomDock
                    .padding(.leading, margins.leading)
                    .padding(.trailing, margins.trailing)
                    .padding(.bottom, max(14, margins.bottom + 4))
            }
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])

            if let host = addressPickerHost {
                CellWarpAddressPicker(
                    store: store,
                    host: host,
                    onConnect: { address in
                        addressPickerHost = nil
                        store.launchCellWarp(game: game, address: address)
                    },
                    onCancel: {
                        withAnimation(.easeOut(duration: 0.18)) { addressPickerHost = nil }
                    }
                )
                .transition(.opacity)
            }
        }
        .onControllerNav(store.inputManager, isActive: isDetailNavActive) { event in
            handleNav(event)
        }
        .onControllerNav(store.inputManager, isActive: showControlsMenu) { event in
            handleControlsMenuNav(event)
        }
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        let count = dockActions.count
        switch event {
        case .left:
            isBackFocused = false
            if count > 0 {
                focusedDockIndex = (focusedDockIndex - 1 + count) % count
            }
            return true
        case .right:
            isBackFocused = false
            if count > 0 {
                focusedDockIndex = (focusedDockIndex + 1) % count
            }
            return true
        case .up:
            isBackFocused = true
            return true
        case .down:
            isBackFocused = false
            return true
        case .confirm:
            if isBackFocused {
                goBack()
            } else if let action = focusedAction {
                triggerAction(action)
            }
            return true
        case .back:
            goBack()
            return true
        case .secondaryAction:
            openControlsMenu()
            return true
        case .tertiaryAction:
            withAnimation(.easeOut(duration: 0.2)) {
                showInfoDrawer.toggle()
            }
            return true
        case .menu:
            store.showSettingsSheet = true
            return true
        case .filterPrev, .filterNext:
            cycleSource(by: event == .filterNext ? 1 : -1)
            return true
        }
    }

    private func cycleSource(by delta: Int) {
        let all = sources
        guard all.count > 1, let current = currentSource, let idx = all.firstIndex(of: current) else { return }
        selectedSource = all[(idx + delta + all.count) % all.count]
    }

    private func play() {
        guard let source = currentSource else { return }
        UserDefaults.standard.set(source.rawValue, forKey: lastSourceKey)
        switch source {
        case .gfn: store.launchGeForceNow(game: game)
        case .moonlight: store.launchMoonlight(game: game)
        case .cellwarp:
            if case let .cellwarp(hostID, _, _) = game.cellwarpTarget,
               let host = store.cellwarpHost(withID: hostID),
               host.addresses.count > 1,
               store.cellwarpSettings.chooseAddressOnPlay {
                withAnimation(.easeOut(duration: 0.18)) { addressPickerHost = host }
            } else {
                store.launchCellWarp(game: game)
            }
        }
    }

    private func goBack() {
        if showInfoDrawer {
            withAnimation(.easeOut(duration: 0.2)) {
                showInfoDrawer = false
            }
        } else {
            store.activeScreen = .home
        }
    }

    private func triggerAction(_ action: DetailDockAction) {
        switch action {
        case .play:
            play()
        case .controls:
            openControlsMenu()
        case .info:
            withAnimation(.easeOut(duration: 0.2)) {
                showInfoDrawer.toggle()
            }
        }
    }

    // MARK: - Dock

    private var bottomDock: some View {
        HStack(spacing: 12) {
            if let source = currentSource {
                playButton(source)
                if sources.count > 1 {
                    sourceSwitcher(selected: source)
                }
            }

            Spacer(minLength: 8)

            controlsButton

            let infoFocused = showFocusRing && focusedAction == .info
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    showInfoDrawer.toggle()
                }
            } label: {
                Image(systemName: showInfoDrawer ? "xmark" : "info.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(showInfoDrawer ? store.accentColor : Color.matteInk.opacity(0.88))
                    .frame(width: 44, height: 44)
                    .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .controllerFocusRing(infoFocused, accent: store.accentColor, cornerRadius: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showInfoDrawer ? "Hide Game Info" : "Show Game Info")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.deckSurface.opacity(0.95), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// "CellWarp · running · 4:32 left" (no countdown when the host keeps it until ended).
    private func resumeSubtitle(_ entry: AppStore.CellWarpLingeringSession, now: Date) -> String {
        guard let until = entry.until else { return "CellWarp · running" }
        let secs = max(0, Int(until.timeIntervalSince(now).rounded(.up)))
        return String(format: "CellWarp · running · %d:%02d left", secs / 60, secs % 60)
    }

    private func sourceName(_ source: PlaySource) -> String {
        switch source {
        case .gfn: return "GeForce NOW"
        case .moonlight:
            if case let .moonlight(_, hostName, _) = game.moonlightTarget { return hostName }
            return "Moonlight"
        case .cellwarp:
            if case let .cellwarp(_, hostName, _) = game.cellwarpTarget { return "CellWarp · \(hostName)" }
            return "CellWarp"
        }
    }

    private func sourceChipName(_ source: PlaySource) -> String {
        switch source {
        case .gfn: return "GFN"
        case .moonlight:
            if case let .moonlight(_, hostName, _) = game.moonlightTarget { return hostName }
            return "Moonlight"
        case .cellwarp: return "CellWarp"
        }
    }

    private func sourceIcon(_ source: PlaySource) -> String {
        switch source {
        case .gfn: return "cloud.fill"
        case .moonlight: return "moon.fill"
        case .cellwarp: return "antenna.radiowaves.left.and.right"
        }
    }

    private func sourceColors(_ source: PlaySource) -> (background: Color, foreground: Color) {
        switch source {
        case .gfn: return (Color.gfnGreen, Color(hex: "#121510"))
        case .moonlight: return (store.accentColor, store.accentColorChoice.onAccentForeground)
        case .cellwarp: return (Color.cellwarpTeal, Color(hex: "#0B1A1D"))
        }
    }

    private func playButton(_ source: PlaySource) -> some View {
        let isFocused = showFocusRing && focusedAction == .play
        let colors = sourceColors(source)
        return Button {
            play()
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let lingering = source == .cellwarp ? store.cellwarpLingering(forGameID: game.id, at: context.date) : nil
                HStack(spacing: 10) {
                    Image(systemName: lingering == nil ? "play.fill" : "arrow.uturn.forward")
                        .font(.system(size: 14, weight: .bold))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(lingering == nil ? "Play" : "Resume")
                            .font(ConsoleType.display(16, weight: .bold))
                        Text(lingering.map { resumeSubtitle($0, now: context.date) } ?? sourceName(source))
                            .font(.system(size: 10, weight: .semibold))
                            .opacity(0.78)
                            .lineLimit(1)
                    }
                }
            }
            .foregroundStyle(colors.foreground)
            .padding(.horizontal, 18)
            .frame(minWidth: 132, alignment: .leading)
            .frame(height: 46)
            .background(colors.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isFocused ? Color.white : Color.clear, lineWidth: isFocused ? 2.5 : 0)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(store.cellwarpLingering(forGameID: game.id) != nil && source == .cellwarp
            ? "Resume on \(sourceName(source))"
            : "Play on \(sourceName(source))")
    }

    private func sourceSwitcher(selected: PlaySource) -> some View {
        HStack(spacing: 2) {
            if showFocusRing {
                Text("LB")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.matteMuted)
                    .padding(.leading, 6)
            }
            ForEach(sources, id: \.self) { source in
                let isSelected = source == selected
                Button {
                    selectedSource = source
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: sourceIcon(source))
                            .font(.system(size: 10, weight: .semibold))
                        Text(sourceChipName(source))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.matteInk : Color.matteMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: 120)
                    .background(isSelected ? Color.deckElevated : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play from \(sourceName(source))")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if showFocusRing {
                Text("RB")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.matteMuted)
                    .padding(.trailing, 6)
            }
        }
        .padding(3)
        .background(Color.deckBlack.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Controls

    private var controlsTarget: ProfileEditTarget { store.editTarget(forGameID: game.id) }

    private var controlsButton: some View {
        let focused = showFocusRing && focusedAction == .controls
        let target = controlsTarget
        let isDefault = target == .standard
        return Button {
            if showControlsMenu { closeControlsMenu() } else { openControlsMenu() }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(store.inputManager.isControllerConnected ? store.accentColor : Color.matteInk.opacity(0.88))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Controls")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.matteMuted)
                    Text(store.displayName(for: target))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.matteInk)
                        .lineLimit(1)
                        .frame(maxWidth: 150, alignment: .leading)
                }
                if !isDefault {
                    Circle().fill(store.accentColor).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .fixedSize(horizontal: true, vertical: false)
            .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(showControlsMenu ? store.accentColor.opacity(0.6) : Color.clear, lineWidth: 1.5)
            )
            .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 12)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Controls: \(store.displayName(for: target))")
    }

    private var controlsMenuItems: [ControlsMenuItem] {
        var items: [ControlsMenuItem] = [.editCurrent]
        if case .game = controlsTarget {} else { items.append(.customize) }
        items += store.profileLibrary.map { .use(profileID: $0.id) }
        return items
    }

    private func openControlsMenu() {
        controlsMenuIndex = 0
        withAnimation(.easeOut(duration: 0.18)) { showControlsMenu = true }
    }

    private func closeControlsMenu() {
        withAnimation(.easeOut(duration: 0.18)) { showControlsMenu = false }
    }

    private func handleControlsMenuNav(_ event: ControllerNavEvent) -> Bool {
        let items = controlsMenuItems
        switch event {
        case .up:
            controlsMenuIndex = max(0, controlsMenuIndex - 1)
        case .down:
            controlsMenuIndex = min(items.count - 1, controlsMenuIndex + 1)
        case .confirm:
            if items.indices.contains(controlsMenuIndex) { select(items[controlsMenuIndex]) }
        case .back, .secondaryAction, .menu:
            closeControlsMenu()
        default:
            break
        }
        return true
    }

    private func select(_ item: ControlsMenuItem) {
        switch item {
        case .editCurrent:
            showControlsMenu = false
            store.openConfigurator(controlsTarget, origin: .game(game.id))
        case .customize:
            showControlsMenu = false
            let target = store.customizeForGame(game.id)
            store.openConfigurator(target, origin: .game(game.id))
        case .use(let profileID):
            let name = store.profileLibrary.first { $0.id == profileID }?.name ?? "profile"
            store.assignProfile(profileID == InputProfile.standardID ? nil : profileID, toGameID: game.id)
            store.showTemporaryBanner("\(game.title) uses \(name)")
            closeControlsMenu()
        }
    }

    private func isCurrent(_ profileID: String) -> Bool {
        switch store.assignment(forGameID: game.id) {
        case nil: return profileID == InputProfile.standardID
        case .linked(let id): return id == profileID
        case .own: return false
        }
    }

    private var controlsMenu: some View {
        let items = controlsMenuItems
        let target = controlsTarget
        let usage = store.usageCount(for: target)
        let hasOwn: Bool = { if case .game = target { return true }; return false }()

        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element) { idx, item in
                let focused = showFocusRing && controlsMenuIndex == idx
                if idx == (hasOwn ? 1 : 2) {
                    Text("USE FOR THIS GAME")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.matteMuted)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                }
                Button {
                    select(item)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: menuIcon(item))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(store.accentColor)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(menuTitle(item, target: target))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.matteInk)
                                .lineLimit(1)
                            if let detail = menuDetail(item, usage: usage, hasOwn: hasOwn) {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(Color.matteMuted)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        if case .use(let id) = item, isCurrent(id) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(store.accentColor)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(focused ? Color.deckElevated : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .frame(width: 300)
        .background(Color.deckSurface.opacity(0.98), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }

    private func menuIcon(_ item: ControlsMenuItem) -> String {
        switch item {
        case .editCurrent: return "slider.horizontal.3"
        case .customize: return "square.on.square"
        case .use(let id): return id == InputProfile.standardID ? "gamecontroller" : "person.2"
        }
    }

    private func menuTitle(_ item: ControlsMenuItem, target: ProfileEditTarget) -> String {
        switch item {
        case .editCurrent:
            if case .game = target { return "Edit This Game's Profile" }
            return "Edit \(store.displayName(for: target))"
        case .customize: return "Customize for This Game Only"
        case .use(let id): return store.profileLibrary.first { $0.id == id }?.name ?? id
        }
    }

    private func menuDetail(_ item: ControlsMenuItem, usage: Int, hasOwn: Bool) -> String? {
        switch item {
        case .editCurrent:
            return hasOwn ? "Only affects \(game.title)" : "Changes apply to \(usage) game\(usage == 1 ? "" : "s")"
        case .customize:
            return "Makes a copy you can change freely"
        case .use(let id):
            if isCurrent(id) { return nil }
            return hasOwn ? "Replaces this game's own profile" : nil
        }
    }

    private func infoDrawer(margins: LandscapeMargins) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle().fill(store.accentColor).frame(width: 7, height: 7)
                        Text(game.title)
                            .font(ConsoleType.display(16, weight: .bold))
                            .foregroundStyle(Color.matteInk)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if case let .geforceNow(gfnID, _) = game.geforceNowTarget {
                            Button("Remove from GFN") {
                                showInfoDrawer = false
                                store.removeGFNGame(id: gfnID, title: game.title)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(hex: "#F06454"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.deckBlack.opacity(0.55), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                    Text(game.metadata.summary.isEmpty ? "No description cached yet." : game.metadata.summary)
                        .font(.caption)
                        .foregroundStyle(Color.matteMuted)
                        .lineLimit(4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    if game.metadata.playtimeMinutes > 0 {
                        specRow("Played", value: formattedPlaytime)
                    }
                    if let hltb = game.metadata.hltbMainHours {
                        specRow("Main Story", value: String(format: "%.1fh", hltb))
                    }
                    specRow("Developer", value: game.metadata.developer)
                    specRow("Publisher", value: game.metadata.publisher)
                    specRow("Released", value: game.metadata.releaseYear)
                    specRow("Controller", value: game.metadata.controllerSupport)
                    if !game.metadata.genres.isEmpty {
                        specRow("Genre", value: game.metadata.genres.prefix(3).joined(separator: ", "))
                    }
                }
                .frame(width: 250)
            }

            if !game.metadata.screenshotURLs.isEmpty {
                HStack(spacing: 8) {
                    ForEach(game.metadata.screenshotURLs.prefix(4), id: \.self) { url in
                        Color.deckElevated
                            .frame(maxWidth: .infinity)
                            .frame(height: 64)
                            .overlay {
                                CachedAsyncImage(url: url) { image in
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } placeholder: {
                                    EmptyView()
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .background(Color.deckSurface.opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.leading, margins.leading)
        .padding(.trailing, margins.trailing)
    }

    private func specRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.matteMuted)
                .frame(width: 68, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.matteInk)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var formattedPlaytime: String {
        let total = game.metadata.playtimeMinutes
        if total <= 0 { return "—" }
        let hrs = total / 60
        let mins = total % 60
        if hrs > 0 {
            return mins > 0 ? "\(hrs)h \(mins)m" : "\(hrs)h"
        }
        return "\(mins)m"
    }

}

// MARK: - CellWarp address picker

/// Popup shown on Play for a CellWarp PC with several addresses: a dropdown of
/// the addresses (default preselected) and Connect / Cancel. Works with a
/// controller: ↑/↓ moves, A opens the dropdown or picks, B backs out.
private struct CellWarpAddressPicker: View {
    @Bindable var store: AppStore
    let host: CellWarpHost
    let onConnect: (String) -> Void
    let onCancel: () -> Void

    private enum Focus { case dropdown, cancel, connect }

    @State private var selection: String = ""
    @State private var isDropdownOpen = false
    @State private var dropdownIndex = 0
    @State private var focus: Focus = .connect

    private var showFocusRing: Bool { store.inputManager.isControllerNavigating }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect to \(host.name)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.matteInk)
                    Text("Choose the address to use for this stream.")
                        .font(.caption2)
                        .foregroundStyle(Color.matteMuted)
                }

                dropdown

                HStack(spacing: 10) {
                    Button(action: onCancel) {
                        Text("Cancel")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.deckElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .controllerFocusRing(showFocusRing && !isDropdownOpen && focus == .cancel, accent: store.accentColor, cornerRadius: 11)
                    }
                    .buttonStyle(.plain)

                    Button { onConnect(selection) } label: {
                        Text("Connect")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color(hex: "#0B1A1D"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.cellwarpTeal, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .controllerFocusRing(showFocusRing && !isDropdownOpen && focus == .connect, accent: Color.white, cornerRadius: 11)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .frame(width: 340)
            .background(Color.deckSurface.opacity(0.98), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
        }
        .onAppear {
            selection = host.effectiveDefaultAddress
        }
        .onControllerNav(store.inputManager, isActive: true) { event in
            handleNav(event)
        }
    }

    private var dropdown: some View {
        VStack(spacing: 0) {
            Button {
                toggleDropdown()
            } label: {
                HStack(spacing: 8) {
                    addressLabel(selection)
                    Spacer()
                    Image(systemName: isDropdownOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.matteMuted)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isDropdownOpen {
                Divider().overlay(Color.white.opacity(0.06))
                VStack(spacing: 2) {
                    ForEach(Array(host.addresses.enumerated()), id: \.element) { idx, address in
                        let focused = showFocusRing && dropdownIndex == idx
                        Button {
                            pick(address)
                        } label: {
                            HStack(spacing: 8) {
                                addressLabel(address)
                                Spacer()
                                if address == selection {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(Color.cellwarpTeal)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(focused ? Color.deckElevated : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .controllerFocusRing(focused, accent: store.accentColor, cornerRadius: 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
            }
        }
        .background(Color.deckBlack.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .controllerFocusRing(showFocusRing && !isDropdownOpen && focus == .dropdown, accent: store.accentColor, cornerRadius: 12)
    }

    /// "LAN · 192.168.1.20  Default"
    private func addressLabel(_ address: String) -> some View {
        HStack(spacing: 6) {
            if let kind = CellWarpAddress.kind(of: address).label {
                Text(kind)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
            }
            Text(address)
                .font(ConsoleType.mono(12))
                .foregroundStyle(Color.matteInk.opacity(0.85))
                .lineLimit(1)
            if address == host.effectiveDefaultAddress {
                Text("Default")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.cellwarpTeal)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.cellwarpTeal.opacity(0.15), in: Capsule())
            }
        }
    }

    private func toggleDropdown() {
        withAnimation(.easeOut(duration: 0.15)) {
            if !isDropdownOpen {
                dropdownIndex = host.addresses.firstIndex(of: selection) ?? 0
            }
            isDropdownOpen.toggle()
        }
    }

    private func pick(_ address: String) {
        selection = address
        focus = .connect
        withAnimation(.easeOut(duration: 0.15)) { isDropdownOpen = false }
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        if isDropdownOpen {
            switch event {
            case .up:
                dropdownIndex = max(0, dropdownIndex - 1)
            case .down:
                dropdownIndex = min(host.addresses.count - 1, dropdownIndex + 1)
            case .confirm:
                if host.addresses.indices.contains(dropdownIndex) { pick(host.addresses[dropdownIndex]) }
            case .back:
                withAnimation(.easeOut(duration: 0.15)) { isDropdownOpen = false }
            default:
                break
            }
            return true
        }
        switch event {
        case .up:
            focus = .dropdown
        case .down:
            if focus == .dropdown { focus = .connect }
        case .left:
            if focus == .connect { focus = .cancel }
        case .right:
            if focus == .cancel { focus = .connect }
        case .confirm:
            switch focus {
            case .dropdown: toggleDropdown()
            case .cancel: onCancel()
            case .connect: onConnect(selection)
            }
        case .back, .menu:
            onCancel()
        default:
            break
        }
        return true
    }
}
