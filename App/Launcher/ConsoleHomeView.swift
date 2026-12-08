import SwiftUI
import UIKit
import PlyxMetadata

/// Calm, matte dark-gray hero launcher inspired by Art Hero:
/// unobstructed game artwork across the upper stage, a single circular Settings button,
/// and a soft-rounded 2:3 cover shelf with full gamepad navigation.
struct ConsoleHomeView: View {
    @Bindable var store: AppStore
    @State private var isSettingsFocused: Bool = false

    private var isHomeNavActive: Bool {
        store.activeScreen == .home && !store.showSettingsSheet && !store.showGFNSignInSheet && !store.showGFNCatalogSheet
    }

    var body: some View {
        let focused = store.focusedGame
        let margins = LandscapeMargins.forOrientation(store.inputManager.currentOrientation)

        GeometryReader { proxy in
            let heroHeight = max(170, proxy.size.height * 0.56)

            ZStack(alignment: .top) {
                Color.deckBlack.ignoresSafeArea()

                // 1. Hero Artwork Stage (pure flat matte gray when no hero artwork is cached)
                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        HeroBackdropView(game: focused)
                            .frame(width: proxy.size.width, height: heroHeight)
                            .clipped()
                            .animation(.easeInOut(duration: 0.3), value: focused?.id)

                        // Soft fade into matte gray canvas ONLY when a real hero image is present
                        if focused?.artwork.heroURL != nil {
                            LinearGradient(
                                colors: [
                                    .clear,
                                    Color.deckBlack.opacity(0.55),
                                    Color.deckBlack
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 84)
                            .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if focused != nil {
                            store.openFocusedGame()
                        }
                    }

                    Spacer(minLength: 0)
                }
                .ignoresSafeArea()

                // 2. Single soft circular Settings button in the top-right corner
                HStack {
                    Spacer()
                    Button {
                        isSettingsFocused = false
                        store.showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isSettingsFocused ? store.accentColor : Color.matteInk.opacity(0.9))
                            .frame(width: 38, height: 38)
                            .background(
                                isSettingsFocused ? Color.deckElevated : Color.deckSurface.opacity(0.88),
                                in: Circle()
                            )
                            .controllerCircleFocusRing(isSettingsFocused, accent: store.accentColor)
                            .scaleEffect(isSettingsFocused ? 1.08 : 1.0)
                            .animation(.easeOut(duration: 0.14), value: isSettingsFocused)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings")
                }
                .padding(.trailing, margins.trailing)
                .padding(.top, 14)

                // 3. Lower Matte Deck: Focused Title + Soft 2:3 Cover Strip
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)

                    if let focused {
                        focusedTitleStrip(game: focused, margins: margins)
                            .padding(.bottom, 10)
                    }

                    if store.filteredGames.isEmpty {
                        emptyLibraryShelf(margins: margins)
                            .padding(.bottom, max(18, margins.bottom + 8))
                    } else {
                        posterShelf(margins: margins)
                            .padding(.bottom, max(10, margins.bottom + 2))
                    }
                }
                .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            }
        }
        .ignoresSafeArea()
        .onControllerNav(store.inputManager, isActive: isHomeNavActive) { event in
            handleNav(event)
        }
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        switch event {
        case .up:
            isSettingsFocused = true
            return true
        case .down:
            if isSettingsFocused {
                isSettingsFocused = false
                return true
            }
            return true
        case .left:
            isSettingsFocused = false
            store.moveFocus(by: -1)
            return true
        case .right:
            isSettingsFocused = false
            store.moveFocus(by: 1)
            return true
        case .confirm:
            if isSettingsFocused || store.filteredGames.isEmpty {
                isSettingsFocused = false
                store.showSettingsSheet = true
            } else {
                store.openFocusedGame()
            }
            return true
        case .back:
            if isSettingsFocused {
                isSettingsFocused = false
                return true
            }
            return false
        case .filterPrev:
            isSettingsFocused = false
            store.cycleFilter(by: -1)
            return true
        case .filterNext:
            isSettingsFocused = false
            store.cycleFilter(by: 1)
            return true
        case .secondaryAction:
            isSettingsFocused = false
            store.openConfigurator(forGameID: store.focusedGame?.id)
            return true
        case .menu:
            isSettingsFocused = false
            store.showSettingsSheet = true
            return true
        case .tertiaryAction:
            return false
        }
    }

    private func focusedTitleStrip(game: UnifiedGame, margins: LandscapeMargins) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(store.accentColor)
                .frame(width: 7, height: 7)

            Text(game.title)
                .font(ConsoleType.display(22, weight: .bold))
                .foregroundStyle(Color.matteInk)
                .lineLimit(1)

            HStack(spacing: 5) {
                if game.hasGeForceNow {
                    Circle()
                        .fill(Color.gfnGreen)
                        .frame(width: 6, height: 6)
                }
                if game.hasMoonlight {
                    Circle()
                        .fill(Color.matteMuted)
                        .frame(width: 6, height: 6)
                }
                if game.hasCellWarp {
                    Circle()
                        .fill(Color.cellwarpTeal)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.top, 1)

            Spacer(minLength: 12)

            if store.selectedFilter != .all {
                Text(store.selectedFilter.title)
                    .font(ConsoleType.label(11, weight: .medium))
                    .foregroundStyle(Color.matteMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.deckSurface, in: Capsule())
            }
        }
        .padding(.leading, margins.leading)
        .padding(.trailing, margins.trailing)
        .contentShape(Rectangle())
        .onTapGesture {
            store.openFocusedGame()
        }
    }

    private func posterShelf(margins: LandscapeMargins) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(store.filteredGames.enumerated()), id: \.element.id) { index, game in
                        let isFocused = !isSettingsFocused && index == store.focusedIndex
                        PosterCoverCard(
                            game: game,
                            isFocused: isFocused,
                            accentColor: store.accentColor
                        )
                        .id(game.id)
                        .onTapGesture {
                            isSettingsFocused = false
                            if index == store.focusedIndex {
                                store.openFocusedGame()
                            } else {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    store.focusedIndex = index
                                }
                                store.syncEngineConfigToFocusedGame()
                            }
                        }
                    }
                }
                .padding(.leading, margins.leading)
                .padding(.trailing, margins.trailing)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            .onChange(of: store.focusedGame?.id) { _, newID in
                if let newID {
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    private func emptyLibraryShelf(margins: LandscapeMargins) -> some View {
        HStack(spacing: 14) {
            Circle()
                .fill(store.accentColor)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text("No games match this filter")
                    .font(ConsoleType.display(15, weight: .semibold))
                    .foregroundStyle(Color.matteInk)
                Text("Change your library filter or connect a source in Settings.")
                    .font(.caption)
                    .foregroundStyle(Color.matteMuted)
            }

            Spacer()

            Button("Open Settings") {
                store.showSettingsSheet = true
            }
            .font(ConsoleType.label(12, weight: .semibold))
            .foregroundStyle(Color.matteInk)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.deckElevated, in: Capsule())
            .controllerCapsuleFocusRing(store.inputManager.isControllerNavigating, accent: store.accentColor)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color.deckSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.leading, margins.leading)
        .padding(.trailing, margins.trailing)
    }
}

