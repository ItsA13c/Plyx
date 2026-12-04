import CoreGraphics
import Foundation

/// A paired CellWarp host (`cellwarp-host` daemon). Identified by its pinned
/// certificate fingerprint; it can be reached at several addresses (LAN at
/// home, Tailscale on the go): the default first, then the rest in order.
public struct CellWarpHost: Codable, Identifiable, Hashable, Sendable {
    public var id: String { fingerprint }
    public var name: String
    /// `host:port` entries as typed by the user (IP or DNS name; port defaults
    /// to 47990). Never empty for a paired host.
    public var addresses: [String]
    /// The address the last successful connection used (shown in Settings).
    public var lastAddress: String?
    /// The address tried first and preselected on Play (nil = the first one).
    public var defaultAddress: String?
    /// SHA-256 host certificate fingerprint learned while pairing (SPAKE2-verified).
    public var fingerprint: String

    /// The first address (the one used for pairing unless reordered).
    public var address: String { addresses.first ?? "" }

    /// `defaultAddress` if it's still in the list, else the first address.
    public var effectiveDefaultAddress: String {
        if let defaultAddress, addresses.contains(defaultAddress) { return defaultAddress }
        return address
    }

    public init(name: String, addresses: [String], fingerprint: String, lastAddress: String? = nil) {
        self.name = name
        self.addresses = addresses
        self.fingerprint = fingerprint
        self.lastAddress = lastAddress
    }

    public init(name: String, address: String, fingerprint: String) {
        self.init(name: name, addresses: [address], fingerprint: fingerprint)
    }

    private enum CodingKeys: String, CodingKey {
        case name, addresses, lastAddress, defaultAddress, fingerprint
        case address // pre-multi-address hosts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        lastAddress = try c.decodeIfPresent(String.self, forKey: .lastAddress)
        defaultAddress = try c.decodeIfPresent(String.self, forKey: .defaultAddress)
        if let list = try c.decodeIfPresent([String].self, forKey: .addresses), !list.isEmpty {
            addresses = list
        } else {
            addresses = [try c.decode(String.self, forKey: .address)]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(addresses, forKey: .addresses)
        try c.encodeIfPresent(lastAddress, forKey: .lastAddress)
        try c.encodeIfPresent(defaultAddress, forKey: .defaultAddress)
        try c.encode(fingerprint, forKey: .fingerprint)
    }
}

/// One entry of the host's app catalog (`apps.toml`).
public struct CellWarpApp: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// 0 = no cover. Cache covers by `(id, coverEtag)`.
    public var coverEtag: UInt64

    public init(id: String, name: String, coverEtag: UInt64) {
        self.id = id
        self.name = name
        self.coverEtag = coverEtag
    }
}

public struct CellWarpAppStatus: Equatable, Sendable {
    public enum State: UInt8, Sendable {
        case idle = 0
        case running = 1
        case exited = 2
        case failed = 3
    }

    public var appId: String
    public var state: State
    public var pid: UInt32
    public var exitCode: Int32
    public var message: String

    public static let idle = CellWarpAppStatus(appId: "", state: .idle, pid: 0, exitCode: 0, message: "")
}

public struct CellWarpSessionInfo: Equatable, Sendable {
    /// The host kept this session (and its game) from an earlier connection.
    public var resumed: Bool
    public var canLaunchApps: Bool
    /// How long the host keeps the game after a disconnect (`UInt32.max` = until ended).
    public var lingerSecs: UInt32
    public var app: CellWarpAppStatus
    /// The host can stream HDR10 (false on pre-v3 hosts).
    public var hdrCapable: Bool
}

/// A video stream configuration: what the client asks for, or what the host
/// actually applied (always show the latter: the host may adjust a request).
public struct CellWarpVideoMode: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateKbps: Int
    /// HDR10: HEVC Main10, BT.2020 primaries, PQ transfer.
    public var hdr: Bool

    public init(width: Int, height: Int, fps: Int, bitrateKbps: Int, hdr: Bool) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.hdr = hdr
    }

    /// "1080p · 60 fps · 15 Mbps · HDR"
    public var summary: String {
        var parts = ["\(height)p", "\(fps) fps"]
        let mbps = Double(bitrateKbps) / 1000
        parts.append(mbps == mbps.rounded() ? "\(Int(mbps)) Mbps" : String(format: "%.1f Mbps", mbps))
        if hdr { parts.append("HDR") }
        return parts.joined(separator: " · ")
    }
}

