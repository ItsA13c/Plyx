import Foundation
import Security

/// Generates, persists, and loads the Moonlight client cryptographic identity
/// (16-hex `uniqueID`, RSA-2048 private key, and self-signed X.509 certificate)
/// using Apple's `Security.framework` and a pure-Swift ASN.1 DER encoder.
public final class MoonlightCertificateStore: @unchecked Sendable {
    public let uniqueID: String
    public let certificatePEM: Data
    public let certificateDER: Data

    public var certificateHex: String {
        Self.hexString(from: certificatePEM)
    }

    /// Raw RSA-2048 signature bytes extracted from this client's X.509 certificate.
    public var certificateSignature: Data {
        (try? Self.extractCertificateSignature(fromDER: certificateDER)) ?? Data()
    }

    private let directory: URL
    private let privateKey: SecKey
    private let lock = NSLock()

    /// Loads an existing identity from `directory` (defaulting to `Application Support/Plyx/MoonlightIdentity/`),
    /// or generates and persists a new RSA-2048 identity if none exists.
    public init(directory: URL? = nil) throws {
        let resolvedDirectory: URL
        if let directory {
            resolvedDirectory = directory
        } else {
            guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw MoonlightError.cryptoError("Unable to locate Application Support directory.")
            }
            resolvedDirectory = appSupport
                .appendingPathComponent("Plyx", isDirectory: true)
                .appendingPathComponent("MoonlightIdentity", isDirectory: true)
        }
        self.directory = resolvedDirectory

        try FileManager.default.createDirectory(at: resolvedDirectory, withIntermediateDirectories: true)

        let uniqueIDURL = resolvedDirectory.appendingPathComponent("uniqueid.txt")
        let keyURL = resolvedDirectory.appendingPathComponent("client.key")
        let certURL = resolvedDirectory.appendingPathComponent("client.crt")

        if FileManager.default.fileExists(atPath: uniqueIDURL.path),
           FileManager.default.fileExists(atPath: keyURL.path),
           FileManager.default.fileExists(atPath: certURL.path),
           let loadedUniqueID = try? String(contentsOf: uniqueIDURL, encoding: .utf8)
               .trimmingCharacters(in: .whitespacesAndNewlines),
           loadedUniqueID.count == 16,
           let keyData = try? Data(contentsOf: keyURL),
           let pemData = try? Data(contentsOf: certURL),
           let derData = try? Self.decodePEM(pemData),
           let loadedKey = try? Self.importRSAPrivateKey(pkcs1DER: keyData),
           SecCertificateCreateWithData(nil, derData as CFData) != nil {
            self.uniqueID = loadedUniqueID
            self.privateKey = loadedKey
            self.certificatePEM = pemData
            self.certificateDER = derData
            return
        }

        // Generate fresh 16-hex uniqueID + RSA-2048 private key + self-signed X.509 certificate.
        let newUniqueID = Self.randomBytes(count: 8).map { String(format: "%02x", $0) }.joined()
        let newPrivateKey = try Self.generateRSAPrivateKey()
        let keyDER = try Self.exportKeyExternalRepresentation(newPrivateKey)

        guard let publicKey = SecKeyCopyPublicKey(newPrivateKey) else {
            throw MoonlightError.cryptoError("Failed to derive RSA public key.")
        }
        let publicKeyPKCS1 = try Self.exportKeyExternalRepresentation(publicKey)
        let certDER = try Self.buildSelfSignedX509DER(
            privateKey: newPrivateKey,
            publicKeyPKCS1DER: publicKeyPKCS1
        )
        let certPEM = Self.encodePEM(der: certDER)

        guard SecCertificateCreateWithData(nil, certDER as CFData) != nil else {
            throw MoonlightError.cryptoError("Generated X.509 DER failed Security.framework validation.")
        }

        try newUniqueID.data(using: .utf8)?.write(to: uniqueIDURL, options: .atomic)
        try keyDER.write(to: keyURL, options: .atomic)
        try certPEM.write(to: certURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)

