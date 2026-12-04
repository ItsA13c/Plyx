import CMoonlightCommon
import Foundation
import PlyxInputEngine
@testable import PlyxMoonlight
import XCTest

final class MoonlightCoreTests: XCTestCase {
    // MARK: - AppleCryptoBridge (CryptoKit AES-GCM)

    func testAppleCryptoBridgeAESGCMRoundTrip12ByteAnd16ByteIV() throws {
        let key = Data((0..<16).map { UInt8($0 + 1) })
        let plaintext = Data("Plyx AES-GCM test payload 12345".utf8)

        for ivLength in [12, 16] {
            let iv = Data((0..<ivLength).map { UInt8($0 ^ 0x5A) })
            let sealed = AppleCryptoBridge.encryptAESGCM(
                key: key,
                iv: iv,
                plaintext: plaintext,
                tagLength: 16
            )
            let box = try XCTUnwrap(sealed)
            XCTAssertEqual(box.ciphertext.count, plaintext.count)
            XCTAssertEqual(box.tag.count, 16)

            let opened = AppleCryptoBridge.decryptAESGCM(
                key: key,
                iv: iv,
                ciphertext: box.ciphertext,
                tag: box.tag
            )
            XCTAssertEqual(opened, plaintext)

            // Tampered tag must fail authentication.
            var badTag = box.tag
            badTag[0] ^= 0xFF
            XCTAssertNil(
                AppleCryptoBridge.decryptAESGCM(
                    key: key,
                    iv: iv,
                    ciphertext: box.ciphertext,
                    tag: badTag
                )
            )
        }
    }

    // MARK: - PlatformCryptoApple (CMoonlightCommon C ABI)

    func testPltGenerateRandomDataProducesNonZeroEntropy() {
        var bytes = [UInt8](repeating: 0, count: 32)
        PltGenerateRandomData(&bytes, Int32(bytes.count))
        XCTAssertTrue(bytes.contains { $0 != 0 })
    }

    func testPltAESCBCPadToBlockSizeChainedEncryptionAndDecrypt() throws {
        let encCtx = try XCTUnwrap(PltCreateCryptoContext(0))
        let decCtx = try XCTUnwrap(PltCreateCryptoContext(0))
        defer {
            PltDestroyCryptoContext(encCtx)
            PltDestroyCryptoContext(decCtx)
        }

        var key: [UInt8] = Array(1...16)
        var iv: [UInt8] = Array(repeating: 0x22, count: 16)

        // InputStream.c uses CIPHER_FLAG_PAD_TO_BLOCK_SIZE with caller buffer sized to ROUND_TO_PKCS7_PADDED_LEN
        let msg = Array("Hello Moonlight CBC!".utf8)
        let paddedCapacity = ((msg.count / 16) + 1) * 16
        var paddedInput = msg + [UInt8](repeating: 0, count: paddedCapacity - msg.count)
        var ciphertext = [UInt8](repeating: 0, count: paddedCapacity)
        var cipherLen: Int32 = 0

        let encOK = PltEncryptMessage(
            encCtx,
            ALGORITHM_AES_CBC,
            CIPHER_FLAG_PAD_TO_BLOCK_SIZE,
            &key,
            16,
            &iv,
            16,
            nil,
            0,
            &paddedInput,
            Int32(msg.count),
            &ciphertext,
            &cipherLen
        )
        XCTAssertTrue(encOK)
        XCTAssertEqual(Int(cipherLen), paddedCapacity)

        // Decrypt with CIPHER_FLAG_RESET_IV | CIPHER_FLAG_FINISH (AudioStream.c pattern)
        var decrypted = [UInt8](repeating: 0, count: paddedCapacity + 16)
        var decryptedLen: Int32 = 0
        let decOK = PltDecryptMessage(
            decCtx,
            ALGORITHM_AES_CBC,
            CIPHER_FLAG_RESET_IV | CIPHER_FLAG_FINISH,
            0,
            1,
            &key,
            16,
            &iv,
            16,
            nil,
            0,
            &ciphertext,
            cipherLen,
            &decrypted,
            &decryptedLen
        )
        XCTAssertTrue(decOK)
        XCTAssertEqual(Array(decrypted.prefix(Int(decryptedLen))), msg)
    }

