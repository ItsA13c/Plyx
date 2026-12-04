import Foundation

public enum SteamGridDBError: Error, Equatable, Sendable {
    case invalidURL
    case invalidResponse
    case httpError(statusCode: Int)
}

public struct SteamGridDBClient: Sendable {
    private static let baseURLString = "https://www.steamgriddb.com/api/v2"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchArtwork(
        title: String,
        steamAppId: Int?,
        apiKey: String
    ) async throws -> GameArtwork? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return nil
        }

        let gameId = try await resolveSteamGridDBGameId(
            title: title,
            steamAppId: steamAppId,
            apiKey: trimmedKey
        )
        guard let gameId else {
            return nil
        }

        async let gridURL = fetchBestGridURL(gameId: gameId, apiKey: trimmedKey)
        async let heroURL = fetchBestBackdropURL(gameId: gameId, apiKey: trimmedKey)
        async let logoURL = fetchBestLogoURL(gameId: gameId, apiKey: trimmedKey)

        let (resolvedGrid, resolvedHero, resolvedLogo) = try await (gridURL, heroURL, logoURL)
        if resolvedGrid == nil && resolvedHero == nil && resolvedLogo == nil {
            return nil
        }

        return GameArtwork(
            gridURL: resolvedGrid,
            heroURL: resolvedHero,
            logoURL: resolvedLogo
        )
    }

    public static func parseGameIdFromSearch(_ data: Data) throws -> Int? {
        let decoder = JSONDecoder()
        if let listResponse = try? decoder.decode(GameSearchListResponse.self, from: data),
           listResponse.success {
            return listResponse.data?.first?.id
        }

        let singleResponse = try decoder.decode(GameLookupSingleResponse.self, from: data)
        guard singleResponse.success else { return nil }
        return singleResponse.data?.id
    }

    public static func parseFirstAssetURL(_ data: Data) throws -> URL? {
        try parseBestAssetURL(data, targetAspectRatio: nil)
    }

    /// Selects the highest-scoring asset URL from a SteamGridDB asset list response.
    /// When `targetAspectRatio` is provided and assets include `width`/`height`, prefers
    /// assets whose aspect ratio is closest to `targetAspectRatio` (avoiding ultra-wide
    /// `3.1:1` desktop hero strips when better-proportioned art is available).
    public static func parseBestAssetURL(
        _ data: Data,
        targetAspectRatio: Double? = nil,
        maxAspectRatio: Double? = nil
    ) throws -> URL? {
        let response = try JSONDecoder().decode(AssetListResponse.self, from: data)
        guard response.success, let items = response.data else {
            return nil
        }

        let validItems: [(entry: AssetEntry, url: URL)] = items.compactMap { entry in
            guard let url = URL(string: entry.url) else { return nil }
            return (entry, url)
        }
        guard !validItems.isEmpty else { return nil }

        guard let targetAspectRatio else {
            return validItems.first?.url
        }

        let filtered = validItems.filter { item in
            guard let maxAspectRatio,
                  let w = item.entry.width,
                  let h = item.entry.height,
                  h > 0 else {
                return true
            }
            return (Double(w) / Double(h)) <= maxAspectRatio
        }

        let pool = filtered.isEmpty ? validItems : filtered

        let best = pool.min { lhs, rhs in
            let lhsScore = aspectDistance(entry: lhs.entry, target: targetAspectRatio)
            let rhsScore = aspectDistance(entry: rhs.entry, target: targetAspectRatio)
            if abs(lhsScore - rhsScore) > 0.05 {
                return lhsScore < rhsScore
            }
            let lhsPixels = (lhs.entry.width ?? 0) * (lhs.entry.height ?? 0)
            let rhsPixels = (rhs.entry.width ?? 0) * (rhs.entry.height ?? 0)
            return lhsPixels > rhsPixels
        }

        return best?.url
    }

    private static func aspectDistance(entry: AssetEntry, target: Double) -> Double {
        guard let w = entry.width, let h = entry.height, h > 0 else {
            return 1.0
        }
        return abs((Double(w) / Double(h)) - target)
    }

    /// Vertical 2:3 cover poster (`600x900`) for the bottom library shelf.
    private func fetchBestGridURL(gameId: Int, apiKey: String) async throws -> URL? {
        if let url = try await fetchAssetURL(
            path: "/grids/game/\(gameId)",
            queryItems: [
                URLQueryItem(name: "dimensions", value: "600x900"),
                URLQueryItem(name: "types", value: "static")
            ],
            targetAspectRatio: 600.0 / 900.0,
            apiKey: apiKey
        ) {
            return url
        }
        return try await fetchAssetURL(
            path: "/grids/game/\(gameId)",
            queryItems: [URLQueryItem(name: "dimensions", value: "600x900")],
            targetAspectRatio: 600.0 / 900.0,
            apiKey: apiKey
        )
    }

    /// Landscape full-bleed backdrop tailored for ~19.5:9 (`2.16:1`) iPhone screens:
    /// 1. `1600x650` static Heroes (`2.46:1` HD textless art — crisp & well-proportioned).
    /// 2. `920x430` `no_logo` static horizontal Grids (`2.14:1` — near-exact iPhone ratio, textless).
    /// 3. Fallback static/any Hero preferring aspect ratio closest to `2.16:1` over `3.1:1` strips.
    private func fetchBestBackdropURL(gameId: Int, apiKey: String) async throws -> URL? {
        let phoneLandscapeAspect = 2.16

        if let wellProportionedHero = try await fetchAssetURL(
            path: "/heroes/game/\(gameId)",
            queryItems: [
                URLQueryItem(name: "dimensions", value: "1600x650"),
                URLQueryItem(name: "types", value: "static")
            ],
            targetAspectRatio: phoneLandscapeAspect,
            apiKey: apiKey
        ) {
            return wellProportionedHero
        }

        if let cleanLandscapeGrid = try await fetchAssetURL(
            path: "/grids/game/\(gameId)",
            queryItems: [
                URLQueryItem(name: "dimensions", value: "920x430"),
                URLQueryItem(name: "styles", value: "no_logo"),
                URLQueryItem(name: "types", value: "static")
            ],
            targetAspectRatio: phoneLandscapeAspect,
            apiKey: apiKey
        ) {
            return cleanLandscapeGrid
        }

        if let staticHero = try await fetchAssetURL(
            path: "/heroes/game/\(gameId)",
            queryItems: [URLQueryItem(name: "types", value: "static")],
            targetAspectRatio: phoneLandscapeAspect,
            maxAspectRatio: 2.65,
            apiKey: apiKey
        ) {
            return staticHero
        }

        return try await fetchAssetURL(
            path: "/heroes/game/\(gameId)",
            queryItems: [],
            targetAspectRatio: phoneLandscapeAspect,
            apiKey: apiKey
        )
    }

    private func fetchBestLogoURL(gameId: Int, apiKey: String) async throws -> URL? {
        if let staticLogo = try await fetchAssetURL(
            path: "/logos/game/\(gameId)",
            queryItems: [URLQueryItem(name: "types", value: "static")],
            targetAspectRatio: nil,
            apiKey: apiKey
        ) {
            return staticLogo
        }
        return try await fetchAssetURL(
            path: "/logos/game/\(gameId)",
            queryItems: [],
            targetAspectRatio: nil,
            apiKey: apiKey
        )
    }

    private func resolveSteamGridDBGameId(
        title: String,
        steamAppId: Int?,
        apiKey: String
    ) async throws -> Int? {
        if let steamAppId {
            if let data = try await get(path: "/games/steam/\(steamAppId)", apiKey: apiKey, allowNotFound: true),
               let id = try Self.parseGameIdFromSearch(data) {
                return id
            }
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let encodedTitle = trimmedTitle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }

        guard let data = try await get(
            path: "/search/autocomplete/\(encodedTitle)",
            apiKey: apiKey,
            allowNotFound: true
        ) else {
            return nil
        }

        return try Self.parseGameIdFromSearch(data)
    }

    private func fetchAssetURL(
        path: String,
        queryItems: [URLQueryItem],
        targetAspectRatio: Double?,
        maxAspectRatio: Double? = nil,
        apiKey: String
    ) async throws -> URL? {
        guard let data = try await get(
            path: path,
            queryItems: queryItems,
            apiKey: apiKey,
            allowNotFound: true
        ) else {
            return nil
        }
        return try Self.parseBestAssetURL(
            data,
            targetAspectRatio: targetAspectRatio,
            maxAspectRatio: maxAspectRatio
        )
    }

    private func get(
        path: String,
        queryItems: [URLQueryItem] = [],
        apiKey: String,
        allowNotFound: Bool
    ) async throws -> Data? {
        var components = URLComponents(string: Self.baseURLString + path)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }

        guard let url = components?.url else {
            throw SteamGridDBError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SteamGridDBError.invalidResponse
        }

        if allowNotFound && http.statusCode == 404 {
            return nil
        }

        guard (200..<300).contains(http.statusCode) else {
            throw SteamGridDBError.httpError(statusCode: http.statusCode)
        }

        return data
    }
}

private struct GameSearchListResponse: Decodable {
    let success: Bool
    let data: [GameSearchEntry]?
}

private struct GameLookupSingleResponse: Decodable {
    let success: Bool
    let data: GameSearchEntry?
}

private struct GameSearchEntry: Decodable {
    let id: Int
}

private struct AssetListResponse: Decodable {
    let success: Bool
    let data: [AssetEntry]?
}

private struct AssetEntry: Decodable {
    let url: String
    let width: Int?
    let height: Int?
}
