import CommonCrypto
import CryptoKit
import Foundation

/// Implements the 5-stage Sunshine / GameStream 4-digit PIN pairing flow.
public final class MoonlightPairingClient: Sendable {
    private let certificateStore: MoonlightCertificateStore
    private let httpClient: MoonlightHTTPClient

    public init(certificateStore: MoonlightCertificateStore, httpClient: MoonlightHTTPClient? = nil) {
        self.certificateStore = certificateStore
        self.httpClient = httpClient ?? MoonlightHTTPClient(certificateStore: certificateStore)
    }

    /// Generates a random 4-digit zero-padded pairing PIN (`"0000"..."9999"`).
    public static func generateRandomPIN() -> String {
        String(format: "%04d", Int.random(in: 0...9999))
    }

    /// Derives the 16-byte AES-128 pairing key via `SHA-256(salt + pinUTF8)[0..<16]` (Gen 7 / Sunshine).
    public static func derivePairingAESKey(salt: Data, pin: String) -> Data {
        var input = salt
        input.append(Data(pin.utf8))
        let digest = SHA256.hash(data: input)
        return Data(digest.prefix(16))
    }

    /// Encrypts block-aligned plaintext using AES-128-ECB with no padding.
    public static func aes128ECBEncrypt(_ data: Data, key: Data) throws -> Data {
        try cryptAES128ECB(data, key: key, operation: CCOperation(kCCEncrypt))
    }

    /// Decrypts block-aligned ciphertext using AES-128-ECB with no padding.
    public static func aes128ECBDecrypt(_ data: Data, key: Data) throws -> Data {
        try cryptAES128ECB(data, key: key, operation: CCOperation(kCCDecrypt))
    }

