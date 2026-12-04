import CMoonlightCommon
import Combine
import Foundation
import PlyxInputEngine

/// Connection lifecycle state for an active Moonlight / Sunshine stream session.
public enum StreamConnectionState: Equatable, Sendable {
    case idle
    case connecting(String)
    case streaming
    case failed(String)
    case disconnected
}

/// Mouse buttons supported by Moonlight relative trackpad / pointer events.
public enum MoonlightMouseButton: Sendable {
    case left
    case right
    case middle

    var cValue: Int32 {
        switch self {
        case .left: return Int32(BUTTON_LEFT)
        case .right: return Int32(BUTTON_RIGHT)
        case .middle: return Int32(BUTTON_MIDDLE)
        }
    }
}

/// Live telemetry reported by `MoonlightStreamSession`.
public struct MoonlightStreamStats: Equatable, Sendable {
    public var fps: Double
    public var rttMs: Int
    public var codecName: String

    public init(fps: Double = 0, rttMs: Int = 0, codecName: String = "HEVC") {
        self.fps = fps
        self.rttMs = rttMs
        self.codecName = codecName
    }
}

/// Manages a `moonlight-common-c` streaming lifecycle, video/audio pipelines, and controller input forwarding.
public final class MoonlightStreamSession: ObservableObject {
    @Published public private(set) var state: StreamConnectionState = .idle
    @Published public private(set) var stats: MoonlightStreamStats = MoonlightStreamStats()

