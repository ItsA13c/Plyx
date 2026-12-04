import Foundation
import Security
import XCTest
@testable import PlyxMoonlight

final class MoonlightControlPlaneTests: XCTestCase {

    // MARK: - Certificate Store & X.509 DER/PEM Tests

    func testCertificateGenerationPersistenceAndSignVerifyRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlyxMoonlightTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try MoonlightCertificateStore(directory: tempDir)

        // 16 lowercase hex chars for uniqueID
        XCTAssertEqual(store.uniqueID.count, 16)
        XCTAssertTrue(store.uniqueID.allSatisfy { $0.isHexDigit })

        // Valid PEM & DER
        let pemString = try XCTUnwrap(String(data: store.certificatePEM, encoding: .utf8))
        XCTAssertTrue(pemString.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        XCTAssertTrue(pemString.contains("-----END CERTIFICATE-----"))
        XCTAssertFalse(store.certificateDER.isEmpty)
        XCTAssertEqual(store.certificateHex.count, store.certificatePEM.count * 2)

        // Security.framework SecCertificate + SecIdentity creation
        let secCert = SecCertificateCreateWithData(nil, store.certificateDER as CFData)
        XCTAssertNotNil(secCert)
        let identity = try store.createClientIdentity()
        XCTAssertNotNil(identity)

        // Signature bytes extracted from DER should be 256 bytes for RSA-2048
        XCTAssertEqual(store.certificateSignature.count, 256)

        // Sign and verify round-trip
        let payload = Data("Plyx-Moonlight-Test-Payload-12345".utf8)
        let signature = try store.signSHA256(payload)
        XCTAssertEqual(signature.count, 256)
        XCTAssertTrue(store.verifySignature(signature, for: payload, certificatePEM: store.certificatePEM))
        XCTAssertFalse(store.verifySignature(signature, for: Data("tampered".utf8), certificatePEM: store.certificatePEM))

        // Persistence reload produces identical uniqueID and certificate
        let reloaded = try MoonlightCertificateStore(directory: tempDir)
        XCTAssertEqual(reloaded.uniqueID, store.uniqueID)
        XCTAssertEqual(reloaded.certificatePEM, store.certificatePEM)
        XCTAssertEqual(reloaded.certificateDER, store.certificateDER)
        XCTAssertTrue(reloaded.verifySignature(signature, for: payload, certificatePEM: reloaded.certificatePEM))
    }

    // MARK: - XML Parsing Tests

    func testParseServerInfoXMLForSunshineHost() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <root status_code="200">
          <hostname>ALEC-DESKTOP</hostname>
          <appversion>7.1.431.-1</appversion>
          <GfeVersion>3.23.0.74</GfeVersion>
          <uniqueid>0123456789ABCDEF</uniqueid>
          <HttpsPort>47984</HttpsPort>
          <ExternalPort>47984</ExternalPort>
          <PairStatus>1</PairStatus>
          <currentgame>1001</currentgame>
          <ServerCodecModeSupport>197377</ServerCodecModeSupport>
          <state>SUNSHINE_SERVER_BUSY</state>
        </root>
        """

        let info = try MoonlightHTTPClient.parseServerInfoXML(Data(xml.utf8))
        XCTAssertEqual(info.hostname, "ALEC-DESKTOP")
        XCTAssertEqual(info.uniqueID, "0123456789ABCDEF")
        XCTAssertEqual(info.appVersion, "7.1.431.-1")
        XCTAssertEqual(info.gfeVersion, "3.23.0.74")
        XCTAssertEqual(info.httpsPort, 47984)
        XCTAssertTrue(info.pairStatus)
        XCTAssertEqual(info.currentGame, 1001)
        XCTAssertEqual(info.serverCodecModeSupport, 197377)
        XCTAssertTrue(info.isSunshine)
    }

    func testBuildLaunchQueryItemsIncludesCoreverLocalAudioAndGamepadMap() {
        let settings = MoonlightStreamSettings(width: 2622, height: 1206, fps: 120, bitrateKbps: 50_000, enableHDR: true)
        let items = MoonlightHTTPClient.buildLaunchQueryItems(
            baseItems: [URLQueryItem(name: "uniqueid", value: "0123456789abcdef")],
            appId: 1091500,
            settings: settings,
            aesKey: Data(repeating: 0xAB, count: 16),
            rikeyId: 42
        )
        let dict = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(dict["appid"], "1091500")
        XCTAssertEqual(dict["mode"], "2622x1206x120")
        XCTAssertEqual(dict["corever"], "1")
        XCTAssertEqual(dict["localAudioPlayMode"], "0")
        XCTAssertEqual(dict["gcmap"], "1")
        XCTAssertEqual(dict["hdrMode"], "1")
        XCTAssertEqual(dict["surroundAudioInfo"], "196610")
        XCTAssertEqual(dict["rikeyid"], "42")
    }

    func testParseAppListXML() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <root status_code="200">
          <App>
            <IsHdrSupported>1</IsHdrSupported>
            <AppTitle>Cyberpunk 2077</AppTitle>
            <ID>1091500</ID>
          </App>
          <App>
            <IsHdrSupported>0</IsHdrSupported>
            <AppTitle>Desktop</AppTitle>
            <ID>881448767</ID>
          </App>
        </root>
        """

