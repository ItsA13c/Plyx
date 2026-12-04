import CellWarpFFI
import Combine
import Foundation
import Network
import PlyxInputEngine
import UIKit

/// Drives one CellWarp stream: connect → size the host display → audio →
/// resume or launch the app → datagram loops. UI observes `state` / `stats`.
@MainActor
public final class CellWarpStreamSession: ObservableObject {
    public enum State: Equatable {
        case idle
        case connecting(String)
        case streaming
        /// The game exited or the session was ended (by this or another device / the host).
        case ended(String)
        case failed(String)
    }

    public struct Stats: Equatable {
        public var fps: Double = 0
        public var targetBitrateKbps: UInt32 = 0
        public var targetFPS: UInt16 = 0
        public var width: Int = 0
        public var height: Int = 0
        public var skippedFrames: UInt64 = 0
        public var decodeErrors: UInt64 = 0
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var stats = Stats()
    @Published public private(set) var runningAppID: String?
    /// Session pointer position in stream pixels (mirrors the host's clamped cursor).
    @Published public private(set) var cursor: CGPoint = .zero
    /// Shown while the trackpad is used; hidden on controller input or after idling.
    @Published public private(set) var cursorVisible = false
    /// What the host is currently sending (its accepted config, not our request).
    @Published public private(set) var videoMode: CellWarpVideoMode?
    /// The host can stream HDR10 in this session.
    @Published public private(set) var hdrCapable = false
    /// How long the host keeps the game after a disconnect (`UInt32.max` = until ended).
    @Published public private(set) var lingerSecs: UInt32 = 0
    /// The host address the current connection uses (remember it for next time).
    @Published public private(set) var connectedAddress: String?
    /// True while a stream re-offer is in flight.
    @Published public private(set) var isApplyingVideo = false

    public enum MouseButton: Sendable {
        case left, right, middle

        var code: UInt16 {
            switch self {
            case .left: return 0x110
            case .right: return 0x111
            case .middle: return 0x112
            }
        }
    }

    public enum KeyboardKey: Sendable {
        case backspace, enter, tab, escape

        var code: UInt16 {
            switch self {
            case .escape: return 1     // KEY_ESC
            case .backspace: return 14 // KEY_BACKSPACE
            case .tab: return 15       // KEY_TAB
            case .enter: return 28     // KEY_ENTER
            }
        }
    }

    /// Types text in the session using Linux key events on a US layout (the
    /// host compositor's default XKB keymap). Characters with no US key are skipped.
    public func sendText(_ text: String) {
        guard let engine else { return }
        for ch in text {
            guard let (code, shift) = CellWarpKeymap.usKey(for: ch) else { continue }
            engine.sendHID(Self.tap(code, shift: shift))
        }
    }

    public func sendKey(_ key: KeyboardKey) {
        guard let engine else { return }
        engine.sendHID(Self.tap(key.code, shift: false))
    }

    /// Press and release in a single datagram (at most 4 events), so a lost
    /// packet drops the whole keystroke instead of leaving a key held down.
    /// Not sent redundantly: the host doesn't de-duplicate, so a repeat would type twice.
    private static func tap(_ code: UInt16, shift: Bool) -> [CwHidEvent] {
        let leftShift: UInt16 = 42
        var events: [CwHidEvent] = []
        if shift { events.append(CwHidEvent(ev_type: 1, code: leftShift, value: 1)) }
        events.append(CwHidEvent(ev_type: 1, code: code, value: 1))
        events.append(CwHidEvent(ev_type: 1, code: code, value: 0))
        if shift { events.append(CwHidEvent(ev_type: 1, code: leftShift, value: 0)) }
        return events
    }

    private var cursorSynced = false
    private var cursorHideTask: Task<Void, Never>?

    public let videoDecoder = CellWarpVideoDecoder()
    private var engine: CellWarpStreamEngine? {
        didSet { inputSink.set(engine) }
    }
    /// Lets the input manager's thread reach the engine without hopping to the main actor.
    private nonisolated let inputSink = CellWarpInputSink()
    private var startTask: Task<Void, Never>?
    private var statsTimer: Timer?
    private var statsLastFrames: UInt64 = 0
    private var statsLastTime: CFAbsoluteTime = 0

    public init() {}