        self.uniqueID = newUniqueID
        self.privateKey = newPrivateKey
        self.certificatePEM = certPEM
        self.certificateDER = certDER
    }

    /// Signs `data` using RSA PKCS#1 v1.5 with SHA-256.
    public func signSHA256(_ data: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            data as CFData,
            &error
        ) as Data? else {
            let message = error?.takeRetainedValue().localizedDescription ?? "Unknown SecKeyCreateSignature error"
            throw MoonlightError.cryptoError(message)
        }
        return signature
    }

    /// Creates an in-memory `SecIdentity` pairing the client X.509 certificate and RSA-2048 private key.
    public func createClientIdentity() throws -> SecIdentity? {
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw MoonlightError.cryptoError("Failed to create SecCertificate from DER data.")
        }
        return SecIdentityCreate(nil, certificate, privateKey)
    }

    /// Verifies an RSA PKCS#1 v1.5 SHA-256 signature against the public key in `certificatePEM`.
    public func verifySignature(_ signature: Data, for data: Data, certificatePEM: Data) -> Bool {
        Self.verifySignature(signature, for: data, certificatePEM: certificatePEM)
    }

    /// Static helper to verify an RSA PKCS#1 v1.5 SHA-256 signature against a PEM-encoded X.509 certificate.
    public static func verifySignature(_ signature: Data, for data: Data, certificatePEM: Data) -> Bool {
        guard let der = try? decodePEM(certificatePEM),
              let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let publicKey = SecCertificateCopyKey(certificate) else {
            return false
        }
        return SecKeyVerifySignature(
            publicKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            data as CFData,
            signature as CFData,
            nil
        )
    }

    // MARK: - Paired Host Certificate Pinning Store

    /// Persists a paired host's PEM certificate on disk so subsequent HTTPS requests pin it.
    public func savePairedHostCertificate(_ pemData: Data, for hostAddress: String) throws {
        lock.lock()
        defer { lock.unlock() }

        let hostsDir = directory.appendingPathComponent("hosts", isDirectory: true)
        try FileManager.default.createDirectory(at: hostsDir, withIntermediateDirectories: true)
        let fileURL = hostsDir.appendingPathComponent("\(Self.sanitizedHostFilename(hostAddress)).crt")
        try pemData.write(to: fileURL, options: .atomic)
    }

    /// Loads a previously pinned host PEM certificate for `hostAddress`, if available.
    public func pairedHostCertificate(for hostAddress: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        let fileURL = directory
            .appendingPathComponent("hosts", isDirectory: true)
            .appendingPathComponent("\(Self.sanitizedHostFilename(hostAddress)).crt")
        return try? Data(contentsOf: fileURL)
    }

    // MARK: - Certificate & Key Utilities

    /// Extracts the raw signature bytes from a DER-encoded X.509 certificate's `signatureValue` BIT STRING.
    public static func extractCertificateSignature(fromDER der: Data) throws -> Data {
        var reader = ASN1DERReader(data: der)
        let certSeq = try reader.readElement(expectedTag: 0x30)
        var inner = ASN1DERReader(data: certSeq)
        _ = try inner.readElement(expectedTag: 0x30) // tbsCertificate
        _ = try inner.readElement(expectedTag: 0x30) // signatureAlgorithm
        let sigBitString = try inner.readElement(expectedTag: 0x03)
        guard sigBitString.count > 1, sigBitString[sigBitString.startIndex] == 0x00 else {
            throw MoonlightError.cryptoError("Invalid X.509 signatureValue BIT STRING.")
        }
        return sigBitString.dropFirst()
    }

    /// Encodes DER bytes into PEM format (`-----BEGIN CERTIFICATE-----`).
    public static func encodePEM(der: Data) -> Data {
        let base64 = der.base64EncodedString()
        var lines: [String] = ["-----BEGIN CERTIFICATE-----"]
        var index = base64.startIndex
        while index < base64.endIndex {
            let nextIndex = base64.index(index, offsetBy: 64, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[index..<nextIndex]))
            index = nextIndex
        }
        lines.append("-----END CERTIFICATE-----")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Decodes a PEM-encoded X.509 certificate into DER bytes.
    public static func decodePEM(_ pem: Data) throws -> Data {
        guard let pemString = String(data: pem, encoding: .utf8) else {
            throw MoonlightError.cryptoError("Certificate PEM is not valid UTF-8.")
        }
        let beginMarker = "-----BEGIN CERTIFICATE-----"
        let endMarker = "-----END CERTIFICATE-----"
        guard let beginRange = pemString.range(of: beginMarker),
              let endRange = pemString.range(of: endMarker, range: beginRange.upperBound..<pemString.endIndex) else {
            throw MoonlightError.cryptoError("Missing PEM certificate boundaries.")
        }
        let body = pemString[beginRange.upperBound..<endRange.lowerBound]
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let der = Data(base64Encoded: body), !der.isEmpty else {
            throw MoonlightError.cryptoError("Invalid base64 payload in certificate PEM.")
        }
        return der
    }

    /// Lowercase hexadecimal string representation of `data`.
    static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Decodes a hexadecimal string into `Data`.
    static func data(fromHex hex: String) -> Data? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count.isMultiple(of: 2) else { return nil }
        var result = Data(capacity: cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<nextIndex], radix: 16) else {
                return nil
            }
            result.append(byte)
            index = nextIndex
        }
        return result
    }

    static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    private static func sanitizedHostFilename(_ host: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return host.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    // MARK: - Private Security.framework Key Helpers

    private static func generateRSAPrivateKey() throws -> SecKey {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
            kSecAttrIsPermanent: false,
            kSecUseDataProtectionKeychain: true
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let message = error?.takeRetainedValue().localizedDescription ?? "SecKeyCreateRandomKey failed"
            throw MoonlightError.cryptoError(message)
        }
        return key
    }

    private static func importRSAPrivateKey(pkcs1DER: Data) throws -> SecKey {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 2048,
            kSecUseDataProtectionKeychain: true
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1DER as CFData, attributes as CFDictionary, &error) else {
            let message = error?.takeRetainedValue().localizedDescription ?? "SecKeyCreateWithData failed"
            throw MoonlightError.cryptoError(message)
        }
        return key
    }

    private static func exportKeyExternalRepresentation(_ key: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            let message = error?.takeRetainedValue().localizedDescription ?? "SecKeyCopyExternalRepresentation failed"
            throw MoonlightError.cryptoError(message)
        }
        return data
    }

    // MARK: - Pure-Swift X.509 v3 ASN.1 DER Builder

    private static func buildSelfSignedX509DER(privateKey: SecKey, publicKeyPKCS1DER: Data) throws -> Data {
        // Serial number: positive 8-byte integer
        var serialBytes = [UInt8](randomBytes(count: 8))
        serialBytes[0] &= 0x7F
        if serialBytes.allSatisfy({ $0 == 0 }) {
            serialBytes[serialBytes.count - 1] = 1
        }
        let serialASN1 = ASN1DEREncoder.integer(unsignedBytes: Data(serialBytes))

        // sha256WithRSAEncryption: 1.2.840.113549.1.1.11
        let sha256WithRSAAlgID = ASN1DEREncoder.sequence([
            ASN1DEREncoder.oid([1, 2, 840, 113549, 1, 1, 11]),
            ASN1DEREncoder.null()
        ])

        // CN=NVIDIA GameStream Client (2.5.4.3)
        let commonName = ASN1DEREncoder.sequence([
            ASN1DEREncoder.set([
                ASN1DEREncoder.sequence([
                    ASN1DEREncoder.oid([2, 5, 4, 3]),
                    ASN1DEREncoder.utf8String("NVIDIA GameStream Client")
                ])
            ])
        ])

        // Validity: 1 day back to 20 years forward
        let now = Date()
        let notBefore = now.addingTimeInterval(-86_400)
        let notAfter = now.addingTimeInterval(20 * 365 * 86_400)
        let validity = ASN1DEREncoder.sequence([
            ASN1DEREncoder.time(notBefore),
            ASN1DEREncoder.time(notAfter)
        ])

        // SubjectPublicKeyInfo: rsaEncryption (1.2.840.113549.1.1.1) + BIT STRING(PKCS#1 RSAPublicKey)
        let spki = ASN1DEREncoder.sequence([
            ASN1DEREncoder.sequence([
                ASN1DEREncoder.oid([1, 2, 840, 113549, 1, 1, 1]),
                ASN1DEREncoder.null()
            ]),
            ASN1DEREncoder.bitString(publicKeyPKCS1DER)
        ])

        // X.509 v3 Extensions: BasicConstraints (non-CA), KeyUsage (digitalSignature | keyEncipherment), EKU (clientAuth)
        let basicConstraintsExt = ASN1DEREncoder.sequence([
            ASN1DEREncoder.oid([2, 5, 29, 19]),
            ASN1DEREncoder.boolean(true),
            ASN1DEREncoder.octetString(ASN1DEREncoder.sequence([]))
        ])
        let keyUsageExt = ASN1DEREncoder.sequence([
            ASN1DEREncoder.oid([2, 5, 29, 15]),
            ASN1DEREncoder.boolean(true),
            ASN1DEREncoder.octetString(ASN1DEREncoder.bitString(Data([0xA0]), unusedBits: 5))
        ])
        let extendedKeyUsageExt = ASN1DEREncoder.sequence([
            ASN1DEREncoder.oid([2, 5, 29, 37]),
            ASN1DEREncoder.octetString(
                ASN1DEREncoder.sequence([
                    ASN1DEREncoder.oid([1, 3, 6, 1, 5, 5, 7, 3, 2]) // id-kp-clientAuth
                ])
            )
        ])
        let extensions = ASN1DEREncoder.explicitTag(
            3,
            content: ASN1DEREncoder.sequence([basicConstraintsExt, keyUsageExt, extendedKeyUsageExt])
        )

        let tbsCertificate = ASN1DEREncoder.sequence([
            ASN1DEREncoder.explicitTag(0, content: ASN1DEREncoder.integer(small: 2)), // v3
            serialASN1,
            sha256WithRSAAlgID,
            commonName,
            validity,
            commonName,
            spki,
            extensions
        ])

        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsCertificate as CFData,
            &signError
        ) as Data? else {
            let message = signError?.takeRetainedValue().localizedDescription ?? "Failed to sign X.509 TBS certificate."
            throw MoonlightError.cryptoError(message)
        }

        return ASN1DEREncoder.sequence([
            tbsCertificate,
            sha256WithRSAAlgID,
            ASN1DEREncoder.bitString(signature)
        ])
    }
}

