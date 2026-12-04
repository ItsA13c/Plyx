import Foundation

public struct RawGFNGame: Codable, Equatable, Sendable {
    public var gameId: String
    public var title: String
    public var storefronts: [String]
    public var steamAppId: Int?

    public init(
        gameId: String,
        title: String,
        storefronts: [String] = [],
        steamAppId: Int? = nil
    ) {
        self.gameId = gameId
        self.title = title
        self.storefronts = storefronts
        self.steamAppId = steamAppId
    }
}

public struct RawMoonlightGame: Codable, Equatable, Sendable {
    public var hostId: String
    public var hostName: String
    public var appId: Int
    public var title: String
    public var assetData: Data?

    public init(
        hostId: String,
        hostName: String,
        appId: Int,
        title: String,
        assetData: Data? = nil
    ) {
        self.hostId = hostId
        self.hostName = hostName
        self.appId = appId
        self.title = title
        self.assetData = assetData
    }
}

public struct RawCellWarpGame: Codable, Equatable, Sendable {
    public var hostId: String
    public var hostName: String
    public var appId: String
    public var title: String
    public var coverEtag: UInt64
    public var coverData: Data?

    public init(
        hostId: String,
        hostName: String,
        appId: String,
        title: String,
        coverEtag: UInt64 = 0,
        coverData: Data? = nil
    ) {
        self.hostId = hostId
        self.hostName = hostName
        self.appId = appId
        self.title = title
        self.coverEtag = coverEtag
        self.coverData = coverData
    }
}

public enum TitleNormalizer {
    private static let trademarkCharacters: Set<Character> = ["™", "®", "©"]
    private static let apostropheCharacters: Set<Character> = ["'", "’", "‘", "`"]
    private static let trailingEditionSuffixes: [String] = [
        "game of the year edition",
        "definitive edition",
        "ultimate edition",
        "complete edition",
        "enhanced edition",
        "collectors edition",
        "collector edition",
        "anniversary edition",
        "special edition",
        "deluxe edition",
        "standard edition",
        "goty edition",
        "goty"
    ]

    public static func normalize(_ title: String) -> String {
        let folded = title.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )

        var cleaned = String()
        cleaned.reserveCapacity(folded.count)

        for scalar in folded.unicodeScalars {
            let char = Character(scalar)
            if trademarkCharacters.contains(char) || apostropheCharacters.contains(char) {
                continue
            }
            if CharacterSet.alphanumerics.contains(scalar) {
                cleaned.append(char)
            } else {
                cleaned.append(" ")
            }
        }

        var normalized = collapseWhitespace(cleaned)
        var didStripSuffix = true
        while didStripSuffix && !normalized.isEmpty {
            didStripSuffix = false
            for suffix in trailingEditionSuffixes {
                if normalized == suffix {
                    normalized = ""
                    didStripSuffix = true
                    break
                } else if normalized.hasSuffix(" " + suffix) {
                    normalized = String(normalized.dropLast(suffix.count + 1))
                        .trimmingCharacters(in: .whitespaces)
                    didStripSuffix = true
                    break
                }
            }
        }

