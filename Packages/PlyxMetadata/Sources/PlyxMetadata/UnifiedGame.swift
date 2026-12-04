import Foundation

public enum GameSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case geforceNow
    case moonlight
    case cellwarp
    // Post-v1 extensible slot:
    // case nativeIOS

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .geforceNow: return "GeForce NOW"
        case .moonlight: return "Moonlight"
        case .cellwarp: return "CellWarp"
        }
    }
}

public enum LaunchTarget: Codable, Equatable, Hashable, Sendable {
    case geforceNow(gameId: String, storefronts: [String])
    case moonlight(hostId: String, hostName: String, appId: Int)
    /// CellWarp host (`hostId` = pinned host fingerprint) and catalog app id.
    case cellwarp(hostId: String, hostName: String, appId: String)

    public var source: GameSource {
        switch self {
        case .geforceNow: return .geforceNow
        case .moonlight: return .moonlight
        case .cellwarp: return .cellwarp
        }
    }
}

public struct GameArtwork: Codable, Equatable, Sendable {
    public var gridURL: URL?
    public var heroURL: URL?
    public var logoURL: URL?
    /// Box art served by a local host (Sunshine `/appasset` or the CellWarp
    /// host's portrait cover); shown when there's no SteamGridDB grid.
    public var moonlightAssetData: Data?
    /// Hex accents used for clean fallback presentation when SteamGridDB key is not yet set
    public var fallbackPrimaryHex: String
    public var fallbackSecondaryHex: String

    public init(
        gridURL: URL? = nil,
        heroURL: URL? = nil,
        logoURL: URL? = nil,
        moonlightAssetData: Data? = nil,
        fallbackPrimaryHex: String = "#1D2432",
        fallbackSecondaryHex: String = "#0C0E14"
    ) {
        self.gridURL = gridURL
        self.heroURL = heroURL
        self.logoURL = logoURL
        self.moonlightAssetData = moonlightAssetData
        self.fallbackPrimaryHex = fallbackPrimaryHex
        self.fallbackSecondaryHex = fallbackSecondaryHex
    }
}

public struct GameMetadataInfo: Codable, Equatable, Sendable {
    public var steamAppId: Int?
    public var summary: String
    public var developer: String
    public var publisher: String
    public var releaseYear: String
    public var genres: [String]
    public var hltbMainHours: Double?
    public var playtimeMinutes: Int
    public var controllerSupport: String
    public var screenshotURLs: [URL]

    public init(
        steamAppId: Int? = nil,
        summary: String = "",
        developer: String = "",
        publisher: String = "",
        releaseYear: String = "",
        genres: [String] = [],
        hltbMainHours: Double? = nil,
        playtimeMinutes: Int = 0,
        controllerSupport: String = "Full Controller Support",
        screenshotURLs: [URL] = []
    ) {
        self.steamAppId = steamAppId
        self.summary = summary
        self.developer = developer
        self.publisher = publisher
        self.releaseYear = releaseYear
        self.genres = genres
        self.hltbMainHours = hltbMainHours
        self.playtimeMinutes = playtimeMinutes
        self.controllerSupport = controllerSupport
        self.screenshotURLs = screenshotURLs
    }
}

public struct UnifiedGame: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var targets: [LaunchTarget]
    public var artwork: GameArtwork
    public var metadata: GameMetadataInfo
    public var lastPlayedAt: Date?

    public var hasGeForceNow: Bool {
        targets.contains { $0.source == .geforceNow }
    }

    public var hasMoonlight: Bool {
        targets.contains { $0.source == .moonlight }
    }

    public var geforceNowTarget: LaunchTarget? {
        targets.first { $0.source == .geforceNow }
    }

    public var moonlightTarget: LaunchTarget? {
        targets.first { $0.source == .moonlight }
    }

    public var hasCellWarp: Bool {
        targets.contains { $0.source == .cellwarp }
    }

    public var cellwarpTarget: LaunchTarget? {
        targets.first { $0.source == .cellwarp }
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        targets: [LaunchTarget],
        artwork: GameArtwork = GameArtwork(),
        metadata: GameMetadataInfo = GameMetadataInfo(),
        lastPlayedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.targets = targets
        self.artwork = artwork
        self.metadata = metadata
        self.lastPlayedAt = lastPlayedAt
    }
}

