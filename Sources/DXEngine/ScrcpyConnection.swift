import Foundation
import DXCore
import QuartzCore

@inline(__always) public func nowMicros() -> Double { CACurrentMediaTime() * 1_000_000 }

/// One running server on the phone and its three sockets.
public final class ScrcpyConnection {
    public let serial: String
    public let command: ServerCommand
    private let adb: ADBClient
    private var shell: SocketStream?
    public private(set) var video: SocketStream?
    public private(set) var audio: SocketStream?
    public private(set) var control: SocketStream?
    private let lock = NSLock()
    private var closed = false
    public var onServerLine: ((String) -> Void)?
    public var onNewDisplay: ((PixelSize, Int, Int) -> Void)?
    public private(set) var lastError: String?

    public init(adb: ADBClient, serial: String, command: ServerCommand) { self.adb = adb; self.serial = serial; self.command = command }

    public func open(server: Data) throws {
        killStale()
        try adb.push(serial, data: server, to: command.remotePath)
        let stream = try adb.open(serial, "shell,v2,raw:" + command.shellCommand)
        shell = stream
        Thread.detachNewThread { [weak self] in self?.readServerOutput(stream) }

        var first: SocketStream?
        let deadline = Date().addingTimeInterval(8)
        while first == nil {
            if isClosed { throw DXError.cancelled }
            if let s = try? adb.open(serial, "localabstract:" + command.socketName, timeout: 3) {
                // The connection succeeds at the ADB level before the server listens: the dummy byte proves that it is really there
                s.setReadTimeout(3)
                if (try? s.read(1)) != nil { s.setReadTimeout(0); first = s; break }
                s.close()
            }
            if Date() > deadline { throw DXError.device(lastError ?? "The server on the phone did not start") }
            Thread.sleep(forTimeInterval: 0.03)
        }
        video = first
        if command.config.audio.source != .off { audio = try adb.open(serial, "localabstract:" + command.socketName) }
        control = try adb.open(serial, "localabstract:" + command.socketName)
    }

    /// Removes servers left behind by a previous crash of this application (never those of scrcpy or of another program).
    private func killStale() {
        // "dxm_ext" only appears on the command line of our server (the jar name is in its environment, and its clean-up helper does not have it).
        // [d] prevents the pattern from matching this very shell.
        _ = try? adb.shell(serial, "pkill -f '[d]xm_ext=true' ; rm -f \(ServerCommand.remotePrefix)-*.jar", timeout: 5)
    }

    private func readServerOutput(_ stream: SocketStream) {
        var buffer = Data()
        while let header = try? stream.read(5), let payload = try? stream.read(Int(header.readLE(1, as: UInt32.self))) {
            guard header[header.startIndex] != 3 else { break }
            buffer.append(payload)
            while let nl = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                if line.contains("ERROR") { lastError = line.replacingOccurrences(of: "[server] ERROR: ", with: "") }
                if let d = ServerCommand.parseNewDisplay(line) { onNewDisplay?(d.size, d.dpi, d.id) }
                onServerLine?(line)
            }
        }
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    /// Closing the sockets makes the server exit; its clean-up process then restores the phone.
    public func close() {
        lock.lock()
        let already = closed; closed = true
        lock.unlock()
        guard !already else { return }
        [video, audio, control].forEach { $0?.shutdown() }
        // Leave the server the time to stop properly before dropping its shell
        let s = shell
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { s?.close() }
    }
}