    func testPltAESCBCEncryptAndDecryptWithResetIVAndFinishAcrossMultiplePackets() throws {
        let encCtx = try XCTUnwrap(PltCreateCryptoContext(0))
        let decCtx = try XCTUnwrap(PltCreateCryptoContext(0))
        defer {
            PltDestroyCryptoContext(encCtx)
            PltDestroyCryptoContext(decCtx)
        }

        var key: [UInt8] = Array(10..<26)

        for packetIndex in UInt8(1)...4 {
            var iv: [UInt8] = [packetIndex] + [UInt8](repeating: 0, count: 15)
            var plaintext = Array("Audio packet #\(packetIndex)".utf8)
            let outCap = ((plaintext.count / 16) + 1) * 16
            var ciphertext = [UInt8](repeating: 0, count: outCap)
            var cipherLen: Int32 = 0

            XCTAssertTrue(
                PltEncryptMessage(
                    encCtx,
                    ALGORITHM_AES_CBC,
                    CIPHER_FLAG_RESET_IV | CIPHER_FLAG_FINISH,
                    &key,
                    16,
                    &iv,
                    16,
                    nil,
                    0,
                    &plaintext,
                    Int32(plaintext.count),
                    &ciphertext,
                    &cipherLen
                )
            )

            var decrypted = [UInt8](repeating: 0, count: outCap + 16)
            var decLen: Int32 = 0
            XCTAssertTrue(
                PltDecryptMessage(
                    decCtx,
                    ALGORITHM_AES_CBC,
                    CIPHER_FLAG_RESET_IV | CIPHER_FLAG_FINISH,
                    0,
                    UInt32(packetIndex),
                    &key,
                    16,
                    &iv,
                    16,
                    nil,
                    0,
                    &ciphertext,
                    cipherLen,
                    &decrypted,
                    &decLen
                )
            )
            XCTAssertEqual(Array(decrypted.prefix(Int(decLen))), plaintext)
        }
    }

    func testPltAESGCMAndReplayWindowProtection() throws {
        let encCtx = try XCTUnwrap(PltCreateCryptoContext(0))
        let decCtx = try XCTUnwrap(PltCreateCryptoContext(2))
        defer {
            PltDestroyCryptoContext(encCtx)
            PltDestroyCryptoContext(decCtx)
        }

        var key: [UInt8] = Array(0..<16)

        func encryptPacket(seq: UInt32, text: String) -> (iv: [UInt8], tag: [UInt8], cipher: [UInt8], plain: [UInt8]) {
            var iv = [UInt8](repeating: 0, count: 12)
            iv[0] = UInt8(seq & 0xFF)
            iv[1] = UInt8((seq >> 8) & 0xFF)
            iv[2] = UInt8((seq >> 16) & 0xFF)
            iv[3] = UInt8((seq >> 24) & 0xFF)
            iv[10] = 0x48
            iv[11] = 0x43

            var plain = Array(text.utf8)
            var cipher = [UInt8](repeating: 0, count: plain.count)
            var tag = [UInt8](repeating: 0, count: 16)
            var cipherLen: Int32 = 0

            let ok = PltEncryptMessage(
                encCtx,
                ALGORITHM_AES_GCM,
                0,
                &key,
                16,
                &iv,
                12,
                &tag,
                16,
                &plain,
                Int32(plain.count),
                &cipher,
                &cipherLen
            )
            XCTAssertTrue(ok)
            XCTAssertEqual(Int(cipherLen), plain.count)
            return (iv, tag, cipher, plain)
        }

        func decryptPacket(seq: UInt32, flags: Int32 = 0, windowIndex: UInt8 = 0, packet: (iv: [UInt8], tag: [UInt8], cipher: [UInt8], plain: [UInt8])) -> Bool {
            var iv = packet.iv
            var tag = packet.tag
            var cipher = packet.cipher
            var out = [UInt8](repeating: 0, count: cipher.count)
            var outLen: Int32 = 0
            let ok = PltDecryptMessage(
                decCtx,
                ALGORITHM_AES_GCM,
                flags,
                windowIndex,
                seq,
                &key,
                16,
                &iv,
                12,
                &tag,
                16,
                &cipher,
                Int32(cipher.count),
                &out,
                &outLen
            )
            if ok {
                XCTAssertEqual(Array(out.prefix(Int(outLen))), packet.plain)
            }
            return ok
        }

        let p100 = encryptPacket(seq: 100, text: "packet-100")
        let p102 = encryptPacket(seq: 102, text: "packet-102")
        let p101 = encryptPacket(seq: 101, text: "packet-101")
        let p700 = encryptPacket(seq: 700, text: "packet-700")

        // First delivery of seq 100 succeeds; replay fails.
        XCTAssertTrue(decryptPacket(seq: 100, packet: p100))
        XCTAssertFalse(decryptPacket(seq: 100, packet: p100))

        // Out-of-order seq 102 then seq 101 both succeed, then replays fail.
        XCTAssertTrue(decryptPacket(seq: 102, packet: p102))
        XCTAssertTrue(decryptPacket(seq: 101, packet: p101))
        XCTAssertFalse(decryptPacket(seq: 101, packet: p101))
        XCTAssertFalse(decryptPacket(seq: 102, packet: p102))

        // Advance past 512-bit window, then old seq 100 (offset 600 >= 512) must fail.
        XCTAssertTrue(decryptPacket(seq: 700, packet: p700))
        XCTAssertFalse(decryptPacket(seq: 100, packet: p100))

        // CIPHER_FLAG_NO_REPLAY_CHECK bypasses replay window check.
        XCTAssertTrue(decryptPacket(seq: 700, flags: CIPHER_FLAG_NO_REPLAY_CHECK, packet: p700))
    }

    // MARK: - MoonlightInputMapper

