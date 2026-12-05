import Foundation

public struct EncoderInfo: Equatable, Codable, Identifiable, Sendable {
    public var codec: VideoCodec
    public var name: String
    public var hardware: Bool
    public var maxBitRate: Int?
    public var maxSize: Int?
    public var performancePoints: [String: Int] = [:]
    public var profiles: [String] = []
    public var id: String { name }
    public var supports10Bit: Bool { profiles.contains { $0.contains("Main10") } }
    public init(codec: VideoCodec, name: String, hardware: Bool, maxBitRate: Int? = nil, maxSize: Int? = nil) {
        self.codec = codec; self.name = name; self.hardware = hardware; self.maxBitRate = maxBitRate; self.maxSize = maxSize
    }

    public func maxFPS(width: Int, height: Int) -> Int? {
        // The smallest performance point that covers the requested size.
        performancePoints.compactMap { key, fps -> (Int, Int)? in
            let p = key.split(separator: "x").compactMap { Int($0) }
            guard p.count == 2, p[0] * p[1] >= width * height else { return nil }
            return (p[0] * p[1], fps)
        }.min { $0.0 < $1.0 }?.1
    }

    /// Parses the encoder section of `dumpsys media.player`.
    public static func parse(_ dump: String) -> [EncoderInfo] {
        var result: [EncoderInfo] = []
        var current: EncoderInfo?
        var mime = ""
        func flush() { if let c = current, !result.contains(where: { $0.name == c.name }) { result.append(c) }; current = nil }
        for raw in dump.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Media type '") { flush(); mime = String(line.dropFirst(12).prefix { $0 != "'" }) }
            if line.hasPrefix("Encoder \""), let name = line.split(separator: "\"").dropFirst().first.map(String.init) {
                flush()
                let codec = VideoCodec(mime: mime) ?? VideoCodec(encoderName: name)
                if let codec { current = EncoderInfo(codec: codec, name: name, hardware: false) }
                continue
            }
            if line.hasPrefix("Decoder \"") { flush(); continue }
            guard current != nil else { continue }
            if line.hasPrefix("hw-accelerated: 1") { current?.hardware = true }
            if line.hasPrefix("string bitrate-range") { current?.maxBitRate = Self.upper(line) }
            if line.hasPrefix("string size-range"), let v = line.split(separator: "\"").last?.split(separator: "-").last?.split(separator: "x").first {
                current?.maxSize = Int(v)
            }
            if line.hasPrefix("string performance-point-"), let key = line.dropFirst(25).components(separatedBy: "-range").first {
                current?.performancePoints[key] = Self.upper(line)
            }
            if let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"), line.contains("/"), !line.hasPrefix("0x"), open < close {
                let p = line[line.index(after: open)..<close]
                if p.contains("/") { current?.profiles.append(String(p)) }
            }
        }
        flush()
        return result
    }

    private static func upper(_ line: String) -> Int? {
        line.split(separator: "\"").last?.split(separator: "-").last.flatMap { Int($0) }
    }
}

public struct DeviceInfo: Equatable, Sendable {
    public var serial: String
    public var hardwareSerial = ""
    public var model = ""
    public var marketName = ""
    public var androidVersion = ""
    public var sdk = 0
    public var oneUI = ""
    public var encoders: [EncoderInfo] = []
    public var usbSpeedMbps: Int?

    public init(serial: String) { self.serial = serial }

    public var displayName: String { marketName.isEmpty ? (model.isEmpty ? serial : model) : marketName }
    public var supportsDesktopDisplay: Bool { sdk >= 37 }
    public var supportsNewDisplay: Bool { sdk >= 29 }

    public static func oneUIVersion(_ raw: String) -> String {
        guard let n = Int(raw), n >= 10000 else { return raw }
        let major = n / 10000, minor = (n / 100) % 100
        return "\(major).\(minor)"
    }

    public static func load(_ adb: ADBShell, serial: String, encoders: Bool = true) throws -> DeviceInfo {
        var d = DeviceInfo(serial: serial)
        let props = ["ro.serialno", "ro.product.model", "ro.product.marketname", "ro.config.marketing_name",
                     "ro.build.version.release", "ro.build.version.sdk", "ro.build.version.oneui"]
        let out = try adb.shell(serial, props.map { "getprop \($0)" }.joined(separator: "; ")).stdout
        let v = out.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        func at(_ i: Int) -> String { i < v.count ? v[i] : "" }
        d.hardwareSerial = at(0); d.model = at(1); d.marketName = at(2).isEmpty ? at(3) : at(2)
        d.androidVersion = at(4); d.sdk = Int(at(5)) ?? 0; d.oneUI = oneUIVersion(at(6))
        if encoders { d.encoders = EncoderInfo.parse(try adb.shell(serial, "dumpsys media.player", timeout: 20).stdout) }
        return d
    }
}

public struct PhoneStatus: Equatable {
    public enum Wakefulness: String { case awake = "Awake", asleep = "Asleep", dozing = "Dozing", dreaming = "Dreaming", unknown }
    public var wakefulness: Wakefulness = .unknown
    public var locked: Bool?
    public var batteryLevel: Int?
    public var batteryTemperature: Double?
    public var thermalStatus: Int?
    public var plugged: Bool?

    public init() {}

    /// Reads state only; never changes anything and never touches the keyguard.
    public static let command = "dumpsys power | grep -m1 mWakefulness=; dumpsys trust | grep -m1 deviceLocked=; dumpsys battery | grep -E '^ *(level|temperature|USB powered|AC powered):'; dumpsys thermalservice | grep -m1 'Thermal Status'"

    public static func parse(_ text: String) -> PhoneStatus {
        var s = PhoneStatus()
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let r = line.range(of: "mWakefulness=") { s.wakefulness = Wakefulness(rawValue: String(line[r.upperBound...])) ?? .unknown }
            if let r = line.range(of: "deviceLocked=") { s.locked = line[r.upperBound...].first == "1" }
            let kv = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "level": s.batteryLevel = Int(kv[1])
            case "temperature": s.batteryTemperature = Double(kv[1]).map { $0 / 10 }
            case "USB powered", "AC powered": s.plugged = (s.plugged ?? false) || kv[1] == "true"
            case "Thermal Status": s.thermalStatus = Int(kv[1])
            default: break
            }
        }
        return s
    }
}
