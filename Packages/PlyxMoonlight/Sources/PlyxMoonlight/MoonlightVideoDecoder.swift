import Foundation

/// Pure-Foundation Annex-B bitstream parser shared by `MoonlightVideoDecoder` and unit tests.
/// Reassembles multi-chunk UDP/RTP fragments before scanning for `00 00 01` / `00 00 00 01` start codes
/// so large H.264/HEVC video slices are never prematurely split across RTP packet boundaries.
public enum MoonlightAnnexBParser {
    /// Extracts one or more raw NALU payloads (with Annex-B `00 00 01` / `00 00 00 01` start codes stripped).
    public static func extractNALUs(from data: Data) -> [Data] {
        guard !data.isEmpty else { return [] }
        return data.withUnsafeBytes { rawBytes in
            guard let base = rawBytes.bindMemory(to: UInt8.self).baseAddress else { return [] }
            let count = rawBytes.count

            func startCodeLength(at index: Int) -> Int {
                if index + 3 < count, base[index] == 0, base[index + 1] == 0, base[index + 2] == 0, base[index + 3] == 1 {
                    return 4
                }
                if index + 2 < count, base[index] == 0, base[index + 1] == 0, base[index + 2] == 1 {
                    return 3
                }
                return 0
            }

            // Locate first start code (skipping any leading padding bytes before the first NALU).
            var firstStart = -1
            var firstLen = 0
            var scan = 0
            while scan < count {
                let sc = startCodeLength(at: scan)
                if sc > 0 {
                    firstStart = scan
                    firstLen = sc
                    break
                }
                scan += 1
            }

            guard firstStart >= 0 else {
                return [data]
            }

            var nalus: [Data] = []
            var naluStart = firstStart + firstLen
            var i = naluStart
            while i < count {
                let sc = startCodeLength(at: i)
                if sc > 0 {
                    if i > naluStart {
                        nalus.append(Data(bytes: base + naluStart, count: i - naluStart))
                    }
                    i += sc
                    naluStart = i
                } else {
                    i += 1
                }
            }

            if count > naluStart {
                nalus.append(Data(bytes: base + naluStart, count: count - naluStart))
            }
            return nalus
        }
    }

    /// Converts a complete reassembled Annex-B frame bitstream into a 4-byte big-endian
    /// length-prefixed AVCC/HVCC payload ready for `CMBlockBuffer` / `VideoToolbox`.
    public static func convertToLengthPrefixed(_ annexB: Data) -> Data {
        let nalus = extractNALUs(from: annexB)
        guard !nalus.isEmpty else { return Data() }

        let totalSize = nalus.reduce(0) { $0 + 4 + $1.count }
        var out = Data(capacity: totalSize)
        for nalu in nalus where !nalu.isEmpty {
            var beLength = UInt32(nalu.count).bigEndian
            withUnsafeBytes(of: &beLength) { out.append(contentsOf: $0) }
            out.append(nalu)
        }
        return out
    }
}

#if canImport(UIKit)
import AVFoundation
import CMoonlightCommon
import CoreMedia
import Foundation
import SwiftUI
import UIKit
import VideoToolbox

/// Hardware-accelerated H.264 / HEVC Annex-B decoder backed by `AVSampleBufferDisplayLayer` + `VideoToolbox`.
public final class MoonlightVideoDecoder {
    public enum Codec: Sendable {
        case h264
        case hevc

        public var displayName: String {
            switch self {
            case .h264: return "H.264"
            case .hevc: return "HEVC"
            }
        }
    }

    public let displayLayer: AVSampleBufferDisplayLayer

    private let lock = NSLock()
    private var codec: Codec = .h264
    private var videoFormatMask: Int32 = 0
    private var formatDescription: CMVideoFormatDescription?
    private var lastSPS: [Data] = []
    private var lastPPS: [Data] = []
    private var lastVPS: [Data] = []
    private var hostHdrActive = false
    private var isStarted = false
    private var decodedFrameCount: UInt64 = 0

    public var onCodecUpdated: ((String) -> Void)?
    public var onFrameDecoded: (() -> Void)?

    public init(displayLayer: AVSampleBufferDisplayLayer = AVSampleBufferDisplayLayer()) {
        self.displayLayer = displayLayer
        displayLayer.videoGravity = .resizeAspect
    }