    func testControllerButtonStickAndTriggerMapping() {
        let state = ProcessedInputState(
            leftStick: Vec2(x: -1.0, y: 1.0),
            rightStick: Vec2(x: 0.5, y: -0.5),
            leftTrigger: 0.5,
            rightTrigger: 1.0,
            pressedButtons: [.a, .x, .dpadUp, .leftShoulder, .menu, .home],
            gyroActive: false,
            triggerStage: .idle,
            detentEvent: nil,
            rawGyro2D: .zero,
            shapedGyroStickDelta: .zero,
            mouseDelta: .zero,
            ds4Motion: .zero,
            estimatedBias: .zero,
            timestamp: 1.0
        )

        let mapped = MoonlightInputMapper.map(state, outputMode: .rightStick)
        XCTAssertNil(mapped.ds4Motion)
        XCTAssertNil(mapped.mouseDelta)

        let expectedFlags = Int32(A_FLAG | X_FLAG | UP_FLAG | LB_FLAG | PLAY_FLAG | SPECIAL_FLAG)
        XCTAssertEqual(mapped.controller.buttonFlags, expectedFlags)
        XCTAssertEqual(mapped.controller.leftTrigger, 128)
        XCTAssertEqual(mapped.controller.rightTrigger, 255)
        XCTAssertEqual(mapped.controller.leftStickX, Int16.min)
        XCTAssertEqual(mapped.controller.leftStickY, Int16.max)
        XCTAssertEqual(mapped.controller.rightStickX, 16384)
        XCTAssertEqual(mapped.controller.rightStickY, -16384)
    }

    func testDS4MotionAndRelativeMouseModes() {
        let motion = DS4MotionPacket(
            gyroDegPerSec: Vec3(x: 120, y: -45, z: 10),
            accelMetersPerSecSq: Vec3(x: 0, y: 9.81, z: 0)
        )
        let ds4State = ProcessedInputState(
            leftStick: .zero,
            rightStick: .zero,
            leftTrigger: 0,
            rightTrigger: 0,
            pressedButtons: [.rightTriggerDigital],
            gyroActive: true,
            triggerStage: .fullPull,
            detentEvent: nil,
            rawGyro2D: .zero,
            shapedGyroStickDelta: .zero,
            mouseDelta: Vec2(x: 14, y: 6),
            ds4Motion: motion,
            estimatedBias: .zero,
            timestamp: 2.0
        )

        let mappedDS4 = MoonlightInputMapper.map(ds4State, outputMode: .nativeDS4Motion)
        XCTAssertEqual(mappedDS4.ds4Motion, motion)
        XCTAssertNil(mappedDS4.mouseDelta)
        XCTAssertEqual(mappedDS4.controller.rightTrigger, 255)

        let mappedMouse = MoonlightInputMapper.map(ds4State, outputMode: .relativeMouse)
        XCTAssertNil(mappedMouse.ds4Motion)
        XCTAssertEqual(mappedMouse.mouseDelta, MoonlightMouseDeltaPacket(dx: 14, dy: -6))
    }

    // MARK: - Annex-B Multi-Packet NALU Reassembly

    func testAnnexBConverterPreservesSingleLargeSliceAcrossMultipleRTPFragments() {
        // Simulate a 4,096-byte HEVC/H.264 slice split across four 1KB RTP chunks plus a second 3-byte-start-code slice.
        let slice1Payload = Data((0..<4096).map { UInt8(($0 % 250) + 5) })
        let slice2Payload = Data([0x26, 0x01, 0xAA, 0xBB, 0xCC, 0xDD])

        var rawStream = Data([0x00, 0x00, 0x00, 0x01])
        rawStream.append(slice1Payload)
        rawStream.append(contentsOf: [0x00, 0x00, 0x01])
        rawStream.append(slice2Payload)

        let avcc = MoonlightAnnexBParser.convertToLengthPrefixed(rawStream)
        // Expected: [4-byte len 4096][slice1][4-byte len 6][slice2]
        XCTAssertEqual(avcc.count, 4 + slice1Payload.count + 4 + slice2Payload.count)

        let len1 = avcc.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        XCTAssertEqual(len1, UInt32(slice1Payload.count))
        XCTAssertEqual(avcc[4..<(4 + slice1Payload.count)], slice1Payload)

        let offset2 = 4 + slice1Payload.count
        let len2 = avcc[offset2..<(offset2 + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        XCTAssertEqual(len2, UInt32(slice2Payload.count))
        XCTAssertEqual(avcc[(offset2 + 4)...], slice2Payload)
    }

    func testMoonlightMouseButtonMappingMatchesLimelightConstants() {
        XCTAssertEqual(MoonlightMouseButton.left.cValue, Int32(BUTTON_LEFT))
        XCTAssertEqual(MoonlightMouseButton.right.cValue, Int32(BUTTON_RIGHT))
        XCTAssertEqual(MoonlightMouseButton.middle.cValue, Int32(BUTTON_MIDDLE))
    }
}
