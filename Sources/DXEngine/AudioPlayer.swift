import AVFoundation
import DXCore

/// 48 kHz stereo PCM with a bounded buffer: latency can never build up, excess samples are dropped.
public final class AudioPlayer {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode!
    private let lock = NSLock()
    private var ring: [Float]
    private var readIndex = 0, available = 0 // in samples (2 per frame)
    private let target: Int, limit: Int
    private var primed = false
    public private(set) var underruns = 0, dropped = 0

    public init(bufferMs: Int) throws {
        target = max(10, bufferMs) * 48 * 2
        limit = target * 2 + 20 * 48 * 2
        ring = [Float](repeating: 0, count: 48000 * 2)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        node = AVAudioSourceNode(format: format) { [weak self] _, _, frames, abl in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            self?.render(Int(frames), list)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            try? self?.engine.start() // headphones plugged, output device changed…
        }
    }
    public var volume: Float { get { engine.mainMixerNode.outputVolume } set { engine.mainMixerNode.outputVolume = newValue } }
    public var bufferedMs: Double { lock.lock(); defer { lock.unlock() }; return Double(available) / 96 }

    private func render(_ frames: Int, _ list: UnsafeMutableAudioBufferListPointer) {
        lock.lock(); defer { lock.unlock() }
        let l = list[0].mData!.assumingMemoryBound(to: Float.self), r = (list.count > 1 ? list[1] : list[0]).mData!.assumingMemoryBound(to: Float.self)
        if !primed || available < frames * 2 {
            if primed { underruns += 1; primed = false }
            for i in 0..<frames { l[i] = 0; r[i] = 0 }
            return
        }
        for i in 0..<frames {
            l[i] = ring[readIndex]; r[i] = ring[readIndex + 1]
            readIndex += 2; if readIndex >= ring.count { readIndex = 0 }
        }
        available -= frames * 2
    }

    public func push(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for v in s {
                var w = readIndex + available
                if w >= ring.count { w -= ring.count }
                if available < ring.count { ring[w] = Float(Int16(littleEndian: v)) / 32768; available += 1 }
            }
        }
        if available > limit {
            let excess = (available - target) & ~1
            readIndex = (readIndex + excess) % ring.count
            available -= excess; dropped += excess / 2
        }
        if !primed && available >= target { primed = true }
    }
    public func stop() { engine.stop() }
}
