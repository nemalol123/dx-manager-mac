import Foundation
import DXCore
import VideoToolbox
import CoreMedia

public struct DecodedFrame {
    public var buffer: CVPixelBuffer
    public var timing: FrameTiming
}

/// Annex B (H.264/H.265) → VideoToolbox, hardware only.
public final class VideoDecoder {
    public var onFrame: ((DecodedFrame) -> Void)?
    public var onSample: ((CMSampleBuffer) -> Void)?
    public let codec: VideoCodec
    private let stats: SessionStats
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var parameterSets: [Data] = []
    private var needKeyFrame = true
    public var onNeedKeyFrame: (() -> Void)?
    private let pending = NSLock()
    private var inFlight = 0

    public init(codec: VideoCodec, stats: SessionStats) { self.codec = codec; self.stats = stats }
    deinit { invalidate() }

    public func invalidate() {
        if let s = session { VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s) }
        session = nil
    }

    static func nalUnits(_ d: Data) -> [Range<Int>] {
        var r: [Range<Int>] = []
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            let n = p.count
            var i = 0, start = -1
            while i + 2 < n {
                if p[i + 2] > 1 { i += 3; continue }
                if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
                    if start >= 0 {
                        var end = i
                        while end > start && p[end - 1] == 0 { end -= 1 }
                        r.append(start..<end)
                    }
                    start = i + 3; i += 3
                } else { i += 1 }
            }
            if start >= 0 && start < n { r.append(start..<n) }
        }
        return r
    }

    private func isParameterSet(_ b: UInt8) -> Bool {
        codec == .h264 ? [7, 8].contains(b & 0x1F) : [32, 33, 34].contains((b >> 1) & 0x3F)
    }

    public func configure(_ data: Data) {
        let sets = Self.nalUnits(data).map { data.subdata(in: data.startIndex + $0.lowerBound..<data.startIndex + $0.upperBound) }.filter { isParameterSet($0[$0.startIndex]) }
        guard !sets.isEmpty else { return }
        if sets == parameterSets, session != nil { return }
        parameterSets = sets
        rebuild()
    }

    private func rebuild() {
        invalidate()
        needKeyFrame = true
        var f: CMFormatDescription?
        let copies = parameterSets.map { [UInt8]($0) }
        let pointers = copies.map { c -> UnsafePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: c.count); p.initialize(from: c, count: c.count); return UnsafePointer(p)
        }
        defer { pointers.forEach { $0.deallocate() } }
        let sizes = copies.map { $0.count }
        let status = codec == .h264
            ? CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                                                                 parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &f)
            : CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                                                                 parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
        guard status == noErr, let f else { dxlog("decoder: format description error \(status)"); return }
        format = f
        let ext = CMFormatDescriptionGetExtensions(f) as? [String: Any] ?? [:]
        let full = (ext[kCMFormatDescriptionExtension_FullRangeVideo as String] as? NSNumber)?.boolValue ?? false
        let ten = ((ext["BitsPerComponent"] as? NSNumber)?.intValue ?? 8) > 8
        let pixel: OSType = ten ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                                : (full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: pixel, kCVPixelBufferMetalCompatibilityKey: true,
                                      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let spec: [CFString: Any] = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true]
        var s: VTDecompressionSession?
        let r = VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: spec as CFDictionary,
                                             imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
        guard r == noErr, let s else { dxlog("decoder: VideoToolbox session error \(r)"); return }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = s
        let d = CMVideoFormatDescriptionGetDimensions(f)
        dxlog("decoder: VideoToolbox hardware \(codec.title) \(d.width)x\(d.height)\(ten ? " 10-bit" : "")")
    }

    public func decode(_ data: Data, key: Bool, timing: FrameTiming) {
        let units = Self.nalUnits(data)
        if key, let first = units.first, isParameterSet(data[data.startIndex + first.lowerBound]) { configure(data) }
        guard let session, let format else { stats.skipped(); return }
        if needKeyFrame {
            guard key else { stats.skipped(); onNeedKeyFrame?(); return }
            needKeyFrame = false
        }
        var avcc = Data(capacity: data.count + 8)
        for u in units {
            let b = data[data.startIndex + u.lowerBound]
            if isParameterSet(b) { continue }
            avcc.appendBE(UInt32(u.count))
            avcc.append(data[(data.startIndex + u.lowerBound)..<(data.startIndex + u.upperBound)])
        }
        guard !avcc.isEmpty else { stats.skipped(); return }
        var block: CMBlockBuffer?
        let n = avcc.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: n, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              avcc.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n) }) == noErr
        else { stats.decodeFailed(); return }
        var info = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: timing.pts, timescale: 1_000_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?, size = n
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &info, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample
        else { stats.decodeFailed(); return }
        if !key, let a = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        onSample?(sample)
        var t = timing
        let r = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            guard status == noErr, let image else {
                self.stats.decodeFailed(); self.needKeyFrame = true; self.onNeedKeyFrame?()
                return
            }
            t.decoded = nowMicros()
            self.stats.decodedFrame()
            self.onFrame?(DecodedFrame(buffer: image, timing: t))
        }
        if r != noErr {
            stats.decodeFailed()
            if r == kVTInvalidSessionErr { rebuild() }
            needKeyFrame = true
            onNeedKeyFrame?()
        }
    }
}

/// Latest-frame mailbox: a frame that was not drawn in time is superseded, never queued.
public final class FrameMailbox {
    private let lock = NSLock()
    private var frame: DecodedFrame?
    private let stats: SessionStats
    public let signal = DispatchSemaphore(value: 0)
    public init(stats: SessionStats) { self.stats = stats }
    public func put(_ f: DecodedFrame) {
        lock.lock()
        let replaced = frame != nil
        frame = f
        lock.unlock()
        if replaced { stats.droppedStale() } else { signal.signal() }
    }
    public func take() -> DecodedFrame? { lock.lock(); defer { lock.unlock() }; let f = frame; frame = nil; return f }
}
