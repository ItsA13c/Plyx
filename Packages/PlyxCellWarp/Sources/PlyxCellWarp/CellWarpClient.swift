import CellWarpFFI
import Foundation

enum CellWarpFFIStatus {
    static func check(_ status: CwStatus) throws {
        switch status {
        case CW_STATUS_OK: return
        case CW_STATUS_NOT_PAIRED: throw CellWarpError.notPaired
        case CW_STATUS_PAIRING_FAILED: throw CellWarpError.pairingFailed
        case CW_STATUS_NO_DATA: throw CellWarpError.timedOut
        case CW_STATUS_TRANSPORT_ERROR: throw CellWarpError.connectionFailed
        case CW_STATUS_PROTOCOL_ERROR, CW_STATUS_CLIENT_ERROR: throw CellWarpError.protocolMismatch
        case CW_STATUS_REFUSED: throw CellWarpError.refused("")
        default: throw CellWarpError.internalError(Int(status.rawValue))
        }
    }
}

/// Owns C strings for the duration of one FFI call.
final class CStringArena {
    private var pointers: [UnsafeMutablePointer<CChar>] = []

    func make(_ string: String?) -> UnsafePointer<CChar>? {
        guard let string, let p = strdup(string) else { return nil }
        pointers.append(p)
        return UnsafePointer(p)
    }

    deinit {
        pointers.forEach { free($0) }
    }
}

public enum CellWarpAddress {
    public static let defaultPort: UInt16 = 47990

    /// Resolve `host[:port]` (IPv4, `[IPv6]:port`, or a DNS / MagicDNS name) to
    /// the numeric `ip:port` form the core expects.
    public static func resolve(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CellWarpError.invalidAddress(input) }

        var host = trimmed
        var port = defaultPort
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.hasPrefix(":") {
                guard let p = UInt16(rest.dropFirst()) else { throw CellWarpError.invalidAddress(input) }
                port = p
            }
        } else if trimmed.filter({ $0 == ":" }).count == 1, let colon = trimmed.lastIndex(of: ":") {
            host = String(trimmed[..<colon])
            guard let p = UInt16(trimmed[trimmed.index(after: colon)...]) else {
                throw CellWarpError.invalidAddress(input)
            }
            port = p
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            throw CellWarpError.invalidAddress(input)
        }
        defer { freeaddrinfo(result) }

        // Prefer IPv4 (most hosts / Tailscale), fall back to IPv6.
        var chosen: UnsafeMutablePointer<addrinfo>? = first
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if entry.pointee.ai_family == AF_INET { chosen = entry; break }
            cursor = entry.pointee.ai_next
        }
        guard let entry = chosen, let sa = entry.pointee.ai_addr else { throw CellWarpError.invalidAddress(input) }

        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(sa, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else {
            throw CellWarpError.invalidAddress(input)
        }
        let ip = String(cString: buffer)
        return entry.pointee.ai_family == AF_INET6 ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }

    public enum Kind: Sendable {
        case lan, tailscale, other

        public var label: String? {
            switch self {
            case .lan: return "LAN"
            case .tailscale: return "Tailscale"
            case .other: return nil
            }
        }
    }

    /// Classify an address as typed (no DNS lookup): private ranges and
    /// `.local` are LAN; 100.64/10, Tailscale's IPv6 prefix and `.ts.net` are Tailscale.
    public static func kind(of input: String) -> Kind {
        let host = hostPart(input).lowercased()
        if host.hasSuffix(".ts.net") || host.hasPrefix("fd7a:115c:a1e0:") { return .tailscale }
        if host.hasSuffix(".local") || host.hasPrefix("fe80:") { return .lan }
        if host.hasPrefix("fc") || host.hasPrefix("fd"), host.contains(":") { return .lan }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return .other }
        switch (octets[0], octets[1]) {
        case (10, _), (192, 168): return .lan
        case (172, 16...31): return .lan
        case (100, 64...127): return .tailscale
        default: return .other
        }
    }

    /// The host without port or brackets.
    static func hostPart(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            return String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
        }
        if trimmed.filter({ $0 == ":" }).count == 1, let colon = trimmed.lastIndex(of: ":") {
            return String(trimmed[..<colon])
        }
        return trimmed
    }

    /// Order to try a host's addresses: the default first, then the rest in list order.
    public static func connectionOrder(for host: CellWarpHost) -> [String] {
        var seen = Set<String>()
        return ([host.effectiveDefaultAddress] + host.addresses).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Fires exactly once across threads.
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

/// What the client asks the host to stream.
public struct CellWarpVideoRequest: Sendable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateKbps: Int
    /// HDR10 (the host falls back to SDR when it can't).
    public var hdr: Bool

    public init(width: Int, height: Int, fps: Int, bitrateKbps: Int, hdr: Bool = false) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.hdr = hdr
    }
}

