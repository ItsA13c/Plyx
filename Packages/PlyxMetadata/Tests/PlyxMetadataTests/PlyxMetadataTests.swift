import XCTest
@testable import PlyxMetadata

final class PlyxMetadataTests: XCTestCase {

    // MARK: - TitleNormalizer

    func testTitleNormalizerStripsSymbolsPunctuationAndEditionSuffixes() {
        XCTAssertEqual(TitleNormalizer.normalize("DOOM Eternal™"), "doom eternal")
        XCTAssertEqual(
            TitleNormalizer.normalize("Shadow of the Tomb Raider: Definitive Edition"),
            "shadow of the tomb raider"
        )
        XCTAssertEqual(
            TitleNormalizer.normalize("Cyberpunk 2077 - Ultimate Edition®"),
            "cyberpunk 2077"
        )
        XCTAssertEqual(
            TitleNormalizer.normalize("Fallout 4: Game of the Year Edition"),
            "fallout 4"
        )
        XCTAssertEqual(
            TitleNormalizer.normalize("Borderlands 2   GOTY Edition ©"),
            "borderlands 2"
        )
        XCTAssertEqual(
            TitleNormalizer.normalize("Tom Clancy's Rainbow Six® Siege"),
            "tom clancys rainbow six siege"
        )
    }

    // MARK: - UnifiedLibraryMerger

    func testMergerDeduplicatesByNormalizedTitleAndSteamAppIdAndPreservesCachedData() {
        let cachedArt = GameArtwork(
            gridURL: URL(string: "https://cdn.example.com/cyberpunk-grid.png"),
            heroURL: URL(string: "https://cdn.example.com/cyberpunk-hero.png"),
            logoURL: URL(string: "https://cdn.example.com/cyberpunk-logo.png"),
            fallbackPrimaryHex: "#4D4512",
            fallbackSecondaryHex: "#0F1922"
        )
        let cachedMetadata = GameMetadataInfo(
            steamAppId: 1091500,
            summary: "Cached summary",
            developer: "CD PROJEKT RED",
            publisher: "CD PROJEKT RED",
            releaseYear: "2020",
            genres: ["RPG"],
            playtimeMinutes: 420
        )
        let lastPlayed = Date(timeIntervalSince1970: 1_700_000_000)

        let existing = [
            UnifiedGame(
                id: "cyberpunk-2077",
                title: "Cyberpunk 2077",
                subtitle: "PHANTOM LIBERTY",
                targets: [.geforceNow(gameId: "old-gfn", storefronts: ["Steam"])],
                artwork: cachedArt,
                metadata: cachedMetadata,
                lastPlayedAt: lastPlayed
            )
        ]

        let moonlightBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let gfnGames = [
            RawGFNGame(
                gameId: "gfn-cp77",
                title: "Cyberpunk 2077™",
                storefronts: ["Steam", "GOG"],
                steamAppId: 1091500
            ),
            RawGFNGame(
                gameId: "gfn-doom",
                title: "DOOM Eternal",
                storefronts: ["Steam"],
                steamAppId: 782330
            )
        ]
        let moonlightGames = [
            RawMoonlightGame(
                hostId: "rig-1",
                hostName: "DESKTOP-RIG",
                appId: 103,
                title: "Cyberpunk 2077: Ultimate Edition",
                assetData: moonlightBytes
            ),
            RawMoonlightGame(
                hostId: "rig-1",
                hostName: "DESKTOP-RIG",
                appId: 104,
                title: "Dead Space",
                assetData: nil
            )
        ]

        let merged = UnifiedLibraryMerger.merge(
            gfnGames: gfnGames,
            moonlightGames: moonlightGames,
            existingGames: existing
        )

        XCTAssertEqual(merged.count, 3)

        let cp77 = merged[0]
        XCTAssertEqual(cp77.id, "cyberpunk-2077")
        XCTAssertEqual(cp77.subtitle, "PHANTOM LIBERTY")
        XCTAssertEqual(cp77.targets.count, 2)
        XCTAssertTrue(cp77.hasGeForceNow)
        XCTAssertTrue(cp77.hasMoonlight)
        XCTAssertEqual(cp77.artwork.gridURL, cachedArt.gridURL)
        XCTAssertEqual(cp77.artwork.fallbackPrimaryHex, "#4D4512")
        XCTAssertEqual(cp77.artwork.moonlightAssetData, moonlightBytes)
        XCTAssertEqual(cp77.metadata.summary, "Cached summary")
        XCTAssertEqual(cp77.metadata.playtimeMinutes, 420)
        XCTAssertEqual(cp77.lastPlayedAt, lastPlayed)

        let doom = merged[1]
        XCTAssertEqual(doom.id, "doom-eternal")
        XCTAssertEqual(doom.metadata.steamAppId, 782330)
        XCTAssertTrue(doom.artwork.fallbackPrimaryHex.hasPrefix("#"))
        XCTAssertEqual(doom.artwork.fallbackPrimaryHex.count, 7)
        XCTAssertNil(doom.artwork.gridURL)

        // Deterministic fallback accent hex colors across repeated merges
        let mergedAgain = UnifiedLibraryMerger.merge(
            gfnGames: gfnGames,
            moonlightGames: moonlightGames,
            existingGames: existing
        )
        XCTAssertEqual(mergedAgain[1].artwork.fallbackPrimaryHex, doom.artwork.fallbackPrimaryHex)
        XCTAssertEqual(mergedAgain[1].artwork.fallbackSecondaryHex, doom.artwork.fallbackSecondaryHex)
    }

