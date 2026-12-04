import Foundation

public enum GFNCatalogError: Error, Equatable, Sendable {
    case invalidHTTPStatus(Int)
    case invalidCatalogFormat
}

/// Fetches, caches, parses, and searches GeForce NOW public and authenticated game catalogs.
public struct GFNCatalogClient: Sendable {
    /// Live public NVIDIA GeForce NOW GraphQL catalog endpoint (returns paginated 750-item pages with real UUIDs and Steam App IDs).
    public static let publicGraphQLURL = URL(string: "https://api-prod.nvidia.com/services/gfngames/v1/gameList")!

    /// Legacy localized static JSON fallback (kept as secondary fallback if GraphQL is unreachable).
    public static let fallbackStaticCatalogURL = URL(string: "https://static.nvidiagrid.net/supported-public-game-list/locales/gfnpc-en-US.json")!

    public static var defaultCacheURL: URL? {
        FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("plyx_gfn_catalog_v2.json")
    }

    private let session: URLSession
    private let cacheURL: URL?

    public init(session: URLSession = .shared, cacheURL: URL? = GFNCatalogClient.defaultCacheURL) {
        self.session = session
        self.cacheURL = cacheURL
    }

    /// Fetches the current live GeForce NOW catalog via NVIDIA's paginated public GraphQL endpoint,
    /// falling back to the localized static feed or disk cache if unavailable.
    public func fetchPublicCatalog() async throws -> [GFNCatalogEntry] {
        do {
            let entries = try await fetchLiveGraphQLCatalog()
            if !entries.isEmpty {
                try? saveCachedEntries(entries)
                return entries
            }
        } catch {
            // Fall through to localized static JSON fallback below.
        }

        do {
            let (data, response) = try await session.data(from: Self.fallbackStaticCatalogURL)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw GFNCatalogError.invalidHTTPStatus(http.statusCode)
            }
            let entries = try Self.parsePublicCatalogJSON(data)
            try? saveCachedEntries(entries)
            return entries
        } catch {
            if let cached = loadCachedCatalog(), !cached.isEmpty {
                return cached
            }
            throw error
        }
    }

    private func fetchLiveGraphQLCatalog(maxPages: Int = 10) async throws -> [GFNCatalogEntry] {
        var allEntries: [GFNCatalogEntry] = []
        var cursor: String? = nil

        for _ in 0..<maxPages {
            let afterClause = cursor.map { " after:\"\($0)\"" } ?? ""
            let query = "{ apps(country:\"US\" language:\"en_US\"\(afterClause)) { numberReturned pageInfo { endCursor hasNextPage } items { id title variants { id appStore storeId } } } }"

            var request = URLRequest(url: Self.publicGraphQLURL)
            request.httpMethod = "POST"
            request.httpBody = Data(query.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(GFNUserScripts.desktopSafariUserAgent, forHTTPHeaderField: "User-Agent")

            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw GFNCatalogError.invalidHTTPStatus(http.statusCode)
            }

            let page = try Self.parsePublicGraphQLPage(data)
            allEntries.append(contentsOf: page.entries)

            if page.hasNextPage, let nextCursor = page.endCursor, !nextCursor.isEmpty {
                cursor = nextCursor
            } else {
                break
            }
        }

        return Self.deduplicateEntries(allEntries)
    }

    public func loadCachedCatalog() -> [GFNCatalogEntry]? {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else {
            return nil
        }
        if let decoded = try? JSONDecoder().decode([GFNCatalogEntry].self, from: data) {
            return decoded
        }
        return try? Self.parsePublicCatalogJSON(data)
    }

    public func saveCachedEntries(_ entries: [GFNCatalogEntry]) throws {
        guard let cacheURL else { return }
        let directory = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(entries)
        try data.write(to: cacheURL, options: .atomic)
    }

    public func saveCachedCatalogData(_ data: Data) throws {
        guard let cacheURL else { return }
        let directory = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: cacheURL, options: .atomic)
    }

    // MARK: - Pure Parsers

    public struct GraphQLCatalogPage: Equatable, Sendable {
        public var entries: [GFNCatalogEntry]
        public var endCursor: String?
        public var hasNextPage: Bool
    }

    /// Parses a single page returned by `https://api-prod.nvidia.com/services/gfngames/v1/gameList`.
    public static func parsePublicGraphQLPage(_ data: Data) throws -> GraphQLCatalogPage {
        let jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        guard let root = jsonObject as? [String: Any],
              let dataDict = root["data"] as? [String: Any],
              let apps = dataDict["apps"] as? [String: Any],
              let items = apps["items"] as? [[String: Any]] else {
            throw GFNCatalogError.invalidCatalogFormat
        }

        let pageInfo = apps["pageInfo"] as? [String: Any]
        let endCursor = nonEmptyString(pageInfo?["endCursor"])
        let hasNextPage = (pageInfo?["hasNextPage"] as? Bool) ?? false

        var entries: [GFNCatalogEntry] = []
        entries.reserveCapacity(items.count)

        for item in items {
            guard let title = nonEmptyString(item["title"]) else { continue }
            let id = extractIdentifier(from: item) ?? normalizedKey(for: title)

            var storefronts: [String] = []
            var steamAppId = extractInt(item["steamAppId"]) ?? extractSteamAppId(from: item["steamUrl"])

            if let variants = item["variants"] as? [[String: Any]] {
                for variant in variants {
                    if let rawStore = nonEmptyString(variant["appStore"]) ?? nonEmptyString(variant["store"]) {
                        let cleanStore = formatStorefrontName(rawStore)
                        appendUnique(cleanStore, to: &storefronts)
                        if steamAppId == nil,
                           rawStore.caseInsensitiveCompare("STEAM") == .orderedSame,
                           let sid = extractInt(variant["storeId"]) {
                            steamAppId = sid
                        }
                    }
                }
            }

            entries.append(
                GFNCatalogEntry(
                    id: id,
                    title: title,
                    storefronts: storefronts,
                    steamAppId: steamAppId,
                    isInUserLibrary: false,
                    heroImageURL: extractGraphQLImageURL(from: item)
                )
            )
        }

        return GraphQLCatalogPage(
            entries: deduplicateEntries(entries),
            endCursor: endCursor,
            hasNextPage: hasNextPage
        )
    }

    /// Parses NVIDIA's public catalog JSON — supports both the live GraphQL `{ data: { apps: { items: [...] } } }`
    /// schema and the legacy static `[...]` array format (`locales/gfnpc-en-US.json`).
    public static func parsePublicCatalogJSON(_ data: Data) throws -> [GFNCatalogEntry] {
        let jsonObject = try JSONSerialization.jsonObject(with: data, options: [])

        if jsonObject is [String: Any] {
            return try parsePublicGraphQLPage(data).entries
        }

        guard let rows = jsonObject as? [[String: Any]] else {
            throw GFNCatalogError.invalidCatalogFormat
        }

        var rawEntries: [GFNCatalogEntry] = []
        rawEntries.reserveCapacity(rows.count)

        for row in rows {
            guard let title = nonEmptyString(row["title"]) else { continue }
            let id = extractIdentifier(from: row) ?? normalizedKey(for: title)

            var storefronts: [String] = []
            if let store = nonEmptyString(row["store"]) {
                appendUnique(formatStorefrontName(store), to: &storefronts)
            }
            if let stores = row["stores"] as? [String] {
                for store in stores where !store.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appendUnique(formatStorefrontName(store), to: &storefronts)
                }
            }

            let steamAppId = extractSteamAppId(from: row["steamUrl"])
                ?? extractInt(row["steamAppId"])
            let heroImageURL = extractURL(from: row["heroImageUrl"])
                ?? extractURL(from: row["boxArtUrl"])

            rawEntries.append(
                GFNCatalogEntry(
                    id: id,
                    title: title,
                    storefronts: storefronts,
                    steamAppId: steamAppId,
                    isInUserLibrary: false,
                    heroImageURL: heroImageURL
                )
            )
        }

        return deduplicateEntries(rawEntries)
    }

    /// Extracts game entries from intercepted GraphQL `MY_LIBRARY` / `panels` / `apps` payloads.
    public static func parseGraphQLLibraryPayload(_ payload: Any) -> [GFNCatalogEntry] {
        var collected: [GFNCatalogEntry] = []
        collectGraphQLEntries(from: payload, into: &collected, depth: 0)
        return deduplicateEntries(collected)
    }

    /// Searches `entries` by `query` and ranks matches by exact, prefix, word-prefix, and substring relevance.
    public static func search(
        _ query: String,
        in entries: [GFNCatalogEntry],
        limit: Int = 40
    ) -> [GFNCatalogEntry] {
        let maxCount = max(0, limit)
        guard maxCount > 0 else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(entries.prefix(maxCount))
        }

        let loweredQuery = trimmed.lowercased()
        let queryTokens = loweredQuery
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var scored: [(entry: GFNCatalogEntry, tier: Int)] = []
        scored.reserveCapacity(min(entries.count, maxCount * 2))

        for entry in entries {
            let loweredTitle = entry.title.lowercased()
            let tier: Int?

            if loweredTitle == loweredQuery {
                tier = 0
            } else if loweredTitle.hasPrefix(loweredQuery) {
                tier = 1
            } else if hasWordPrefixMatch(loweredQuery, in: loweredTitle) {
                tier = 2
            } else if loweredTitle.contains(loweredQuery) {
                tier = 3
            } else if queryTokens.count > 1 && queryTokens.allSatisfy({ loweredTitle.contains($0) }) {
                tier = 4
            } else {
                tier = nil
            }

            if let tier {
                scored.append((entry, tier))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            if lhs.entry.isInUserLibrary != rhs.entry.isInUserLibrary {
                return lhs.entry.isInUserLibrary && !rhs.entry.isInUserLibrary
            }
            if lhs.entry.title.count != rhs.entry.title.count {
                return lhs.entry.title.count < rhs.entry.title.count
            }
            return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
        }

        return scored.prefix(maxCount).map(\.entry)
    }

    // MARK: - Helpers

    private static func formatStorefrontName(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "STEAM": return "Steam"
        case "EPIC": return "Epic"
        case "XBOX": return "Xbox"
        case "GOG": return "GOG"
        case "EA_APP", "ORIGIN", "EA": return "EA"
        case "UBISOFT_CONNECT", "UPLAY", "UBISOFT": return "Ubisoft"
        case "BATTLE_NET", "BATTLENET": return "Battle.net"
        default: return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func collectGraphQLEntries(
        from node: Any,
        into results: inout [GFNCatalogEntry],
        depth: Int
    ) {
        guard depth <= 12 else { return }

        if let array = node as? [Any] {
            for element in array {
                collectGraphQLEntries(from: element, into: &results, depth: depth + 1)
            }
            return
        }

        guard let dict = node as? [String: Any] else { return }

        if let entry = parseGraphQLGameNode(dict) {
            results.append(entry)
        }

        let containerKeys = [
            "data", "panels", "sections", "apps", "items", "games", "edges", "node", "content"
        ]
        for key in containerKeys {
            if let child = dict[key] {
                collectGraphQLEntries(from: child, into: &results, depth: depth + 1)
            }
        }
    }

    private static func parseGraphQLGameNode(_ dict: [String: Any]) -> GFNCatalogEntry? {
        guard let title = nonEmptyString(dict["title"]),
              let id = extractIdentifier(from: dict) else {
            return nil
        }

        var storefronts: [String] = []
        if let store = nonEmptyString(dict["store"]) ?? nonEmptyString(dict["appStore"]) {
            appendUnique(formatStorefrontName(store), to: &storefronts)
        }
        if let list = dict["storefronts"] as? [String] {
            for store in list {
                appendUnique(formatStorefrontName(store), to: &storefronts)
            }
        }
        var steamAppId = extractInt(dict["steamAppId"])
            ?? extractInt(dict["steamId"])
            ?? extractSteamAppId(from: dict["steamUrl"])

        if let variants = dict["variants"] as? [[String: Any]] {
            for variant in variants {
                if let store = nonEmptyString(variant["appStore"])
                    ?? nonEmptyString(variant["store"])
                    ?? nonEmptyString(variant["storeName"]) {
                    appendUnique(formatStorefrontName(store), to: &storefronts)
                    if steamAppId == nil,
                       store.caseInsensitiveCompare("STEAM") == .orderedSame,
                       let sid = extractInt(variant["storeId"]) {
                        steamAppId = sid
                    }
                }
            }
        }

        let heroImageURL = extractGraphQLImageURL(from: dict)

        return GFNCatalogEntry(
            id: id,
            title: title,
            storefronts: storefronts,
            steamAppId: steamAppId,
            isInUserLibrary: true,
            heroImageURL: heroImageURL
        )
    }

    private static func extractGraphQLImageURL(from dict: [String: Any]) -> URL? {
        for key in ["heroImageUrl", "heroImageURL", "boxArtUrl", "imageUrl"] {
            if let url = extractURL(from: dict[key]) {
                return url
            }
        }

        if let images = dict["images"] as? [String: Any] {
            for key in ["HERO_IMAGE", "GAME_BOX_ART", "KEY_ART", "TV_BANNER", "url"] {
                if let url = extractURL(from: images[key]) {
                    return url
                }
            }
        }

        if let images = dict["images"] as? [[String: Any]] {
            for image in images {
                if let url = extractURL(from: image["url"]) {
                    return url
                }
            }
        }

        return nil
    }

    private static func deduplicateEntries(_ entries: [GFNCatalogEntry]) -> [GFNCatalogEntry] {
        var merged: [GFNCatalogEntry] = []
        var indexByNormalizedTitle: [String: Int] = [:]
        var indexById: [String: Int] = [:]

        for entry in entries {
            let titleKey = normalizedKey(for: entry.title)
            let existingIndex = indexById[entry.id] ?? indexByNormalizedTitle[titleKey]

            if let idx = existingIndex {
                for store in entry.storefronts {
                    appendUnique(store, to: &merged[idx].storefronts)
                }
                if merged[idx].steamAppId == nil {
                    merged[idx].steamAppId = entry.steamAppId
                }
                if merged[idx].heroImageURL == nil {
                    merged[idx].heroImageURL = entry.heroImageURL
                }
                merged[idx].isInUserLibrary = merged[idx].isInUserLibrary || entry.isInUserLibrary
                if !looksLikeUUID(merged[idx].id), looksLikeUUID(entry.id) {
                    merged[idx].id = entry.id
                }
                indexById[entry.id] = idx
                indexById[merged[idx].id] = idx
            } else {
                let idx = merged.count
                merged.append(entry)
                indexById[entry.id] = idx
                if !titleKey.isEmpty {
                    indexByNormalizedTitle[titleKey] = idx
                }
            }
        }

        return merged
    }

    private static func extractIdentifier(from dict: [String: Any]) -> String? {
        for key in ["id", "cmsId", "uuid", "gameId"] {
            if let str = nonEmptyString(dict[key]) {
                return str
            }
            if let num = dict[key] as? Int {
                return String(num)
            }
        }
        return nil
    }

    private static func extractSteamAppId(from value: Any?) -> Int? {
        guard let urlString = nonEmptyString(value),
              let range = urlString.range(of: #"store\.steampowered\.com/app/(\d+)"#, options: .regularExpression) else {
            return nil
        }
        let match = String(urlString[range])
        guard let lastSlash = match.lastIndex(of: "/") else { return nil }
        let digits = match[match.index(after: lastSlash)...]
        return Int(digits)
    }

    private static func extractInt(_ value: Any?) -> Int? {
        if let intVal = value as? Int {
            return intVal
        }
        if let strVal = nonEmptyString(value) {
            return Int(strVal)
        }
        return nil
    }

    private static func extractURL(from value: Any?) -> URL? {
        guard let raw = nonEmptyString(value) else { return nil }
        return URL(string: raw)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func appendUnique(_ value: String, to list: inout [String]) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !list.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            list.append(trimmed)
        }
    }

    private static func normalizedKey(for title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func looksLikeUUID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }

    private static func hasWordPrefixMatch(_ query: String, in title: String) -> Bool {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        return words.contains { $0.hasPrefix(query) }
    }
}