    /// Executes the 5-stage Sunshine / GameStream PIN pairing handshake and returns the server's X.509 certificate PEM.
    public func pair(host: MoonlightHost, pin: String) async throws -> Data {
        let httpPort = host.port > 0 ? host.port : 47989
        let uniqueID = certificateStore.uniqueID

        // Query /serverinfo first if available to discover the host's HTTPS port and server type.
        let serverInfo = try? await httpClient.fetchServerInfo(host: host)
        let httpsPort = serverInfo?.httpsPort ?? (httpPort > 5 ? httpPort - 5 : 47984)
        // Sunshine/Apollo display `devicename` in the PIN UI; legacy NVIDIA GFE expects "roth".
        let deviceName = (serverInfo?.isSunshine ?? true) ? "Plyx" : "roth"

        // Stage 1: Generate 16-byte salt & derive AES-128 key, then request server cert (/pair?...&phrase=getservercert).
        // Sunshine holds this HTTP request open until the user enters the 4-digit PIN in the Web UI, so use a 300s timeout.
        let salt = MoonlightCertificateStore.randomBytes(count: 16)
        let aesKey = Self.derivePairingAESKey(salt: salt, pin: pin)

        let stage1URL = try buildPairURL(
            scheme: "http",
            host: host.address,
            port: httpPort,
            uniqueID: uniqueID,
            deviceName: deviceName,
            extraItems: [
                URLQueryItem(name: "phrase", value: "getservercert"),
                URLQueryItem(name: "salt", value: MoonlightCertificateStore.hexString(from: salt)),
                URLQueryItem(name: "clientcert", value: certificateStore.certificateHex)
            ]
        )
        let stage1Root = try await performPairRequest(url: stage1URL, timeoutInterval: 300)
        try ensurePairedFlag(stage1Root, stage: "getservercert")

        guard let plainCertHex = stage1Root.elements["plaincert"],
              let serverCertPEM = MoonlightCertificateStore.data(fromHex: plainCertHex),
              !serverCertPEM.isEmpty else {
            throw MoonlightError.pairingFailed("Server did not return a valid <plaincert>.")
        }
        let serverCertDER = try MoonlightCertificateStore.decodePEM(serverCertPEM)
        let serverCertSignature = try MoonlightCertificateStore.extractCertificateSignature(fromDER: serverCertDER)

        // Stage 2: Send AES-128-ECB encrypted 16-byte client challenge.
        let clientChallenge = MoonlightCertificateStore.randomBytes(count: 16)
        let encryptedChallenge = try Self.aes128ECBEncrypt(clientChallenge, key: aesKey)

        let stage2URL = try buildPairURL(
            scheme: "http",
            host: host.address,
            port: httpPort,
            uniqueID: uniqueID,
            deviceName: deviceName,
            extraItems: [
                URLQueryItem(name: "clientchallenge", value: MoonlightCertificateStore.hexString(from: encryptedChallenge))
            ]
        )
        let stage2Root = try await performPairRequest(url: stage2URL)
        try ensurePairedFlag(stage2Root, stage: "clientchallenge")

        guard let challengeRespHex = stage2Root.elements["challengeresponse"],
              let encryptedChallengeResp = MoonlightCertificateStore.data(fromHex: challengeRespHex),
              !encryptedChallengeResp.isEmpty else {
            throw MoonlightError.pairingFailed("Server did not return <challengeresponse>.")
        }

        let decryptedChallengeResp = try Self.aes128ECBDecrypt(encryptedChallengeResp, key: aesKey)
        // Sunshine SHA-256 layout: [0..<32] = serverResponseHash, [32..<48] = serverChallenge (16 bytes).
        guard decryptedChallengeResp.count >= 48 else {
            throw MoonlightError.pinRejected
        }
        let serverResponseHash = Data(decryptedChallengeResp.prefix(32))
        let serverChallenge = Data(decryptedChallengeResp[32..<48])

        // Stage 3: Compute SHA-256(serverChallenge + clientCertSignature + clientSecret), encrypt, and send.
        let clientCertSignature = try MoonlightCertificateStore.extractCertificateSignature(
            fromDER: certificateStore.certificateDER
        )
        let clientSecret = MoonlightCertificateStore.randomBytes(count: 16)

        var challengeHashInput = Data()
        challengeHashInput.append(serverChallenge)
        challengeHashInput.append(clientCertSignature)
        challengeHashInput.append(clientSecret)
        let clientChallengeHash = Data(SHA256.hash(data: challengeHashInput))
        let encryptedServerChallengeResp = try Self.aes128ECBEncrypt(clientChallengeHash, key: aesKey)

        let stage3URL = try buildPairURL(
            scheme: "http",
            host: host.address,
            port: httpPort,
            uniqueID: uniqueID,
            deviceName: deviceName,
            extraItems: [
                URLQueryItem(
                    name: "serverchallengeresp",
                    value: MoonlightCertificateStore.hexString(from: encryptedServerChallengeResp)
                )
            ]
        )
        let stage3Root = try await performPairRequest(url: stage3URL)
        if stage3Root.elements["paired"] == "0" {
            throw MoonlightError.pinRejected
        }
        try ensurePairedFlag(stage3Root, stage: "serverchallengeresp")

        guard let pairingSecretHex = stage3Root.elements["pairingsecret"],
              let pairingSecretData = MoonlightCertificateStore.data(fromHex: pairingSecretHex),
              pairingSecretData.count > 16 else {
            throw MoonlightError.pairingFailed("Server did not return a valid <pairingsecret>.")
        }

        let serverSecret = Data(pairingSecretData.prefix(16))
        let serverSecretSignature = Data(pairingSecretData.dropFirst(16))

        // Verify the server's RSA signature over `serverSecret` using the server certificate from Stage 1.
        guard certificateStore.verifySignature(serverSecretSignature, for: serverSecret, certificatePEM: serverCertPEM) else {
            throw MoonlightError.pairingFailed("Server pairing signature verification failed.")
        }

        // Verify the Stage 2 `serverResponseHash` against SHA-256(clientChallenge + serverCertSignature + serverSecret).
        var expectedServerHashInput = Data()
        expectedServerHashInput.append(clientChallenge)
        expectedServerHashInput.append(serverCertSignature)
        expectedServerHashInput.append(serverSecret)
        let expectedServerHash = Data(SHA256.hash(data: expectedServerHashInput))
        guard serverResponseHash == expectedServerHash else {
            throw MoonlightError.pinRejected
        }

        // Stage 4: Sign `clientSecret` with our RSA-2048 private key and send `clientpairingsecret`.
        let clientSecretSignature = try certificateStore.signSHA256(clientSecret)
        var clientPairingSecret = Data()
        clientPairingSecret.append(clientSecret)
        clientPairingSecret.append(clientSecretSignature)

        let stage4URL = try buildPairURL(
            scheme: "http",
            host: host.address,
            port: httpPort,
            uniqueID: uniqueID,
            deviceName: deviceName,
            extraItems: [
                URLQueryItem(
                    name: "clientpairingsecret",
                    value: MoonlightCertificateStore.hexString(from: clientPairingSecret)
                )
            ]
        )
        let stage4Root = try await performPairRequest(url: stage4URL)
        if stage4Root.elements["paired"] == "0" {
            throw MoonlightError.pinRejected
        }
        try ensurePairedFlag(stage4Root, stage: "clientpairingsecret")

        // Stage 5: Confirm mutual TLS pairing over HTTPS `/pair?...&phrase=pairchallenge`.
        try certificateStore.savePairedHostCertificate(serverCertPEM, for: host.address)

        let stage5URL = try buildPairURL(
            scheme: "https",
            host: host.address,
            port: httpsPort,
            uniqueID: uniqueID,
            deviceName: deviceName,
            extraItems: [
                URLQueryItem(name: "phrase", value: "pairchallenge")
            ]
        )
        let stage5Root = try await performPairRequest(
            url: stage5URL,
            pinnedServerCertificatePEM: serverCertPEM
        )
        try ensurePairedFlag(stage5Root, stage: "pairchallenge")

        return serverCertPEM
    }

