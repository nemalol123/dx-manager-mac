import Foundation

public struct ShellResult: Equatable, Sendable {
    public var exitCode: Int
    public var stdout: String
    public var stderr: String
    public var ok: Bool { exitCode == 0 }
    public init(exitCode: Int, stdout: String, stderr: String) {
        self.exitCode = exitCode; self.stdout = stdout; self.stderr = stderr
    }
}

/// Everything above the transport depends on this protocol, so it can be tested without a phone.
/// Implementations are called from background queues, so they must be safe to share between threads.
public protocol ADBShell: AnyObject, Sendable {
    func shell(_ serial: String, _ command: String, timeout: Double) throws -> ShellResult
}

public extension ADBShell {
    func shell(_ serial: String, _ command: String) throws -> ShellResult {
        try shell(serial, command, timeout: 15)
    }
    func output(_ serial: String, _ command: String) throws -> String {
        try shell(serial, command, timeout: 15).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Native client for the ADB server smart-socket protocol.
///
/// Talking to the server directly (instead of spawning `adb`) has two benefits: a server started by another program is never killed
/// because of a client/server version mismatch, and streams are opened straight to the device without allocating forwarded ports.
/// Immutable (port and adb path only): every call opens its own socket, so one client is shared across threads.
public final class ADBClient: ADBShell {
    public let port: UInt16
    public let adbPath: String?

    public init(adbPath: String?, port: UInt16? = nil) {
        self.adbPath = adbPath
        let env = ProcessInfo.processInfo.environment["ANDROID_ADB_SERVER_PORT"].flatMap { UInt16($0) }
        self.port = port ?? env ?? 5037
    }

    // MARK: Server

    public var isServerRunning: Bool { (try? SocketStream.connect(port: port)) != nil }

    /// Starts the ADB server only if none is listening. Never kills an existing one.
    public func ensureServer() throws {
        if isServerRunning { return }
        guard let adbPath, FileManager.default.isExecutableFile(atPath: adbPath) else {
            throw DXError.adbServerUnavailable("adb executable not found")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adbPath)
        p.arguments = ["-P", String(port), "start-server"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if isServerRunning { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw DXError.adbServerUnavailable("adb start-server failed")
    }

    // MARK: Smart socket protocol

    static func encode(_ service: String) -> Data {
        let payload = Data(service.utf8)
        return Data(String(format: "%04x", payload.count).utf8) + payload
    }

    private func send(_ service: String, on s: SocketStream) throws {
        try s.write(Self.encode(service))
        let status = String(decoding: try s.read(4), as: UTF8.self)
        guard status == "OKAY" else {
            if status == "FAIL" { throw DXError.adb(try readBlock(s)) }
            throw DXError.protocolError("unexpected ADB status \(status)")
        }
    }

    private func readBlock(_ s: SocketStream) throws -> String {
        let lenText = String(decoding: try s.read(4), as: UTF8.self)
        guard let len = Int(lenText, radix: 16) else { throw DXError.protocolError("bad ADB length") }
        return String(decoding: try s.read(len), as: UTF8.self)
    }

    public func host(_ service: String, timeout: Double = 10) throws -> String {
        let s = try SocketStream.connect(port: port)
        defer { s.close() }
        s.setReadTimeout(timeout)
        try send("host:" + service, on: s)
        return try readBlock(s)
    }

    /// Opens a service on the device (e.g. `shell:…`, `sync:`, `localabstract:…`).
    public func open(_ serial: String, _ service: String, timeout: Double = 10) throws -> SocketStream {
        let s = try SocketStream.connect(port: port)
        do {
            s.setReadTimeout(timeout)
            try send("host:transport:" + serial, on: s)
            try send(service, on: s)
            s.setReadTimeout(0)
            return s
        } catch {
            s.close()
            throw error
        }
    }

    // MARK: Devices

    public func devices() throws -> [ADBDevice] { ADBDevice.parse(try host("devices-l")) }

    /// Blocks, calling `handler` each time the device list changes, until the connection drops or `cancel` is called on the stream.
    public func trackDevices(_ started: (SocketStream) -> Void, handler: ([ADBDevice]) -> Void) throws {
        let s = try SocketStream.connect(port: port)
        defer { s.close() }
        try send("host:track-devices-l", on: s)
        started(s)
        while true { handler(ADBDevice.parse(try readBlock(s))) }
    }

    // MARK: Wireless

    @discardableResult
    public func connectWireless(_ endpoint: String) throws -> String {
        let r = try host("connect:" + endpoint, timeout: 20)
        guard r.contains("connected to") && !r.contains("cannot") && !r.contains("failed") else { throw DXError.adb(r) }
        return r
    }

    public func disconnectWireless(_ endpoint: String) throws { _ = try host("disconnect:" + endpoint) }

    /// The pairing code is only held in memory.
    @discardableResult
    public func pair(_ endpoint: String, code: String) throws -> String {
        let r = try host("pair:\(code):\(endpoint)", timeout: 30)
        guard r.lowercased().contains("successfully paired") else { throw DXError.adb(r) }
        return r
    }

    public func mdnsServices() throws -> [MDNSService] { MDNSService.parse(try host("mdns:services")) }

    // MARK: Shell

    public func shell(_ serial: String, _ command: String, timeout: Double) throws -> ShellResult {
        let s = try open(serial, "shell,v2,raw:" + command)
        defer { s.close() }
        s.setReadTimeout(timeout)
        var out = Data(), err = Data()
        while true {
            let header: Data
            do { header = try s.read(5) } catch DXError.connectionClosed {
                return ShellResult(exitCode: -1, stdout: String(decoding: out, as: UTF8.self), stderr: String(decoding: err, as: UTF8.self))
            }
            let len = Int(header.readLE(1, as: UInt32.self))
            let payload = try s.read(len)
            switch header[header.startIndex] {
            case 1: out.append(payload)
            case 2: err.append(payload)
            case 3:
                return ShellResult(exitCode: Int(payload.first ?? 255), stdout: String(decoding: out, as: UTF8.self),
                                   stderr: String(decoding: err, as: UTF8.self))
            default: break
            }
        }
    }

    // MARK: Sync (file transfer)

    public func push(_ serial: String, data: Data, to path: String, mode: Int = 0o644, progress: ((Double) -> Void)? = nil) throws {
        let s = try open(serial, "sync:")
        defer { s.close() }
        let spec = Data("\(path),\(0o100000 | mode)".utf8)
        var head = Data("SEND".utf8); head.appendLE(UInt32(spec.count)); head.append(spec)
        try s.write(head)
        var offset = 0
        while offset < data.count {
            let n = min(65536, data.count - offset)
            var chunk = Data("DATA".utf8); chunk.appendLE(UInt32(n))
            chunk.append(data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + n)))
            try s.write(chunk)
            offset += n
            progress?(Double(offset) / Double(data.count))
        }
        var done = Data("DONE".utf8); done.appendLE(UInt32(Date().timeIntervalSince1970))
        try s.write(done)
        s.setReadTimeout(60)
        let status = try s.read(8)
        if String(decoding: status.prefix(4), as: UTF8.self) != "OKAY" {
            let len = Int(status.readLE(4, as: UInt32.self))
            throw DXError.adb(String(decoding: (try? s.read(min(len, 4096))) ?? Data(), as: UTF8.self))
        }
    }

    public func push(_ serial: String, file: URL, to path: String, progress: ((Double) -> Void)? = nil) throws {
        try push(serial, data: try Data(contentsOf: file, options: .mappedIfSafe), to: path, progress: progress)
    }
}

public struct ADBDevice: Equatable, Identifiable, Hashable, Sendable {
    public enum Transport: String, Codable, Sendable { case usb = "USB", wifi = "Wi-Fi" }
    public var serial: String
    public var state: String
    public var model: String
    public var id: String { serial }
    public var isReady: Bool { state == "device" }
    public var transport: Transport {
        serial.contains(":") || serial.contains("._adb-tls-connect._tcp") ? .wifi : .usb
    }

    public init(serial: String, state: String, model: String) {
        self.serial = serial; self.state = state; self.model = model
    }

    public static func parse(_ text: String) -> [ADBDevice] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 2 else { return nil }
            let model = f.first { $0.hasPrefix("model:") }.map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: "-") } ?? ""
            return ADBDevice(serial: f[0], state: f[1], model: model)
        }
    }
}

public struct MDNSService: Equatable {
    public var name: String
    public var type: String
    public var endpoint: String
    public static func parse(_ text: String) -> [MDNSService] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 3, f[1].contains("_adb") else { return nil }
            return MDNSService(name: f[0], type: f[1], endpoint: f[2])
        }
    }
}