public enum SampleGameCatalog {
    public static let phase1DemoGames: [UnifiedGame] = [
        UnifiedGame(
            id: "doom-eternal",
            title: "DOOM Eternal",
            subtitle: "THE ANCIENT GODS",
            targets: [
                .geforceNow(gameId: "2641992d-b1ab-4491-9bf1-f7b446230aa7", storefronts: ["Steam", "Xbox", "Epic", "GOG"]),
                .moonlight(hostId: "local-pc", hostName: "DESKTOP-RIG", appId: 101)
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#6F1D14", fallbackSecondaryHex: "#1E0B08"),
            metadata: GameMetadataInfo(
                steamAppId: 782330,
                summary: "Hell's armies have invaded Earth. Become the Slayer in an epic single-player campaign to conquer demons across dimensions and stop the final destruction of humanity.",
                developer: "id Software",
                publisher: "Bethesda Softworks",
                releaseYear: "2020",
                genres: ["FPS", "Action"],
                hltbMainHours: 14.5,
                playtimeMinutes: 640
            ),
            lastPlayedAt: Date().addingTimeInterval(-3600 * 3)
        ),
        UnifiedGame(
            id: "shadow-of-the-tomb-raider",
            title: "Shadow of the Tomb Raider",
            subtitle: "DEFINITIVE EDITION",
            targets: [
                .geforceNow(gameId: "affa3f36-85f0-40ee-b3c6-f80a0c3f2b98", storefronts: ["Steam", "Epic", "Xbox"]),
                .moonlight(hostId: "local-pc", hostName: "DESKTOP-RIG", appId: 102)
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#2E3A26", fallbackSecondaryHex: "#131710"),
            metadata: GameMetadataInfo(
                steamAppId: 750920,
                summary: "As Lara Croft races to save the world from a Maya apocalypse, she must become the Tomb Raider she is destined to be.",
                developer: "Eidos-Montréal",
                publisher: "Crystal Dynamics",
                releaseYear: "2018",
                genres: ["Action", "Adventure"],
                hltbMainHours: 13.0,
                playtimeMinutes: 120
            ),
            lastPlayedAt: Date().addingTimeInterval(-3600 * 18)
        ),
        UnifiedGame(
            id: "cyberpunk-2077",
            title: "Cyberpunk 2077",
            subtitle: "PHANTOM LIBERTY",
            targets: [
                .geforceNow(gameId: "e5fc8a96-2cda-49ef-bd13-513bdc68045b", storefronts: ["Steam", "GOG"]),
                .moonlight(hostId: "local-pc", hostName: "DESKTOP-RIG", appId: 103)
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#4D4512", fallbackSecondaryHex: "#0F1922"),
            metadata: GameMetadataInfo(
                steamAppId: 1091500,
                summary: "An open-world, action-adventure RPG set in the dark future of Night City — a dangerous megalopolis obsessed with power, glamor, and ceaseless body modification.",
                developer: "CD PROJEKT RED",
                publisher: "CD PROJEKT RED",
                releaseYear: "2020",
                genres: ["RPG", "Open World"],
                hltbMainHours: 25.0,
                playtimeMinutes: 1840
            ),
            lastPlayedAt: Date().addingTimeInterval(-3600 * 48)
        ),
        UnifiedGame(
            id: "dead-space",
            title: "Dead Space",
            targets: [
                .moonlight(hostId: "local-pc", hostName: "DESKTOP-RIG", appId: 104)
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#142B33", fallbackSecondaryHex: "#081014"),
            metadata: GameMetadataInfo(
                steamAppId: 1693980,
                summary: "The sci-fi survival-horror classic returns, completely rebuilt to offer an even more immersive experience aboard the USG Ishimura.",
                developer: "Motive",
                publisher: "Electronic Arts",
                releaseYear: "2023",
                genres: ["Horror", "Third-Person"],
                hltbMainHours: 12.0,
                playtimeMinutes: 310
            )
        ),
        UnifiedGame(
            id: "apex-legends",
            title: "Apex Legends",
            targets: [
                .geforceNow(gameId: "cb2b1b5f-54ba-45fd-9839-96bbfe1376cd", storefronts: ["Steam", "EA"])
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#54191B", fallbackSecondaryHex: "#190C0C"),
            metadata: GameMetadataInfo(
                steamAppId: 1172470,
                summary: "Master an ever-growing roster of legendary characters with powerful abilities and experience strategic squad play in the next evolution of Hero Shooter.",
                developer: "Respawn Entertainment",
                publisher: "Electronic Arts",
                releaseYear: "2019",
                genres: ["FPS", "Battle Royale"],
                playtimeMinutes: 920
            )
        ),
        UnifiedGame(
            id: "halo-infinite",
            title: "Halo Infinite",
            targets: [
                .geforceNow(gameId: "e758fbb3-5a92-431d-91df-dd404e16437b", storefronts: ["Steam", "Xbox"]),
                .moonlight(hostId: "local-pc", hostName: "DESKTOP-RIG", appId: 106)
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#193A2F", fallbackSecondaryHex: "#0A1412"),
            metadata: GameMetadataInfo(
                steamAppId: 1240440,
                summary: "When all hope is lost and humanity's fate hangs in the balance, the Master Chief is ready to confront the most ruthless foe he's ever faced.",
                developer: "343 Industries",
                publisher: "Xbox Game Studios",
                releaseYear: "2021",
                genres: ["FPS", "Sci-Fi"],
                hltbMainHours: 11.0,
                playtimeMinutes: 430
            )
        ),
        UnifiedGame(
            id: "control-ultimate",
            title: "Control Ultimate",
            targets: [
                .geforceNow(gameId: "df7191a4-1233-4944-9079-b9ed363008c1", storefronts: ["Steam", "Epic", "Xbox"]),
                .moonlight(hostId: "local-pc", hostName: "DESKTOP-RIG", appId: 107)
            ],
            artwork: GameArtwork(fallbackPrimaryHex: "#3E1520", fallbackSecondaryHex: "#120A0E"),
            metadata: GameMetadataInfo(
                steamAppId: 870780,
                summary: "Winner of over 80 awards, Control is a visually stunning third-person action-adventure that will keep you on the edge of your seat.",
                developer: "Remedy Entertainment",
                publisher: "505 Games",
                releaseYear: "2020",
                genres: ["Action", "Sci-Fi"],
                hltbMainHours: 12.0,
                playtimeMinutes: 270
            )
        )
    ]
}