    @discardableResult
    public func setup(videoFormat: Int32, width: Int32, height: Int32, redrawRate: Int32) -> Int32 {
        lock.lock()
        self.videoFormatMask = videoFormat
        if (videoFormat & Int32(VIDEO_FORMAT_MASK_H265)) != 0 {
            self.codec = .hevc
        } else {
            self.codec = .h264
        }

        self.formatDescription = nil
        self.lastSPS = []
        self.lastPPS = []
        self.lastVPS = []
        self.decodedFrameCount = 0
        let codecName = self.codec.displayName
        lock.unlock()

        // Flush synchronously before start() so we never race against the first IDR frame.
        displayLayer.sampleBufferRenderer.flush()
        DispatchQueue.main.async { [weak self] in
            self?.onCodecUpdated?(codecName)
        }
        return 0
    }

    public func start() {
        lock.lock()
        isStarted = true
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        isStarted = false
        lock.unlock()

        displayLayer.sampleBufferRenderer.flush()
    }

    public func cleanup() {
        lock.lock()
        isStarted = false
        hostHdrActive = false
        formatDescription = nil
        lastSPS = []
        lastPPS = []
        lastVPS = []
        lock.unlock()
    }

    /// Invoked from `clSetHdrMode` when the host dynamically enables or disables HDR mid-stream.
    public func setHdrMode(_ enabled: Bool) {
        lock.lock()
        let changed = (hostHdrActive != enabled)
        hostHdrActive = enabled
        if changed {
            formatDescription = nil
        }
        let active = isStarted
        lock.unlock()

        if changed && active {
            LiRequestIdrFrame()
        }
    }

    public func submitDecodeUnit(_ decodeUnitPtr: UnsafeMutablePointer<DECODE_UNIT>) -> Int32 {
        lock.lock()
        guard isStarted else {
            lock.unlock()
            return DR_OK
        }
        let activeCodec = codec
        let currentMask = videoFormatMask
        let currentHostHdr = hostHdrActive
        lock.unlock()

        let decodeUnit = decodeUnitPtr.pointee
        let isIDR = decodeUnit.frameType == FRAME_TYPE_IDR

        var vpsList: [Data] = []
        var spsList: [Data] = []
        var ppsList: [Data] = []
        var contiguousPicAnnexB = Data()
        contiguousPicAnnexB.reserveCapacity(max(64, Int(decodeUnit.fullLength)))

        // moonlight-common-c splits a single large video NALU across dozens of ~1KB LENTRY RTP chunks.
        // Concatenate all BUFFER_TYPE_PICDATA entries FIRST before scanning for Annex-B start codes!
        var entryPtr = decodeUnit.bufferList
        while let entry = entryPtr {
            let length = Int(entry.pointee.length)
            if length > 0, let rawBytes = entry.pointee.data {
                let rawData = Data(bytes: rawBytes, count: length)
                switch entry.pointee.bufferType {
                case BUFFER_TYPE_VPS:
                    vpsList.append(contentsOf: Self.extractAnnexBNALUs(from: rawData))
                case BUFFER_TYPE_SPS:
                    spsList.append(contentsOf: Self.extractAnnexBNALUs(from: rawData))
                case BUFFER_TYPE_PPS:
                    ppsList.append(contentsOf: Self.extractAnnexBNALUs(from: rawData))
                default:
                    contiguousPicAnnexB.append(rawData)
                }
            }
            entryPtr = entry.pointee.next
        }

        if isIDR {
            let newFormatDesc = updateFormatDescriptionIfNeeded(
                codec: activeCodec,
                videoFormatMask: currentMask,
                hdrActive: decodeUnit.hdrActive || currentHostHdr,
                colorspace: decodeUnit.colorspace,
                vps: vpsList,
                sps: spsList,
                pps: ppsList
            )
            if newFormatDesc == nil {
                return DR_NEED_IDR
            }
        }

        lock.lock()
        let activeFormatDesc = formatDescription
        lock.unlock()

        guard let activeFormatDesc else {
            return DR_NEED_IDR
        }

        // Convert the complete reassembled Annex-B frame bitstream into 4-byte length-prefixed AVCC/HVCC NALUs.
        let avccPayload = Self.convertAnnexBToLengthPrefixed(contiguousPicAnnexB)
        guard !avccPayload.isEmpty else {
            return DR_OK
        }

        guard let sampleBuffer = createSampleBuffer(
            avccData: avccPayload,
            formatDescription: activeFormatDesc,
            presentationTimeUs: decodeUnit.presentationTimeUs
        ) else {
            return DR_NEED_IDR
        }

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            return DR_NEED_IDR
        }

