import AVFoundation
import DXCore
import os

/// Jitter buffer of 48 kHz stereo PCM between the network thread and the real-time render callback.
/// Latency is bounded (excess samples are dropped). The server stops sending after a while of silence and resumes with the sound:
/// such a gap is idle time, not an underrun, and playback resumes from the fresh data with the normal target buffering.
public final class AudioRing {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let ring: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var readIndex = 0, available = 0 // in samples (2 per frame)
    private let target: Int, limit: Int
    private let idleGap: Double
    private var primed = false
    /// Ran dry while playing; an underrun or the start of an idle gap, decided when data comes back.
    private var starved = false
    private var lastPush = -Double.infinity
    /// The last packet was (near) digital silence: the server goes quiet after silence, so running dry after it is idle time.
    private var lastSilent = false
    /// Largest sample magnitude still taken for silence.
    public static let silenceLevel: Int16 = 8
    private var _underruns = 0, _dropped = 0

    /// `idleGap`: seconds without any packet after which the stream is considered idle, whatever the last packet held.
    public init(bufferMs: Int, idleGap: Double = 0.25) {
        target = max(10, bufferMs) * 48 * 2
        limit = target * 2 + 20 * 48 * 2
        capacity = 48000 * 2
        ring = .allocate(capacity: capacity); ring.initialize(repeating: 0, count: capacity)
        lock = .allocate(capacity: 1); lock.initialize(to: os_unfair_lock())
        self.idleGap = idleGap
    }
    deinit { ring.deallocate(); lock.deinitialize(count: 1); lock.deallocate() }

    @inline(__always) private func locked<T>(_ body: () -> T) -> T { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return body() }

    public var bufferedMs: Double { locked { Double(available) / 96 } }
    public var underruns: Int { locked { _underruns } }
    public var dropped: Int { locked { _dropped } }
    public var isPlaying: Bool { locked { primed } }

    /// Little-endian interleaved Int16 stereo from the network. `now` in seconds (monotonic).
    public func push(_ bytes: UnsafeRawBufferPointer, now: Double = ProcessInfo.processInfo.systemUptime) {
        let count = bytes.count / 4 * 2 // whole stereo frames
        // The write position never moves under the consumer (it only advances the read index and shrinks `available` together),
        // so the conversion into the free part of the ring happens outside of the lock.
        let (write, free): (Int, Int) = locked {
            let idle = now - lastPush > idleGap || (starved && lastSilent)
            lastPush = now
            if idle && !primed {
                // Back from an idle gap: whatever was left before it is stale, start from the fresh data (no underrun)
                readIndex = (readIndex + available) % capacity; available = 0; starved = false
            } else if starved {
                _underruns += 1; starved = false
            }
            return ((readIndex + available) % capacity, capacity - available)
        }
        let n = min(count, free)
        var silent = true
        if let src = bytes.baseAddress {
            var w = write
            for k in 0..<count {
                let v = Int16(littleEndian: src.loadUnaligned(fromByteOffset: k * 2, as: Int16.self))
                if silent && (v > Self.silenceLevel || v < -Self.silenceLevel) { silent = false }
                guard k < n else { continue } // ring full: the newest samples are dropped
                ring[w] = Float(v) / 32768
                w += 1; if w == capacity { w = 0 }
            }
        }
        locked {
            lastSilent = silent
            available += n
            if available > limit {
                let excess = (available - target) & ~1
                readIndex = (readIndex + excess) % capacity
                available -= excess; _dropped += excess / 2
            }
            if !primed && available >= target { primed = true }
        }
    }

    /// Real-time render callback: no allocation, a short critical section (two block copies at most).
    public func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        os_unfair_lock_lock(lock)
        let need = frames * 2
        if !primed || available < need {
            if primed { primed = false; starved = true }
            os_unfair_lock_unlock(lock)
            left.update(repeating: 0, count: frames)
            if right != left { right.update(repeating: 0, count: frames) }
            return
        }
        var r = readIndex
        for i in 0..<frames {
            left[i] = ring[r]; right[i] = ring[r + 1]
            r += 2; if r >= capacity { r = 0 }
        }
        readIndex = r
        available -= need
        os_unfair_lock_unlock(lock)
    }
}

/// 48 kHz stereo PCM with a bounded buffer: latency can never build up, excess samples are dropped.
public final class AudioPlayer {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode!
    public let buffer: AudioRing

    public init(bufferMs: Int) throws {
        let ring = AudioRing(bufferMs: bufferMs)
        buffer = ring
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        // The callback holds the ring itself: no weak reference to resolve on the real-time thread
        node = AVAudioSourceNode(format: format) { _, _, frames, abl in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            let l = list[0].mData!.assumingMemoryBound(to: Float.self), r = (list.count > 1 ? list[1] : list[0]).mData!.assumingMemoryBound(to: Float.self)
            ring.render(frames: Int(frames), left: l, right: r)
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
    public var bufferedMs: Double { buffer.bufferedMs }
    public var underruns: Int { buffer.underruns }
    public var dropped: Int { buffer.dropped }

    public func push(_ bytes: UnsafeRawBufferPointer) { buffer.push(bytes) }
    public func push(_ data: Data) { data.withUnsafeBytes { buffer.push($0) } }
    public func stop() { engine.stop() }
}