public enum CellWarpEvent: Sendable {
    case appStatus(CellWarpAppStatus)
    case adaptation(targetFPS: UInt16, targetBitrateKbps: UInt32, fecPermille: UInt16)
    case sessionEnded
    case connectionClosed(code: UInt32)
}

public enum CellWarpError: LocalizedError, Equatable {
    case notPaired
    case pairingFailed
    case refused(String)
    case timedOut
    case connectionFailed
    case protocolMismatch
    case invalidAddress(String)
    /// None of the host's addresses answered (message lists them).
    case unreachable(String)
    case internalError(Int)

    /// The host itself answered (so trying another address won't help).
    var reachedHost: Bool {
        switch self {
        case .notPaired, .pairingFailed, .protocolMismatch, .refused: return true
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notPaired:
            return "This iPhone isn't paired with the CellWarp host. Pair it again in Settings."
        case .pairingFailed:
            return "Pairing failed: the PIN didn't match, was rejected, or expired. Try again with a new PIN."
        case .refused(let message):
            return message.isEmpty ? "The host refused the request." : message
        case .timedOut:
            return "The CellWarp host didn't answer in time."
        case .connectionFailed:
            return "Couldn't reach the CellWarp host. Check the address and that UDP port 47990 is open."
        case .protocolMismatch:
            return "The CellWarp host speaks an incompatible protocol version."
        case .invalidAddress(let address):
            return "\"\(address)\" isn't a valid host address."
        case .unreachable(let message):
            return message
        case .internalError(let code):
            return "CellWarp internal error (\(code))."
        }
    }
}

/// Client-side stream preferences.
public struct CellWarpStreamSettings: Codable, Equatable, Sendable {
    /// Use the iPhone panel's aspect ratio at `streamHeight` (no letterboxing).
    public var matchDeviceAspect: Bool = true
    /// Vertical resolution when matching the device aspect (720, 864, 1080).
    public var streamHeight: Int = 720
    /// Fixed size when `matchDeviceAspect` is off.
    public var width: Int = 1280
    public var height: Int = 720
    public var fps: Int = 60
    /// Host virtual-display refresh (120 on ProMotion phones).
    public var displayRefreshHz: Int = 120
    /// Starting bitrate; the host's congestion control adapts from here.
    public var startBitrateKbps: Int = 6_000
    public var audioEnabled: Bool = true
    public var audioBitrateKbps: Int = 48
    /// Ask for HDR10 at connect (only honoured when the host is HDR-capable).
    public var hdr: Bool = false
    /// Show the address picker on Play for hosts with several addresses. Off:
    /// try the default address, then the others in order until one connects.
    public var chooseAddressOnPlay: Bool = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case matchDeviceAspect, streamHeight, width, height, fps, displayRefreshHz
        case startBitrateKbps, audioEnabled, audioBitrateKbps, hdr, chooseAddressOnPlay
    }

    /// Missing keys keep their defaults, so adding a setting never resets the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CellWarpStreamSettings()
        matchDeviceAspect = try c.decodeIfPresent(Bool.self, forKey: .matchDeviceAspect) ?? d.matchDeviceAspect
        streamHeight = try c.decodeIfPresent(Int.self, forKey: .streamHeight) ?? d.streamHeight
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? d.height
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
        displayRefreshHz = try c.decodeIfPresent(Int.self, forKey: .displayRefreshHz) ?? d.displayRefreshHz
        startBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .startBitrateKbps) ?? d.startBitrateKbps
        audioEnabled = try c.decodeIfPresent(Bool.self, forKey: .audioEnabled) ?? d.audioEnabled
        audioBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .audioBitrateKbps) ?? d.audioBitrateKbps
        hdr = try c.decodeIfPresent(Bool.self, forKey: .hdr) ?? d.hdr
        chooseAddressOnPlay = try c.decodeIfPresent(Bool.self, forKey: .chooseAddressOnPlay) ?? d.chooseAddressOnPlay
    }

    /// Stream size for a panel of `nativeSize` pixels (any orientation).
    public func resolvedSize(nativeSize: CGSize) -> (width: Int, height: Int) {
        guard matchDeviceAspect else {
            return (Self.even(width), Self.even(height))
        }
        let long = max(nativeSize.width, nativeSize.height)
        let short = min(nativeSize.width, nativeSize.height)
        guard long > 0, short > 0 else { return (1280, 720) }
        let h = max(360, min(streamHeight, Int(short)))
        let w = Int((Double(h) * Double(long) / Double(short)).rounded())
        return (Self.even(min(w, 3840)), Self.even(h))
    }

    private static func even(_ value: Int) -> Int { max(2, value - value % 2) }
}
