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
    private var units: [Range<Int>] = []
    /// Recycles the packet buffers once VideoToolbox releases them.
    private let pool = CMMemoryPoolCreate(options: nil)
    private var poolAllocator: CFAllocator { CMMemoryPoolGetAllocator(pool) }
    private var needKeyFrame = true
    public var onNeedKeyFrame: (() -> Void)?
    private let pending = NSLock()
    private var inFlight = 0

    public init(codec: VideoCodec, stats: SessionStats) { self.codec = codec; self.stats = stats }
    deinit { invalidate(); CMMemoryPoolInvalidate(pool) }

    /// Annex B → AVCC without a copy: when the kept units follow each other, each after a 4-byte start code, the start codes become
    /// big-endian lengths and the sample range is returned. Otherwise nothing is modified and nil is returned.
    static func rewriteInPlace(_ bytes: UnsafeMutablePointer<UInt8>, units: [Range<Int>], keep: (UInt8) -> Bool) -> Range<Int>? {
        var start = -1, end = -1
        for u in units where keep(bytes[u.lowerBound]) {
            let s = u.lowerBound - 4
            guard s >= 0, end < 0 || s == end, bytes[s] == 0, bytes[s + 1] == 0, bytes[s + 2] == 0, bytes[s + 3] == 1 else { return nil }
            if start < 0 { start = s }
            end = u.upperBound
        }
        guard start >= 0 else { return nil }
        for u in units where keep(bytes[u.lowerBound]) { writeLength(u.count, to: bytes + u.lowerBound - 4) }
        return start..<end
    }

    /// Annex B → AVCC with one copy; returns the bytes written.
    @discardableResult
    static func copyAVCC(_ bytes: UnsafePointer<UInt8>, units: [Range<Int>], keep: (UInt8) -> Bool, to out: UnsafeMutablePointer<UInt8>) -> Int {
        var o = out
        for u in units where keep(bytes[u.lowerBound]) {
            writeLength(u.count, to: o)
            (o + 4).update(from: bytes + u.lowerBound, count: u.count)
            o += 4 + u.count
        }
        return o - out
    }

    @inline(__always) private static func writeLength(_ n: Int, to p: UnsafeMutablePointer<UInt8>) {
        p[0] = UInt8(truncatingIfNeeded: n >> 24); p[1] = UInt8(truncatingIfNeeded: n >> 16); p[2] = UInt8(truncatingIfNeeded: n >> 8); p[3] = UInt8(truncatingIfNeeded: n)
    }

    public func invalidate() {
        if let s = session { VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s) }
        session = nil
    }

    static func nalUnits(_ d: Data) -> [Range<Int>] {
        var r: [Range<Int>] = []
        d.withUnsafeBytes { nalUnits($0, into: &r) }
        return r
    }

    /// NAL unit payload ranges (start codes excluded, trailing zeros of a unit trimmed) of an Annex B buffer.
    static func nalUnits(_ p: UnsafeRawBufferPointer, into r: inout [Range<Int>]) {
        r.removeAll(keepingCapacity: true)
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

    private func isParameterSet(_ b: UInt8) -> Bool {
        if codec == .h264 { let t = b & 0x1F; return t == 7 || t == 8 }
        let t = (b >> 1) & 0x3F
        return t >= 32 && t <= 34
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

    /// A packet buffer from the decoder's memory pool: the socket reads the payload straight into it, then `decode(_:key:timing:)`.
    public struct Packet {
        public let block: CMBlockBuffer
        public let bytes: UnsafeMutableRawPointer
        public let count: Int
    }

    public func packet(size: Int) -> Packet? {
        guard size > 0 else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: poolAllocator, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        var p: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &p) == kCMBlockBufferNoErr,
              let p else { return nil }
        return Packet(block: block, bytes: UnsafeMutableRawPointer(p), count: size)
    }

    /// Annex B in a `Data` (tests, tools): one copy into a packet buffer.
    public func decode(_ data: Data, key: Bool, timing: FrameTiming) {
        guard let p = packet(size: data.count) else { stats.skipped(); return }
        data.copyBytes(to: p.bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        decode(p, key: key, timing: timing)
    }

    /// Annex B packet → AVCC sample. When every slice has a 4-byte start code (the usual MediaCodec output), the start codes are
    /// rewritten in place into lengths and the packet buffer itself is the sample (no copy); otherwise the slices are copied once.
    public func decode(_ packet: Packet, key: Bool, timing: FrameTiming) {
        let bytes = packet.bytes.assumingMemoryBound(to: UInt8.self)
        let buffer = UnsafeRawBufferPointer(start: packet.bytes, count: packet.count)
        Self.nalUnits(buffer, into: &units)
        if key, let first = units.first, isParameterSet(bytes[first.lowerBound]) { configure(Data(buffer)) }
        guard let session, let format else { stats.skipped(); return }
        if needKeyFrame {
            guard key else { stats.skipped(); onNeedKeyFrame?(); return }
            needKeyFrame = false
        }
        // Slices only: parameter sets went to the format description
        func keep(_ b: UInt8) -> Bool { !isParameterSet(b) }
        var total = 0
        for u in units where keep(bytes[u.lowerBound]) { total += 4 + u.count }
        guard total > 0 else { stats.skipped(); return }
        var block: CMBlockBuffer?
        let n: Int
        if let r = Self.rewriteInPlace(bytes, units: units, keep: keep) {
            n = r.count
            if r.lowerBound == 0 && n == packet.count { block = packet.block }
            else if CMBlockBufferCreateWithBufferReference(allocator: nil, referenceBuffer: packet.block, offsetToData: r.lowerBound, dataLength: n,
                                                           flags: 0, blockBufferOut: &block) != noErr { block = nil }
        } else {
            n = total
            if let out = self.packet(size: n) {
                Self.copyAVCC(bytes, units: units, keep: keep, to: out.bytes.assumingMemoryBound(to: UInt8.self))
                block = out.block
            }
        }
        guard let block else { stats.decodeFailed(); return }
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
