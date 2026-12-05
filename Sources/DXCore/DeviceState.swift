import Foundation

/// A phone setting changed by the application, with everything needed to put it back.
public struct SettingChange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case setting, compat, association }
    public var kind: Kind
    public var namespace: String
    public var key: String
    /// nil: the setting did not exist.
    public var original: String?
    public var applied: String
    public var temporary: Bool
    public init(kind: Kind = .setting, namespace: String, key: String, original: String?, applied: String, temporary: Bool = true) {
        self.kind = kind; self.namespace = namespace; self.key = key; self.original = original; self.applied = applied; self.temporary = temporary
    }
}

/// Write-ahead journal of phone settings changed by us. It is persisted *before* the change is made, so that a crash, a power cut or an
/// unplugged cable never loses the original value: pending entries are restored the next time the same phone is seen.
/// `entries` is only touched under `lock`, `url` never changes.
public final class StateJournal: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var entries: [String: [SettingChange]]

    public init(url: URL) {
        self.url = url
        entries = (try? JSONDecoder().decode([String: [SettingChange]].self, from: Data(contentsOf: url))) ?? [:]
    }

    public func pending(_ device: String) -> [SettingChange] { lock.lock(); defer { lock.unlock() }; return entries[device] ?? [] }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }

    func record(_ device: String, _ change: SettingChange) throws {
        lock.lock(); defer { lock.unlock() }
        var list = entries[device] ?? []
        // Keep the oldest original value
        if let i = list.firstIndex(where: { $0.namespace == change.namespace && $0.key == change.key }) {
            list[i].applied = change.applied
        } else { list.append(change) }
        entries[device] = list
        try save()
    }

    func remove(_ device: String, _ change: SettingChange) {
        lock.lock(); defer { lock.unlock() }
        entries[device]?.removeAll { $0.namespace == change.namespace && $0.key == change.key }
        if entries[device]?.isEmpty == true { entries[device] = nil }
        try? save()
    }
}

/// Reversible changes of phone settings.
public final class DeviceStateManager: Sendable {
    private let adb: ADBShell
    private let journal: StateJournal
    public var journalRef: StateJournal { journal }
    public init(adb: ADBShell, journal: StateJournal) { self.adb = adb; self.journal = journal }

    static let namespaces: Set<String> = ["global", "system", "secure"]
    static func valid(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) } }

    /// - `device` identifies the phone (hardware serial), `serial` its current ADB transport.
    public func set(device: String, serial: String, namespace: String, key: String, value: String, temporary: Bool = true) throws {
        guard Self.namespaces.contains(namespace), Self.valid(key) else { throw DXError.unsupported("invalid setting \(namespace)/\(key)") }
        let current = try adb.output(serial, "settings get \(namespace) \(key)")
        let original = current == "null" || current.isEmpty ? nil : current
        if original == value { return }
        try journal.record(device, SettingChange(namespace: namespace, key: key, original: original, applied: value, temporary: temporary))
        let r = try adb.shell(serial, "settings put \(namespace) \(key) \(ServerCommand.quote(value))")
        guard r.ok else { throw DXError.device("settings put \(key): \(r.stderr)") }
    }

    public func setCompat(device: String, serial: String, change: String, package: String, enabled: Bool) throws {
        guard Self.valid(change), Self.valid(package) else { throw DXError.unsupported("invalid compat change") }
        try journal.record(device, SettingChange(kind: .compat, namespace: package, key: change, original: nil,
                                                 applied: enabled ? "enable" : "disable", temporary: false))
        let r = try adb.shell(serial, "am compat \(enabled ? "enable" : "disable") \(change) \(package)")
        guard r.ok, !(r.stdout + r.stderr).lowercased().contains("exception") else {
            journal.remove(device, SettingChange(kind: .compat, namespace: package, key: change, original: nil, applied: ""))
            throw DXError.device("am compat: \(r.stderr.isEmpty ? r.stdout : r.stderr)")
        }
    }

    public func resetCompat(device: String, serial: String, change: String, package: String) throws {
        guard Self.valid(change), Self.valid(package) else { throw DXError.unsupported("invalid compat change") }
        _ = try adb.shell(serial, "am compat reset \(change) \(package)")
        journal.remove(device, SettingChange(kind: .compat, namespace: package, key: change, original: nil, applied: ""))
    }

    /// Restores every pending change. A value the user modified in the meantime is left alone.
    @discardableResult
    public func restore(device: String, serial: String, includePersistent: Bool = false) -> (restored: [SettingChange], failed: [SettingChange]) {
        var restored: [SettingChange] = [], failed: [SettingChange] = []
        for c in journal.pending(device).reversed() where c.temporary || includePersistent {
            do {
                if c.kind == .association {
                    try CompanionAssociation.remove(adb, serial: serial)
                } else if c.kind == .compat {
                    let r = try adb.shell(serial, "am compat reset \(c.key) \(c.namespace)")
                    guard r.ok else { throw DXError.device(r.stderr) }
                } else {
                    let now = try adb.output(serial, "settings get \(c.namespace) \(c.key)")
                    if now == c.applied {
                        let cmd = c.original.map { "settings put \(c.namespace) \(c.key) \(ServerCommand.quote($0))" } ?? "settings delete \(c.namespace) \(c.key)"
                        let r = try adb.shell(serial, cmd)
                        guard r.ok else { throw DXError.device(r.stderr) }
                    }
                }
                journal.remove(device, c)
                restored.append(c)
            } catch { failed.append(c) }
        }
        return (restored, failed)
    }
}