    /// Connect to `host` and stream `appID` (resumes it if it's already running
    /// there). `address` pins one of the host's addresses; nil tries the default
    /// address, then the others in order.
    public func start(
        host: CellWarpHost,
        address: String? = nil,
        appID: String,
        settings: CellWarpStreamSettings,
        deviceName: String
    ) {
        stopEngine(endSession: false)
        videoMode = nil
        connectedAddress = nil
        hdrCapable = false
        lingerSecs = 0
        state = .connecting("Connecting to \(host.name)…")
        let size = settings.resolvedSize(nativeSize: UIScreen.main.nativeBounds.size)
        let decoder = videoDecoder

        startTask = Task { [weak self] in
            do {
                let identity = try await Task.detached { try CellWarpIdentityStore.loadOrCreate() }.value
                let multiAddress = host.addresses.count > 1
                let pinned = address != nil
                let (connection, connectedTo) = try await CellWarpClient.connect(
                    host: host,
                    address: address,
                    deviceName: deviceName,
                    identity: identity,
                    video: CellWarpVideoRequest(
                        width: size.width,
                        height: size.height,
                        fps: settings.fps,
                        bitrateKbps: settings.startBitrateKbps,
                        hdr: settings.hdr
                    ),
                    onAttempt: { attempt in
                        guard multiAddress else { return }
                        let label = CellWarpAddress.kind(of: attempt).label.map { "\($0) (\(attempt))" } ?? attempt
                        Task { @MainActor [weak self] in
                            if case .connecting = self?.state {
                                self?.state = .connecting(pinned ? "Connecting via \(label)…" : "Trying \(label)…")
                            }
                        }
                    }
                )
                self?.connectedAddress = connectedTo
                self?.state = .connecting("Starting \(appID)…")
                let launched = try await Task.detached { () -> (CellWarpStreamEngine, String, CellWarpSessionInfo) in
                    _ = try? connection.offerVirtualOutput(width: size.width, height: size.height, refreshHz: settings.displayRefreshHz)
                    var audio: CellWarpAudioPlayer?
                    if settings.audioEnabled, let config = try? connection.negotiateAudio(bitrateKbps: settings.audioBitrateKbps), config.enabled {
                        audio = CellWarpAudioPlayer(config: config)
                    }
                    let info = try connection.query()
                    var running = info.app
                    if !(running.state == .running && running.appId == appID) {
                        if running.state == .running {
                            // The user picked a different game: switch (like Sunshine's "quit current app").
                            _ = try connection.stopApp()
                        }
                        running = try connection.launch(appID: appID)
                    }
                    let engine = CellWarpStreamEngine(connection: connection, decoder: decoder, audio: audio)
                    return (engine, running.appId, info)
                }.value
                guard let self, !Task.isCancelled else {
                    let orphan = launched.0
                    Task.detached { orphan.stop(endSession: false) }
                    return
                }
                self.engine = launched.0
                self.runningAppID = launched.1
                self.hdrCapable = launched.2.hdrCapable
                self.lingerSecs = launched.2.lingerSecs
                self.videoMode = connection.negotiatedMode
                launched.0.onEvent = { [weak self] event in
                    Task { @MainActor in self?.handle(event) }
                }
                launched.0.onConnectionLost = { [weak self] in
                    Task { @MainActor in self?.handleConnectionLost() }
                }
                launched.0.start()
                self.state = .streaming
                self.startStatsTimer()
            } catch is CancellationError {
                return
            } catch {
                self?.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Forward controller state (call at input rate from any thread). Any real
    /// controller activity hides the trackpad cursor.
    public nonisolated func sendInput(_ input: ProcessedInputState) {
        if inputSink.push(CellWarpInputMapper.map(input), gyroActive: input.gyroActive) {
            Task { @MainActor [weak self] in self?.hideCursor() }
        }
    }

    // MARK: - Mid-stream video changes

    /// Ask the host to change the running stream. Returns (and publishes) what
    /// the host accepted; the decoder picks up the new stream headers itself.
    @discardableResult
    public func applyVideo(_ requested: CellWarpVideoMode) async throws -> CellWarpVideoMode {
        guard let engine else { throw CellWarpError.connectionFailed }
        var request = requested
        if !hdrCapable { request.hdr = false }
        isApplyingVideo = true
        defer { isApplyingVideo = false }
        let accepted = try await Task.detached { try engine.reofferVideo(request) }.value
        videoMode = accepted
        stats.targetBitrateKbps = UInt32(clamping: accepted.bitrateKbps)
        return accepted
    }

    // MARK: - Trackpad pointer (the session's own seat, never the PC desktop)

    /// Relative pointer motion in stream pixels.
    public func sendMouseMove(dx: Int, dy: Int) {
        guard let engine, dx != 0 || dy != 0 else { return }
        let size = videoDecoder.videoSize
        guard size.width > 0, size.height > 0 else { return }
        if !cursorSynced {
            // The host keeps its cursor across reconnects: pin it to the top-left
            // corner (it clamps), then walk it to where we think it is.
            if cursor == .zero { cursor = CGPoint(x: size.width / 2, y: size.height / 2) }
            engine.sendHID([rel(0, -100_000), rel(1, -100_000)])
            engine.sendHID([rel(0, Int32(cursor.x)), rel(1, Int32(cursor.y))])
            cursorSynced = true
        }
        let x = min(max(cursor.x + CGFloat(dx), 0), size.width - 1)
        let y = min(max(cursor.y + CGFloat(dy), 0), size.height - 1)
        let mx = Int32(x - cursor.x), my = Int32(y - cursor.y)
        cursor = CGPoint(x: x, y: y)
        if mx != 0 || my != 0 { engine.sendHID([rel(0, mx), rel(1, my)]) }
        showCursor()
    }

    /// A press also re-focuses the game window on the host.
    public func sendMouseButton(_ button: MouseButton, pressed: Bool) {
        guard let engine else { return }
        if !cursorSynced { sendMouseMove(dx: 1, dy: 0) }
        engine.sendHID([CwHidEvent(ev_type: 1, code: button.code, value: pressed ? 1 : 0)], redundant: true)
        showCursor()
    }

    /// Scroll in high-resolution units (120 = one wheel notch), +dy = up.
    public func sendMouseScroll(dy: Int, dx: Int) {
        guard let engine else { return }
        var events: [CwHidEvent] = []
        if dy != 0 { events.append(rel(8, Int32(dy / 12))) }
        if dx != 0 { events.append(rel(6, Int32(dx / 12))) }
        if !events.isEmpty { engine.sendHID(events) }
        showCursor()
    }

    private func rel(_ code: UInt16, _ value: Int32) -> CwHidEvent {
        CwHidEvent(ev_type: 2, code: code, value: value)
    }

    private func showCursor() {
        if !cursorVisible { cursorVisible = true }
        inputSink.cursorShown = true
        cursorHideTask?.cancel()
        cursorHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hideCursor()
        }
    }

    private func hideCursor() {
        inputSink.cursorShown = false
        if cursorVisible { cursorVisible = false }
    }

    /// Leave the stream. `endSession: true` quits the game on the host;
    /// false keeps it running there (resume later from any device).
    public func stop(endSession: Bool) {
        stopEngine(endSession: endSession)
        if case .streaming = state { state = .idle }
        if case .connecting = state { state = .idle }
    }

    private func stopEngine(endSession: Bool) {
        cursorSynced = false
        cursorHideTask?.cancel()
        hideCursor()
        startTask?.cancel()
        startTask = nil
        statsTimer?.invalidate()
        statsTimer = nil
        if let engine {
            self.engine = nil
            Task.detached { engine.stop(endSession: endSession) }
        }
    }

    private func handle(_ event: CellWarpEvent) {
        switch event {
        case .appStatus(let status):
            if status.state == .exited || status.state == .failed {
                stopEngine(endSession: false)
                cursorSynced = false
            state = .ended(status.state == .failed && !status.message.isEmpty
                    ? "The game failed: \(status.message)"
                    : "The game closed on the host.")
            }
        case .adaptation(let fps, let kbps, _):
            stats.targetFPS = fps
            stats.targetBitrateKbps = kbps
        case .sessionEnded:
            stopEngine(endSession: false)
            state = .ended("The session was ended on the host.")
        case .connectionClosed(let code):
            stopEngine(endSession: false)
            switch code {
            case UInt32(CW_CLOSE_SUPERSEDED):
                state = .ended("Another device took over this session.")
            case UInt32(CW_CLOSE_SESSION_ENDED):
                state = .ended("The session was ended on the host.")
            case UInt32(CW_CLOSE_NOT_PAIRED):
                state = .failed(CellWarpError.notPaired.errorDescription ?? "Not paired")
            default:
                state = .failed("Connection to the host was lost. The game keeps running there for a few minutes; Retry resumes it.")
            }
        }
    }

    private func handleConnectionLost() {
        guard case .streaming = state else { return }
        stopEngine(endSession: false)
        state = .failed("Connection to the host was lost. The game keeps running there for a few minutes; Retry resumes it.")
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsLastFrames = videoDecoder.decodedFrames
        statsLastTime = CFAbsoluteTimeGetCurrent()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.engine else { return }
                let now = CFAbsoluteTimeGetCurrent()
                let frames = self.videoDecoder.decodedFrames
                self.stats.fps = Double(frames &- self.statsLastFrames) / max(now - self.statsLastTime, 0.001)
                self.statsLastFrames = frames
                self.statsLastTime = now
                let size = self.videoDecoder.videoSize
                self.stats.width = Int(size.width)
                self.stats.height = Int(size.height)
                self.stats.skippedFrames = engine.skippedFrames
                self.stats.decodeErrors = engine.decodeErrors
            }
        }
    }
}

/// The real-time part: owns the core and the threads. All `CwClientCore`
/// access is serialized by `coreLock`.
final class CellWarpStreamEngine: @unchecked Sendable {
    private let connection: CellWarpConnection
    private let decoder: CellWarpVideoDecoder
    private let audio: CellWarpAudioPlayer?
    private let core: OpaquePointer
    private let coreLock = NSLock()
    private let running = ManagedAtomicFlag()
    private let threads = DispatchGroup()
    private var hasInput = false
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature: String?

