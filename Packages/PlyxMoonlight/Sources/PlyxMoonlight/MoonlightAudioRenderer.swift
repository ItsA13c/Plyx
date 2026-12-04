#if canImport(UIKit)
import AVFoundation
import AudioToolbox
import CMoonlightCommon
import Foundation

/// Low-latency Opus audio decoder and renderer built on Apple `AudioToolbox` + `AVAudioEngine`.
public final class MoonlightAudioRenderer {
    /// Non-zero sentinel returned from `AudioConverterComplexInputDataProc` once the single packet is consumed.
    private static let noMoreDataStatus: OSStatus = 0x6E6F6461 // 'noda'
    /// Cap queued PCM buffers (~30ms at 5ms/packet) so network jitter never causes unbounded audio lag drift.
    private static let maxQueuedBuffers: Int = 6
    /// Maximum Opus frame length at 48 kHz (60ms = 2880 samples) for `CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION`.
    private static let maxOpusFrameSamples: AVAudioFrameCount = 2880

    private final class InputContext {
        var data: UnsafePointer<UInt8>?
        var byteSize: UInt32 = 0
        var channelCount: UInt32 = 2
        var packetDesc = AudioStreamPacketDescription()
        var consumed = false
    }

    private let lock = NSLock()
    private var converter: AudioConverterRef?
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var pcmFormat: AVAudioFormat?
    private var outputASBD = AudioStreamBasicDescription()
    private var samplesPerFrame: UInt32 = 240
    private var channelCount: UInt32 = 2
    private var isRunning = false
    private var pendingBufferCount = 0
    private let inputContext = InputContext()

    public init() {}

    deinit {
        cleanup()
    }

    @discardableResult
    public func initialize(
        audioConfiguration: Int32,
        opusConfig: OPUS_MULTISTREAM_CONFIGURATION
    ) -> Int32 {
        cleanup()

        let sampleRate = Double(opusConfig.sampleRate > 0 ? opusConfig.sampleRate : 48_000)
        let channels = UInt32(max(1, min(2, opusConfig.channelCount)))
        let frameSamples = UInt32(opusConfig.samplesPerFrame > 0 ? opusConfig.samplesPerFrame : 240)

        var inputDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: frameSamples,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else {
            return -1
        }

        var outputDesc = format.streamDescription.pointee
        var newConverter: AudioConverterRef?
        let status = AudioConverterNew(&inputDesc, &outputDesc, &newConverter)
        guard status == noErr, let newConverter else {
            return Int32(status)
        }

        let audioEngine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        audioEngine.attach(node)
        audioEngine.connect(node, to: audioEngine.mainMixerNode, format: format)

        lock.lock()
        self.converter = newConverter
        self.engine = audioEngine
        self.playerNode = node
        self.pcmFormat = format
        self.outputASBD = outputDesc
        self.samplesPerFrame = frameSamples
        self.channelCount = channels
        lock.unlock()

        return 0
    }

    public func start() {
        lock.lock()
        let audioEngine = engine
        let node = playerNode
        lock.unlock()

        guard let audioEngine, let node else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setPreferredSampleRate(pcmFormat?.sampleRate ?? 48_000)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)

            if !audioEngine.isRunning {
                try audioEngine.start()
            }
            if !node.isPlaying {
                node.play()
            }

            lock.lock()
            isRunning = true
            lock.unlock()
        } catch {
            lock.lock()
            isRunning = false
            lock.unlock()
        }
    }

    public func stop() {
        lock.lock()
        isRunning = false
        pendingBufferCount = 0
        let audioEngine = engine
        let node = playerNode
        lock.unlock()

        node?.stop()
        audioEngine?.stop()
    }

    public func cleanup() {
        stop()

        lock.lock()
        let oldConverter = converter
        converter = nil
        engine = nil
        playerNode = nil
        pcmFormat = nil
        lock.unlock()

        if let oldConverter {
            AudioConverterDispose(oldConverter)
        }
    }

    public func decodeAndPlaySample(_ sampleData: UnsafeMutablePointer<CChar>?, length: Int32) {
        guard let sampleData, length > 0 else { return }

        lock.lock()
        guard isRunning, let converter, let pcmFormat, let playerNode else {
            lock.unlock()
            return
        }

        // Drop excess packets if the playback queue has backed up due to network jitter.
        if pendingBufferCount >= Self.maxQueuedBuffers {
            lock.unlock()
            return
        }

        let frameCapacity = max(AVAudioFrameCount(samplesPerFrame), Self.maxOpusFrameSamples)
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCapacity) else {
            lock.unlock()
            return
        }
        pcmBuffer.frameLength = frameCapacity

        inputContext.data = UnsafeRawPointer(sampleData).assumingMemoryBound(to: UInt8.self)
        inputContext.byteSize = UInt32(length)
        inputContext.channelCount = channelCount
        inputContext.packetDesc = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: 0,
            mDataByteSize: UInt32(length)
        )
        inputContext.consumed = false

        var outputPacketCount = frameCapacity
        let contextPtr = Unmanaged.passUnretained(inputContext).toOpaque()

        let status = AudioConverterFillComplexBuffer(
            converter,
            Self.inputDataProc,
            contextPtr,
            &outputPacketCount,
            pcmBuffer.mutableAudioBufferList,
            nil
        )

        let succeeded = (status == noErr || status == Self.noMoreDataStatus) && outputPacketCount > 0
        if succeeded {
            pendingBufferCount += 1
        }
        lock.unlock()

        guard succeeded else { return }
        pcmBuffer.frameLength = outputPacketCount
        playerNode.scheduleBuffer(pcmBuffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.pendingBufferCount > 0 {
                self.pendingBufferCount -= 1
            }
            self.lock.unlock()
        }
    }

    private static let inputDataProc: AudioConverterComplexInputDataProc = {
        _,
        ioNumberDataPackets,
        ioData,
        outDataPacketDescription,
        inUserData in
        guard let inUserData else {
            ioNumberDataPackets.pointee = 0
            return MoonlightAudioRenderer.noMoreDataStatus
        }

        let ctx = Unmanaged<InputContext>.fromOpaque(inUserData).takeUnretainedValue()
        if ctx.consumed || ctx.data == nil || ctx.byteSize == 0 {
            ioNumberDataPackets.pointee = 0
            return MoonlightAudioRenderer.noMoreDataStatus
        }

        ctx.consumed = true
        ioNumberDataPackets.pointee = 1

        let bufferList = UnsafeMutableAudioBufferListPointer(ioData)
        if !bufferList.isEmpty {
            bufferList[0].mNumberChannels = ctx.channelCount
            bufferList[0].mDataByteSize = ctx.byteSize
            bufferList[0].mData = UnsafeMutableRawPointer(mutating: ctx.data)
        }

        if let outDataPacketDescription {
            outDataPacketDescription.pointee = withUnsafeMutablePointer(to: &ctx.packetDesc) { $0 }
        }

        return noErr
    }
}
#endif
