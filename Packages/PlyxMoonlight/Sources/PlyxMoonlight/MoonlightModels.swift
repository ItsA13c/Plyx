import Foundation

/// An application or game exposed by a Sunshine / Apollo / GameStream host (`/applist`).
public struct MoonlightApp: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var title: String
    public var isHDRSupported: Bool
    public var assetData: Data?

    public init(
        id: Int,
        title: String,
        isHDRSupported: Bool = false,
        assetData: Data? = nil
    ) {
        self.id = id
        self.title = title
        self.isHDRSupported = isHDRSupported
        self.assetData = assetData
    }
}

/// Metadata parsed from a GameStream / Sunshine `/serverinfo` response.
public struct MoonlightServerInfo: Codable, Equatable, Sendable {
    public var hostname: String
    public var uniqueID: String
    public var appVersion: String
    public var gfeVersion: String
    public var httpsPort: Int
    public var pairStatus: Bool
    public var currentGame: Int
    public var isSunshine: Bool
    public var serverCodecModeSupport: Int

    public init(
        hostname: String,
        uniqueID: String,
        appVersion: String,
        gfeVersion: String = "",
        httpsPort: Int = 47984,
        pairStatus: Bool = false,
        currentGame: Int = 0,
        isSunshine: Bool = false,
        serverCodecModeSupport: Int = 0
    ) {
        self.hostname = hostname
        self.uniqueID = uniqueID
        self.appVersion = appVersion
        self.gfeVersion = gfeVersion
        self.httpsPort = httpsPort
        self.pairStatus = pairStatus
        self.currentGame = currentGame
        self.isSunshine = isSunshine
        self.serverCodecModeSupport = serverCodecModeSupport
    }
}

/// Session parameters returned by `/launch` or `/resume` for starting `moonlight-common-c`.
public struct MoonlightLaunchResult: Equatable, Sendable {
    public var rtspSessionURL: String
    public var aesKey: Data
    public var aesIV: Data
    public var rikeyId: UInt32

    public init(
        rtspSessionURL: String,
        aesKey: Data,
        aesIV: Data,
        rikeyId: UInt32
    ) {
        self.rtspSessionURL = rtspSessionURL
        self.aesKey = aesKey
        self.aesIV = aesIV
        self.rikeyId = rikeyId
    }
}

/// Errors produced by the Moonlight / Sunshine control plane.
public enum MoonlightError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case httpError(Int)
    case pairingFailed(String)
    case pinRejected
    case hostUnreachable
    case xmlParseFailed
    case cryptoError(String)
    case streamStartFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The Moonlight host URL is invalid."
        case .httpError(let statusCode):
            return "The host returned HTTP/GameStream status code \(statusCode)."
        case .pairingFailed(let reason):
            return "Pairing failed: \(reason)"
        case .pinRejected:
            return "The pairing PIN was rejected by the host."
        case .hostUnreachable:
            return "The Moonlight host is unreachable."
        case .xmlParseFailed:
            return "Failed to parse the XML response from the host."
        case .cryptoError(let detail):
            return "Cryptographic operation failed: \(detail)"
        case .streamStartFailed(let code):
            return "Failed to start stream (error code \(code))."
        }
    }
}