    func testMergerDeduplicatesTwoGFNEntriesBySteamAppId() {
        let gfnGames = [
            RawGFNGame(gameId: "gfn-1", title: "The Witcher 3", storefronts: ["Steam"], steamAppId: 292030),
            RawGFNGame(gameId: "gfn-2", title: "Witcher 3 Complete Edition", storefronts: ["GOG"], steamAppId: 292030)
        ]

        let merged = UnifiedLibraryMerger.merge(gfnGames: gfnGames, moonlightGames: [])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].targets.count, 2)
    }

    // MARK: - SteamStoreClient Parsing

    func testSteamSearchResponseParsingPrefersBestMatch() throws {
        let json = """
        {
          "total": 2,
          "items": [
            { "type": "app", "name": "DOOM Eternal Soundtrack", "id": 123456 },
            { "type": "app", "name": "DOOM Eternal", "id": 782330 }
          ]
        }
        """
        let appId = try SteamStoreClient.parseSearchResponse(Data(json.utf8), query: "DOOM Eternal")
        XCTAssertEqual(appId, 782330)
    }

    func testSteamSearchResponseReturnsNilWhenEmpty() throws {
        let json = """
        { "total": 0, "items": [] }
        """
        let appId = try SteamStoreClient.parseSearchResponse(Data(json.utf8), query: "Unknown Game")
        XCTAssertNil(appId)
    }

    func testSteamAppDetailsResponseParsing() throws {
        let json = """
        {
          "782330": {
            "success": true,
            "data": {
              "steam_appid": 782330,
              "short_description": "Become the Slayer across dimensions.",
              "developers": ["id Software"],
              "publishers": ["Bethesda Softworks"],
              "release_date": { "coming_soon": false, "date": "Mar 19, 2020" },
              "genres": [
                { "id": "1", "description": "Action" },
                { "id": "2", "description": "FPS" }
              ],
              "categories": [
                { "id": 2, "description": "Single-player" },
                { "id": 28, "description": "Full controller support" }
              ],
              "screenshots": [
                { "id": 0, "path_thumbnail": "https://cdn.steam.com/s1.jpg", "path_full": "https://cdn.steam.com/f1.jpg" },
                { "id": 1, "path_thumbnail": "https://cdn.steam.com/s2.jpg" },
                { "id": 2, "path_full": "https://cdn.steam.com/f3.jpg" },
                { "id": 3, "path_thumbnail": "https://cdn.steam.com/s4.jpg" },
                { "id": 4, "path_thumbnail": "https://cdn.steam.com/s5.jpg" }
              ]
            }
          }
        }
        """

        let info = try SteamStoreClient.parseAppDetailsResponse(Data(json.utf8), appId: 782330)
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.steamAppId, 782330)
        XCTAssertEqual(info?.summary, "Become the Slayer across dimensions.")
        XCTAssertEqual(info?.developer, "id Software")
        XCTAssertEqual(info?.publisher, "Bethesda Softworks")
        XCTAssertEqual(info?.releaseYear, "2020")
        XCTAssertEqual(info?.genres, ["Action", "FPS"])
        XCTAssertEqual(info?.controllerSupport, "Full Controller Support")
        XCTAssertEqual(info?.screenshotURLs.count, 4)
        XCTAssertEqual(info?.screenshotURLs.last?.absoluteString, "https://cdn.steam.com/s4.jpg")
    }

    func testSteamAppDetailsPartialControllerSupport() throws {
        let json = """
        {
          "1091500": {
            "success": true,
            "data": {
              "steam_appid": 1091500,
              "short_description": "Night City RPG.",
              "developers": ["CD PROJEKT RED"],
              "publishers": ["CD PROJEKT RED"],
              "release_date": { "date": "Dec 10, 2020" },
              "categories": [
                { "id": 18, "description": "Partial Controller Support" }
              ]
            }
          }
        }
        """

        let info = try SteamStoreClient.parseAppDetailsResponse(Data(json.utf8), appId: 1091500)
        XCTAssertEqual(info?.controllerSupport, "Partial Controller Support")
        XCTAssertEqual(info?.releaseYear, "2020")
    }

    // MARK: - SteamGridDBClient Parsing & Short-Circuit

    func testSteamGridDBEmptyKeyShortCircuitsWithoutNetwork() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = SteamGridDBClient(session: session)

        let resultEmpty = try await client.fetchArtwork(title: "DOOM Eternal", steamAppId: 782330, apiKey: "")
        let resultWhitespace = try await client.fetchArtwork(title: "DOOM Eternal", steamAppId: 782330, apiKey: "   \n ")

        XCTAssertNil(resultEmpty)
        XCTAssertNil(resultWhitespace)
    }

    func testSteamGridDBParsingHelpers() throws {
        let searchArrayJSON = """
        {
          "success": true,
          "data": [
            { "id": 5249821, "name": "DOOM Eternal" },
            { "id": 9999999, "name": "DOOM Eternal: The Ancient Gods" }
          ]
        }
        """
        XCTAssertEqual(try SteamGridDBClient.parseGameIdFromSearch(Data(searchArrayJSON.utf8)), 5249821)

        let steamLookupJSON = """
        {
          "success": true,
          "data": { "id": 5249821, "name": "DOOM Eternal" }
        }
        """
        XCTAssertEqual(try SteamGridDBClient.parseGameIdFromSearch(Data(steamLookupJSON.utf8)), 5249821)

        let assetJSON = """
        {
          "success": true,
          "data": [
            { "id": 101, "url": "https://cdn2.steamgriddb.com/grid/doom.png" },
            { "id": 102, "url": "https://cdn2.steamgriddb.com/grid/doom-alt.png" }
          ]
        }
        """
        XCTAssertEqual(
            try SteamGridDBClient.parseFirstAssetURL(Data(assetJSON.utf8))?.absoluteString,
            "https://cdn2.steamgriddb.com/grid/doom.png"
        )
    }

    func testSteamGridDBPrefersPhoneProportionedBackdropOverUltraWideRibbon() throws {
        let heroJSON = """
        {
          "success": true,
          "data": [
            { "id": 1, "width": 3840, "height": 1240, "url": "https://cdn2.steamgriddb.com/hero/ultrawide-31.png" },
            { "id": 2, "width": 1920, "height": 620, "url": "https://cdn2.steamgriddb.com/hero/ribbon-31.png" },
            { "id": 3, "width": 1600, "height": 650, "url": "https://cdn2.steamgriddb.com/hero/tall-246.png" }
          ]
        }
        """
        let selected = try SteamGridDBClient.parseBestAssetURL(
            Data(heroJSON.utf8),
            targetAspectRatio: 2.16,
            maxAspectRatio: 2.65
        )
        XCTAssertEqual(selected?.absoluteString, "https://cdn2.steamgriddb.com/hero/tall-246.png")
    }

    func testSteamGridDBBackdropFallsBackToCleanNoLogoLandscapeGridBeforeUltraWideHero() async throws {
        MockURLProtocol.handler = { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("/games/steam/782330") {
                return (200, Data(#"{ "success": true, "data": { "id": 555 } }"#.utf8))
            } else if urlString.contains("/grids/game/555") && urlString.contains("600x900") {
                return (200, Data(#"{ "success": true, "data": [{ "width": 600, "height": 900, "url": "https://sgdb.example/poster-600x900.png" }] }"#.utf8))
            } else if urlString.contains("/heroes/game/555") && urlString.contains("1600x650") {
                return (200, Data(#"{ "success": true, "data": [] }"#.utf8))
            } else if urlString.contains("/grids/game/555") && urlString.contains("920x430") && urlString.contains("no_logo") {
                return (200, Data(#"{ "success": true, "data": [{ "width": 920, "height": 430, "url": "https://sgdb.example/backdrop-920x430.png" }] }"#.utf8))
            } else if urlString.contains("/logos/game/555") {
                return (200, Data(#"{ "success": true, "data": [{ "url": "https://sgdb.example/logo.png" }] }"#.utf8))
            }
            return (404, Data())
        }

        let mockConfig = URLSessionConfiguration.ephemeral
        mockConfig.protocolClasses = [MockURLProtocol.self]
        let client = SteamGridDBClient(session: URLSession(configuration: mockConfig))

        let artwork = try await client.fetchArtwork(title: "DOOM Eternal", steamAppId: 782330, apiKey: "test-key")
        XCTAssertEqual(artwork?.gridURL?.absoluteString, "https://sgdb.example/poster-600x900.png")
        XCTAssertEqual(artwork?.heroURL?.absoluteString, "https://sgdb.example/backdrop-920x430.png")
        XCTAssertEqual(artwork?.logoURL?.absoluteString, "https://sgdb.example/logo.png")
    }

    // MARK: - MetadataEnricher Disk Cache & End-to-End Offline Mock

    func testMetadataEnricherPersistsAndReadsDiskCache() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlyxMetadataTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        MockURLProtocol.handler = { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("storesearch") {
                let body = """
                { "total": 1, "items": [{ "type": "app", "name": "DOOM Eternal", "id": 782330 }] }
                """
                return (200, Data(body.utf8))
            } else if urlString.contains("appdetails") {
                let body = """
                {
                  "782330": {
                    "success": true,
                    "data": {
                      "steam_appid": 782330,
                      "short_description": "Rip and tear.",
                      "developers": ["id Software"],
                      "publishers": ["Bethesda Softworks"],
                      "release_date": { "date": "Mar 19, 2020" },
                      "genres": [{ "description": "Action" }],
                      "categories": [{ "description": "Full controller support" }],
                      "screenshots": [{ "path_thumbnail": "https://cdn.steam.com/1.jpg" }]
                    }
                  }
                }
                """
                return (200, Data(body.utf8))
            } else if urlString.contains("steamgriddb.com") {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-sgdb-key")
                if urlString.contains("/games/steam/782330") {
                    return (200, Data(#"{ "success": true, "data": { "id": 555 } }"#.utf8))
                } else if urlString.contains("/grids/game/555") {
                    return (200, Data(#"{ "success": true, "data": [{ "url": "https://sgdb.example/grid.png" }] }"#.utf8))
                } else if urlString.contains("/heroes/game/555") {
                    return (200, Data(#"{ "success": true, "data": [{ "url": "https://sgdb.example/hero.png" }] }"#.utf8))
                } else if urlString.contains("/logos/game/555") {
                    return (200, Data(#"{ "success": true, "data": [{ "url": "https://sgdb.example/logo.png" }] }"#.utf8))
                }
            }
            return (404, Data())
        }

        let mockConfig = URLSessionConfiguration.ephemeral
        mockConfig.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: mockConfig)

        let enricher = MetadataEnricher(
            cacheDirectoryURL: tempDir,
            steamStoreClient: SteamStoreClient(session: mockSession),
            steamGridDBClient: SteamGridDBClient(session: mockSession)
        )

        let baseGame = UnifiedGame(
            id: "doom-eternal",
            title: "DOOM Eternal",
            targets: [.geforceNow(gameId: "gfn-doom", storefronts: ["Steam"])],
            artwork: GameArtwork(fallbackPrimaryHex: "#6F1D14", fallbackSecondaryHex: "#1E0B08"),
            metadata: GameMetadataInfo(playtimeMinutes: 120)
        )

        let enriched = await enricher.enrich(baseGame, steamGridDBAPIKey: "test-sgdb-key")
        XCTAssertEqual(enriched.metadata.steamAppId, 782330)
        XCTAssertEqual(enriched.metadata.summary, "Rip and tear.")
        XCTAssertEqual(enriched.metadata.developer, "id Software")
        XCTAssertEqual(enriched.metadata.releaseYear, "2020")
        XCTAssertEqual(enriched.metadata.playtimeMinutes, 120)
        XCTAssertEqual(enriched.artwork.gridURL?.absoluteString, "https://sgdb.example/grid.png")
        XCTAssertEqual(enriched.artwork.heroURL?.absoluteString, "https://sgdb.example/hero.png")
        XCTAssertEqual(enriched.artwork.logoURL?.absoluteString, "https://sgdb.example/logo.png")
        XCTAssertEqual(enriched.artwork.fallbackPrimaryHex, "#6F1D14")

        // Create a brand new MetadataEnricher pointing at the same cache dir with a failing URLSession
        // to prove disk cache persistence works with zero network calls.
        let failingConfig = URLSessionConfiguration.ephemeral
        failingConfig.protocolClasses = [FailingURLProtocol.self]
        let failingSession = URLSession(configuration: failingConfig)

        let offlineEnricher = MetadataEnricher(
            cacheDirectoryURL: tempDir,
            steamStoreClient: SteamStoreClient(session: failingSession),
            steamGridDBClient: SteamGridDBClient(session: failingSession)
        )

        let cachedResult = await offlineEnricher.enrich(baseGame, steamGridDBAPIKey: "test-sgdb-key")
        XCTAssertEqual(cachedResult.metadata.steamAppId, 782330)
        XCTAssertEqual(cachedResult.metadata.summary, "Rip and tear.")
        XCTAssertEqual(cachedResult.artwork.gridURL?.absoluteString, "https://sgdb.example/grid.png")
        XCTAssertEqual(cachedResult.artwork.heroURL?.absoluteString, "https://sgdb.example/hero.png")
        XCTAssertEqual(cachedResult.artwork.logoURL?.absoluteString, "https://sgdb.example/logo.png")
    }
}

// MARK: - Offline URLProtocol Helpers

private final class FailingURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (statusCode, data) = try handler(request)
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