/// Blocking entry points into the Rust core. Call them off the main thread
/// (they're wrapped in `Task.detached` by the async helpers below).
public enum CellWarpClient {
    /// 6-digit PIN to show the user while pairing.
    public static func generatePIN() -> String {
        guard let p = cw_pair_generate_pin() else { return "000000" }
        defer { cw_string_free(p) }
        return String(cString: p)
    }

    /// Pair with a host: the user enters `pin` on the host (web UI PIN page or
    /// `cellwarp-host pair`). Returns the host fingerprint to persist.
    public static func pair(
        address: String,
        deviceName: String,
        pin: String,
        identity: CellWarpIdentity,
        timeout: TimeInterval = 150
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let resolved = try CellWarpAddress.resolve(address)
            let arena = CStringArena()
            var config = makeConfig(
                arena: arena,
                address: resolved,
                deviceName: deviceName,
                identity: identity,
                expectedFingerprint: nil,
                video: CellWarpVideoRequest(width: 1280, height: 720, fps: 60, bitrateKbps: 2500)
            )
            var hostFP: UnsafeMutablePointer<CChar>?
            let status = pin.withCString { cw_session_pair(&config, $0, UInt32(timeout * 1000), &hostFP) }
            defer { cw_string_free(hostFP) }
            try CellWarpFFIStatus.check(status)
            guard let hostFP else { throw CellWarpError.pairingFailed }
            return String(cString: hostFP)
        }.value
    }

    /// Connect (Hello → warp → video negotiation). With `address`, only that
    /// address is tried; otherwise the host's default address first, then the
    /// rest in list order until one connects. When several are tried, each gets
    /// `perAddressTimeout` seconds (the core has no connect timeout of its own
    /// and an unreachable address would otherwise hang ~30 s). `onAttempt` is
    /// called (on a background thread) with each address before it's tried.
    /// The stream starts flowing as datagrams right away.
    public static func connect(
        host: CellWarpHost,
        address: String? = nil,
        deviceName: String,
        identity: CellWarpIdentity,
        video: CellWarpVideoRequest,
        perAddressTimeout: TimeInterval = 4,
        onAttempt: (@Sendable (String) -> Void)? = nil
    ) async throws -> (connection: CellWarpConnection, address: String) {
        let order = address.map { [$0] } ?? CellWarpAddress.connectionOrder(for: host)
        var lastError: Error = CellWarpError.connectionFailed
        for address in order {
            onAttempt?(address)
            do {
                let connection = try await connectOnce(
                    address: address,
                    fingerprint: host.fingerprint,
                    deviceName: deviceName,
                    identity: identity,
                    video: video,
                    timeout: order.count > 1 ? perAddressTimeout : nil
                )
                return (connection, address)
            } catch let error as CellWarpError where error.reachedHost {
                // The host answered and said no: other addresses won't change that.
                throw error
            } catch {
                lastError = error
            }
        }
        if order.count > 1 {
            throw CellWarpError.unreachable("Couldn't reach \(host.name) at \(order.joined(separator: " or ")).")
        }
        throw lastError
    }

    /// One blocking connect on its own thread, abandoned after `timeout`. An
    /// abandoned attempt that connects later is disconnected straight away.
    private static func connectOnce(
        address: String,
        fingerprint: String,
        deviceName: String,
        identity: CellWarpIdentity,
        video: CellWarpVideoRequest,
        timeout: TimeInterval?
    ) async throws -> CellWarpConnection {
        let gate = OnceGate()
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                let result = Result { () throws -> CellWarpConnection in
                    let resolved = try CellWarpAddress.resolve(address)
                    let arena = CStringArena()
                    var config = makeConfig(
                        arena: arena,
                        address: resolved,
                        deviceName: deviceName,
                        identity: identity,
                        expectedFingerprint: fingerprint,
                        video: video
                    )
                    var negotiated = CwNegotiatedSession()
                    var session: OpaquePointer?
                    try CellWarpFFIStatus.check(cw_session_connect(&config, &negotiated, &session))
                    guard let session else { throw CellWarpError.connectionFailed }
                    return CellWarpConnection(session: session, negotiated: negotiated)
                }
                if gate.claim() {
                    continuation.resume(with: result)
                } else if case .success(let late) = result {
                    late.disconnect()
                }
            }
            thread.qualityOfService = .userInitiated
            thread.start()
            if let timeout {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if gate.claim() { continuation.resume(throwing: CellWarpError.timedOut) }
                }
            }
        }
    }

    static func makeConfig(
        arena: CStringArena,
        address: String,
        deviceName: String,
        identity: CellWarpIdentity,
        expectedFingerprint: String?,
        video: CellWarpVideoRequest
    ) -> CwSessionConfig {
        let w = UInt16(clamping: video.width)
        let h = UInt16(clamping: video.height)
        return CwSessionConfig(
            host_addr: arena.make(address),
            server_name: arena.make("host"),
            client_name: arena.make(deviceName),
            client_cert_pem: arena.make(identity.certificatePEM),
            client_key_pem: arena.make(identity.privateKeyPEM),
            expected_host_fingerprint: arena.make(expectedFingerprint),
            uplink_rate_hz: 250,
            video: CwVideoConfig(
                codec: UInt8(CW_CODEC_HEVC),
                width: w,
                height: h,
                fps: UInt16(clamping: video.fps),
                bitrate_kbps: UInt32(clamping: video.bitrateKbps),
                max_datagram_payload: 0,
                hdr: video.hdr
            ),
            // Warp (stick-driven reprojection) needs the Metal renderer; until
            // then ask for a plain stream so there is no overscan border to crop.
            warp: CwWarpConfig(
                enabled: false,
                overscan_percent: 0,
                hud_mask_enabled: false,
                fov_deg: 90,
                nominal_width: w,
                nominal_height: h,
                hud_grid_w: 1,
                hud_grid_h: 1
            )
        )
    }
}

