import XCTest
import PlyxInputEngine
@testable import PlyxProfiles

final class ProfileStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlyxProfilesTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    private func fpsProfile(trigger: TriggerSide = .left) -> InputProfile {
        var config = InputEngineConfig.standard
        config.gyroEnabled = true
        config.twoStageTrigger = TwoStageTriggerConfig(enabled: true, trigger: trigger)
        return InputProfile(id: "fps", name: "FPS", config: config)
    }

    func testFreshStoreDefaultsEveryGameToStockStandard() {
        let store = ProfileStore(directoryURL: tempDirectory)
        XCTAssertEqual(store.standard, .stockStandard)
        XCTAssertFalse(store.standard.config.gyroEnabled)
        XCTAssertEqual(store.resolvedProfile(forGameID: "halo"), .stockStandard)
        XCTAssertEqual(store.library.map(\.id), [InputProfile.standardID])
        XCTAssertTrue(store.assignments.isEmpty, "No games are seeded with profiles")
    }

    func testEditAndResetStandard() throws {
        let store = ProfileStore(directoryURL: tempDirectory)
        var edited = store.standard
        edited.config.bindings.set(.control(.b), for: .a)
        try store.saveStandard(edited)

        XCTAssertEqual(ProfileStore(directoryURL: tempDirectory).standard.config.bindings.target(for: .a), .control(.b))

        try store.resetStandard()
        XCTAssertEqual(store.standard, .stockStandard)
        XCTAssertEqual(ProfileStore(directoryURL: tempDirectory).standard, .stockStandard)
    }

    func testSharedProfileLinkedByManyGamesWithPerGameOwnProfile() throws {
        let store = ProfileStore(directoryURL: tempDirectory)
        try store.saveCustomProfile(fpsProfile())
        try store.assign(.linked(profileID: "fps"), toGameID: "halo")
        try store.assign(.linked(profileID: "fps"), toGameID: "doom")

        var titanfall = fpsProfile(trigger: .right)
        titanfall.name = "Titanfall 2"
        try store.assign(.own(titanfall), toGameID: "titanfall")

        // Editing FPS reaches every linked game but not the game with its own profile.
        var fps = try XCTUnwrap(store.profile(withID: "fps"))
        fps.config.shaping.sensitivityX = 3.0
        try store.saveCustomProfile(fps)

        let fresh = ProfileStore(directoryURL: tempDirectory)
        XCTAssertEqual(fresh.resolvedProfile(forGameID: "halo").config.shaping.sensitivityX, 3.0)
        XCTAssertEqual(fresh.resolvedProfile(forGameID: "doom").id, "fps")
        let own = fresh.resolvedProfile(forGameID: "titanfall")
        XCTAssertEqual(own.id, ProfileStore.ownProfileID(forGameID: "titanfall"))
        XCTAssertEqual(own.config.twoStageTrigger.trigger, .right)
        XCTAssertNotEqual(own.config.shaping.sensitivityX, 3.0)
        XCTAssertEqual(fresh.resolvedProfile(forGameID: "other"), .stockStandard)

        XCTAssertEqual(
            Set(fresh.gameIDs(usingSharedProfile: "fps", among: ["halo", "doom", "titanfall", "other"])),
            ["halo", "doom"]
        )
        XCTAssertEqual(fresh.gameIDs(usingSharedProfile: InputProfile.standardID, among: ["halo", "other"]), ["other"])
    }

    func testDeletingSharedProfileFallsBackToStandard() throws {
        let store = ProfileStore(directoryURL: tempDirectory)
        try store.saveCustomProfile(fpsProfile())
        try store.assign(.linked(profileID: "fps"), toGameID: "halo")
        try store.deleteCustomProfile(id: "fps")

        XCTAssertNil(store.assignment(forGameID: "halo"))
        let fresh = ProfileStore(directoryURL: tempDirectory)
        XCTAssertTrue(fresh.customProfiles.isEmpty)
        XCTAssertEqual(fresh.resolvedProfile(forGameID: "halo"), .stockStandard)
    }

    func testAssigningStandardOrNilClearsAndSpecialCharacterIDs() throws {
        let store = ProfileStore(directoryURL: tempDirectory)
        let gameID = "steam/app:782330 (DOOM)"
        try store.assign(.own(fpsProfile()), toGameID: gameID)
        XCTAssertNotNil(ProfileStore(directoryURL: tempDirectory).assignment(forGameID: gameID))

        try store.assign(.linked(profileID: InputProfile.standardID), toGameID: gameID)
        XCTAssertNil(store.assignment(forGameID: gameID))
        XCTAssertNil(ProfileStore(directoryURL: tempDirectory).assignment(forGameID: gameID))
    }

    func testImportGetsFreshIDAndExportRoundTrips() throws {
        let store = ProfileStore(directoryURL: tempDirectory)
        let data = try store.exportJSON(for: fpsProfile())
        let imported = try store.importJSON(data)
        XCTAssertNotEqual(imported.id, "fps")
        XCTAssertEqual(imported.name, "FPS")
        XCTAssertEqual(imported.config, fpsProfile().config)
    }

    func testLegacyFilesMigrate() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: tempDirectory.appendingPathComponent("overrides"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDirectory.appendingPathComponent("custom"), withIntermediateDirectories: true)

        func legacyConfig(_ mode: String, _ button: String = "leftShoulder") -> String {
            """
            {"outputMode":"rightStick","coordinateSpace":"playerSpace","activationMode":"\(mode)","activationButton":"\(button)",
             "twoStageTrigger":{"enabled":true,"trigger":"left","softPullThreshold":0.15,"fullPullThreshold":0.85,"hysteresis":0.03,"suppressTriggerInSoftZone":false,"hapticsEnabled":true},
             "shaping":{"sensitivityX":1.8,"sensitivityY":1.6,"invertX":false,"invertY":false,"antiDeadzone":0.14,"antiDeadzoneShape":"circular","outerDeadzone":0.98,"responseCurveExponent":1,"steadyAimThreshold":0.18,"steadyAimSmoothing":0.35,"stickDeadzone":0.05,"mousePixelsPerRadian":420},
             "autoCalibrationEnabled":true}
            """
        }
        func legacyProfile(id: String, name: String, builtIn: Bool, _ config: String) -> String {
            #"{"id":"\#(id)","name":"\#(name)","summary":"","isBuiltIn":\#(builtIn),"updatedAt":"2026-01-01T00:00:00Z","config":\#(config)}"#
        }

        // Old global default (a preset) → becomes a shared profile; Standard takes over.
        try Data(legacyProfile(id: "global-default", name: "Universal FPS (Soft-Pull ADS)", builtIn: false, legacyConfig("softPullTrigger")).utf8)
            .write(to: tempDirectory.appendingPathComponent("global_default.json"))
        // A user override → own profile.
        try Data(#"{"gameID":"halo","profile":\#(legacyProfile(id: "override-halo", name: "Halo Profile", builtIn: false, legacyConfig("holdButton", "rightShoulder")))}"#.utf8)
            .write(to: tempDirectory.appendingPathComponent("overrides/halo.json"))
        // The silent DOOM seed → removed.
        try Data(#"{"gameID":"doom-eternal","profile":\#(legacyProfile(id: "preset-dual-stage-tactical", name: "Dual-Stage Tactical (DOOM)", builtIn: true, legacyConfig("softPullTrigger")))}"#.utf8)
            .write(to: tempDirectory.appendingPathComponent("overrides/doom.json"))

        let store = ProfileStore(directoryURL: tempDirectory)
        XCTAssertEqual(store.standard, .stockStandard)
        XCTAssertFalse(fm.fileExists(atPath: tempDirectory.appendingPathComponent("global_default.json").path))
        XCTAssertEqual(store.customProfiles.map(\.name), ["Universal FPS (old default)"])
        XCTAssertTrue(store.customProfiles[0].config.gyroEnabled)

        guard case .own(let halo)? = store.assignment(forGameID: "halo") else { return XCTFail("halo should keep its own profile") }
        XCTAssertEqual(halo.config.bindings.target(for: .rightShoulder), .gyroHold)
        XCTAssertNil(store.assignment(forGameID: "doom-eternal"))

        // Migration is stable across reloads.
        let again = ProfileStore(directoryURL: tempDirectory)
        XCTAssertEqual(again.customProfiles.count, 1)
        XCTAssertEqual(again.resolvedProfile(forGameID: "halo"), halo)
    }
}