// MARK: - Minimal ASN.1 DER Encoder & Reader

private enum ASN1DEREncoder {
    static func tlv(tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        let count = content.count
        if count < 0x80 {
            out.append(UInt8(count))
        } else {
            var lengthBytes: [UInt8] = []
            var remaining = count
            while remaining > 0 {
                lengthBytes.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            out.append(0x80 | UInt8(lengthBytes.count))
            out.append(contentsOf: lengthBytes)
        }
        out.append(content)
        return out
    }

    static func sequence(_ elements: [Data]) -> Data {
        tlv(tag: 0x30, content: elements.reduce(into: Data()) { $0.append($1) })
    }

    static func set(_ elements: [Data]) -> Data {
        tlv(tag: 0x31, content: elements.reduce(into: Data()) { $0.append($1) })
    }

    static func explicitTag(_ number: UInt8, content: Data) -> Data {
        tlv(tag: 0xA0 | (number & 0x1F), content: content)
    }

    static func integer(small value: UInt8) -> Data {
        tlv(tag: 0x02, content: Data([value]))
    }

    static func integer(unsignedBytes raw: Data) -> Data {
        var bytes = [UInt8](raw)
        while bytes.count > 1 && bytes.first == 0 {
            bytes.removeFirst()
        }
        if bytes.isEmpty {
            bytes = [0]
        }
        if (bytes[0] & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return tlv(tag: 0x02, content: Data(bytes))
    }

    static func bitString(_ bytes: Data, unusedBits: UInt8 = 0) -> Data {
        var content = Data([unusedBits])
        content.append(bytes)
        return tlv(tag: 0x03, content: content)
    }

    static func octetString(_ bytes: Data) -> Data {
        tlv(tag: 0x04, content: bytes)
    }

    static func boolean(_ value: Bool) -> Data {
        tlv(tag: 0x01, content: Data([value ? 0xFF : 0x00]))
    }

    static func null() -> Data {
        Data([0x05, 0x00])
    }

    static func utf8String(_ string: String) -> Data {
        tlv(tag: 0x0C, content: Data(string.utf8))
    }

    static func oid(_ components: [UInt]) -> Data {
        precondition(components.count >= 2)
        var encoded = Data([UInt8(components[0] * 40 + components[1])])
        for component in components.dropFirst(2) {
            var value = component
            var chunks: [UInt8] = [UInt8(value & 0x7F)]
            value >>= 7
            while value > 0 {
                chunks.insert(UInt8((value & 0x7F) | 0x80), at: 0)
                value >>= 7
            }
            encoded.append(contentsOf: chunks)
        }
        return tlv(tag: 0x06, content: encoded)
    }

    static func time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let year = calendar.component(.year, from: date)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if (1950...2049).contains(year) {
            formatter.dateFormat = "yyMMddHHmmss'Z'"
            return tlv(tag: 0x17, content: Data(formatter.string(from: date).utf8))
        } else {
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            return tlv(tag: 0x18, content: Data(formatter.string(from: date).utf8))
        }
    }
}

private struct ASN1DERReader {
    private let data: Data
    private var offset: Int

