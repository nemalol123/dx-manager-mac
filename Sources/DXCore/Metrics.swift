import Foundation

/// Maps the device monotonic clock to the Mac clock using the ping with the smallest round trip.
public struct ClockSync {
    private var samples: [(rtt: Double, offset: Double)] = []
    public private(set) var rttMs: Double?
    public init() {}

    /// All dates in µs.
    public mutating func add(sent: Int64, device: Int64, received: Int64) {
        let rtt = Double(received - sent)
        guard rtt >= 0 else { return }
        samples.append((rtt, Double(device) - Double(sent + received) / 2))
        if samples.count > 40 { samples.removeFirst() }
        let recent = samples.suffix(5).map { $0.rtt }.sorted()
        rttMs = recent[recent.count / 2] / 1000
    }
    public var isReady: Bool { samples.count >= 3 }
    /// device − client, in µs; its uncertainty is at most half the best round trip.
    public var offset: Double? { samples.min { $0.rtt < $1.rtt }?.offset }
    public var uncertaintyMs: Double? { samples.min { $0.rtt < $1.rtt }.map { $0.rtt / 2000 } }
    public func toClient(_ device: Int64) -> Double? { offset.map { Double(device) - $0 } }
}

/// The last `capacity` values in a ring: adding is O(1); percentiles sort a copy, only when they are asked for.
public struct RollingStat {
    private var values: [Double] = []
    private var head = 0 // oldest value once the ring is full
    private let capacity: Int
    public init(_ capacity: Int = 240) { self.capacity = Swift.max(1, capacity); values.reserveCapacity(self.capacity) }
    public mutating func add(_ v: Double) {
        if values.count < capacity { values.append(v); return }
        values[head] = v
        head += 1; if head == capacity { head = 0 }
    }
    public mutating func reset() { values.removeAll(keepingCapacity: true); head = 0 }
    public var count: Int { values.count }
    /// Oldest first.
    public var ordered: [Double] { head == 0 ? values : Array(values[head...] + values[..<head]) }
    public var mean: Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
    public func percentile(_ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s[Swift.min(s.count - 1, Swift.max(0, Int((p * Double(s.count - 1)).rounded())))]
    }
    public var median: Double? { percentile(0.5) }
    public var p95: Double? { percentile(0.95) }
    public var max: Double? { values.max() }
}

/// Dated values (µs) over a sliding time window, in a growable ring; dates are expected in non-decreasing order.
public struct SlidingWindow {
    private var dates: [Double]
    private var values: [Int]
    private var head = 0
    public private(set) var count = 0
    /// Sum of the values in the window.
    public private(set) var sum = 0
    public let span: Double
    public init(span: Double = 1_000_000, capacity: Int = 256) {
        self.span = span
        dates = [Double](repeating: 0, count: Swift.max(2, capacity)); values = [Int](repeating: 0, count: Swift.max(2, capacity))
    }
    public mutating func add(_ value: Int = 1, at date: Double) {
        evict(now: date)
        if count == dates.count { grow() }
        var i = head + count; if i >= dates.count { i -= dates.count }
        dates[i] = date; values[i] = value
        count += 1; sum += value
    }
    /// Drops the values older than `span` before `now`.
    public mutating func evict(now: Double) {
        while count > 0 && now - dates[head] > span {
            sum -= values[head]
            head += 1; if head == dates.count { head = 0 }
            count -= 1
        }
    }
    public mutating func reset() { head = 0; count = 0; sum = 0 }
    private mutating func grow() {
        let n = dates.count
        var d = [Double](repeating: 0, count: n * 2), v = [Int](repeating: 0, count: n * 2)
        for k in 0..<count { let i = (head + k) % n; d[k] = dates[i]; v[k] = values[i] }
        dates = d; values = v; head = 0
    }
}

public enum MetricKind: String, Codable { case measured, estimated, unavailable }

public struct Metric: Codable, Equatable {
    public var name: String
    public var value: Double?
    public var unit: String
    public var kind: MetricKind
    public init(_ name: String, _ value: Double?, _ unit: String, _ kind: MetricKind) {
        self.name = name; self.value = value; self.unit = unit; self.kind = value == nil ? .unavailable : kind
    }
    public var text: String { value.map { String(format: $0.magnitude >= 100 || unit == "" ? "%.0f" : "%.1f", $0) + (unit.isEmpty ? "" : " " + unit) } ?? "—" }
}

public struct FrameTiming: Equatable {
    public var pts: Int64          // device µs, date of the composed Android frame
    public var encoded: Int64?     // device µs, date the encoder output was sent
    public var received: Double    // client µs
    public var decoded: Double = 0
    public var presented: Double = 0
    public init(pts: Int64, encoded: Int64?, received: Double) { self.pts = pts; self.encoded = encoded; self.received = received }
}

/// Thread-safe statistics of one session.
public final class SessionStats {
    public struct Snapshot {
        public var fps = 0.0, bitRate = 0.0
        public var size = PixelSize(0, 0)
        public var codec = ""
        public var encode: Double?, encodeP95: Double?, transport: Double?, transportP95: Double?
        public var decode: Double?, decodeP95: Double?, present: Double?, total: Double?, totalP95: Double?
        public var rtt: Double?, clockUncertainty: Double?
        public var received = 0, decoded = 0, presented = 0, droppedStale = 0, skippedForKey = 0, decodeErrors = 0
        public var decodeQueue = 0
        public var targetBitRate = 0
        public var started = Date()
        public var bytes = 0
    }