        return normalized
    }

    private static func collapseWhitespace(_ input: String) -> String {
        input
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

public enum UnifiedLibraryMerger {
    public static func merge(
        gfnGames: [RawGFNGame],
        moonlightGames: [RawMoonlightGame],
        cellwarpGames: [RawCellWarpGame] = [],
        existingGames: [UnifiedGame] = []
    ) -> [UnifiedGame] {
        var existingBySteamId: [Int: UnifiedGame] = [:]
        var existingByNormalizedTitle: [String: UnifiedGame] = [:]

        for game in existingGames {
            if let steamAppId = game.metadata.steamAppId, existingBySteamId[steamAppId] == nil {
                existingBySteamId[steamAppId] = game
            }
            let normalized = TitleNormalizer.normalize(game.title)
            if !normalized.isEmpty, existingByNormalizedTitle[normalized] == nil {
                existingByNormalizedTitle[normalized] = game
            }
        }

        var buckets: [MergeBucket] = []
        var steamIdToBucketIndex: [Int: Int] = [:]
        var normalizedTitleToBucketIndex: [String: Int] = [:]

        func resolveExisting(steamAppId: Int?, normalizedTitle: String) -> UnifiedGame? {
            if let steamAppId, let match = existingBySteamId[steamAppId] {
                return match
            }
            if !normalizedTitle.isEmpty, let match = existingByNormalizedTitle[normalizedTitle] {
                return match
            }
            return nil
        }

        for gfn in gfnGames {
            let normalized = TitleNormalizer.normalize(gfn.title)
            let target = LaunchTarget.geforceNow(gameId: gfn.gameId, storefronts: gfn.storefronts)

            let existingIndex = gfn.steamAppId.flatMap { steamIdToBucketIndex[$0] }
                ?? (!normalized.isEmpty ? normalizedTitleToBucketIndex[normalized] : nil)

            if let index = existingIndex {
                buckets[index].appendTarget(target)
                if buckets[index].steamAppId == nil {
                    buckets[index].steamAppId = gfn.steamAppId
                }
                if buckets[index].matchedExisting == nil {
                    buckets[index].matchedExisting = resolveExisting(
                        steamAppId: gfn.steamAppId,
                        normalizedTitle: normalized
                    )
                }
                if let steamAppId = gfn.steamAppId {
                    steamIdToBucketIndex[steamAppId] = index
                }
                if !normalized.isEmpty {
                    normalizedTitleToBucketIndex[normalized] = index
                }
            } else {
                let matched = resolveExisting(steamAppId: gfn.steamAppId, normalizedTitle: normalized)
                var bucket = MergeBucket(
                    primaryTitle: gfn.title,
                    normalizedTitle: normalized,
                    steamAppId: gfn.steamAppId,
                    matchedExisting: matched
                )
                bucket.appendTarget(target)
                let newIndex = buckets.count
                buckets.append(bucket)
                if let steamAppId = gfn.steamAppId {
                    steamIdToBucketIndex[steamAppId] = newIndex
                }
                if !normalized.isEmpty {
                    normalizedTitleToBucketIndex[normalized] = newIndex
                }
            }
        }

        for moonlight in moonlightGames {
            let normalized = TitleNormalizer.normalize(moonlight.title)
            let target = LaunchTarget.moonlight(
                hostId: moonlight.hostId,
                hostName: moonlight.hostName,
                appId: moonlight.appId
            )

            if !normalized.isEmpty, let index = normalizedTitleToBucketIndex[normalized] {
                buckets[index].appendTarget(target)
                if buckets[index].moonlightAssetData == nil, let assetData = moonlight.assetData {
                    buckets[index].moonlightAssetData = assetData
                }
            } else {
                let matched = resolveExisting(steamAppId: nil, normalizedTitle: normalized)
                var bucket = MergeBucket(
                    primaryTitle: moonlight.title,
                    normalizedTitle: normalized,
                    steamAppId: matched?.metadata.steamAppId,
                    moonlightAssetData: moonlight.assetData,
                    matchedExisting: matched
                )
                bucket.appendTarget(target)
                let newIndex = buckets.count
                buckets.append(bucket)
                if let steamAppId = matched?.metadata.steamAppId {
                    steamIdToBucketIndex[steamAppId] = newIndex
                }
                if !normalized.isEmpty {
                    normalizedTitleToBucketIndex[normalized] = newIndex
                }
            }
        }

        // CellWarp hosts merge into the same title buckets (one card, several Play buttons).
        for cw in cellwarpGames {
            let normalized = TitleNormalizer.normalize(cw.title)
            let target = LaunchTarget.cellwarp(hostId: cw.hostId, hostName: cw.hostName, appId: cw.appId)

            if !normalized.isEmpty, let index = normalizedTitleToBucketIndex[normalized] {
                buckets[index].appendTarget(target)
                if buckets[index].moonlightAssetData == nil, let cover = cw.coverData {
                    buckets[index].moonlightAssetData = cover
                }
            } else {
                let matched = resolveExisting(steamAppId: nil, normalizedTitle: normalized)
                var bucket = MergeBucket(
                    primaryTitle: cw.title,
                    normalizedTitle: normalized,
                    steamAppId: matched?.metadata.steamAppId,
                    moonlightAssetData: cw.coverData,
                    matchedExisting: matched
                )
                bucket.appendTarget(target)
                let newIndex = buckets.count
                buckets.append(bucket)
                if let steamAppId = matched?.metadata.steamAppId {
                    steamIdToBucketIndex[steamAppId] = newIndex
                }
                if !normalized.isEmpty {
                    normalizedTitleToBucketIndex[normalized] = newIndex
                }
            }
        }

        var usedIDs: Set<String> = []
        return buckets.enumerated().map { index, bucket in
            let id = makeUniqueID(for: bucket, index: index, usedIDs: &usedIDs)
            return bucket.buildUnifiedGame(id: id)
        }
    }

    private static func makeUniqueID(
        for bucket: MergeBucket,
        index: Int,
        usedIDs: inout Set<String>
    ) -> String {
        let baseID: String
        if let existingID = bucket.matchedExisting?.id, !existingID.isEmpty {
            baseID = existingID
        } else if !bucket.normalizedTitle.isEmpty {
            baseID = bucket.normalizedTitle.replacingOccurrences(of: " ", with: "-")
        } else if let steamAppId = bucket.steamAppId {
            baseID = "steam-\(steamAppId)"
        } else {
            baseID = "game-\(index)"
        }

        var candidate = baseID
        var suffix = 2
        while usedIDs.contains(candidate) {
            candidate = "\(baseID)-\(suffix)"
            suffix += 1
        }
        usedIDs.insert(candidate)
        return candidate
    }

    static func fallbackAccentHexPair(for title: String) -> (primary: String, secondary: String) {
        let key = TitleNormalizer.normalize(title)
        let hashInput = key.isEmpty ? title : key
        let hash = fnv1a64(hashInput)

        // Generate rich dark console-style palette from hash bits.
        let hueDegrees = Double(hash % 360)
        let saturation = 0.45 + Double((hash >> 12) & 0xFF) / 255.0 * 0.30
        let primaryBrightness = 0.24 + Double((hash >> 20) & 0xFF) / 255.0 * 0.14
        let secondaryBrightness = 0.08 + Double((hash >> 28) & 0xFF) / 255.0 * 0.06

        let primaryHex = hexColor(hueDegrees: hueDegrees, saturation: saturation, brightness: primaryBrightness)
        let secondaryHex = hexColor(hueDegrees: hueDegrees, saturation: saturation * 0.85, brightness: secondaryBrightness)
        return (primaryHex, secondaryHex)
    }

    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return hash
    }

    private static func hexColor(hueDegrees: Double, saturation: Double, brightness: Double) -> String {
        let h = hueDegrees / 60.0
        let c = brightness * saturation
        let x = c * (1.0 - abs(h.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = brightness - c

        let (r1, g1, b1): (Double, Double, Double)
        switch Int(h) % 6 {
        case 0: (r1, g1, b1) = (c, x, 0)
        case 1: (r1, g1, b1) = (x, c, 0)
        case 2: (r1, g1, b1) = (0, c, x)
        case 3: (r1, g1, b1) = (0, x, c)
        case 4: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }

        let r = Int(((r1 + m) * 255.0).rounded().clamped(to: 0...255))
        let g = Int(((g1 + m) * 255.0).rounded().clamped(to: 0...255))
        let b = Int(((b1 + m) * 255.0).rounded().clamped(to: 0...255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

private struct MergeBucket {
    var primaryTitle: String
    var normalizedTitle: String
    var steamAppId: Int?
    var targets: [LaunchTarget] = []
    var moonlightAssetData: Data?
    var matchedExisting: UnifiedGame?

    mutating func appendTarget(_ target: LaunchTarget) {
        if !targets.contains(target) {
            targets.append(target)
        }
    }

    func buildUnifiedGame(id: String) -> UnifiedGame {
        let artwork: GameArtwork
        if var existingArtwork = matchedExisting?.artwork {
            if let moonlightAssetData {
                existingArtwork.moonlightAssetData = moonlightAssetData
            }
            artwork = existingArtwork
        } else {
            let (primaryHex, secondaryHex) = UnifiedLibraryMerger.fallbackAccentHexPair(for: primaryTitle)
            artwork = GameArtwork(
                moonlightAssetData: moonlightAssetData,
                fallbackPrimaryHex: primaryHex,
                fallbackSecondaryHex: secondaryHex
            )
        }

        var metadata = matchedExisting?.metadata ?? GameMetadataInfo()
        if metadata.steamAppId == nil {
            metadata.steamAppId = steamAppId
        }

        return UnifiedGame(
            id: id,
            title: primaryTitle,
            subtitle: matchedExisting?.subtitle,
            targets: targets,
            artwork: artwork,
            metadata: metadata,
            lastPlayedAt: matchedExisting?.lastPlayedAt
        )
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
