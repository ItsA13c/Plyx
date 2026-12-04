import CellWarpFFI
import Foundation
import Security

/// This device's mTLS identity. Generated once and kept in the Keychain:
/// hosts pin the certificate when pairing, so regenerating it unpairs the
/// device everywhere.
public struct CellWarpIdentity: Codable, Equatable, Sendable {
    public var certificatePEM: String
    public var privateKeyPEM: String
    public var fingerprint: String
}

public enum CellWarpIdentityStore {
    private static let service = "com.plyx.cellwarp"
    private static let account = "device-identity"

    /// Load the persisted identity, creating and saving one on first use.
    public static func loadOrCreate(commonName: String = "Plyx") throws -> CellWarpIdentity {
        if let existing = load() {
            return existing
        }
        let identity = try generate(commonName: commonName)
        try save(identity)
        return identity
    }

    static func generate(commonName: String) throws -> CellWarpIdentity {
        var cert: UnsafeMutablePointer<CChar>?
        var key: UnsafeMutablePointer<CChar>?
        var fp: UnsafeMutablePointer<CChar>?
        let status = commonName.withCString { cw_identity_generate($0, &cert, &key, &fp) }
        defer {
            cw_string_free(cert)
            cw_string_free(key)
            cw_string_free(fp)
        }
        try CellWarpFFIStatus.check(status)
        guard let cert, let key, let fp else { throw CellWarpError.internalError(-1) }
        return CellWarpIdentity(
            certificatePEM: String(cString: cert),
            privateKeyPEM: String(cString: key),
            fingerprint: String(cString: fp)
        )
    }

    static func load() -> CellWarpIdentity? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(CellWarpIdentity.self, from: data)
    }

    static func save(_ identity: CellWarpIdentity) throws {
        let data = try JSONEncoder().encode(identity)
        let base: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw CellWarpError.internalError(Int(status)) }
    }
}