    public var onRumble: ((UInt16, UInt16) -> Void)? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return _onRumble
        }
        set {
            callbackLock.lock()
            _onRumble = newValue
            callbackLock.unlock()
        }
    }

    #if canImport(UIKit)
    public let videoDecoder: MoonlightVideoDecoder
    public let audioRenderer: MoonlightAudioRenderer
    #endif

    private let connectionQueue = DispatchQueue(label: "com.plyx.moonlight.connection", qos: .userInteractive)
    private let stateLock = NSLock()
    private let callbackLock = NSLock()
    private var _onRumble: ((UInt16, UInt16) -> Void)?
    private var isStreaming = false
    private var isStopping = false
    private var sentControllerArrival = false
    private var statsTimer: DispatchSourceTimer?
    private var lastFrameCount: UInt64 = 0
    private var currentFrameCount: UInt64 = 0
    private var lastStatsTimestamp: TimeInterval = 0

    private static let activeSessionLock = NSLock()
    private static weak var activeSession: MoonlightStreamSession?

    #if canImport(UIKit)
    public init(
        videoDecoder: MoonlightVideoDecoder = MoonlightVideoDecoder(),
        audioRenderer: MoonlightAudioRenderer = MoonlightAudioRenderer()
    ) {
        self.videoDecoder = videoDecoder
        self.audioRenderer = audioRenderer
        self.videoDecoder.onCodecUpdated = { [weak self] codecName in
            self?.updateCodecName(codecName)
        }
        self.videoDecoder.onFrameDecoded = { [weak self] in
            self?.incrementDecodedFrameCount()
        }
    }
    #else
    public init() {}
    #endif

    deinit {
        stopStatsTimer()
    }

    /// Starts streaming to `host` using `launchResult` and `settings` via `LiStartConnection`.
    public func start(
        host: MoonlightHost,
        launchResult: MoonlightLaunchResult,
        settings: MoonlightStreamSettings,
        serverInfo: MoonlightServerInfo? = nil
    ) {
        stateLock.lock()
        isStopping = false
        isStreaming = false
        sentControllerArrival = false
        currentFrameCount = 0
        lastFrameCount = 0
        lastStatsTimestamp = Date.timeIntervalSinceReferenceDate
        stateLock.unlock()

        Self.activeSessionLock.lock()
        Self.activeSession = self
        Self.activeSessionLock.unlock()

        publishState(.connecting("Starting connection"))

        let address = host.address
        let appVersion = serverInfo?.appVersion ?? "7.1.431.-1"
        let gfeVersion = serverInfo?.gfeVersion ?? ""
        let reportedCodecSupport = serverInfo?.serverCodecModeSupport ?? 0
        let rtspURL = launchResult.rtspSessionURL

        connectionQueue.async { [weak self] in
            self?.runConnection(
                address: address,
                appVersion: appVersion,
                gfeVersion: gfeVersion,
                reportedCodecSupport: reportedCodecSupport,
                rtspURL: rtspURL,
                launchResult: launchResult,
                settings: settings
            )
        }
    }

    private func runConnection(
        address: String,
        appVersion: String,
        gfeVersion: String,
        reportedCodecSupport: Int,
        rtspURL: String,
        launchResult: MoonlightLaunchResult,
        settings: MoonlightStreamSettings
    ) {
        var streamConfig = STREAM_CONFIGURATION()
        LiInitializeStreamConfiguration(&streamConfig)
        streamConfig.width = Int32(settings.width)
        streamConfig.height = Int32(settings.height)
        streamConfig.fps = Int32(settings.fps)
        streamConfig.bitrate = Int32(settings.bitrateKbps)
        streamConfig.packetSize = 1024
        streamConfig.streamingRemotely = STREAM_CFG_AUTO
        // AUDIO_CONFIGURATION_STEREO = MAKE_AUDIO_CONFIGURATION(2, 0x3)
        streamConfig.audioConfiguration = Int32((0x3 << 16) | (2 << 8) | 0xCA)
        let hevc10Mask: Int32 = settings.enableHDR ? Int32(VIDEO_FORMAT_H265_MAIN10) : 0
        streamConfig.supportedVideoFormats = Int32(VIDEO_FORMAT_H264) | Int32(VIDEO_FORMAT_H265) | hevc10Mask
        streamConfig.clientRefreshRateX100 = Int32(settings.fps * 100)
        streamConfig.colorSpace = Int32(settings.enableHDR ? COLORSPACE_REC_2020 : COLORSPACE_REC_709)
        streamConfig.colorRange = COLOR_RANGE_LIMITED
        streamConfig.encryptionFlags = Int32(bitPattern: UInt32(ENCFLG_ALL))

        Self.copyKeyBytes(launchResult.aesKey, into: &streamConfig.remoteInputAesKey)
        let ivBytes: Data
        if launchResult.aesIV.count >= 16 {
            ivBytes = launchResult.aesIV
        } else {
            ivBytes = withUnsafeBytes(of: launchResult.rikeyId.bigEndian) { Data($0) }
                + Data(repeating: 0, count: 12)
        }
        Self.copyKeyBytes(ivBytes, into: &streamConfig.remoteInputAesIv)

        var drCallbacks = DECODER_RENDERER_CALLBACKS()
        LiInitializeVideoCallbacks(&drCallbacks)
        drCallbacks.capabilities = CAPABILITY_DIRECT_SUBMIT
        drCallbacks.setup = Self.drSetup
        drCallbacks.start = Self.drStart
        drCallbacks.stop = Self.drStop
        drCallbacks.cleanup = Self.drCleanup
        drCallbacks.submitDecodeUnit = Self.drSubmitDecodeUnit

        var arCallbacks = AUDIO_RENDERER_CALLBACKS()
        LiInitializeAudioCallbacks(&arCallbacks)
        arCallbacks.capabilities = CAPABILITY_DIRECT_SUBMIT | CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION
        arCallbacks.`init` = Self.arInit
        arCallbacks.start = Self.arStart
        arCallbacks.stop = Self.arStop
        arCallbacks.cleanup = Self.arCleanup
        arCallbacks.decodeAndPlaySample = Self.arDecodeAndPlaySample

        var clCallbacks = CONNECTION_LISTENER_CALLBACKS()
        LiInitializeConnectionCallbacks(&clCallbacks)
        clCallbacks.stageStarting = Self.clStageStarting
        clCallbacks.stageComplete = Self.clStageComplete
        clCallbacks.stageFailed = Self.clStageFailed
        clCallbacks.connectionStarted = Self.clConnectionStarted
        clCallbacks.connectionTerminated = Self.clConnectionTerminated
        clCallbacks.rumble = Self.clRumble
        clCallbacks.setHdrMode = Self.clSetHdrMode
        clCallbacks.setMotionEventState = Self.clSetMotionEventState

        let scm10Bit: Int32 = settings.enableHDR ? Int32(SCM_HEVC_MAIN10) : 0
        let fallbackCodecSupport = Int32(SCM_H264) | Int32(SCM_HEVC) | scm10Bit
        let codecSupport = reportedCodecSupport != 0 ? Int32(reportedCodecSupport) : fallbackCodecSupport

        let startStatus: Int32 = address.withCString { addrPtr in
            appVersion.withCString { appVerPtr in
                gfeVersion.withCString { gfeVerPtr in
                    rtspURL.withCString { rtspPtr in
                        var serverInformation = SERVER_INFORMATION()
                        LiInitializeServerInformation(&serverInformation)
                        serverInformation.address = addrPtr
                        serverInformation.serverInfoAppVersion = appVerPtr
                        serverInformation.serverInfoGfeVersion = gfeVerPtr
                        serverInformation.rtspSessionUrl = rtspPtr
                        serverInformation.serverCodecModeSupport = codecSupport

                        return LiStartConnection(
                            &serverInformation,
                            &streamConfig,
                            &clCallbacks,
                            &drCallbacks,
                            &arCallbacks,
                            nil,
                            0,
                            nil,
                            0
                        )
                    }
                }
            }
        }

        stateLock.lock()
        let stopped = isStopping
        stateLock.unlock()

        if startStatus != 0 && !stopped {
            setStreaming(false)
            publishState(.failed("Stream connection failed (error \(startStatus))"))
        }
    }

    /// Stops the active Moonlight stream and tears down C sockets/threads.
    public func stop() {
        stateLock.lock()
        isStopping = true
        isStreaming = false
        stateLock.unlock()

        stopStatsTimer()
        LiInterruptConnection()

        connectionQueue.async { [weak self] in
            LiStopConnection()
            self?.publishState(.disconnected)
        }
    }

    /// Sends mapped controller, DS4 motion, and relative mouse events to `moonlight-common-c`.
    public func sendInput(_ state: ProcessedInputState, outputMode: GyroOutputMode) {
        stateLock.lock()
        let active = isStreaming
        let needsArrival = !sentControllerArrival
        if active && needsArrival {
            sentControllerArrival = true
        }
        stateLock.unlock()

        guard active else { return }

        if needsArrival {
            let buttonCaps = UInt32(
                A_FLAG | B_FLAG | X_FLAG | Y_FLAG |
                UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG |
                LB_FLAG | RB_FLAG | PLAY_FLAG | BACK_FLAG |
                LS_CLK_FLAG | RS_CLK_FLAG | SPECIAL_FLAG
            )
            let caps = UInt16(
                LI_CCAP_ANALOG_TRIGGERS | LI_CCAP_RUMBLE | LI_CCAP_ACCEL | LI_CCAP_GYRO
            )
            let controllerType: UInt8 = outputMode == .nativeDS4Motion
                ? UInt8(LI_CTYPE_PS)
                : UInt8(LI_CTYPE_XBOX)
            LiSendControllerArrivalEvent(0, 0x1, controllerType, buttonCaps, caps)
        }

        let mapped = MoonlightInputMapper.map(state, outputMode: outputMode)
        let pad = mapped.controller

        LiSendMultiControllerEvent(
            0,
            0x1,
            pad.buttonFlags,
            pad.leftTrigger,
            pad.rightTrigger,
            pad.leftStickX,
            pad.leftStickY,
            pad.rightStickX,
            pad.rightStickY
        )

        if let motion = mapped.ds4Motion {
            LiSendControllerMotionEvent(
                0,
                UInt8(LI_MOTION_TYPE_GYRO),
                motion.gyroDegPerSec.x,
                motion.gyroDegPerSec.y,
                motion.gyroDegPerSec.z
            )
            LiSendControllerMotionEvent(
                0,
                UInt8(LI_MOTION_TYPE_ACCEL),
                motion.accelMetersPerSecSq.x,
                motion.accelMetersPerSecSq.y,
                motion.accelMetersPerSecSq.z
            )
        }

        if let mouse = mapped.mouseDelta {
            LiSendMouseMoveEvent(mouse.dx, mouse.dy)
        }
    }

    /// Sends a relative mouse movement delta from the full-screen trackpad overlay.
    public func sendMouseMove(dx: Int16, dy: Int16) {
        guard dx != 0 || dy != 0 else { return }
        stateLock.lock()
        let active = isStreaming
        stateLock.unlock()
        guard active else { return }
        LiSendMouseMoveEvent(dx, dy)
    }

    /// Sends a mouse button press or release event from the full-screen trackpad overlay.
    public func sendMouseButton(_ button: MoonlightMouseButton, pressed: Bool) {
        stateLock.lock()
        let active = isStreaming
        stateLock.unlock()
        guard active else { return }
        let action = pressed ? Int8(BUTTON_ACTION_PRESS) : Int8(BUTTON_ACTION_RELEASE)
        LiSendMouseButtonEvent(action, button.cValue)
    }

    /// Sends high-resolution mouse scroll deltas (vertical + optional Sunshine horizontal scroll).
    public func sendMouseScroll(deltaY: Int16, deltaX: Int16 = 0) {
        guard deltaY != 0 || deltaX != 0 else { return }
        stateLock.lock()
        let active = isStreaming
        stateLock.unlock()
        guard active else { return }
        if deltaY != 0 {
            LiSendHighResScrollEvent(deltaY)
        }
        if deltaX != 0 {
            _ = LiSendHighResHScrollEvent(deltaX)
        }
    }

    /// Keys the software keyboard sends as real key presses (Windows virtual-key codes).
    public enum KeyboardKey: Sendable {
        case backspace, enter, tab, escape

        var virtualKey: Int16 {
            switch self {
            case .backspace: return 0x08
            case .tab: return 0x09
            case .enter: return 0x0D
            case .escape: return 0x1B
            }
        }
    }

    /// Types text on the host as Unicode (Sunshine), so symbols and emoji arrive as typed.
    public func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        stateLock.lock()
        let active = isStreaming
        stateLock.unlock()
        guard active else { return }
        var utf8 = Array(text.utf8)
        utf8.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buf.count) { ptr in
                _ = LiSendUtf8TextEvent(ptr, UInt32(buf.count))
            }
        }
    }

    /// Taps a non-text key (press then release).
    public func sendKey(_ key: KeyboardKey) {
        stateLock.lock()
        let active = isStreaming
        stateLock.unlock()
        guard active else { return }
        _ = LiSendKeyboardEvent(key.virtualKey, Int8(KEY_ACTION_DOWN), 0)
        _ = LiSendKeyboardEvent(key.virtualKey, Int8(KEY_ACTION_UP), 0)
    }

    // MARK: - Internal State & Stats

    private func setStreaming(_ streaming: Bool) {
        stateLock.lock()
        isStreaming = streaming
        stateLock.unlock()
    }

    private func publishState(_ newState: StreamConnectionState) {
        DispatchQueue.main.async { [weak self] in
            self?.state = newState
        }
    }

    private func updateCodecName(_ codecName: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stats.codecName = codecName
        }
    }

    private func incrementDecodedFrameCount() {
        stateLock.lock()
        currentFrameCount &+= 1
        stateLock.unlock()
    }

    private func startStatsTimer() {
        stopStatsTimer()

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }

            self.stateLock.lock()
            let active = self.isStreaming
            let frames = self.currentFrameCount
            let prevFrames = self.lastFrameCount
            let now = Date.timeIntervalSinceReferenceDate
            let dt = max(0.001, now - self.lastStatsTimestamp)
            self.lastFrameCount = frames
            self.lastStatsTimestamp = now
            self.stateLock.unlock()

            guard active else { return }

            let fps = Double(frames &- prevFrames) / dt
            var rtt: UInt32 = 0
            var rttVariance: UInt32 = 0
            let hasRTT = LiGetEstimatedRttInfo(&rtt, &rttVariance)

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.stats.fps = fps
                if hasRTT {
                    self.stats.rttMs = Int(rtt)
                }
            }
        }

        stateLock.lock()
        statsTimer = timer
        stateLock.unlock()
        timer.resume()
    }

    private func stopStatsTimer() {
        stateLock.lock()
        let timer = statsTimer
        statsTimer = nil
        stateLock.unlock()
        timer?.cancel()
    }

    private static func copyKeyBytes<T>(_ data: Data, into tuple: inout T) {
        withUnsafeMutableBytes(of: &tuple) { dest in
            dest.initializeMemory(as: UInt8.self, repeating: 0)
            let count = min(dest.count, data.count)
            if count > 0 {
                _ = data.prefix(count).copyBytes(to: dest.bindMemory(to: UInt8.self))
            }
        }
    }

    private static func currentSession() -> MoonlightStreamSession? {
        activeSessionLock.lock()
        defer { activeSessionLock.unlock() }
        return activeSession
    }

    // MARK: - C Decoder Callbacks

    private static let drSetup: DecoderRendererSetup = { videoFormat, width, height, redrawRate, _, _ in
        #if canImport(UIKit)
        return currentSession()?.videoDecoder.setup(
            videoFormat: videoFormat,
            width: width,
            height: height,
            redrawRate: redrawRate
        ) ?? 0
        #else
        return 0
        #endif
    }

    private static let drStart: DecoderRendererStart = {
        #if canImport(UIKit)
        currentSession()?.videoDecoder.start()
        #endif
    }

    private static let drStop: DecoderRendererStop = {
        #if canImport(UIKit)
        currentSession()?.videoDecoder.stop()
        #endif
    }

    private static let drCleanup: DecoderRendererCleanup = {
        #if canImport(UIKit)
        currentSession()?.videoDecoder.cleanup()
        #endif
    }

    private static let drSubmitDecodeUnit: DecoderRendererSubmitDecodeUnit = { decodeUnit in
        #if canImport(UIKit)
        guard let decodeUnit, let session = currentSession() else {
            return DR_OK
        }
        return session.videoDecoder.submitDecodeUnit(decodeUnit)
        #else
        return DR_OK
        #endif
    }

    // MARK: - C Audio Callbacks

    private static let arInit: AudioRendererInit = { audioConfiguration, opusConfig, _, _ in
        #if canImport(UIKit)
        guard let opusConfig, let session = currentSession() else {
            return 0
        }
        return session.audioRenderer.initialize(
            audioConfiguration: audioConfiguration,
            opusConfig: opusConfig.pointee
        )
        #else
        return 0
        #endif
    }

    private static let arStart: AudioRendererStart = {
        #if canImport(UIKit)
        currentSession()?.audioRenderer.start()
        #endif
    }

    private static let arStop: AudioRendererStop = {
        #if canImport(UIKit)
        currentSession()?.audioRenderer.stop()
        #endif
    }

    private static let arCleanup: AudioRendererCleanup = {
        #if canImport(UIKit)
        currentSession()?.audioRenderer.cleanup()
        #endif
    }

    private static let arDecodeAndPlaySample: AudioRendererDecodeAndPlaySample = { sampleData, sampleLength in
        #if canImport(UIKit)
        currentSession()?.audioRenderer.decodeAndPlaySample(sampleData, length: sampleLength)
        #endif
    }

    // MARK: - C Connection Listener Callbacks

    private static let clStageStarting: ConnListenerStageStarting = { stage in
        guard let session = currentSession() else { return }
        let stageName = LiGetStageName(stage).map { String(cString: $0) } ?? "Connecting"
        session.publishState(.connecting(stageName.capitalized))
    }

    private static let clStageComplete: ConnListenerStageComplete = { _ in }

    private static let clStageFailed: ConnListenerStageFailed = { stage, errorCode in
        guard let session = currentSession() else { return }
        let stageName = LiGetStageName(stage).map { String(cString: $0) } ?? "Stage \(stage)"
        session.setStreaming(false)
        session.stopStatsTimer()
        session.publishState(.failed("\(stageName) failed (\(errorCode))"))
    }

    private static let clConnectionStarted: ConnListenerConnectionStarted = {
        guard let session = currentSession() else { return }
        session.setStreaming(true)
        session.startStatsTimer()
        session.publishState(.streaming)
    }

    private static let clConnectionTerminated: ConnListenerConnectionTerminated = { errorCode in
        guard let session = currentSession() else { return }
        session.setStreaming(false)
        session.stopStatsTimer()
        if errorCode == ML_ERROR_GRACEFUL_TERMINATION {
            session.publishState(.disconnected)
        } else {
            session.publishState(.failed("Connection terminated (\(errorCode))"))
        }
    }

    private static let clRumble: ConnListenerRumble = { controllerNumber, lowFreqMotor, highFreqMotor in
        guard controllerNumber == 0, let session = currentSession() else { return }
        session.onRumble?(lowFreqMotor, highFreqMotor)
    }

    private static let clSetHdrMode: ConnListenerSetHdrMode = { hdrEnabled in
        #if canImport(UIKit)
        currentSession()?.videoDecoder.setHdrMode(hdrEnabled)
        #endif
    }

    private static let clSetMotionEventState: ConnListenerSetMotionEventState = { _, _, _ in
        // Sunshine / DS4 virtual controller motion reporting is driven by the user's PlyxInputEngine output mode.
    }
}
