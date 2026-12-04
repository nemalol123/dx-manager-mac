import Foundation

public enum DXError: Error, LocalizedError, Equatable {
    case adbServerUnavailable(String)
    case adb(String)
    case connectionClosed
    case timeout(String)
    case protocolError(String)
    case device(String)
    case unsupported(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .adbServerUnavailable(let m): return "ADB server unavailable: \(m)"
        case .adb(let m): return "ADB: \(m)"
        case .connectionClosed: return "Connection closed"
        case .timeout(let m): return "Timed out: \(m)"
        case .protocolError(let m): return "Protocol error: \(m)"
        case .device(let m): return m
        case .unsupported(let m): return m
        case .cancelled: return "Cancelled"
        }
    }
}

/// Blocking byte stream over a POSIX socket. Reads and writes may happen on different threads.
public final class SocketStream {
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var fd: Int32
    private var isShutdown = false

    public init(fd: Int32) {
        self.fd = fd
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close() }

    public static func connect(host: String = "127.0.0.1", port: UInt16) throws -> SocketStream {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DXError.adbServerUnavailable(String(cString: strerror(errno))) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard r == 0 else {
            let message = String(cString: strerror(errno))
            Darwin.close(fd)
            throw DXError.adbServerUnavailable(message)
        }
        let s = SocketStream(fd: fd)
        // Input events are tiny: never let Nagle hold them back.
        s.setOption(IPPROTO_TCP, TCP_NODELAY, 1)
        return s
    }

    public func setOption(_ level: Int32, _ name: Int32, _ value: Int32) {
        var v = value
        setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
    }

    public func setReadTimeout(_ seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    public func read(into pointer: UnsafeMutableRawPointer, count: Int) throws {
        var done = 0
        while done < count {
            let n = Darwin.read(fd, pointer + done, count - done)
            if n > 0 { done += n; continue }
            if n == 0 { throw DXError.connectionClosed }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { throw DXError.timeout("socket read") }
            throw DXError.connectionClosed
        }
    }

    public func read(_ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        // Small reads stay inline in `Data`; larger ones are read into uninitialized memory (no zero fill) that the `Data` then owns
        if count <= 64 {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { try read(into: $0.baseAddress!, count: count) }
            return data
        }
        guard let p = malloc(count) else { throw DXError.protocolError("cannot allocate \(count) bytes") }
        do { try read(into: p, count: count) } catch { free(p); throw error }
        return Data(bytesNoCopy: p, count: count, deallocator: .free)
    }

    /// Reads a big-endian integer without any allocation.
    public func readBE<T: FixedWidthInteger>(_: T.Type = T.self) throws -> T {
        var v = T.zero
        try withUnsafeMutableBytes(of: &v) { try read(into: $0.baseAddress!, count: MemoryLayout<T>.size) }
        return T(bigEndian: v)
    }

    /// Reads whatever is available (at most `max` bytes). Returns nil on EOF.
    public func readSome(_ max: Int = 65536) throws -> Data? {
        var data = Data(count: max)
        while true {
            let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, max) }
            if n > 0 { return data.prefix(n) }
            if n == 0 { return nil }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { throw DXError.timeout("socket read") }
            throw DXError.connectionClosed
        }
    }

    public func readAll() throws -> Data {
        var out = Data()
        while let chunk = try readSome() { out.append(chunk) }
        return out
    }

    public func write(_ data: Data) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try data.withUnsafeBytes { raw in
            var done = 0
            while done < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + done, raw.count - done)
                if n > 0 { done += n; continue }
                if n < 0 && errno == EINTR { continue }
                throw DXError.connectionClosed
            }
        }
    }

    /// Wakes up any blocked reader/writer.
    public func shutdown() {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0, !isShutdown else { return }
        isShutdown = true
        Darwin.shutdown(fd, SHUT_RDWR)
    }

    public func close() {
        shutdown()
        lock.lock(); defer { lock.unlock() }
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }
}

public extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    func readBE<T: FixedWidthInteger>(_ offset: Int, as: T.Type = T.self) -> T {
        var v: T = 0
        let start = startIndex + offset
        for i in 0..<MemoryLayout<T>.size { v = (v << 8) | T(truncatingIfNeeded: self[start + i]) }
        return v
    }
    func readLE<T: FixedWidthInteger>(_ offset: Int, as: T.Type = T.self) -> T {
        readBE(offset, as: T.self).byteSwapped
    }
}