    init(data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    mutating func readElement(expectedTag: UInt8? = nil) throws -> Data {
        guard offset < data.endIndex else {
            throw MoonlightError.cryptoError("Unexpected end of ASN.1 DER data.")
        }
        let tag = data[offset]
        offset = data.index(after: offset)
        if let expectedTag, tag != expectedTag {
            throw MoonlightError.cryptoError("Unexpected ASN.1 tag 0x\(String(format: "%02x", tag)), expected 0x\(String(format: "%02x", expectedTag)).")
        }
        guard offset < data.endIndex else {
            throw MoonlightError.cryptoError("Truncated ASN.1 DER length.")
        }

        let firstLenByte = data[offset]
        offset = data.index(after: offset)
        let length: Int
        if firstLenByte < 0x80 {
            length = Int(firstLenByte)
        } else {
            let numBytes = Int(firstLenByte & 0x7F)
            guard numBytes > 0, numBytes <= 4,
                  let endLenIndex = data.index(offset, offsetBy: numBytes, limitedBy: data.endIndex) else {
                throw MoonlightError.cryptoError("Invalid ASN.1 DER multi-byte length.")
            }
            var parsed = 0
            for byte in data[offset..<endLenIndex] {
                parsed = (parsed << 8) | Int(byte)
            }
            offset = endLenIndex
            length = parsed
        }

        guard let endValueIndex = data.index(offset, offsetBy: length, limitedBy: data.endIndex) else {
            throw MoonlightError.cryptoError("ASN.1 DER value exceeds buffer length.")
        }
        let content = data[offset..<endValueIndex]
        offset = endValueIndex
        return Data(content)
    }
}