/// Full-bleed game hero artwork. Uses flat matte charcoal when no artwork is loaded (zero gradient filler).
struct HeroBackdropView: View {
    let game: UnifiedGame?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.deckBlack
                if let heroURL = game?.artwork.heroURL {
                    CachedAsyncImage(url: heroURL) { image in
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    } placeholder: {
                        Color.deckBlack
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }
}

struct FloatingHeroLogoView: View {
    let game: UnifiedGame

    var body: some View {
        if let logoURL = game.artwork.logoURL {
            CachedAsyncImage(url: logoURL) { image in
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 320, maxHeight: 96, alignment: .leading)
                    .shadow(color: .black.opacity(0.65), radius: 10, y: 3)
            } placeholder: {
                typographyLockup
            }
        } else {
            typographyLockup
        }
    }

    private var typographyLockup: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let subtitle = game.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(ConsoleType.label(12, weight: .medium))
                    .foregroundStyle(Color.matteMuted)
            }
            Text(game.title)
                .font(ConsoleType.display(34, weight: .bold))
                .foregroundStyle(Color.matteInk)
                .lineLimit(2)
                .frame(maxWidth: 420, alignment: .leading)
        }
    }
}

struct PosterCoverCard: View {
    let game: UnifiedGame
    let isFocused: Bool
    var accentColor: Color = .white

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Group {
                    if let gridURL = game.artwork.gridURL {
                        CachedAsyncImage(url: gridURL) { image in
                            image.resizable().aspectRatio(contentMode: .fill)
                        } placeholder: {
                            moonlightOrFallbackPoster
                        }
                    } else {
                        moonlightOrFallbackPoster
                    }
                }
                .frame(width: 94, height: 134)
                .clipped()

                // Quiet top-right source availability dots
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 4) {
                            if game.hasGeForceNow {
                                Circle()
                                    .fill(Color.gfnGreen)
                                    .frame(width: 5.5, height: 5.5)
                            }
                            if game.hasMoonlight {
                                Circle()
                                    .fill(Color.matteInk.opacity(0.75))
                                    .frame(width: 5.5, height: 5.5)
                            }
                            if game.hasCellWarp {
                                Circle()
                                    .fill(Color.cellwarpTeal)
                                    .frame(width: 5.5, height: 5.5)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color.deckBlack.opacity(0.72), in: Capsule())
                    }
                    .padding(.top, 7)
                    .padding(.trailing, 7)
                    Spacer()
                }
            }
            .frame(width: 94, height: 134)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ? accentColor.opacity(0.9) : Color.clear,
                        lineWidth: isFocused ? 2 : 0
                    )
            )
            .opacity(isFocused ? 1.0 : 0.72)

            // Tiny restrained focus indicator pill
            Capsule()
                .fill(isFocused ? accentColor : Color.clear)
                .frame(width: 18, height: 3)
        }
        .scaleEffect(isFocused ? 1.04 : 0.97)
        .animation(.easeOut(duration: 0.16), value: isFocused)
    }

    @ViewBuilder
    private var moonlightOrFallbackPoster: some View {
        if let assetData = game.artwork.moonlightAssetData, let uiImage = UIImage(data: assetData) {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            // Flat matte dark-gray tile — zero colored gradient filler
            ZStack {
                Color.deckSurface
                Text(game.title)
                    .font(ConsoleType.display(13, weight: .semibold))
                    .foregroundStyle(Color.matteInk.opacity(0.82))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 10)
            }
        }
    }
}