        renderer.enqueue(sampleBuffer)

        lock.lock()
        decodedFrameCount &+= 1
        lock.unlock()
        onFrameDecoded?()

        return DR_OK
    }

    private func updateFormatDescriptionIfNeeded(
        codec: Codec,
        videoFormatMask: Int32,
        hdrActive: Bool,
        colorspace: UInt8,
        vps: [Data],
        sps: [Data],
        pps: [Data]
    ) -> CMVideoFormatDescription? {
        lock.lock()
        defer { lock.unlock() }

        let nextVPS = vps.isEmpty ? lastVPS : vps
        let nextSPS = sps.isEmpty ? lastSPS : sps
        let nextPPS = pps.isEmpty ? lastPPS : pps

        let parameterSetsChanged = (nextVPS != lastVPS) || (nextSPS != lastSPS) || (nextPPS != lastPPS)
        if !parameterSetsChanged, let existing = formatDescription {
            return existing
        }

        guard !nextSPS.isEmpty, !nextPPS.isEmpty else {
            return formatDescription
        }

        var createdDescription: CMVideoFormatDescription?
        let status: OSStatus

        switch codec {
        case .h264:
            let allSets = nextSPS + nextPPS
            status = Self.withParameterSetPointers(allSets) { pointers, sizes, count in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: count,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &createdDescription
                )
            }

        case .hevc:
            guard !nextVPS.isEmpty else {
                return formatDescription
            }
            let extensions = hevcExtensions(
                hdrActive: hdrActive || ((videoFormatMask & Int32(VIDEO_FORMAT_MASK_10BIT)) != 0),
                colorspace: colorspace
            )
            let allSets = nextVPS + nextSPS + nextPPS
            status = Self.withParameterSetPointers(allSets) { pointers, sizes, count in
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: count,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    extensions: extensions as CFDictionary?,
                    formatDescriptionOut: &createdDescription
                )
            }
        }

        guard status == noErr, let createdDescription else {
            return nil
        }

        lastVPS = nextVPS
        lastSPS = nextSPS
        lastPPS = nextPPS
        formatDescription = createdDescription
        return createdDescription
    }

    private static func withParameterSetPointers(
        _ sets: [Data],
        body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>, Int) -> OSStatus
    ) -> OSStatus {
        guard !sets.isEmpty else {
            return OSStatus(kCMFormatDescriptionError_InvalidParameter)
        }
        // Copy into stable contiguous backing buffer so pointers stay valid for the entire C call.
        var contiguous = Data()
        var offsets: [Int] = []
        var sizes: [Int] = []
        offsets.reserveCapacity(sets.count)
        sizes.reserveCapacity(sets.count)
        for set in sets {
            offsets.append(contiguous.count)
            sizes.append(set.count)
            contiguous.append(set)
        }
        return contiguous.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return OSStatus(kCMFormatDescriptionError_InvalidParameter)
            }
            let pointers = offsets.map { base.advanced(by: $0) }
            return pointers.withUnsafeBufferPointer { ptrBuf in
                sizes.withUnsafeBufferPointer { sizeBuf in
                    body(ptrBuf.baseAddress!, sizeBuf.baseAddress!, sets.count)
                }
            }
        }
    }

    private func hevcExtensions(hdrActive: Bool, colorspace: UInt8) -> [CFString: Any]? {
        guard hdrActive || colorspace == UInt8(COLORSPACE_REC_2020) else {
            return nil
        }

        var extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        ]

        var hdrMeta = SS_HDR_METADATA()
        if LiGetHdrMetadata(&hdrMeta) {
            // SS_HDR_METADATA contains anonymous structs that Swift cannot access by field name;
            // read its packed uint16_t layout directly (3 primaries, whitePoint, max/minDisplay, maxCLL, maxFALL).
            withUnsafeBytes(of: &hdrMeta) { raw in
                let words = raw.bindMemory(to: UInt16.self)
                guard words.count >= 12 else { return }

                if words[8] > 0 {
                    var mdcv = Data(capacity: 24)
                    for index in 0..<8 {
                        var be = words[index].bigEndian
                        mdcv.append(Data(bytes: &be, count: 2))
                    }
                    var maxLum = (UInt32(words[8]) * 10_000).bigEndian
                    var minLum = UInt32(words[9]).bigEndian
                    mdcv.append(Data(bytes: &maxLum, count: 4))
                    mdcv.append(Data(bytes: &minLum, count: 4))
                    extensions[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = mdcv as CFData
                }

                if words[10] > 0 || words[11] > 0 {
                    var clli = Data(capacity: 4)
                    var maxCLL = words[10].bigEndian
                    var maxFALL = words[11].bigEndian
                    clli.append(Data(bytes: &maxCLL, count: 2))
                    clli.append(Data(bytes: &maxFALL, count: 2))
                    extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo] = clli as CFData
                }
            }
        }

        return extensions
    }

    private func createSampleBuffer(
        avccData: Data,
        formatDescription: CMVideoFormatDescription,
        presentationTimeUs: UInt64
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let totalLength = avccData.count

        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalLength,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalLength,
            flags: 0,
            blockBufferOut: &blockBuffer
        )

        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else {
            return nil
        }

        let copyStatus = avccData.withUnsafeBytes { rawBuffer in
            CMBlockBufferReplaceDataBytes(
                with: rawBuffer.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: totalLength
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            return nil
        }

        let pts = CMTime(value: Int64(presentationTimeUs), timescale: 1_000_000)
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleSize = totalLength
        var sampleBuffer: CMSampleBuffer?

        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        guard sampleStatus == noErr, let sampleBuffer else {
            return nil
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        return sampleBuffer
    }

    /// Extracts one or more raw NALU payloads (with Annex-B `00 00 01` / `00 00 00 01` start codes stripped).
    public static func extractAnnexBNALUs(from data: Data) -> [Data] {
        MoonlightAnnexBParser.extractNALUs(from: data)
    }

    /// Converts a complete reassembled Annex-B frame bitstream into a 4-byte big-endian
    /// length-prefixed AVCC/HVCC payload ready for `CMBlockBuffer` / `VideoToolbox`.
    public static func convertAnnexBToLengthPrefixed(_ annexB: Data) -> Data {
        MoonlightAnnexBParser.convertToLengthPrefixed(annexB)
    }
}

