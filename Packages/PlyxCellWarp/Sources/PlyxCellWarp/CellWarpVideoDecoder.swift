import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import UIKit
import VideoToolbox

/// HEVC Annex-B → `VTDecompressionSession` → `AVSampleBufferDisplayLayer`.
///
/// Decodes synchronously so the caller learns per frame whether decoding
/// worked: CellWarp ACKs every decoded frame (that ACK lets the host answer a
/// loss with a small recovery frame instead of a keyframe) and reports
/// failures so the host sends recovery.
private final class DecodeResult: @unchecked Sendable {
    var status: OSStatus = noErr
    var image: CVImageBuffer?
}

public final class CellWarpVideoDecoder: @unchecked Sendable {
    public let displayLayer = AVSampleBufferDisplayLayer()

    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var outputFormat: CMVideoFormatDescription?
    public private(set) var decodedFrames: UInt64 = 0
    public private(set) var videoSize: CGSize = .zero
    /// The current stream is HDR10 (PQ / BT.2020, decoded to 10-bit).
    public private(set) var isHDR = false
    /// HDR10 static metadata from the host's SEI (ST 2086 mastering display, CLL).
    private var masteringDisplay: Data?
    private var contentLightLevel: Data?

    public init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
    }

    deinit {
        invalidate()
    }

    public func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
        outputFormat = nil
        parameterSets = []
        isHDR = false
        updateDynamicRange(hdr: false)
    }

    /// Decode one complete access unit (Annex-B). Returns false on failure,
    /// including "no parameter sets yet" (the caller asks the host for recovery).
    @discardableResult
    public func decode(annexB: UnsafeBufferPointer<UInt8>, presentationUs: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        var vps: [Data] = []
        var sps: [Data] = []
        var pps: [Data] = []
        var sample = Data(capacity: annexB.count + 16)
        var hdrSEI: HDRStaticMetadata?

        for nalu in Self.nalUnits(in: annexB) where !nalu.isEmpty {
            let type = (nalu[nalu.startIndex] >> 1) & 0x3F
            switch type {
            case 32: vps.append(Data(nalu))
            case 33: sps.append(Data(nalu))
            case 34: pps.append(Data(nalu))
            case 35: continue // access unit delimiter
            case 39:
                // Prefix SEI: the host sends HDR10 metadata with every HDR keyframe.
                if let meta = HDRStaticMetadata(seiNAL: Data(nalu)) { hdrSEI = meta }
                var length = UInt32(nalu.count).bigEndian
                withUnsafeBytes(of: &length) { sample.append(contentsOf: $0) }
                sample.append(contentsOf: nalu)
            default:
                var length = UInt32(nalu.count).bigEndian
                withUnsafeBytes(of: &length) { sample.append(contentsOf: $0) }
                sample.append(contentsOf: nalu)
            }
        }

        if !vps.isEmpty, !sps.isEmpty, !pps.isEmpty {
            // A keyframe: the host's HDR10 metadata SEI says whether it's HDR10
            // (VideoToolbox doesn't reliably surface the SPS colour info).
            let sets = vps + sps + pps
            let hdr = hdrSEI != nil
            if let hdrSEI {
                masteringDisplay = hdrSEI.masteringDisplay
                contentLightLevel = hdrSEI.contentLightLevel
            }
            if sets != parameterSets || session == nil || hdr != isHDR {
                guard makeSession(parameterSets: sets, hdrHint: hdr) else { return false }
            }
        }
        guard let session, let formatDescription, !sample.isEmpty else { return false }
        guard let sampleBuffer = Self.makeSampleBuffer(sample, format: formatDescription, presentationUs: presentationUs) else {
            return false
        }

        // No async flag: the handler runs before DecodeFrame returns.
        let result = DecodeResult()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: nil
        ) { status, _, imageBuffer, _, _ in
            result.status = status
            result.image = imageBuffer
        }
        let decodeStatus = result.status
        let decoded = result.image

        if status == kVTInvalidSessionErr || decodeStatus == kVTInvalidSessionErr {
            // iOS tears sessions down in the background: rebuild on the next IDR.
            VTDecompressionSessionInvalidate(session)
            self.session = nil
            parameterSets = []
            return false
        }
        guard status == noErr, decodeStatus == noErr, let decoded else { return false }

        display(decoded, presentationUs: presentationUs)
        decodedFrames &+= 1
        return true
    }

    private func makeSession(parameterSets sets: [Data], hdrHint: Bool) -> Bool {
        if let session {
            VTDecompressionSessionInvalidate(session)
            self.session = nil
        }
        var description: CMVideoFormatDescription?
        let status = Self.withPointers(sets) { pointers, sizes, count in
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                extensions: hdrHint ? Self.hdrFormatExtensions : nil,
                formatDescriptionOut: &description
            )
        }
        guard status == noErr, let description else { return false }

        // HDR10 streams (PQ transfer in the SPS VUI) decode to 10-bit; 8-bit
        // output would band and, without the colour tags, look washed out.
        let hdr = hdrHint
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: hdr
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var newSession: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        guard createStatus == noErr, let newSession else { return false }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_MaximizePowerEfficiency, value: kCFBooleanFalse)

        session = newSession
        formatDescription = description
        parameterSets = sets
        outputFormat = nil
        let dims = CMVideoFormatDescriptionGetDimensions(description)
        videoSize = CGSize(width: Int(dims.width), height: Int(dims.height))
        if hdr != isHDR {
            isHDR = hdr
            updateDynamicRange(hdr: hdr)
        }
        return true
    }

    /// BT.2020 / PQ colour tags for the HDR10 format description (VideoToolbox
    /// doesn't reliably carry them over from the SPS VUI).
    private static let hdrFormatExtensions: CFDictionary = [
        kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
        kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
        kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
        kCMFormatDescriptionExtension_FullRangeVideo: false
    ] as CFDictionary

    /// Tag decoded HDR frames so the display layer renders them as PQ / BT.2020
    /// and tone-maps with the host's HDR10 metadata.
    private func tagHDR(_ image: CVImageBuffer) {
        CVBufferSetAttachment(image, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(image, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        if let masteringDisplay {
            CVBufferSetAttachment(image, kCVImageBufferMasteringDisplayColorVolumeKey, masteringDisplay as CFData, .shouldPropagate)
        }
        if let contentLightLevel {
            CVBufferSetAttachment(image, kCVImageBufferContentLightLevelInfoKey, contentLightLevel as CFData, .shouldPropagate)
        }
    }

    /// EDR on for HDR streams only (it costs power).
    private func updateDynamicRange(hdr: Bool) {
        let layer = displayLayer
        let apply = {
            if #available(iOS 26.0, *) {
                layer.preferredDynamicRange = hdr ? .high : .standard
            } else {
                layer.wantsExtendedDynamicRangeContent = hdr
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func display(_ image: CVImageBuffer, presentationUs: UInt64) {
        if isHDR { tagHDR(image) }
        if outputFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(outputFormat!, imageBuffer: image) {
            var fmt: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescriptionOut: &fmt)
            outputFormat = fmt
        }
        guard let outputFormat else { return }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(presentationUs), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var buffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: image,
            formatDescription: outputFormat,
            sampleTiming: &timing,
            sampleBufferOut: &buffer
        ) == noErr, let buffer else { return }
        Self.markDisplayImmediately(buffer)

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(buffer)
    }

    // MARK: - Helpers

    /// Split Annex-B into NAL units (start codes removed).
    static func nalUnits(in data: UnsafeBufferPointer<UInt8>) -> [Slice<UnsafeBufferPointer<UInt8>>] {
        let n = data.count
        var units: [Slice<UnsafeBufferPointer<UInt8>>] = []
        var i = 0
        var start = -1
        while i + 2 < n {
            if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    // Zero bytes before a start code (4-byte codes, trailing_zero_8bits)
                    // are never part of the NAL unit.
                    while end > start, data[end - 1] == 0 { end -= 1 }
                    units.append(data[start..<end])
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < n {
            units.append(data[start..<n])
        }
        return units
    }

    private static func makeSampleBuffer(_ avcc: Data, format: CMVideoFormatDescription, presentationUs: UInt64) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(presentationUs), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sample
        ) == noErr else { return nil }
        return sample
    }

    private static func markDisplayImmediately(_ buffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(
            dict,
            Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
            Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
        )
    }

    private static func withPointers(
        _ sets: [Data],
        body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>, Int) -> OSStatus
    ) -> OSStatus {
        var contiguous = Data()
        var offsets: [Int] = []
        let sizes = sets.map(\.count)
        for set in sets {
            offsets.append(contiguous.count)
            contiguous.append(set)
        }
        return contiguous.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            let pointers = offsets.map { UnsafePointer(base.advanced(by: $0)) }
            return pointers.withUnsafeBufferPointer { p in
                sizes.withUnsafeBufferPointer { s in body(p.baseAddress!, s.baseAddress!, sets.count) }
            }
        }
    }
}