/// A live connection. All methods block (control requests wait for the
/// host's reply), so call them from background threads. Thread-safe: the core
/// serializes control requests internally.
public final class CellWarpConnection: @unchecked Sendable {
    let session: OpaquePointer
    public let protocolVersion: UInt8
    public let negotiatedWidth: Int
    public let negotiatedHeight: Int
    public let negotiatedFPS: Int
    /// The stream the host accepted at connect time.
    public let negotiatedMode: CellWarpVideoMode
    let negotiatedMaxPayload: UInt16
    private let lock = NSLock()
    private var closed = false

    init(session: OpaquePointer, negotiated: CwNegotiatedSession) {
        self.session = session
        self.protocolVersion = negotiated.protocol_version
        self.negotiatedWidth = Int(negotiated.video.width)
        self.negotiatedHeight = Int(negotiated.video.height)
        self.negotiatedFPS = Int(negotiated.video.fps)
        self.negotiatedMode = CellWarpVideoMode(negotiated.video)
        self.negotiatedMaxPayload = negotiated.video.max_datagram_payload
    }

    deinit {
        disconnect()
    }

    /// Close the QUIC connection. The host keeps the game running for its
    /// linger time so a later connect resumes it. Make sure no thread is still
    /// inside a datagram/event call on this connection.
    public func disconnect() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        cw_session_disconnect(session)
    }

    public func query(timeoutMs: UInt32 = 3000) throws -> CellWarpSessionInfo {
        var info = CwSessionInfo()
        try CellWarpFFIStatus.check(cw_session_query(session, timeoutMs, &info))
        let app = Self.takeAppStatus(&info.app)
        return CellWarpSessionInfo(
            resumed: info.resumed,
            canLaunchApps: info.can_launch_apps,
            lingerSecs: info.linger_secs,
            app: app,
            hdrCapable: info.hdr_capable
        )
    }

    /// Change the running stream (resolution, fps, starting bitrate, HDR).
    /// Returns what the host applied, which may differ from `mode`. Size, fps
    /// and bitrate apply in place followed by a keyframe; toggling HDR restarts
    /// the host encoder (new VPS/SPS/PPS + keyframe).
    public func reofferVideo(_ mode: CellWarpVideoMode, timeoutMs: UInt32 = 5000) throws -> CellWarpVideoMode {
        var offer = CwVideoConfig(
            codec: UInt8(CW_CODEC_HEVC),
            width: UInt16(clamping: mode.width),
            height: UInt16(clamping: mode.height),
            fps: UInt16(clamping: mode.fps),
            bitrate_kbps: UInt32(clamping: mode.bitrateKbps),
            max_datagram_payload: negotiatedMaxPayload,
            hdr: mode.hdr
        )
        var accepted = CwVideoConfig()
        try CellWarpFFIStatus.check(cw_session_reoffer_video(session, &offer, timeoutMs, &accepted))
        return CellWarpVideoMode(accepted)
    }

    public func listApps(timeoutMs: UInt32 = 5000) throws -> [CellWarpApp] {
        var entries: UnsafeMutablePointer<CwAppEntry>?
        var count = 0
        try CellWarpFFIStatus.check(cw_session_list_apps(session, timeoutMs, &entries, &count))
        defer { cw_app_list_free(entries, count) }
        guard let entries else { return [] }
        return (0..<count).map { i in
            let e = entries[i]
            return CellWarpApp(
                id: e.id.map { String(cString: $0) } ?? "",
                name: e.name.map { String(cString: $0) } ?? "",
                coverEtag: e.cover_etag
            )
        }
    }

    /// Portrait cover image bytes (JPEG/PNG/WebP), or nil if the app has none.
    public func cover(appID: String, timeoutMs: UInt32 = 15000) throws -> Data? {
        var cover = CwAppCover()
        let status = appID.withCString { cw_session_get_app_cover(session, $0, timeoutMs, &cover) }
        defer { cw_app_cover_free(&cover) }
        try CellWarpFFIStatus.check(status)
        guard let ptr = cover.data_ptr, cover.data_len > 0 else { return nil }
        return Data(bytes: ptr, count: cover.data_len)
    }

    public func launch(appID: String, timeoutMs: UInt32 = 10000) throws -> CellWarpAppStatus {
        var out = CwAppStatus()
        let status = appID.withCString { cw_session_launch_app(session, $0, timeoutMs, &out) }
        let result = Self.takeAppStatus(&out)
        if status == CW_STATUS_REFUSED {
            throw CellWarpError.refused(result.message)
        }
        try CellWarpFFIStatus.check(status)
        return result
    }

    public func stopApp(timeoutMs: UInt32 = 10000) throws -> CellWarpAppStatus {
        var out = CwAppStatus()
        let status = cw_session_stop_app(session, timeoutMs, &out)
        let result = Self.takeAppStatus(&out)
        try CellWarpFFIStatus.check(status)
        return result
    }

    /// Stop the game and end the host session.
    public func endSession(timeoutMs: UInt32 = 5000) throws {
        try CellWarpFFIStatus.check(cw_session_end(session, timeoutMs))
    }

    /// Size the host's virtual display. Returns the size the host applied.
    @discardableResult
    public func offerVirtualOutput(width: Int, height: Int, refreshHz: Int, timeoutMs: UInt32 = 5000) throws -> (width: Int, height: Int, refreshHz: Int) {
        var w: UInt16 = 0
        var h: UInt16 = 0
        var mhz: UInt32 = 0
        try CellWarpFFIStatus.check(cw_session_offer_virtual_output(
            session,
            UInt16(clamping: width),
            UInt16(clamping: height),
            UInt32(clamping: refreshHz * 1000),
            0,
            timeoutMs,
            &w, &h, &mhz
        ))
        return (Int(w), Int(h), Int((mhz + 500) / 1000))
    }

    public func negotiateAudio(bitrateKbps: Int, timeoutMs: UInt32 = 3000) throws -> CwAudioConfig {
        var config = CwAudioConfig()
        try CellWarpFFIStatus.check(cw_session_negotiate_audio(session, UInt16(clamping: bitrateKbps), timeoutMs, &config))
        return config
    }

    /// Next host notification within `timeoutMs`, or nil.
    public func pollEvent(timeoutMs: UInt32 = 200) -> CellWarpEvent? {
        var ev = CwSessionEvent()
        guard cw_session_poll_event(session, timeoutMs, &ev) == CW_STATUS_OK else { return nil }
        let app = Self.takeAppStatus(&ev.app)
        switch Int32(ev.kind) {
        case CW_EVENT_APP_STATUS: return .appStatus(app)
        case CW_EVENT_STREAM_ADAPTATION:
            return .adaptation(targetFPS: ev.target_fps, targetBitrateKbps: ev.target_bitrate_kbps, fecPermille: ev.fec_ratio_permille)
        case CW_EVENT_SESSION_ENDED: return .sessionEnded
        case CW_EVENT_CONNECTION_CLOSED: return .connectionClosed(code: ev.close_code)
        default: return nil
        }
    }

    /// Re-bind the UDP socket after a network change (Wi-Fi ↔ cellular); QUIC migrates the connection.
    public func rebindSocket() {
        _ = cw_session_rebind_socket(session)
    }

    @discardableResult
    func send(_ buffer: UnsafePointer<UInt8>, _ length: Int) -> Bool {
        cw_session_send_datagram(session, buffer, length) == CW_STATUS_OK
    }

    /// Receive one datagram into `buffer`. Returns its length, 0 on timeout, -1 when the connection is gone.
    func receive(into buffer: UnsafeMutablePointer<UInt8>, capacity: Int, timeoutMs: UInt32) -> Int {
        var length = 0
        let status = cw_session_recv_datagram(session, timeoutMs, buffer, capacity, &length)
        switch status {
        case CW_STATUS_OK: return length
        case CW_STATUS_NO_DATA, CW_STATUS_BUFFER_TOO_SMALL: return 0
        default: return -1
        }
    }

    static func takeAppStatus(_ status: inout CwAppStatus) -> CellWarpAppStatus {
        let result = CellWarpAppStatus(
            appId: status.app_id.map { String(cString: $0) } ?? "",
            state: CellWarpAppStatus.State(rawValue: status.state) ?? .idle,
            pid: status.pid,
            exitCode: status.exit_code,
            message: status.message.map { String(cString: $0) } ?? ""
        )
        cw_app_status_free(&status)
        return result
    }
}

extension CellWarpVideoMode {
    init(_ config: CwVideoConfig) {
        self.init(
            width: Int(config.width),
            height: Int(config.height),
            fps: Int(config.fps),
            bitrateKbps: Int(config.bitrate_kbps),
            hdr: config.hdr
        )
    }
}