        let apps = try MoonlightHTTPClient.parseAppListXML(Data(xml.utf8))
        XCTAssertEqual(apps.count, 2)
        XCTAssertEqual(apps[0], MoonlightApp(id: 1091500, title: "Cyberpunk 2077", isHDRSupported: true))
        XCTAssertEqual(apps[1], MoonlightApp(id: 881448767, title: "Desktop", isHDRSupported: false))
    }

    func testParseLaunchSessionURL() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <root status_code="200">
          <sessionUrl0>rtsp://192.168.1.50:48010</sessionUrl0>
          <gamesession>1</gamesession>
        </root>
        """

        let sessionURL = try MoonlightHTTPClient.parseLaunchSessionURL(Data(xml.utf8))
        XCTAssertEqual(sessionURL, "rtsp://192.168.1.50:48010")
    }

    func testParseXMLThrowsOnNon200Status() {
        let xml = #"<root status_code="401" status_message="Unauthorized"/>"#
        XCTAssertThrowsError(try MoonlightHTTPClient.parseAppListXML(Data(xml.utf8))) { error in
            XCTAssertEqual(error as? MoonlightError, .httpError(401))
        }
    }

    // MARK: - Pairing Crypto & PIN Tests

    func testGenerateRandomPINFormat() {
        for _ in 0..<25 {
            let pin = MoonlightPairingClient.generateRandomPIN()
            XCTAssertEqual(pin.count, 4)
            XCTAssertTrue(pin.allSatisfy(\.isNumber))
        }
    }

    func testPairingAESKeyDerivationAndAES128ECBRoundTrip() throws {
        // Known vector: SHA-256(salt + "1234")[0..<16]
        let salt = Data((0..<16).map { UInt8($0) })
        let key = MoonlightPairingClient.derivePairingAESKey(salt: salt, pin: "1234")
        XCTAssertEqual(key.count, 16)

        // Verify deterministic derivation
        let key2 = MoonlightPairingClient.derivePairingAESKey(salt: salt, pin: "1234")
        XCTAssertEqual(key, key2)
        XCTAssertNotEqual(key, MoonlightPairingClient.derivePairingAESKey(salt: salt, pin: "4321"))

        // AES-128-ECB encrypt/decrypt round-trip on 48-byte challenge response
        let plaintext = Data((0..<48).map { UInt8($0 * 3 & 0xFF) })
        let ciphertext = try MoonlightPairingClient.aes128ECBEncrypt(plaintext, key: key)
        XCTAssertEqual(ciphertext.count, 48)
        XCTAssertNotEqual(ciphertext, plaintext)

        let decrypted = try MoonlightPairingClient.aes128ECBDecrypt(ciphertext, key: key)
        XCTAssertEqual(decrypted, plaintext)
    }
}
