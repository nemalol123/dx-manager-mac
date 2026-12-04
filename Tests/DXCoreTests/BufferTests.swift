import XCTest
@testable import DXCore
@testable import DXEngine

// MARK: Ring buffers of the statistics, Annex B rewriting, audio jitter buffer
final class BufferTests: XCTestCase {
    func testRollingStatKeepsTheLastValues() {
        var r = RollingStat(3)
        XCTAssertNil(r.median)
        for v in 1...5 { r.add(Double(v)) }
        XCTAssertEqual(r.count, 3); XCTAssertEqual(r.ordered, [3, 4, 5])
        XCTAssertEqual(r.median, 4); XCTAssertEqual(r.max, 5); XCTAssertEqual(r.mean, 4); XCTAssertEqual(r.percentile(0), 3)
        r.add(10); XCTAssertEqual(r.ordered, [4, 5, 10])
        r.reset(); XCTAssertEqual(r.count, 0); XCTAssertNil(r.p95)
        r.add(7); XCTAssertEqual(r.ordered, [7])
        var big = RollingStat()
        for v in 0..<1000 { big.add(Double(v)) }
        XCTAssertEqual(big.count, 240); XCTAssertEqual(big.ordered.first, 760); XCTAssertEqual(big.ordered.last, 999)
    }

    func testSlidingWindow() {
        var w = SlidingWindow(span: 1_000_000, capacity: 2)
        for k in 0..<10 { w.add(100, at: Double(k) * 100_000) } // grows past its first capacity
        XCTAssertEqual(w.count, 10); XCTAssertEqual(w.sum, 1000)
        w.add(5, at: 1_050_000) // the value at 0 is older than one second
        XCTAssertEqual(w.count, 10); XCTAssertEqual(w.sum, 905)
        w.evict(now: 1_850_000)
        XCTAssertEqual(w.count, 2); XCTAssertEqual(w.sum, 105) // 900_000 and 1_050_000
        w.evict(now: 5_000_000); XCTAssertEqual(w.count, 0); XCTAssertEqual(w.sum, 0)
        w.add(1, at: 5_000_001); XCTAssertEqual(w.count, 1)
    }

    func testStatsWindowAndCongestion() {
        let s = SessionStats()
        XCTAssertEqual(s.lastReceivedDate, -.infinity); XCTAssertEqual(s.congestion().received, 0)
        for k in 0..<120 {
            let d = Double(k) * 10_000
            s.received(bytes: 1000, at: d)
            var t = FrameTiming(pts: 0, encoded: nil, received: d); t.decoded = d + 1000; t.presented = d + 2000
            s.decodedFrame(); s.presented(t)
        }
        let r = s.snapshot(now: 1_195_000)
        XCTAssertEqual(r.fps, 100); XCTAssertEqual(r.bitRate, 100 * 1000 * 8)
        XCTAssertEqual(r.decode!, 1, accuracy: 1e-9); XCTAssertEqual(r.present!, 1, accuracy: 1e-9)
        XCTAssertEqual(s.lastReceivedDate, 1_190_000); XCTAssertEqual(s.congestion().received, 120); XCTAssertEqual(s.congestion().queue, 0)
        XCTAssertNil(s.congestion().delay, "no clock sync, no transport delay")
    }