/// UIKit container view backed by an `AVSampleBufferDisplayLayer`.
public final class MoonlightDisplayContainerView: UIView {
    public override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    public var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}

/// UIKit container view that keeps its attached `AVSampleBufferDisplayLayer` sized to `bounds`
/// across SwiftUI initial layout and orientation changes.
public final class MoonlightVideoHostView: UIView {
    private weak var videoLayer: AVSampleBufferDisplayLayer?

    public func attach(displayLayer: AVSampleBufferDisplayLayer) {
        if displayLayer.superlayer !== layer {
            displayLayer.removeFromSuperlayer()
            layer.addSublayer(displayLayer)
        }
        videoLayer = displayLayer
        syncLayerFrame()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        syncLayerFrame()
    }

    private func syncLayerFrame() {
        guard let videoLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }
}

/// SwiftUI view rendering decoded Moonlight video frames via `AVSampleBufferDisplayLayer`.
public struct MoonlightVideoView: UIViewRepresentable {
    public let decoder: MoonlightVideoDecoder

    public init(decoder: MoonlightVideoDecoder) {
        self.decoder = decoder
    }

    public func makeUIView(context: Context) -> MoonlightVideoHostView {
        let hostView = MoonlightVideoHostView(frame: .zero)
        hostView.backgroundColor = .black
        hostView.attach(displayLayer: decoder.displayLayer)
        return hostView
    }

    public func updateUIView(_ uiView: MoonlightVideoHostView, context: Context) {
        uiView.attach(displayLayer: decoder.displayLayer)
    }
}
#endif
