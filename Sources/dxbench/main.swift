// Hardware benchmark: opens a real session in a window and writes measured values as JSON.
import AppKit
import DXCore
import DXEngine

struct Args {
    var v: [String: String] = [:]
    init() {
        var i = CommandLine.arguments.dropFirst().makeIterator()
        while let a = i.next() { if a.hasPrefix("--"), let b = i.next() { v[String(a.dropFirst(2))] = b } }
    }
    subscript(_ k: String) -> String? { v[k] }
    func int(_ k: String, _ d: Int) -> Int { v[k].flatMap { Int($0) } ?? d }
}
let args = Args()
setvbuf(stdout, nil, _IOLBF, 0)
LogStore.shared.onAppend = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

let adb = ADBClient(adbPath: args["adb"] ?? "/opt/homebrew/bin/adb")
try adb.ensureServer()
guard let device = try adb.devices().first(where: { $0.isReady && (args["serial"] == nil || $0.serial == args["serial"]) }) else { print("no device"); exit(2) }
let info = try DeviceInfo.load(adb, serial: device.serial)
var config = SessionConfig().applyingProfile(PerformanceProfile(rawValue: args["profile"] ?? "balanced") ?? .balanced)
if let c = args["codec"].flatMap(VideoCodec.init(rawValue:)) { config.video.codec = c }
if let m = args["mbps"].flatMap(Double.init) { config.video.bitRate = Int(m * 1e6) }
if let f = args["fps"].flatMap(Int.init) { config.video.maxFPS = f }
if let m = args["mode"].flatMap(DisplayMode.init(rawValue:)) { config.display.mode = m }
if let m = args["brmode"].flatMap(BitRateMode.init(rawValue:)) { config.video.bitRateMode = m }
config.video.adaptiveBitRate = args["abr"] == "1"
config.video.lowLatencyEncoder = args["ll"] != "0"
if args["vsync"] != nil { config.video.vsync = args["vsync"] == "1" }
if let t = args["tenbit"] { config.video.tenBit = t == "1" }
if let d = args.int("dpi", 0) as Int?, d > 0 { config.display.dpi = d }
if let m = args["maxside"].flatMap(Int.init) { config.video.maxStreamSide = m }
config.video.operatingRate = args.int("oprate", 0)
config.power.turnScreenOff = args["screenoff"] == "1"
config.audio.source = args["audio"] == "1" ? .output : .off
config.power.keepRunningWhenLocked = args["locked"] != "0"
config.power.independentFromPhone = args["indep"] == "1"
config.power.autoSwitch = args["auto"] == "1"
config.connection.autoReconnect = args["reconnect"] == "1"
let wh = (args["size"] ?? "1920x1080").split(separator: "x").compactMap { Int($0) }
let size = PixelSize(wh[0], wh[1])
config.display.resolutionMode = args["match"] == "1" ? .matchWindow : .fixed
config.display.size = size
let seconds = Double(args["seconds"] ?? "15")!

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let scale = NSScreen.main?.backingScaleFactor ?? 2
let store = DeviceStateManager(adb: adb, journal: StateJournal(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dxbench-journal.json")))
let server = try Data(contentsOf: URL(fileURLWithPath: args["server"] ?? "Resources/scrcpy-server"))
let session = try Session(adb: adb, state: store, serverData: server, info: info, serial: device.serial, config: config, size: size, backingScale: Double(scale))

let frame = NSRect(x: 40, y: 80, width: Double(size.width) / scale, height: Double(size.height) / scale)
let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
window.title = "DX bench"
let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
view.layer = session.renderer.layer; view.wantsLayer = true
window.contentView = view
window.level = .floating
window.orderFrontRegardless()
session.renderer.resize(PixelSize(Int(view.bounds.width * scale), Int(view.bounds.height * scale)), scale: scale)
session.stats.keepLog = true

func stat(_ v: [Double]) -> [String: Double] {
    guard !v.isEmpty else { return [:] }
    let s = v.sorted()
    func q(_ p: Double) -> Double { (s[Int((Double(s.count - 1) * p).rounded())] * 100).rounded() / 100 }
    return ["n": Double(s.count), "min": q(0), "p50": q(0.5), "p95": q(0.95), "p99": q(0.99), "max": q(1)]
}

// Input → image latency: alternate the hover between a control and an empty place, and look for the change in a small region
extension CVPixelBuffer { var height: Int { CVPixelBufferGetHeight(self) } }
final class InputProbe {
    let point: VideoPoint, away: VideoPoint
    var sentAt = 0.0, baseline = 0.0, on = false, armed = false
    var results: [Double] = []
    let lock = NSLock()
    let roi: VideoPoint, click: Bool, threshold: Double
    init(_ p: VideoPoint, _ a: VideoPoint, roi r: VideoPoint, click c: Bool, threshold t: Double) { point = p; away = a; roi = r; click = c; threshold = t }
    /// Copy of the luma of the region of interest
    static func patch(_ b: CVPixelBuffer, _ p: VideoPoint, _ r: Int) -> [UInt8] {
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return [] }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(b, 0), ten = stride >= CVPixelBufferGetWidth(b) * 2
        var out = [UInt8](); out.reserveCapacity(4 * r * r)
        for y in max(0, p.y - r)..<(p.y + r) { for x in max(0, p.x - r)..<(p.x + r) { out.append(base.load(fromByteOffset: ten ? y * stride + x * 2 + 1 : y * stride + x, as: UInt8.self)) } }
        return out
    }
    var last: [UInt8] = [], base: [UInt8] = []
    func frame(_ f: DecodedFrame) {
        let l = Self.patch(f.buffer, roi, f.buffer.height / 14)
        lock.lock(); defer { lock.unlock() }
        last = l
        guard armed, base.count == l.count, f.timing.decoded > sentAt else { return }
        var d = 0
        for i in 0..<l.count { d += abs(Int(l[i]) - Int(base[i])) }
        if Double(d) / Double(max(1, l.count)) > threshold { results.append((f.timing.decoded - sentAt) / 1000); armed = false }
    }
    func fire(_ s: Session) {
        lock.lock(); base = last; sentAt = nowMicros(); armed = true; on.toggle(); let target = on ? point : away; lock.unlock()
        if args["wheel"] == "1" {
            s.send(.wheel(point, h: 0, v: on ? -1 : 1, buttons: [], meta: 0))
            return
        }
        if click {
            s.send(.mouse(.down, point, actionButton: .primary, buttons: .primary))
            s.send(.mouse(.up, point, actionButton: .primary, buttons: []))
            return
        }
        s.send(.mouse(.hoverMove, target, actionButton: [], buttons: []))
    }
}
var probe: InputProbe?
if let p = args["probe"]?.split(separator: ",").compactMap({ Double($0) }), p.count == 2 {
    let t = VideoPoint(x: Int(p[0] * Double(size.width)), y: Int(p[1] * Double(size.height)), size: size)
    let r = args["roi"]?.split(separator: ",").compactMap { Double($0) } ?? p
    let q = InputProbe(t, VideoPoint(x: t.x, y: size.height / 3, size: size), roi: VideoPoint(x: Int(r[0] * Double(size.width)), y: Int(r[1] * Double(size.height)), size: size),
                       click: args["click"] == "1", threshold: Double(args["threshold"] ?? "2")!)
    probe = q
    session.observeFrames { q.frame($0) }
}

/// Drags the caption of the Settings window with the mouse, resizes it by its corner and reports the bounds seen by Android.
func runInputTest() {
    DispatchQueue.global().async {
        func task() -> AndroidTask? {
            let d = (try? adb.shell(device.serial, "dumpsys activity activities | grep -E '^Display #|\\* Task\\{|^ *mBounds='").stdout) ?? ""
            return AndroidTask.parse(d, display: session.displayID ?? -1).first { $0.description.contains("settings") && $0.mode == "freeform" }
        }
        func m(_ a: MotionAction, _ x: Int, _ y: Int, _ ab: MouseButtons, _ b: MouseButtons) { session.send(.mouse(a, VideoPoint(x: x, y: y, size: size), actionButton: ab, buttons: b)); Thread.sleep(forTimeInterval: 0.012) }
        func drag(_ x0: Int, _ y0: Int, _ dx: Int, _ dy: Int) {
            m(.hoverMove, x0, y0, [], []); Thread.sleep(forTimeInterval: 0.2)
            m(.down, x0, y0, .primary, .primary)
            for i in 1...30 { m(.move, x0 + dx * i / 30, y0 + dy * i / 30, [], .primary) }
            m(.up, x0 + dx, y0 + dy, .primary, []); Thread.sleep(forTimeInterval: 1.2)
        }
        guard let a = task(), let b = a.bounds else { print("input test: no window"); return }
        print("input: window", b)
        _ = try? adb.shell(device.serial, "am task resize \(a.id) 300 150 1300 800"); Thread.sleep(forTimeInterval: 1)
        let t0 = task()!.bounds!
        drag((t0.l + t0.r) / 2, t0.t + 20 * config.display.dpi / 160, 150, 90)
        let t1 = task()!.bounds!
        print("input: caption drag", t0, "->", t1, t1.l - t0.l == 150 || abs(t1.l - t0.l - 150) < 6 ? "OK" : "FAILED")
        drag(t1.r - 1, t1.b - 1, 120, 60)
        let t2 = task()!.bounds!
        print("input: corner resize", t1, "->", t2, t2.width > t1.width + 60 ? "OK" : "FAILED")
    }
}

var running = false
session.onState = { st in
    print("state: \(st)")
    if st == .running && !running {
        running = true
        if let c = args["start"] { session.launch(component: c, profile: args["full"] == "1" ? .fullscreen : args["inputtest"] == "1" ? .desktop : .standard) { print("launch:", $0.map { "\($0)" } ?? "ok") } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            session.stats.resetRolling()
            let before = session.stats.snapshot(now: nowMicros()), t0 = nowMicros()
            _ = ProcessMetrics.cpuPercent()
            if args["inputtest"] == "1" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { runInputTest() } }
            if args["swipe"] == "1" {
                // Two-finger trackpad swipe: shot before, right after the fingers lift, and after the fling
                let dir = args["swipedir"] == "down" ? 1.0 : -1.0
                let c = VideoPoint(x: Int(Double(size.width) * 0.5), y: size.height / 2, size: size)
                let out = args["out"] ?? NSTemporaryDirectory()
                try? session.screenshot(to: URL(fileURLWithPath: out + "/swipe0.png"))
                var y = Double(c.y), n = 0
                session.send(.touchpadScroll(.down, c, dx: 0, dy: 0))
                Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { t in
                    n += 1
                    if n <= 15 {
                        y += 30 * dir
                        session.send(.touchpadScroll(.move, VideoPoint(x: c.x, y: Int(y), size: size), dx: 0, dy: Float(30 * dir)))
                    } else {
                        t.invalidate()
                        session.send(.touchpadScroll(.up, VideoPoint(x: c.x, y: Int(y), size: size), dx: 0, dy: 0))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { try? session.screenshot(to: URL(fileURLWithPath: out + "/swipe1.png")) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { try? session.screenshot(to: URL(fileURLWithPath: out + "/swipe2.png")); print("swipe: done") }
                    }
                }
            }
            if args["scroll"] == "1" {
                var n = 0
                let c = VideoPoint(x: Int(Double(size.width) * 0.31), y: size.height * 2 / 5, size: size)
                Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
                    n += 1
                    session.send(.wheel(c, h: 0, v: (n / 90) % 2 == 0 ? -0.25 : 0.25, buttons: [], meta: 0))
                }
            }
            if let probe {
                for i in 0..<Int(seconds / 1.2) { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.2 + Double.random(in: 0...0.03)) { probe.fire(session) } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                let s = session.stats.snapshot(now: nowMicros()), dt = (nowMicros() - t0) / 1e6
                let log = session.stats.frameLog()
                let off = session.stats.clock.offset ?? 0
                var out: [String: Any] = [
                    "profile": config.profile.rawValue, "codec": s.codec, "size": s.size.text, "mode": config.display.mode.rawValue, "fpsCap": config.video.maxFPS,
                    "targetMbps": Double(s.targetBitRate) / 1e6, "fps": (Double(s.presented - before.presented) / dt * 10).rounded() / 10,
                    "mbps": (Double(s.bytes - before.bytes) * 8 / dt / 1e4).rounded() / 100, "superseded": s.droppedStale - before.droppedStale, "decodeErrors": s.decodeErrors,
                    "encode": stat(log.compactMap { f in f.encoded.map { Double($0 - f.pts) / 1000 } }),
                    "transport": stat(log.compactMap { f in f.encoded.map { (f.received - (Double($0) - off)) / 1000 } }),
                    "decode": stat(log.map { ($0.decoded - $0.received) / 1000 }), "present": stat(log.map { ($0.presented - $0.decoded) / 1000 }),
                    "total": stat(log.map { ($0.presented - (Double($0.pts) - off)) / 1000 }),
                    "interval": stat(zip(log.dropFirst(), log).map { ($0.presented - $1.presented) / 1000 }),
                    "clockUncertaintyMs": s.clockUncertainty ?? -1, "rttMs": s.rtt ?? -1, "cpu%": ProcessMetrics.cpuPercent() ?? -1, "memMB": ProcessMetrics.memoryMB() ?? -1,
                    "batteryC": session.phone.batteryTemperature ?? -1, "audioMs": session.audioBufferedMs ?? -1, "audioUnderruns": session.audioUnderruns,
                ]
                let n = log.count / 10
                if n > 100 {
                    // Accumulated delay would show up here
                    let t = { (f: FrameTiming) in (f.presented - (Double(f.pts) - off)) / 1000 }
                    out["transportFirst10%"] = stat(log.prefix(n).compactMap { f in f.encoded.map { (f.received - (Double($0) - off)) / 1000 } })
                    out["transportLast10%"] = stat(log.suffix(n).compactMap { f in f.encoded.map { (f.received - (Double($0) - off)) / 1000 } })
                    out["totalFirst10%"] = stat(log.prefix(n).map(t)); out["totalLast10%"] = stat(log.suffix(n).map(t))
                }
                if let probe { out["inputToDecoded"] = stat(probe.results) }
                let json = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                if let o = args["out"] { try? json.write(to: URL(fileURLWithPath: o)) }
                if let p = args["shot"] { try? session.screenshot(to: URL(fileURLWithPath: p)) }
                session.stop { DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { exit(0) } }
            }
        }
    }
    if case .failed = st { exit(3) }
    if case .paused = st, args["waitlock"] != "1" { print("phone locked or asleep: stopping"); session.stop { exit(4) } }
}
session.start()
DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 40) { print("timeout"); exit(5) }
app.run()
