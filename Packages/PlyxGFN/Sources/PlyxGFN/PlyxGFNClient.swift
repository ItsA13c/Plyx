import Foundation
import PlyxInputEngine

/// Phase 1 scaffold for GeForce NOW WebKit wrapper & hybrid library sync (full implementation in Phase 2).
public struct GFNLaunchConfiguration: Codable, Equatable, Sendable {
    public var gameId: String
    public var autoClickPlay: Bool
    public var customUserAgent: String?
    public var displayPreset: GFNDisplayPreset
    public var fillScreen: Bool
    public var codecPreference: GFNVideoCodecPreference

    public init(
        gameId: String,
        autoClickPlay: Bool = false,
        customUserAgent: String? = nil,
        displayPreset: GFNDisplayPreset = .p1080,
        fillScreen: Bool = false,
        codecPreference: GFNVideoCodecPreference = .auto
    ) {
        self.gameId = gameId
        self.autoClickPlay = autoClickPlay
        self.customUserAgent = customUserAgent
        self.displayPreset = displayPreset
        self.fillScreen = fillScreen
        self.codecPreference = codecPreference
    }

    /// Direct GeForce NOW `DeeplinkService.handlePlayGame` URL:
    /// - UUID `gameId`: `https://play.geforcenow.com/mall/#/deeplink?action=play-game&game-id=<UUID>`
    /// - Numeric `cmsId`: `https://play.geforcenow.com/mall/#/deeplink?action=play-game&cms-id=<NUMERIC>`
    ///
    /// Unlike omitting `action` (which defaults to `action=view-game` and opens the Home page),
    /// `action=play-game` sets `isDeeplinkGameLaunch = true` and invokes `launchService.launchStreamer(...)`
    /// directly without landing on the Home menu.
    public var deepLinkURL: URL? {
        let trimmed = gameId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        let isNumericCmsId = trimmed.allSatisfy(\.isNumber)
        let idParam = isNumericCmsId ? "cms-id=\(encoded)" : "game-id=\(encoded)"
        return URL(string: "https://play.geforcenow.com/mall/#/deeplink?action=play-game&\(idParam)")
    }
}

public protocol GFNInputForwarding: Sendable {
    func forward(state: ProcessedInputState)
}
