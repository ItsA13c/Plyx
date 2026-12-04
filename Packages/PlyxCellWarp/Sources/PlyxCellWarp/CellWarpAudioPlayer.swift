import AVFoundation
import CellWarpFFI
import Foundation

/// Pull-driven Opus playback: the render callback takes 20 ms steps from the
/// core's jitter buffer, which decodes them with its bundled libopus. Lost or
/// late packets come back concealed (Opus PLC fades the last sound instead of
/// cutting to silence), and the buffer deepens itself when the link is jittery.
/// Datagrams go in through `push(_:_:)` from the receive thread.
final class CellWarpAudioPlayer: @unchecked Sendable {
    private static let maxFrames = 2880 // 60 ms at 48 kHz

    private let jitter: OpaquePointer
    private let engine = AVAudioEngine()
    private let format: AVAudioFormat
    private var sourceNode: AVAudioSourceNode?

    // Render thread only: interleaved stereo from the core, then split.
    private var interleaved: [Float]
    private var left: [Float]
    private var right: [Float]
    private var readPos = 0
    private var fill = 0

    init?(config: CwAudioConfig) {
        let rate = Double(config.sample_rate_hz > 0 ? config.sample_rate_hz : 48_000)
        let channels = UInt32(max(1, min(2, Int(config.channels))))
        let frameSamples = Int(rate) * Int(max(config.frame_duration_ms, 1)) / 1000
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false) else {
            return nil
        }
        // Start at 2 frames (40 ms); the core grows it up to 8 on jittery links.
        guard let jb = cw_audio_buffer_new(2, 16, UInt16(clamping: frameSamples)) else {
            return nil
        }
        format = fmt
        jitter = jb
        interleaved = [Float](repeating: 0, count: Self.maxFrames * 2)
        left = [Float](repeating: 0, count: Self.maxFrames)
        right = left
    }

    deinit {
        stop()
        cw_audio_buffer_free(jitter)
    }

    /// Feed one `0x04` datagram (thread-safe).
    func push(_ data: UnsafePointer<UInt8>, _ length: Int) {
        _ = cw_audio_buffer_push(jitter, data, length)
    }

    /// Concealment / underrun / buffer-depth counters (thread-safe).
    func stats() -> CwAudioStats {
        var st = CwAudioStats()
        _ = cw_audio_buffer_stats(jitter, &st)
        return st
    }

    func start() {
        let node = AVAudioSourceNode(format: format) { [unowned self] _, _, frameCount, audioBufferList -> OSStatus in
            self.render(frames: Int(frameCount), into: audioBufferList)
            return noErr
        }
        sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setPreferredSampleRate(format.sampleRate)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            try engine.start()
        } catch {
            // Stream continues silently if audio can't start.
        }
    }

    func stop() {
        engine.stop()
        if let node = sourceNode {
            engine.detach(node)
            sourceNode = nil
        }
    }

    // MARK: - Render thread

    private func render(frames: Int, into list: UnsafeMutablePointer<AudioBufferList>) {
        let out = UnsafeMutableAudioBufferListPointer(list)
        var written = 0
        while written < frames {
            if fill - readPos == 0, !refill() {
                break
            }
            let n = min(fill - readPos, frames - written)
            for (index, buffer) in out.enumerated() {
                guard let dst = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let src = index == 0 ? left : right
                src.withUnsafeBufferPointer { s in
                    (dst + written).update(from: s.baseAddress! + readPos, count: n)
                }
            }
            readPos += n
            written += n
        }
        if written < frames {
            for buffer in out {
                guard let dst = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                (dst + written).update(repeating: 0, count: frames - written)
            }
        }
    }

    /// Decode one 20 ms step into the PCM queue. False while the jitter buffer is still filling.
    private func refill() -> Bool {
        readPos = 0
        fill = 0
        var frames = 0
        let status = interleaved.withUnsafeMutableBufferPointer { buf in
            cw_audio_buffer_render(jitter, buf.baseAddress, buf.count, &frames)
        }
        guard status == CW_STATUS_OK, frames > 0 else { return false }
        let n = min(frames, Self.maxFrames)
        let mono = format.channelCount == 1
        interleaved.withUnsafeBufferPointer { src in
            for i in 0..<n {
                let l = src[2 * i], r = src[2 * i + 1]
                left[i] = mono ? (l + r) * 0.5 : l
                right[i] = r
            }
        }
        fill = n
        return true
    }
}
