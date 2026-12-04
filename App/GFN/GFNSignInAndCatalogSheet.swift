import SwiftUI
import PlyxGFN

/// Embedded WKWebView sheet for signing into GeForce NOW and passively capturing "My Library" via GraphQL.
/// Controller support: B closes, LB/RB cycles User-Agent profile, X reloads.
struct GFNSignInSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var webController = GFNWebViewController()
    @State private var syncedCount: Int = 0

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                GFNWebView(controller: webController)
                    .ignoresSafeArea(edges: .bottom)

                if syncedCount > 0 {
                    HStack(spacing: 8) {
                        Circle().fill(Color.gfnGreen).frame(width: 8, height: 8)
                        Text("Synced \(syncedCount) games from GeForce NOW")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.matteInk)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.deckSurface.opacity(0.95), in: Capsule())
                    .padding(.bottom, 16)
                }
            }
            .navigationTitle("Sign In to GeForce NOW")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Menu {
                        ForEach(GFNBrowserProfile.allCases) { profile in
                            Button {
                                applyProfile(profile)
                            } label: {
                                if store.gfnBrowserProfile == profile {
                                    Label(profile.displayName, systemImage: "checkmark")
                                } else {
                                    Text(profile.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("UA: \(store.gfnBrowserProfile.displayName)")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if webController.isLoading {
                        ProgressView()
                    } else {
                        Button {
                            webController.loadHome()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .onAppear {
                webController.applyBrowserProfile(store.gfnBrowserProfile, displayPreset: store.gfnDisplayPreset)
                webController.onLibraryEntriesDiscovered = { entries in
                    store.ingestGFNLibraryEntries(entries)
                    syncedCount = store.syncedGFNCount
                }
                webController.loadHome()
            }
        }
        .preferredColorScheme(.dark)
        .onControllerNav(store.inputManager) { event in
            switch event {
            case .back, .menu:
                dismiss()
                return true
            case .filterPrev:
                cycleProfile(delta: -1)
                return true
            case .filterNext:
                cycleProfile(delta: 1)
                return true
            case .tertiaryAction:
                webController.loadHome()
                return true
            default:
                return true
            }
        }
    }

    private func applyProfile(_ profile: GFNBrowserProfile) {
        store.gfnBrowserProfile = profile
        webController.applyBrowserProfile(profile, displayPreset: store.gfnDisplayPreset)
        webController.loadHome()
    }

    private func cycleProfile(delta: Int) {
        let all = GFNBrowserProfile.allCases
        guard let idx = all.firstIndex(of: store.gfnBrowserProfile) else { return }
        applyProfile(all[(idx + delta + all.count) % all.count])
    }
}

/// Public GFN catalog browser (`gfnpc.json` fallback + discovery) in matte dark gray
/// with full controller navigation (Up/Down browse, A pins focused game, B closes).
struct GFNCatalogSearchSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @State private var catalog: [GFNCatalogEntry] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var focusedIndex: Int = 0

    private let catalogClient = GFNCatalogClient()

    private var filteredEntries: [GFNCatalogEntry] {
        GFNCatalogClient.search(query, in: catalog, limit: 60)
    }

    private var showFocusRing: Bool {
        store.inputManager.isControllerNavigating
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.deckBlack.ignoresSafeArea()

                if isLoading && catalog.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView().tint(store.accentColor)
                        Text("Loading GeForce NOW catalog…")
                            .font(.caption)
                            .foregroundStyle(Color.matteMuted)
                    }
                } else if let errorMessage, catalog.isEmpty {
                    ContentUnavailableView(
                        "Catalog Unavailable",
                        systemImage: "wifi.exclamationmark",
                        description: Text(errorMessage)
                    )
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 8) {
                                ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { idx, entry in
                                    catalogRow(for: entry, isFocused: showFocusRing && idx == focusedIndex)
                                        .id(entry.id)
                                        .onTapGesture {
                                            focusedIndex = idx
                                        }
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                        }
                        .onChange(of: focusedIndex) { _, newIdx in
                            let entries = filteredEntries
                            if newIdx >= 0, newIdx < entries.count {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    proxy.scrollTo(entries[newIdx].id, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search GeForce NOW catalog")
            .navigationTitle("Add GeForce NOW Games")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: query) { _, _ in
                focusedIndex = 0
            }
            .task {
                await loadCatalog()
            }
        }
        .preferredColorScheme(.dark)
        .onControllerNav(store.inputManager) { event in
            handleNav(event)
        }
    }

    private func handleNav(_ event: ControllerNavEvent) -> Bool {
        let entries = filteredEntries
        switch event {
        case .back, .menu:
            dismiss()
            return true
        case .up:
            if !entries.isEmpty {
                focusedIndex = max(0, focusedIndex - 1)
            }
            return true
        case .down:
            if !entries.isEmpty {
                focusedIndex = min(entries.count - 1, focusedIndex + 1)
            }
            return true
        case .confirm:
            if focusedIndex >= 0, focusedIndex < entries.count {
                let entry = entries[focusedIndex]
                if store.hasGFNGame(id: entry.id, title: entry.title) {
                    store.removeGFNGame(id: entry.id, title: entry.title)
                } else {
                    store.pinGFNCatalogEntry(entry)
                }
            }
            return true
        default:
            return true
        }
    }

    private func catalogRow(for entry: GFNCatalogEntry, isFocused: Bool) -> some View {
        let isPinned = store.hasGFNGame(id: entry.id, title: entry.title)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.matteInk)
                if !entry.storefronts.isEmpty {
                    Text(entry.storefronts.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(Color.matteMuted)
                }
            }
            Spacer()
            Button {
                if isPinned {
                    store.removeGFNGame(id: entry.id, title: entry.title)
                } else {
                    store.pinGFNCatalogEntry(entry)
                }
            } label: {
                Text(isPinned ? "Remove" : "Pin")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isPinned ? Color(hex: "#F06454") : Color(hex: "#121510"))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        isPinned ? Color.deckBlack.opacity(0.55) : Color.gfnGreen,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isFocused ? Color.deckElevated : Color.deckSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .controllerFocusRing(isFocused, accent: store.accentColor, cornerRadius: 12)
    }

    private func loadCatalog() async {
        if let cached = catalogClient.loadCachedCatalog(), !cached.isEmpty {
            catalog = cached
        }
        isLoading = true
        defer { isLoading = false }
        do {
            catalog = try await catalogClient.fetchPublicCatalog()
            errorMessage = nil
        } catch {
            if catalog.isEmpty {
                errorMessage = error.localizedDescription
            }
        }
    }
}