    func testNALUnitsFromPointer() {
        let d: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 0, 0, 3, 9]
        var r: [Range<Int>] = [0..<1]
        d.withUnsafeBytes { VideoDecoder.nalUnits($0, into: &r) }
        XCTAssertEqual(r, [4..<7, 10..<12, 16..<21])
    }

    /// H.265: VPS, SPS, PPS then two slices, all with 4-byte start codes: rewritten in place, parameter sets left out.
    func testAnnexBRewrittenInPlace() {
        var d: [UInt8] = [0, 0, 0, 1, 0x40, 1, 0, 0, 0, 1, 0x42, 1, 0, 0, 0, 1, 0x44, 1,
                          0, 0, 0, 1, 0x26, 1, 0xAA, 0, 0, 0, 1, 0x02, 1, 0xBB, 0xCC]
        let keep: (UInt8) -> Bool = { b in let t = (b >> 1) & 0x3F; return !(t >= 32 && t <= 34) }
        let units = VideoDecoder.nalUnits(Data(d))
        let r = d.withUnsafeMutableBufferPointer { VideoDecoder.rewriteInPlace($0.baseAddress!, units: units, keep: keep) }
        XCTAssertEqual(r, 18..<33)
        XCTAssertEqual(Array(d[18..<33]), [0, 0, 0, 3, 0x26, 1, 0xAA, 0, 0, 0, 4, 0x02, 1, 0xBB, 0xCC])
        XCTAssertEqual(Array(d[0..<6]), [0, 0, 0, 1, 0x40, 1], "parameter sets untouched")
        // Same result as the copying path
        var out = [UInt8](repeating: 0, count: 15)
        let src: [UInt8] = [0, 0, 0, 1, 0x26, 1, 0xAA, 0, 0, 1, 0x02, 1, 0xBB, 0xCC]
        let u2 = VideoDecoder.nalUnits(Data(src))
        var copy = src
        XCTAssertNil(copy.withUnsafeMutableBufferPointer { VideoDecoder.rewriteInPlace($0.baseAddress!, units: u2, keep: keep) }, "3-byte start code: no in-place rewrite")
        XCTAssertEqual(copy, src, "nothing modified when it falls back")
        let n = src.withUnsafeBufferPointer { s in out.withUnsafeMutableBufferPointer { VideoDecoder.copyAVCC(s.baseAddress!, units: u2, keep: keep, to: $0.baseAddress!) } }
        XCTAssertEqual(n, 15); XCTAssertEqual(out, [0, 0, 0, 3, 0x26, 1, 0xAA, 0, 0, 0, 4, 0x02, 1, 0xBB, 0xCC])
    }

    // MARK: Audio

    private func pcm(_ frames: Int, value: Int16) -> [UInt8] {
        var d = [UInt8](); d.reserveCapacity(frames * 4)
        for _ in 0..<frames * 2 { let v = UInt16(bitPattern: value); d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
        return d
    }
    private func push(_ a: AudioRing, _ frames: Int, value: Int16, at t: Double) { pcm(frames, value: value).withUnsafeBytes { a.push($0, now: t) } }
    /// Renders `frames` and returns the first left sample.
    @discardableResult private func render(_ a: AudioRing, _ frames: Int) -> Float {
        var l = [Float](repeating: 9, count: frames), r = [Float](repeating: 9, count: frames)
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in a.render(frames: frames, left: lp.baseAddress!, right: rp.baseAddress!) } }
        return l[0]
    }

    func testAudioPrimesAtTargetAndPlays() {
        let a = AudioRing(bufferMs: 20) // 960 frames
        push(a, 480, value: 16384, at: 0)
        XCTAssertEqual(render(a, 256), 0, "not primed yet: silence"); XCTAssertEqual(a.underruns, 0)
        push(a, 480, value: 16384, at: 0.01)
        XCTAssertTrue(a.isPlaying); XCTAssertEqual(a.bufferedMs, 20, accuracy: 0.01)
        XCTAssertEqual(render(a, 256), 0.5); XCTAssertEqual(a.bufferedMs, 20 - 256.0 / 48, accuracy: 0.01)
    }

    /// The server goes quiet after silence: running dry then is idle time, and playback restarts from the fresh data.
    func testSilenceGapIsIdleNotUnderrun() {
        let a = AudioRing(bufferMs: 20)
        push(a, 960, value: 1000, at: 0)
        render(a, 512)
        push(a, 960, value: 0, at: 0.02) // the silence sent before the server stops
        for _ in 0..<5 { render(a, 512) } // runs dry, then idle
        XCTAssertFalse(a.isPlaying); XCTAssertEqual(a.underruns, 0)
        XCTAssertGreaterThan(a.bufferedMs, 0, "a partial block is left over")
        push(a, 480, value: 8000, at: 0.1) // sound again
        XCTAssertEqual(a.underruns, 0)
        XCTAssertEqual(a.bufferedMs, 10, accuracy: 0.01, "stale leftover dropped: only the fresh data")
        push(a, 480, value: 8000, at: 0.11)
        XCTAssertEqual(render(a, 256), Float(8000) / 32768, "fresh data first")
    }

    /// A long gap after sound is idle time as well (the server stopped or the phone went quiet).
    func testLongGapIsIdle() {
        let a = AudioRing(bufferMs: 20, idleGap: 0.25)
        push(a, 960, value: 1000, at: 0)
        for _ in 0..<3 { render(a, 512) }
        push(a, 960, value: 1000, at: 1.0)
        XCTAssertEqual(a.underruns, 0); XCTAssertEqual(a.bufferedMs, 20, accuracy: 0.01)
    }

    /// Sound that stops short and comes back quickly is a real underrun: counted, and the leftover is kept (it is contiguous).
    func testShortStallIsUnderrun() {
        let a = AudioRing(bufferMs: 20)
        push(a, 1000, value: 1000, at: 0)
        render(a, 512); render(a, 512) // 1000 → 488 → dry
        XCTAssertFalse(a.isPlaying)
        push(a, 960, value: 2000, at: 0.05)
        XCTAssertEqual(a.underruns, 1)
        XCTAssertEqual(a.bufferedMs, (488.0 + 960) / 48, accuracy: 0.01)
    }

    func testAudioLatencyIsBounded() {
        let a = AudioRing(bufferMs: 20) // limit = 60 ms
        for k in 0..<10 { push(a, 480, value: 100, at: Double(k) * 0.001) }
        XCTAssertLessThanOrEqual(a.bufferedMs, 60); XCTAssertGreaterThan(a.dropped, 0)
    }
}