    var onEvent: ((CellWarpEvent) -> Void)?
    var onConnectionLost: (() -> Void)?
    private(set) var skippedFrames: UInt64 = 0
    private(set) var decodeErrors: UInt64 = 0

    init(connection: CellWarpConnection, decoder: CellWarpVideoDecoder, audio: CellWarpAudioPlayer?) {
        self.connection = connection
        self.decoder = decoder
        self.audio = audio
        self.core = cw_core_new(0)
    }

    deinit {
        cw_core_free(core)
    }

    func start() {
        running.set(true)
        audio?.start()
        spawn("cellwarp.recv", qos: .userInteractive) { [self] in receiveLoop() }
        spawn("cellwarp.uplink", qos: .userInteractive) { [self] in uplinkLoop() }
        spawn("cellwarp.events", qos: .utility) { [self] in eventLoop() }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let signature = path.availableInterfaces.map(\.name).joined(separator: ",") + "|\(path.status)"
            if let last = self.lastPathSignature, last != signature, path.status == .satisfied, self.running.get() {
                // Wi-Fi ↔ cellular: re-bind so QUIC migrates instead of timing out.
                self.connection.rebindSocket()
            }
            self.lastPathSignature = signature
        }
        pathMonitor.start(queue: DispatchQueue(label: "cellwarp.path"))
    }

