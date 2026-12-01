import Foundation

public struct TrustedDevice: Codable, Equatable, Identifiable {
    /// Hardware serial number: stable across USB, Wi-Fi and address changes.
    public var id: String
    public var name: String
    public var lastEndpoint: String?
    public var lastSeen: Date
    public init(id: String, name: String, lastEndpoint: String? = nil, lastSeen: Date = Date()) {
        self.id = id; self.name = name; self.lastEndpoint = lastEndpoint; self.lastSeen = lastSeen
    }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable { case system, en, ru; public var id: String { rawValue } }
public enum AppTheme: String, Codable, CaseIterable, Identifiable { case system, light, dark; public var id: String { rawValue } }

public struct AppSettings: Codable, Equatable {
    public var version = 1
    public var session = SessionConfig()
    public var language: AppLanguage = .system
    public var theme: AppTheme = .system
    public var alwaysOnTop = false
    public var fullscreenOnConnect = false
    public var connectOnLaunch = false
    public var showHUD = false
    public var showMenuBar = true
    public var downloadFolder = "/sdcard/Download/"
    public var adbPath = ""
    public var appProfiles: [String: AppProfile] = [:]
    public var trusted: [TrustedDevice] = []
    public var windowFrame: String?
    public init() {}

    // Unknown or missing keys never discard the rest of the user's settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ f: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)).flatMap { $0 } ?? f }
        version = v(.version, d.version); session = v(.session, d.session); language = v(.language, d.language); theme = v(.theme, d.theme)
        alwaysOnTop = v(.alwaysOnTop, d.alwaysOnTop); fullscreenOnConnect = v(.fullscreenOnConnect, d.fullscreenOnConnect)
        connectOnLaunch = v(.connectOnLaunch, d.connectOnLaunch); showHUD = v(.showHUD, d.showHUD); showMenuBar = v(.showMenuBar, d.showMenuBar)
        downloadFolder = v(.downloadFolder, d.downloadFolder); adbPath = v(.adbPath, d.adbPath); appProfiles = v(.appProfiles, d.appProfiles)
        trusted = v(.trusted, d.trusted); windowFrame = v(.windowFrame, d.windowFrame)
    }

    public mutating func remember(_ info: DeviceInfo, serial: String) {
        let id = info.hardwareSerial.isEmpty ? serial : info.hardwareSerial
        let endpoint = serial.contains(":") ? serial : trusted.first { $0.id == id }?.lastEndpoint
        trusted.removeAll { $0.id == id }
        trusted.insert(TrustedDevice(id: id, name: info.displayName, lastEndpoint: endpoint), at: 0)
        if trusted.count > 20 { trusted.removeLast() }
    }
}

public final class SettingsStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DX Manager", isDirectory: true)
    }
    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url) else { return AppSettings() }
        if let s = try? JSONDecoder().decode(AppSettings.self, from: data) { return s }
        // Never overwrite a file we could not understand
        try? FileManager.default.copyItem(at: url, to: url.deletingPathExtension().appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json"))
        return AppSettings()
    }
    public func save(_ s: AppSettings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(s).write(to: url, options: .atomic)
    }
}

/// Removes everything that identifies the user, the phone or the network from diagnostic text.
public enum Sanitizer {
    public static func clean(_ text: String, secrets: [String] = []) -> String {
        var t = text
        for s in secrets where s.count >= 4 { t = t.replacingOccurrences(of: s, with: "<device>") }
        let home = NSHomeDirectory()
        t = t.replacingOccurrences(of: home, with: "~")
        for (p, r) in [
            (#"\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b"#, "<mac>"),
            (#"adb-[A-Za-z0-9]+-[A-Za-z0-9]+(?:\._adb[A-Za-z0-9_.-]*)?"#, "<device>"),
            (#"\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b"#, "<ip>"),
            (#"\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b"#, "<ip6>"),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<email>"),
            (#"/Users/[^/\s]+"#, "/Users/<user>"),
            (#"\b(pair(?:ing)?[ :=]+(?:code[ :=]+)?)\d{6}\b"#, "$1<code>"),
            (#"\b\d{15}\b"#, "<imei>"),
        ] { t = t.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive]) }
        return t
    }
}

/// In-memory log, sanitized on export.
public final class LogStore {
    public static let shared = LogStore()
    private let lock = NSLock()
    private var lines: [String] = []
    public var onAppend: ((String) -> Void)?
    private let formatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()
    public init() {}
    public func add(_ message: String) {
        lock.lock()
        let l = formatter.string(from: Date()) + "  " + message
        lines.append(l); if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
        lock.unlock()
        onAppend?(l)
    }
    public var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}
public func dxlog(_ m: String) { LogStore.shared.add(m) }

public enum DiagnosticsReport {
    public static func build(appVersion: String, os: String, device: DeviceInfo?, config: SessionConfig, stats: SessionStats.Snapshot?,
                             metrics: [Metric], phone: PhoneStatus?, log: String, now: Date = Date()) -> String {
        var o = "# DX Manager diagnostics\n\n- Date: \(ISO8601DateFormatter().string(from: now))\n- App: \(appVersion)\n- macOS: \(os)\n"
        if let d = device {
            o += "- Phone: \(d.model), Android \(d.androidVersion) (SDK \(d.sdk)), One UI \(d.oneUI)\n- Connection: \(d.serial.contains(":") || d.serial.contains("_adb") ? "Wi-Fi" : "USB")\n"
        }
        if let p = phone {
            o += "- Phone state: \(p.wakefulness.rawValue), locked: \(p.locked.map(String.init) ?? "?"), battery \(p.batteryLevel.map(String.init) ?? "?")%, \(p.batteryTemperature.map { String(format: "%.1f °C", $0) } ?? "?"), thermal status \(p.thermalStatus.map(String.init) ?? "?")\n"
        }
        o += "\n## Metrics\n\n| Metric | Value | Kind |\n|:--|:--|:--|\n"
        for m in metrics { o += "| \(m.name) | \(m.text) | \(m.kind.rawValue) |\n" }
        if let s = stats { o += "\nFrames: received \(s.received), decoded \(s.decoded), presented \(s.presented), superseded \(s.droppedStale), decode errors \(s.decodeErrors)\n" }
        if let d = device, !d.encoders.isEmpty {
            o += "\n## Encoders\n\n" + d.encoders.map { "- \($0.name) (\($0.codec.title), \($0.hardware ? "hardware" : "software"), max \(($0.maxBitRate ?? 0) / 1_000_000) Mbps, max side \($0.maxSize ?? 0))" }.joined(separator: "\n") + "\n"
        }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        o += "\n## Configuration\n\n```json\n" + String(decoding: (try? e.encode(config)) ?? Data(), as: UTF8.self) + "\n```\n\n## Log\n\n```\n\(log)\n```\n"
        return Sanitizer.clean(o, secrets: [device?.serial, device?.hardwareSerial].compactMap { $0 })
    }
}