// MARK: - Displays

public struct AndroidDisplay: Equatable {
    public var id: Int
    public var name: String
    public var size: PixelSize
    public var type: String
    public var state: String
    public var flags: [String]

    /// Parses `DisplayInfo{"name", displayId N, …}` records of `dumpsys display`.
    public static func parse(_ dump: String) -> [AndroidDisplay] {
        var result: [AndroidDisplay] = []
        var search = dump.startIndex..<dump.endIndex
        while let r = dump.range(of: "DisplayInfo{\"", range: search) {
            let end = dump.range(of: "\n", range: r.upperBound..<dump.endIndex)?.lowerBound ?? dump.endIndex
            let body = String(dump[r.upperBound..<end])
            search = end..<dump.endIndex
            guard let q = body.firstIndex(of: "\""), let id = capture(body, #"displayId (\d+)"#).flatMap({ Int($0) }),
                  let w = capture(body, #"real (\d+) x \d+"#).flatMap({ Int($0) }),
                  let h = capture(body, #"real \d+ x (\d+)"#).flatMap({ Int($0) }) else { continue }
            let d = AndroidDisplay(id: id, name: String(body[..<q]), size: PixelSize(w, h), type: capture(body, #"type ([A-Z]+)"#) ?? "",
                                   state: capture(body, #"state ([A-Z_]+)"#) ?? "",
                                   flags: body.components(separatedBy: ", ").filter { $0.hasPrefix("FLAG_") })
            if !result.contains(where: { $0.id == id }) { result.append(d) }
        }
        return result
    }
    private static func capture(_ s: String, _ p: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }
}

/// The DX Manager v2.0.1 mechanism: a simulated secondary display.
public final class OverlayDisplayController {
    public static let key = "overlay_display_devices"
    private let adb: ADBShell
    private let state: DeviceStateManager
    public init(adb: ADBShell, state: DeviceStateManager) { self.adb = adb; self.state = state }

    public static func value(size: PixelSize, dpi: Int) -> String { "\(size.even.width)x\(size.even.height)/\(dpi),hdmi" }

    public func create(device: String, serial: String, size: PixelSize, dpi: Int, timeout: Double = 8) throws -> Int {
        let before = Set(AndroidDisplay.parse(try adb.shell(serial, "dumpsys display").stdout).map(\.id))
        try state.set(device: device, serial: serial, namespace: "global", key: Self.key, value: Self.value(size: size, dpi: dpi))
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let now = AndroidDisplay.parse(try adb.shell(serial, "dumpsys display").stdout)
            if let d = now.first(where: { $0.id > 0 && !before.contains($0.id) && ($0.type == "OVERLAY" || $0.size == size.even) }) { return d.id }
            if let d = now.first(where: { $0.type == "OVERLAY" && $0.size == size.even }) { return d.id }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        throw DXError.timeout("overlay display creation")
    }
}

// MARK: - Applications

public enum AppProfile: String, Codable, CaseIterable, Identifiable {
    case standard, desktop, tablet, phone, forceResizable, fixedAspect, fullscreen
    public var id: String { rawValue }
    /// Window in dp, nil = let the system decide.
    public var windowDp: PixelSize? {
        switch self {
        case .desktop: return PixelSize(1280, 800)
        case .tablet: return PixelSize(840, 1000)
        case .phone: return PixelSize(412, 846)
        case .fixedAspect: return PixelSize(1120, 630)
        default: return nil
        }
    }
    public var changesGlobalState: Bool { self == .forceResizable }
}

public struct AppEntry: Equatable, Identifiable, Hashable {
    public var package: String
    public var label: String
    public var system: Bool
    public var id: String { package }
    public init(package: String, label: String, system: Bool) { self.package = package; self.label = label; self.system = system }

    /// Parses `cmd package query-activities --brief` (one `package/activity` per line).
    public static func parseLaunchers(_ text: String) -> [(package: String, activity: String)] {
        text.split(separator: "\n").compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard l.contains("/"), !l.contains(" "), let s = l.firstIndex(of: "/") else { return nil }
            return (String(l[..<s]), l)
        }
    }
}

public struct AppLauncher {
    /// android.app.compat FORCE_RESIZE_APP, an overridable per-package change.
    public static let forceResizeChange = "FORCE_RESIZE_APP"
    static let windowingFullscreen = 1, windowingFreeform = 5

    /// Command that starts an app on a display according to its profile.
    public static func command(component: String, display: Int, profile: AppProfile) -> String {
        var c = "am start --display \(display)"
        switch profile {
        case .fullscreen: c += " --windowingMode \(windowingFullscreen)"
        case .standard: break
        default: c += " --windowingMode \(windowingFreeform)"
        }
        return c + " -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n " + ServerCommand.quote(component)
    }

    /// Centered bounds (px) for a profile.
    public static func bounds(profile: AppProfile, display: PixelSize, dpi: Int) -> (l: Int, t: Int, r: Int, b: Int)? {
        guard let dp = profile.windowDp else { return nil }
        let k = Double(dpi) / 160
        var w = Double(dp.width) * k, h = Double(dp.height) * k
        let s = min(1, Double(display.width) * 0.92 / w, Double(display.height) * 0.84 / h)
        w *= s; h *= s
        let l = Int((Double(display.width) - w) / 2), t = Int((Double(display.height) - h) / 2)
        return (l, t, l + Int(w), t + Int(h))
    }
}

/// Companion device association owned by `com.android.shell`, which allows the server to create a virtual device for the DeX display.
/// Identified by a fixed locally administered MAC address, so that the phone's other associations (Smart View, Android Auto…) are never touched.
public enum CompanionAssociation {
    public static let mac = "02:44:58:4d:00:01"
    static let package = "com.android.shell"
    static let profile = "android.app.role.COMPANION_DEVICE_APP_STREAMING"

    /// Ids of our associations in `cmd companiondevice list`.
    public static func parse(_ text: String) -> [Int] {
        text.components(separatedBy: "Association{").dropFirst().compactMap { a in
            guard a.contains("mPackageName='\(package)'"), a.lowercased().contains("mdevicemacaddress=\(mac)") else { return nil }
            return a.range(of: #"mId=(\d+)"#, options: .regularExpression).flatMap { Int(a[$0].dropFirst(4)) }
        }
    }

    public static func find(_ adb: ADBShell, serial: String, user: Int = 0) throws -> Int? {
        parse(try adb.shell(serial, "cmd companiondevice list \(user)").stdout).min()
    }

    /// Returns the association id, creating it when needed (and recording it in the journal before).
    public static func ensure(_ adb: ADBShell, journal: StateJournal, device: String, serial: String, user: Int = 0) throws -> Int {
        let entry = SettingChange(kind: .association, namespace: package, key: "companion-association", original: nil, applied: mac, temporary: false)
        // Recorded even when it already exists, so that "Undo everything on the phone" always removes it
        try journal.record(device, entry)
        if let id = try find(adb, serial: serial, user: user) { return id }
        _ = try adb.shell(serial, "cmd companiondevice associate \(user) \(package) \(mac) \(profile)")
        guard let id = try find(adb, serial: serial, user: user) else { throw DXError.device("The phone refused the companion association") }
        return id
    }

    public static func remove(_ adb: ADBShell, serial: String, user: Int = 0) throws {
        for _ in 0..<5 {
            guard try find(adb, serial: serial, user: user) != nil else { return }
            _ = try adb.shell(serial, "cmd companiondevice disassociate \(user) \(package) \(mac)")
        }
    }
}