    /// Stop threads, optionally end the host session, then disconnect. Blocks briefly.
    func stop(endSession: Bool) {
        let wasRunning = running.get()
        running.set(false)
        pathMonitor.cancel()
        if wasRunning {
            _ = threads.wait(timeout: .now() + 1.5)
        }
        audio?.stop()
        if endSession {
            try? connection.endSession()
        }
        connection.disconnect()
        decoder.invalidate()
    }

    func reofferVideo(_ mode: CellWarpVideoMode) throws -> CellWarpVideoMode {
        try connection.reofferVideo(mode)
    }

    func pushInput(_ state: CwInputState) {
        var s = state
        coreLock.lock()
        _ = cw_core_push_input(core, CellWarpClock.nowMicros32(), &s, nil)
        hasInput = true
        coreLock.unlock()
    }

    private var hidSeq: UInt32 = 0
    private let hidLock = NSLock()

    /// Send pointer events (4 per datagram). `redundant` sends each datagram
    /// twice so a lost press/release can't leave a button stuck.
    func sendHID(_ events: [CwHidEvent], redundant: Bool = false) {
        guard running.get() else { return }
        var buffer = [UInt8](repeating: 0, count: 64)
        var start = 0
        while start < events.count {
            let chunk = Array(events[start..<min(start + 4, events.count)])
            start += 4
            hidLock.lock()
            hidSeq &+= 1
            let seq = hidSeq
            hidLock.unlock()
            var len = 0
            let status = chunk.withUnsafeBufferPointer { evs in
                buffer.withUnsafeMutableBufferPointer { out in
                    cw_build_hid_datagram(seq, CellWarpClock.nowMicros32(), evs.baseAddress, evs.count, out.baseAddress, out.count, &len)
                }
            }
            guard status == CW_STATUS_OK, len > 0 else { continue }
            buffer.withUnsafeBufferPointer { b in
                connection.send(b.baseAddress!, len)
                if redundant { connection.send(b.baseAddress!, len) }
            }
        }
    }

    private func spawn(_ name: String, qos: QualityOfService, _ body: @escaping () -> Void) {
        threads.enter()
        let thread = Thread { [threads] in
            body()
            threads.leave()
        }
        thread.name = name
        thread.qualityOfService = qos
        thread.start()
    }