    private let lock = NSLock()
    private var s = Snapshot()
    private var encode = RollingStat(), transport = RollingStat(), decode = RollingStat(), present = RollingStat(), total = RollingStat()
    private var window = SlidingWindow()         // received bytes over the last second
    private var presentedDates = SlidingWindow() // presented frames over the last second
    private var lastReceived = -Double.infinity
    public private(set) var clock = ClockSync()
    private var log: [FrameTiming] = []
    public var keepLog = false

    public init() {}

    private func sync<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    public func stream(size: PixelSize, codec: String) { sync { s.size = size; s.codec = codec } }
    public func target(bitRate: Int) { sync { s.targetBitRate = bitRate } }
    public func received(bytes: Int, at date: Double) {
        sync {
            s.received += 1; s.bytes += bytes; s.decodeQueue += 1
            window.add(bytes, at: date); lastReceived = date
        }
    }
    public func decodedFrame() { sync { s.decoded += 1; s.decodeQueue = max(0, s.decodeQueue - 1) } }
    public func decodeFailed() { sync { s.decodeErrors += 1; s.decodeQueue = max(0, s.decodeQueue - 1) } }
    public func skipped() { sync { s.skippedForKey += 1; s.decodeQueue = max(0, s.decodeQueue - 1) } }
    public func droppedStale() { sync { s.droppedStale += 1 } }
    public func pong(sent: Int64, device: Int64, received: Int64) { sync { clock.add(sent: sent, device: device, received: received) } }

    public func presented(_ t: FrameTiming) {
        sync {
            s.presented += 1
            presentedDates.add(at: t.presented)
            decode.add((t.decoded - t.received) / 1000)
            present.add((t.presented - t.decoded) / 1000)
            if let e = t.encoded {
                encode.add(Double(e - t.pts) / 1000)
                if clock.isReady, let c = clock.toClient(e) { transport.add((t.received - c) / 1000) }
            }
            if clock.isReady, let c = clock.toClient(t.pts) { total.add((t.presented - c) / 1000) }
            if keepLog { log.append(t) }
        }
    }
    public func frameLog() -> [FrameTiming] { sync { log } }
    public func resetRolling() { sync { encode.reset(); transport.reset(); decode.reset(); present.reset(); total.reset(); log.removeAll() } }

    /// One-way delay from encoder output to reception; the congestion signal.
    public var transportDelay: Double? { sync { transport.median } }
    /// Inputs of the bit rate controller without a full snapshot (one sort instead of nine).
    /// `received`: frames received so far, to tell whether any arrived since the previous call.
    public func congestion() -> (delay: Double?, queue: Int, received: Int) { sync { (transport.median, s.decodeQueue, s.received) } }
    /// Client date (µs) of the last video packet received, -∞ before the first one.
    public var lastReceivedDate: Double { sync { lastReceived } }

    public func snapshot(now: Double) -> Snapshot {
        sync {
            var r = s
            window.evict(now: now)
            presentedDates.evict(now: now)
            r.fps = Double(presentedDates.count)
            r.bitRate = Double(window.sum) * 8
            r.encode = encode.median; r.encodeP95 = encode.p95; r.transport = transport.median; r.transportP95 = transport.p95
            r.decode = decode.median; r.decodeP95 = decode.p95; r.present = present.median
            r.total = total.median; r.totalP95 = total.p95
            r.rtt = clock.rttMs; r.clockUncertainty = clock.uncertaintyMs
            return r
        }
    }
}

/// Delay-based bit rate controller. It reacts to queueing (one-way delay above its floor), not to loss: the transport is reliable, so
/// congestion shows up as accumulated latency.
public struct BitRateController {
    public let ceiling: Int
    public let floor: Int
    public private(set) var target: Int
    private var baseDelay: Double?
    private var cleanSince: Double?
    private var lastChange = -1e9

    public init(ceiling: Int, floor: Int = 4_000_000) {
        self.ceiling = ceiling; self.floor = min(floor, ceiling); self.target = ceiling
    }

    /// - Parameters: `delay` one-way transport delay in ms; `now` in seconds. Returns a new target, or nil if unchanged.
    public mutating func update(delay: Double?, queue: Int, now: Double) -> Int? {
        guard let delay else { return nil }
        baseDelay = min(baseDelay.map { $0 + 0.02 } ?? delay, delay) // the floor may slowly rise (route change)
        let queueing = delay - (baseDelay ?? delay)
        if queueing > 25 || queue > 6 {
            cleanSince = nil
            guard now - lastChange > 1.0, target > floor else { return nil }
            lastChange = now
            target = max(floor, Int(Double(target) * (queueing > 80 ? 0.5 : 0.75)))
            return target
        }
        if queueing < 8 {
            if cleanSince == nil { cleanSince = now }
            if target < ceiling, now - cleanSince! > 5, now - lastChange > 3 {
                lastChange = now
                target = min(ceiling, Int(Double(target) * 1.15))
                return target
            }
        } else { cleanSince = nil }
        return nil
    }
}

public struct ReconnectPolicy: Equatable {
    public var maxAttempts: Int
    public private(set) var attempt = 0
    public init(maxAttempts: Int) { self.maxAttempts = maxAttempts }
    /// Delay before the next attempt, or nil when it is time to give up.
    public mutating func next() -> Double? {
        guard attempt < maxAttempts else { return nil }
        attempt += 1
        return min(8, 0.5 * pow(2, Double(attempt - 1)))
    }
    public mutating func reset() { attempt = 0 }
}
