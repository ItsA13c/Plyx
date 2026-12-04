import CellWarpFFI
import CoreGraphics
import XCTest
@testable import PlyxCellWarp
import PlyxInputEngine

final class PlyxCellWarpUnitTests: XCTestCase {
    func testResolvedSizeMatchesPanelAspect() {
        var s = CellWarpStreamSettings()
        // iPhone 15/16 Pro panel, portrait-reported like UIScreen.nativeBounds.
        let size = s.resolvedSize(nativeSize: CGSize(width: 1179, height: 2556))
        XCTAssertEqual(size.height, 720)
        XCTAssertEqual(size.width, 1560)
        s.matchDeviceAspect = false
        XCTAssertEqual(s.resolvedSize(nativeSize: .zero).width, 1280)
    }

    func testInputMapperFlipsYAndMapsButtons() {
        var state = ProcessedInputState.neutral
        state.leftStick = Vec2(x: 1, y: 1)
        state.rightStick = Vec2(x: -1, y: -0.5)
        state.leftTrigger = 0.5
        state.pressedButtons = [.a, .menu, .rightTriggerDigital]
        let m = CellWarpInputMapper.map(state)
        XCTAssertEqual(m.lx, 32767)
        XCTAssertEqual(m.ly, -32768) // up on the phone = negative Y for the host's evdev pad
        XCTAssertEqual(m.rx, -32768)
        XCTAssertEqual(m.ry, 16384)
        XCTAssertEqual(m.lt, 128)
        XCTAssertEqual(m.rt, 255)
        XCTAssertEqual(m.buttons, CellWarpInputMapper.Button.south | CellWarpInputMapper.Button.start)
    }

    func testNALSplitterHandlesThreeAndFourByteStartCodes() {
        let bytes: [UInt8] = [0, 0, 0, 1, 0x40, 0x01, 0xAA, 0, 0, 1, 0x42, 0x01, 0xBB, 0, 0, 0, 1, 0x26, 0x01, 0xCC]
        bytes.withUnsafeBufferPointer { buf in
            let units = CellWarpVideoDecoder.nalUnits(in: buf).map { Array($0) }
            XCTAssertEqual(units, [[0x40, 0x01, 0xAA], [0x42, 0x01, 0xBB], [0x26, 0x01, 0xCC]])
        }
    }

    func testAddressResolution() throws {
        XCTAssertEqual(try CellWarpAddress.resolve("192.168.1.5"), "192.168.1.5:47990")
        XCTAssertEqual(try CellWarpAddress.resolve(" 10.0.0.2:5000 "), "10.0.0.2:5000")
        XCTAssertThrowsError(try CellWarpAddress.resolve(""))
    }
}

/// Live test against a running cellwarp-host. Skipped unless the runner sets
/// TEST_RUNNER_CELLWARP_HOST (e.g. 192.168.12.151:47990) and
/// TEST_RUNNER_CELLWARP_PIN; someone approves that PIN on the host meanwhile.
/// Does not launch a game: it streams whatever the host's headless display shows.
final class PlyxCellWarpLiveTests: XCTestCase {
    func testPairConnectAppsAudioAndDecode() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["CELLWARP_HOST"], let pin = env["CELLWARP_PIN"] else {
            throw XCTSkip("set TEST_RUNNER_CELLWARP_HOST / TEST_RUNNER_CELLWARP_PIN to run")
        }
        // Fresh identity (no Keychain in a hostless test bundle).
        let identity = try CellWarpIdentityStore.generate(commonName: "Plyx-test")
        print("CELLWARP_TEST_CLIENT_FP=\(identity.fingerprint)")

        let fingerprint = try await CellWarpClient.pair(
            address: address, deviceName: "Plyx Simulator test", pin: pin, identity: identity, timeout: 90
        )
        XCTAssertEqual(fingerprint.count, 64)
        let host = CellWarpHost(name: "test", address: address, fingerprint: fingerprint)

        let connection = try await CellWarpClient.connect(
            host: host, deviceName: "Plyx Simulator test", identity: identity,
            video: CellWarpVideoRequest(width: 1560, height: 720, fps: 60, bitrateKbps: 4000)
        )
        XCTAssertGreaterThanOrEqual(connection.protocolVersion, 2)
        print("CELLWARP_TEST negotiated \(connection.negotiatedWidth)x\(connection.negotiatedHeight)@\(connection.negotiatedFPS)")

        let applied = try connection.offerVirtualOutput(width: 1560, height: 720, refreshHz: 120)
        print("CELLWARP_TEST virtual output \(applied)")
        XCTAssertEqual(applied.width, 1560)
        XCTAssertEqual(applied.height, 720)

        let info = try connection.query()
        print("CELLWARP_TEST session resumed=\(info.resumed) linger=\(info.lingerSecs) app=\(info.app.state)")
        XCTAssertTrue(info.canLaunchApps)

        let apps = try connection.listApps()
        print("CELLWARP_TEST apps=\(apps.count) first=\(apps.first?.name ?? "-")")
        XCTAssertFalse(apps.isEmpty)
        if let withCover = apps.first(where: { $0.coverEtag != 0 }) {
            let cover = try connection.cover(appID: withCover.id)
            print("CELLWARP_TEST cover \(withCover.id) bytes=\(cover?.count ?? 0)")
            XCTAssertGreaterThan(cover?.count ?? 0, 10_000)
        }

        let audio = try connection.negotiateAudio(bitrateKbps: 48)
        print("CELLWARP_TEST audio enabled=\(audio.enabled) \(audio.sample_rate_hz)Hz ch=\(audio.channels)")
        XCTAssertTrue(audio.enabled)
        let player = CellWarpAudioPlayer(config: audio)
        XCTAssertNotNil(player, "Opus AudioConverter should be available")

        // Run the real engine for a few seconds and count decoded frames.
        let decoder = CellWarpVideoDecoder()
        let engine = CellWarpStreamEngine(connection: connection, decoder: decoder, audio: nil)
        engine.start()
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline { try await Task.sleep(nanoseconds: 200_000_000) }
        let decoded = decoder.decodedFrames
        print("CELLWARP_TEST decoded=\(decoded) skipped=\(engine.skippedFrames) errors=\(engine.decodeErrors) size=\(decoder.videoSize)")
        engine.stop(endSession: false)
        XCTAssertGreaterThan(decoded, 30, "expected a few seconds of decoded HEVC frames")
        XCTAssertEqual(engine.decodeErrors, 0)
    }
}
