import Foundation

/// On-disk record for one game's assignment. Legacy files (pre-library) only have `profile`.
private struct GameAssignmentRecord: Codable {
    let gameID: String
    var linkedProfileID: String?
    var profile: InputProfile?
}

/// JSON-persisted controller profiles.
///
/// - `standard`: the default every game uses unless told otherwise. Editable, resettable, never deleted.
/// - `customProfiles`: named shared profiles ("FPS") that many games can link to.
/// - `assignments`: per-game choice — link to a shared profile, or a game-only profile.
///
/// Layout under `directoryURL`: `standard.json`, `custom/<id>.json`, `overrides/<gameID>.json`.
public final class ProfileStore {
    public let directoryURL: URL
    public private(set) var standard: InputProfile
    public private(set) var customProfiles: [InputProfile]
    public private(set) var assignments: [String: GameProfileAssignment]

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directoryURL: URL, fileManager: FileManager = .default) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        self.standard = .stockStandard
        self.customProfiles = []
        self.assignments = [:]

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        try? reload()
    }

    public convenience init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory

        let defaultDirectory = appSupport
            .appendingPathComponent("Plyx", isDirectory: true)
            .appendingPathComponent("Profiles", isDirectory: true)

        self.init(directoryURL: defaultDirectory)
    }

    // MARK: - Lookup

    /// Standard followed by shared profiles — everything a game can link to.
    public var library: [InputProfile] { [standard] + customProfiles }

    public func profile(withID id: String) -> InputProfile? {
        id == InputProfile.standardID ? standard : customProfiles.first { $0.id == id }
    }

    public func assignment(forGameID gameID: String) -> GameProfileAssignment? {
        assignments[gameID]
    }

    public func resolvedProfile(forGameID gameID: String) -> InputProfile {
        switch assignments[gameID] {
        case .own(let profile): return profile
        case .linked(let id): return profile(withID: id) ?? standard
        case nil: return standard
        }
    }

    /// Game IDs that resolve to the shared profile `id` (including Standard by default).
    public func gameIDs(usingSharedProfile id: String, among allGameIDs: [String]) -> [String] {
        allGameIDs.filter { gameID in
            switch assignments[gameID] {
            case .linked(let linked): return linked == id
            case .own: return false
            case nil: return id == InputProfile.standardID
            }
        }
    }

    // MARK: - Standard

    public func saveStandard(_ profile: InputProfile) throws {
        var updated = profile
        updated.id = InputProfile.standardID
        updated.isBuiltIn = true
        try ensureDirectories()
        try encoder.encode(updated).write(to: standardURL, options: .atomic)
        standard = updated
    }

    public func resetStandard() throws {
        standard = .stockStandard
        if fileManager.fileExists(atPath: standardURL.path) {
            try fileManager.removeItem(at: standardURL)
        }
    }

    // MARK: - Shared profiles

    public func saveCustomProfile(_ profile: InputProfile) throws {
        precondition(!profile.isStandard, "Use saveStandard for the Standard profile")
        var updated = profile
        updated.isBuiltIn = false
        try ensureDirectories()
        try encoder.encode(updated).write(to: customProfileURL(forID: updated.id), options: .atomic)
        if let index = customProfiles.firstIndex(where: { $0.id == updated.id }) {
            customProfiles[index] = updated
        } else {
            customProfiles.append(updated)
        }
        sortCustomProfiles()
    }

    /// Deletes a shared profile. Games linked to it fall back to Standard.
    public func deleteCustomProfile(id: String) throws {
        customProfiles.removeAll { $0.id == id }
        let fileURL = customProfileURL(forID: id)
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
        for (gameID, assignment) in assignments {
            if case .linked(id) = assignment {
                try assign(nil, toGameID: gameID)
            }
        }
    }

    // MARK: - Per-game

    /// `nil` puts the game back on Standard.
    public func assign(_ assignment: GameProfileAssignment?, toGameID gameID: String) throws {
        let fileURL = overrideFileURL(forGameID: gameID)
        switch assignment {
        case nil, .linked(InputProfile.standardID):
            assignments.removeValue(forKey: gameID)
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.removeItem(at: fileURL)
            }
        case .linked(let id):
            try ensureDirectories()
            let record = GameAssignmentRecord(gameID: gameID, linkedProfileID: id, profile: nil)
            try encoder.encode(record).write(to: fileURL, options: .atomic)
            assignments[gameID] = .linked(profileID: id)
        case .own(var profile):
            profile.isBuiltIn = false
            profile.id = Self.ownProfileID(forGameID: gameID)
            try ensureDirectories()
            let record = GameAssignmentRecord(gameID: gameID, linkedProfileID: nil, profile: profile)
            try encoder.encode(record).write(to: fileURL, options: .atomic)
            assignments[gameID] = .own(profile)
        }
    }

    public static func ownProfileID(forGameID gameID: String) -> String { "game-\(gameID)" }

    // MARK: - Import / export

    public func exportJSON(for profile: InputProfile) throws -> Data {
        try encoder.encode(profile)
    }

    /// Decodes a profile with a fresh ID so it never overwrites an existing one.
    public func importJSON(_ data: Data) throws -> InputProfile {
        var profile = try decoder.decode(InputProfile.self, from: data)
        profile.id = UUID().uuidString
        profile.isBuiltIn = false
        return profile
    }

    // MARK: - Loading & migration

    public func reload() throws {
        try ensureDirectories()

        standard = .stockStandard
        if fileManager.fileExists(atPath: standardURL.path) {
            var loaded = try decoder.decode(InputProfile.self, from: Data(contentsOf: standardURL))
            loaded.id = InputProfile.standardID
            loaded.isBuiltIn = true
            standard = loaded
        }

        var loadedCustom: [InputProfile] = []
        for url in try jsonFiles(in: customProfilesDirectoryURL) {
            if let profile = try? decoder.decode(InputProfile.self, from: Data(contentsOf: url)) {
                loadedCustom.append(profile)
            }
        }
        customProfiles = loadedCustom
        sortCustomProfiles()

        var loadedAssignments: [String: GameProfileAssignment] = [:]
        var legacyRecordsToRewrite: [(String, InputProfile)] = []
        for url in try jsonFiles(in: overridesDirectoryURL) {
            guard let record = try? decoder.decode(GameAssignmentRecord.self, from: Data(contentsOf: url)) else { continue }
            if let linked = record.linkedProfileID {
                loadedAssignments[record.gameID] = .linked(profileID: linked)
            } else if let profile = record.profile {
                if Self.isUntouchedDoomSeed(gameID: record.gameID, profile: profile) {
                    try? fileManager.removeItem(at: url)
                    continue
                }
                if profile.isBuiltIn || profile.id != Self.ownProfileID(forGameID: record.gameID) {
                    legacyRecordsToRewrite.append((record.gameID, profile))
                }
                var own = profile
                own.isBuiltIn = false
                own.id = Self.ownProfileID(forGameID: record.gameID)
                loadedAssignments[record.gameID] = .own(own)
            }
        }
        assignments = loadedAssignments

        for (gameID, profile) in legacyRecordsToRewrite {
            try? assign(.own(profile), toGameID: gameID)
        }

        try migrateLegacyGlobalDefault()
    }

    /// The old app stored a "global default" that was always one of the gyro presets.
    /// Keep it as a shared profile so nothing is lost, and let Standard take over as the default.
    private func migrateLegacyGlobalDefault() throws {
        guard fileManager.fileExists(atPath: legacyGlobalDefaultURL.path) else { return }
        if let legacy = try? decoder.decode(InputProfile.self, from: Data(contentsOf: legacyGlobalDefaultURL)) {
            let baseName = legacy.name.components(separatedBy: " (").first ?? legacy.name
            let migrated = InputProfile(
                name: "\(baseName) (old default)",
                summary: legacy.summary,
                config: legacy.config
            )
            try saveCustomProfile(migrated)
        }
        try fileManager.removeItem(at: legacyGlobalDefaultURL)
    }

    private static func isUntouchedDoomSeed(gameID: String, profile: InputProfile) -> Bool {
        gameID == "doom-eternal" && profile.id == "preset-dual-stage-tactical" && profile.isBuiltIn
    }

    // MARK: - Paths

    private var standardURL: URL {
        directoryURL.appendingPathComponent("standard.json", isDirectory: false)
    }

    private var legacyGlobalDefaultURL: URL {
        directoryURL.appendingPathComponent("global_default.json", isDirectory: false)
    }

    private var overridesDirectoryURL: URL {
        directoryURL.appendingPathComponent("overrides", isDirectory: true)
    }

    private var customProfilesDirectoryURL: URL {
        directoryURL.appendingPathComponent("custom", isDirectory: true)
    }

    private func overrideFileURL(forGameID gameID: String) -> URL {
        overridesDirectoryURL.appendingPathComponent("\(safeFilename(gameID)).json", isDirectory: false)
    }

    private func customProfileURL(forID id: String) -> URL {
        customProfilesDirectoryURL.appendingPathComponent("\(safeFilename(id)).json", isDirectory: false)
    }

    private func jsonFiles(in directory: URL) throws -> [URL] {
        try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "json" }
    }

    private func sortCustomProfiles() {
        customProfiles.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func safeFilename(_ raw: String) -> String {
        let encoded = Data(raw.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return encoded.isEmpty ? "default" : encoded
    }

    private func ensureDirectories() throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: overridesDirectoryURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: customProfilesDirectoryURL, withIntermediateDirectories: true)
    }
}