    private func receiveLoop() {
        let capacity = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        let feedback = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        defer {
            buffer.deallocate()
            feedback.deallocate()
        }
        while running.get() {
            let length = connection.receive(into: buffer, capacity: capacity, timeoutMs: 100)
            if length < 0 {
                if running.get() { onConnectionLost?() }
                return
            }
            guard length > 0 else { continue }
            switch buffer[0] {
            case 0x02:
                handleVideoSlice(buffer, length, feedback)
            case 0x04:
                audio?.push(buffer, length)
            default:
                // 0x05 HUD mask / 0x07 warp telemetry: only used by the warp renderer.
                break
            }
        }
    }

    private func handleVideoSlice(_ data: UnsafeMutablePointer<UInt8>, _ length: Int, _ feedback: UnsafeMutablePointer<UInt8>) {
        var frame = CwEncodedFrame()
        coreLock.lock()
        let status = cw_core_push_video_slice(core, data, length, CellWarpClock.nowMicros32(), &frame)
        coreLock.unlock()
        guard status == CW_STATUS_OK else { return }
        defer { cw_encoded_frame_free(&frame) }

        // A frame whose reference chain is broken must not reach the decoder:
        // keep showing the last good frame until the host's recovery frame.
        guard frame.chain_clean else {
            skippedFrames &+= 1
            return
        }
        guard let bytes = frame.data_ptr, frame.data_len > 0 else { return }
        let ok = decoder.decode(
            annexB: UnsafeBufferPointer(start: bytes, count: frame.data_len),
            presentationUs: CellWarpClock.nowMicros()
        )
        coreLock.lock()
        if ok {
            var len = 0
            if cw_core_build_frame_feedback(core, &frame, CellWarpClock.nowMicros32(), feedback, 64, &len) == CW_STATUS_OK, len > 0 {
                coreLock.unlock()
                connection.send(feedback, len)
                return
            }
        } else {
            decodeErrors &+= 1
            _ = cw_core_notify_decode_error(core)
        }
        coreLock.unlock()
    }

    /// Input at 250 Hz, network feedback every 25 ms.
    private func uplinkLoop() {
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
        defer { buffer.deallocate() }
        var nextFeedback = CellWarpClock.nowMicros()
        while running.get() {
            let now = CellWarpClock.nowMicros()
            var len = 0
            coreLock.lock()
            let inputReady = hasInput && cw_core_build_uplink_input(core, UInt32(truncatingIfNeeded: now), buffer, 256, &len) == CW_STATUS_OK
            coreLock.unlock()
            if inputReady, len > 0 {
                connection.send(buffer, len)
            }
            if now >= nextFeedback {
                nextFeedback = now + 25_000
                coreLock.lock()
                let fbReady = cw_core_build_network_feedback(core, buffer, 256, &len) == CW_STATUS_OK
                coreLock.unlock()
                if fbReady, len > 0 {
                    connection.send(buffer, len)
                }
            }
            Thread.sleep(forTimeInterval: 0.004)
        }
    }

    private func eventLoop() {
        while running.get() {
            if let event = connection.pollEvent(timeoutMs: 200) {
                onEvent?(event)
            }
        }
    }
}

final class CellWarpInputSink: @unchecked Sendable {
    private let lock = NSLock()
    private weak var engine: CellWarpStreamEngine?
    private var last = CwInputState()
    private var shown = false

    func set(_ newEngine: CellWarpStreamEngine?) { lock.lock(); engine = newEngine; lock.unlock() }

    var cursorShown: Bool {
        get { lock.lock(); defer { lock.unlock() }; return shown }
        set { lock.lock(); shown = newValue; lock.unlock() }
    }

    /// Forward controller state; returns true when it changed while the
    /// trackpad cursor is showing (so the caller hides it).
    /// The right stick carries gyro aim when gyro is active, so it only counts
    /// as controller activity when gyro is off (moving the phone shouldn't
    /// hide the cursor).
    func push(_ state: CwInputState, gyroActive: Bool) -> Bool {
        lock.lock()
        let target = engine
        var sig = state
        if gyroActive { sig.rx = 0; sig.ry = 0 }
        let changed = sig.buttons != last.buttons || sig.lt != last.lt || sig.rt != last.rt
            || abs(Int(sig.lx) - Int(last.lx)) > 3000 || abs(Int(sig.ly) - Int(last.ly)) > 3000
            || abs(Int(sig.rx) - Int(last.rx)) > 3000 || abs(Int(sig.ry) - Int(last.ry)) > 3000
        last = sig
        let hide = changed && shown
        if hide { shown = false }
        lock.unlock()
        target?.pushInput(state)
        return hide
    }
}

/// Minimal lock-protected Bool shared between threads.
final class ManagedAtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
}