    // MARK: - Private Helpers

    private func buildPairURL(
        scheme: String,
        host: String,
        port: Int,
        uniqueID: String,
        deviceName: String,
        extraItems: [URLQueryItem]
    ) throws -> URL {
        var items = [
            URLQueryItem(name: "uniqueid", value: uniqueID),
            URLQueryItem(name: "uuid", value: UUID().uuidString.lowercased()),
            URLQueryItem(name: "devicename", value: deviceName),
            URLQueryItem(name: "updateState", value: "1")
        ]
        items.append(contentsOf: extraItems)
        return try httpClient.buildURL(
            scheme: scheme,
            host: host,
            port: port,
            path: "/pair",
            queryItems: items
        )
    }

    private func performPairRequest(
        url: URL,
        pinnedServerCertificatePEM: Data? = nil,
        timeoutInterval: TimeInterval? = nil
    ) async throws -> SimpleXMLRoot {
        let data = try await httpClient.performGET(
            url: url,
            pinnedServerCertificatePEM: pinnedServerCertificatePEM,
            timeoutInterval: timeoutInterval
        )
        let root = try MoonlightHTTPClient.parseSimpleXMLRoot(data)
        if let statusCode = root.statusCode, statusCode != 200 {
            throw MoonlightError.httpError(statusCode)
        }
        return root
    }

    private func ensurePairedFlag(_ root: SimpleXMLRoot, stage: String) throws {
        guard root.elements["paired"] == "1" else {
            throw MoonlightError.pairingFailed("Host did not confirm <paired>1</paired> during \(stage).")
        }
    }

    private static func cryptAES128ECB(_ data: Data, key: Data, operation: CCOperation) throws -> Data {
        guard key.count == kCCKeySizeAES128 else {
            throw MoonlightError.cryptoError("AES-128 key must be 16 bytes (got \(key.count)).")
        }
        guard !data.isEmpty, data.count.isMultiple(of: kCCBlockSizeAES128) else {
            throw MoonlightError.cryptoError("AES-128-ECB input length (\(data.count)) must be a non-zero multiple of 16.")
        }

        var output = Data(count: data.count)
        var bytesMoved = 0

        let status = output.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        kCCKeySizeAES128,
                        nil,
                        inPtr.baseAddress,
                        data.count,
                        outPtr.baseAddress,
                        data.count,
                        &bytesMoved
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw MoonlightError.cryptoError("CommonCrypto AES-128-ECB failed with status \(status).")
        }
        output.count = bytesMoved
        return output
    }
}
