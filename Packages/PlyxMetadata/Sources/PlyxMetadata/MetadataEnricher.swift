import Foundation

public actor MetadataEnricher {
    public let cacheDirectoryURL: URL
    private let steamStoreClient: SteamStoreClient
    private let steamGridDBClient: SteamGridDBClient
    private let fileManager: FileManager

    public init(
        cacheDirectoryURL: URL? = nil,
        steamStoreClient: SteamStoreClient = SteamStoreClient(),
        steamGridDBClient: SteamGridDBClient = SteamGridDBClient()
    ) {
        self.fileManager = .default
        if let cacheDirectoryURL {
            self.cacheDirectoryURL = cacheDirectoryURL
        } else {
            let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.cacheDirectoryURL = cachesBase.appendingPathComponent("PlyxMetadata", isDirectory: true)
        }
        self.steamStoreClient = steamStoreClient
        self.steamGridDBClient = steamGridDBClient
    }

    private static let currentCacheVersion = 2

    public func enrich(
        _ game: UnifiedGame,
        steamGridDBAPIKey: String,
        forceRefresh: Bool = false
    ) async -> UnifiedGame {
        if !forceRefresh, let cached = loadCachedEntry(forGameID: game.id),
           cached.cacheVersion == Self.currentCacheVersion {
            return applyCachedEntry(cached, to: game)
        }

        var resolvedSteamAppId = game.metadata.steamAppId
        if resolvedSteamAppId == nil {
            resolvedSteamAppId = try? await steamStoreClient.searchAppId(forTitle: game.title)
        }

        var updatedMetadata = game.metadata
        if let resolvedSteamAppId {
            updatedMetadata.steamAppId = resolvedSteamAppId
        }

        var fetchedMetadata: GameMetadataInfo?
        if let resolvedSteamAppId {
            fetchedMetadata = try? await steamStoreClient.fetchMetadata(steamAppId: resolvedSteamAppId)
            if let fetched = fetchedMetadata {
                updatedMetadata = mergeMetadata(existing: updatedMetadata, fetched: fetched)
            }
        }

        let trimmedKey = steamGridDBAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var fetchedArtwork: GameArtwork?
        var updatedArtwork = game.artwork

        if !trimmedKey.isEmpty {
            fetchedArtwork = try? await steamGridDBClient.fetchArtwork(
                title: game.title,
                steamAppId: resolvedSteamAppId,
                apiKey: trimmedKey
            )
            if let artwork = fetchedArtwork {
                updatedArtwork = mergeArtwork(existing: updatedArtwork, fetched: artwork)
            }
        }

        let didEnrichSomething = fetchedMetadata != nil
            || fetchedArtwork != nil
            || resolvedSteamAppId != game.metadata.steamAppId

        if didEnrichSomething {
            let entry = CachedEnrichmentEntry(
                cacheVersion: Self.currentCacheVersion,
                metadata: updatedMetadata,
                artwork: updatedArtwork,
                updatedAt: Date()
            )
            saveCachedEntry(entry, forGameID: game.id)
        }

        var updatedGame = game
        updatedGame.metadata = updatedMetadata
        updatedGame.artwork = updatedArtwork
        return updatedGame
    }

    private func cacheFileURL(forGameID gameID: String) -> URL {
        let sanitized = gameID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return cacheDirectoryURL.appendingPathComponent("\(sanitized).json", isDirectory: false)
    }

    private func loadCachedEntry(forGameID gameID: String) -> CachedEnrichmentEntry? {
        let fileURL = cacheFileURL(forGameID: gameID)
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(CachedEnrichmentEntry.self, from: data)
    }

    private func saveCachedEntry(_ entry: CachedEnrichmentEntry, forGameID gameID: String) {
        do {
            try fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entry)
            try data.write(to: cacheFileURL(forGameID: gameID), options: .atomic)
        } catch {
            // Cache persistence is best-effort; enrichment still returns updated in-memory model.
        }
    }

    private func applyCachedEntry(_ cached: CachedEnrichmentEntry, to game: UnifiedGame) -> UnifiedGame {
        var updated = game
        updated.metadata = mergeMetadata(existing: game.metadata, fetched: cached.metadata)
        updated.artwork = mergeArtwork(existing: game.artwork, fetched: cached.artwork)
        return updated
    }

    private func mergeMetadata(existing: GameMetadataInfo, fetched: GameMetadataInfo) -> GameMetadataInfo {
        GameMetadataInfo(
            steamAppId: fetched.steamAppId ?? existing.steamAppId,
            summary: fetched.summary.isEmpty ? existing.summary : fetched.summary,
            developer: fetched.developer.isEmpty ? existing.developer : fetched.developer,
            publisher: fetched.publisher.isEmpty ? existing.publisher : fetched.publisher,
            releaseYear: fetched.releaseYear.isEmpty ? existing.releaseYear : fetched.releaseYear,
            genres: fetched.genres.isEmpty ? existing.genres : fetched.genres,
            hltbMainHours: existing.hltbMainHours ?? fetched.hltbMainHours,
            playtimeMinutes: existing.playtimeMinutes,
            controllerSupport: fetched.controllerSupport.isEmpty ? existing.controllerSupport : fetched.controllerSupport,
            screenshotURLs: fetched.screenshotURLs.isEmpty ? existing.screenshotURLs : fetched.screenshotURLs
        )
    }

    private func mergeArtwork(existing: GameArtwork, fetched: GameArtwork) -> GameArtwork {
        GameArtwork(
            gridURL: fetched.gridURL ?? existing.gridURL,
            heroURL: fetched.heroURL ?? existing.heroURL,
            logoURL: fetched.logoURL ?? existing.logoURL,
            moonlightAssetData: existing.moonlightAssetData ?? fetched.moonlightAssetData,
            fallbackPrimaryHex: existing.fallbackPrimaryHex,
            fallbackSecondaryHex: existing.fallbackSecondaryHex
        )
    }
}

private struct CachedEnrichmentEntry: Codable, Sendable {
    let cacheVersion: Int?
    let metadata: GameMetadataInfo
    let artwork: GameArtwork
    let updatedAt: Date
}