/// UIView hosting the decoder's display layer, kept sized to bounds.
public final class CellWarpVideoHostView: UIView {
    private weak var videoLayer: AVSampleBufferDisplayLayer?

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        if layer.superlayer !== self.layer {
            layer.removeFromSuperlayer()
            self.layer.addSublayer(layer)
        }
        videoLayer = layer
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer?.frame = bounds
        CATransaction.commit()
    }
}

public struct CellWarpVideoView: UIViewRepresentable {
    public let decoder: CellWarpVideoDecoder

    public init(decoder: CellWarpVideoDecoder) {
        self.decoder = decoder
    }

    public func makeUIView(context: Context) -> CellWarpVideoHostView {
        let view = CellWarpVideoHostView(frame: .zero)
        view.backgroundColor = .black
        view.attach(decoder.displayLayer)
        return view
    }

    public func updateUIView(_ uiView: CellWarpVideoHostView, context: Context) {
        uiView.attach(decoder.displayLayer)
    }
}

/// HDR10 static metadata from a prefix SEI NAL: `mastering_display_colour_volume`
/// (payload 137, 24 bytes) and `content_light_level_info` (payload 144, 4 bytes).
/// Both payloads are already in the big-endian layout Core Video's
/// `kCVImageBufferMasteringDisplayColorVolumeKey` / `ContentLightLevelInfoKey` expect.
struct HDRStaticMetadata {
    var masteringDisplay: Data?
    var contentLightLevel: Data?

    init?(seiNAL nal: Data) {
        // Drop the 2-byte NAL header and emulation-prevention bytes (00 00 03).
        var rbsp = [UInt8]()
        rbsp.reserveCapacity(nal.count)
        var zeros = 0
        for byte in nal.dropFirst(2) {
            if zeros >= 2 && byte == 3 { zeros = 0; continue }
            rbsp.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        var i = 0
        while i < rbsp.count, rbsp[i] != 0x80 { // 0x80 = rbsp trailing bits
            var type = 0
            while i < rbsp.count, rbsp[i] == 0xFF { type += 255; i += 1 }
            guard i < rbsp.count else { break }
            type += Int(rbsp[i]); i += 1
            var size = 0
            while i < rbsp.count, rbsp[i] == 0xFF { size += 255; i += 1 }
            guard i < rbsp.count else { break }
            size += Int(rbsp[i]); i += 1
            guard i + size <= rbsp.count else { break }
            let payload = Data(rbsp[i..<(i + size)])
            if type == 137, size == 24 { masteringDisplay = payload }
            if type == 144, size == 4 { contentLightLevel = payload }
            i += size
        }
        if masteringDisplay == nil && contentLightLevel == nil { return nil }
    }
}
