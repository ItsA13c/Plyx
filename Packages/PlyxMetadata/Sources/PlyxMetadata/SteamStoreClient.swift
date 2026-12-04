import Foundation

public enum SteamStoreError: Error, Equatable, Sendable {
    case invalidURL
    case invalidResponse
    case httpError(statusCode: Int)
}

public struct SteamStoreClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func searchAppId(forTitle title: String) async throws -> Int? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var components = URLComponents(string: "https://store.steampowered.com/api/storesearch/")
        components?.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "l", value: "english"),
            URLQueryItem(name: "cc", value: "US")
        ]

        guard let url = components?.url else {
            throw SteamStoreError.invalidURL
        }

        let (data, response) = try await session.data(from: url)
        try validateHTTPResponse(response)
        return try Self.parseSearchResponse(data, query: trimmed)
    }

    public func fetchMetadata(steamAppId: Int) async throws -> GameMetadataInfo? {
        var components = URLComponents(string: "https://store.steampowered.com/api/appdetails")
        components?.queryItems = [
            URLQueryItem(name: "appids", value: String(steamAppId)),
            URLQueryItem(name: "l", value: "english")
        ]

        guard let url = components?.url else {
            throw SteamStoreError.invalidURL
        }

        let (data, response) = try await session.data(from: url)
        try validateHTTPResponse(response)
        return try Self.parseAppDetailsResponse(data, appId: steamAppId)
    }

    public static func parseSearchResponse(_ data: Data, query: String) throws -> Int? {
        let decoded = try JSONDecoder().decode(StoreSearchResponse.self, from: data)
        let items = decoded.items ?? []
        guard !items.isEmpty else { return nil }

        let appItems = items.filter { $0.type == nil || $0.type == "app" }
        let candidates = appItems.isEmpty ? items : appItems

        let normalizedQuery = TitleNormalizer.normalize(query)
        if !normalizedQuery.isEmpty {
            if let exact = candidates.first(where: { TitleNormalizer.normalize($0.name) == normalizedQuery }) {
                return exact.id
            }
            if let prefixMatch = candidates.first(where: {
                TitleNormalizer.normalize($0.name).hasPrefix(normalizedQuery)
            }) {
                return prefixMatch.id
            }
            if let containsMatch = candidates.first(where: {
                TitleNormalizer.normalize($0.name).contains(normalizedQuery)
            }) {
                return containsMatch.id
            }
        }

        return candidates.first?.id
    }

    public static func parseAppDetailsResponse(_ data: Data, appId: Int) throws -> GameMetadataInfo? {
        let envelopes = try JSONDecoder().decode([String: AppDetailsEnvelope].self, from: data)
        guard let envelope = envelopes[String(appId)],
              envelope.success,
              let details = envelope.data else {
            return nil
        }

        let developer = (details.developers ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        let publisher = (details.publishers ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        let releaseYear = extractYear(from: details.releaseDate?.date)
        let genres = (details.genres ?? [])
            .compactMap { $0.description?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let screenshotURLs = (details.screenshots ?? [])
            .compactMap { screenshot -> URL? in
                guard let urlString = screenshot.pathThumbnail ?? screenshot.pathFull else {
                    return nil
                }
                return URL(string: urlString)
            }
            .prefix(4)

        let controllerSupport = parseControllerSupport(from: details.categories ?? [])

        return GameMetadataInfo(
            steamAppId: details.steamAppId ?? appId,
            summary: details.shortDescription ?? "",
            developer: developer,
            publisher: publisher,
            releaseYear: releaseYear,
            genres: genres,
            controllerSupport: controllerSupport,
            screenshotURLs: Array(screenshotURLs)
        )
    }

    private func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw SteamStoreError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SteamStoreError.httpError(statusCode: http.statusCode)
        }
    }

    private static func extractYear(from dateString: String?) -> String {
        guard let dateString else { return "" }
        guard let range = dateString.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) else {
            return ""
        }
        return String(dateString[range])
    }

    private static func parseControllerSupport(from categories: [SteamCategory]) -> String {
        let descriptions = categories.compactMap { $0.description?.lowercased() }
        if descriptions.contains(where: { $0.contains("full controller support") }) {
            return "Full Controller Support"
        }
        if descriptions.contains(where: { $0.contains("partial controller support") }) {
            return "Partial Controller Support"
        }
        return ""
    }
}

private struct StoreSearchResponse: Decodable {
    let items: [StoreSearchItem]?
}

private struct StoreSearchItem: Decodable {
    let id: Int
    let name: String
    let type: String?
}

private struct AppDetailsEnvelope: Decodable {
    let success: Bool
    let data: AppDetailsData?
}

private struct AppDetailsData: Decodable {
    let steamAppId: Int?
    let shortDescription: String?
    let developers: [String]?
    let publishers: [String]?
    let releaseDate: SteamReleaseDate?
    let genres: [SteamGenre]?
    let categories: [SteamCategory]?
    let screenshots: [SteamScreenshot]?

    enum CodingKeys: String, CodingKey {
        case steamAppId = "steam_appid"
        case shortDescription = "short_description"
        case developers
        case publishers
        case releaseDate = "release_date"
        case genres
        case categories
        case screenshots
    }
}

private struct SteamReleaseDate: Decodable {
    let date: String?
}

private struct SteamGenre: Decodable {
    let description: String?
}

private struct SteamCategory: Decodable {
    let description: String?
}

private struct SteamScreenshot: Decodable {
    let pathThumbnail: String?
    let pathFull: String?

    enum CodingKeys: String, CodingKey {
        case pathThumbnail = "path_thumbnail"
        case pathFull = "path_full"
    }
}
