import Foundation

public struct VideoPoint: Equatable {
    public var x: Int, y: Int, size: PixelSize
    public init(x: Int, y: Int, size: PixelSize) { self.x = x; self.y = y; self.size = size }
}

public enum MotionAction: UInt8 { case down = 0, up = 1, move = 2, cancel = 3, hoverMove = 7, hoverEnter = 9, hoverExit = 10 }

public struct MouseButtons: OptionSet {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let primary = MouseButtons(rawValue: 1)
    public static let secondary = MouseButtons(rawValue: 2)
    public static let tertiary = MouseButtons(rawValue: 4)
    public static let back = MouseButtons(rawValue: 8)
    public static let forward = MouseButtons(rawValue: 16)
    /// HID report bits: left, right, middle, 4, 5.
    public var hid: UInt8 { UInt8(rawValue & 0x1F) }
}

/// Messages sent to the scrcpy server (types 0–22 are upstream, 100+ are DX Manager extensions).
public enum ControlMessage: Equatable {
    case key(down: Bool, code: Int32, repeat: Int32, meta: Int32)
    case text(String)
    case touch(MotionAction, pointer: UInt64, VideoPoint, pressure: Float, actionButton: UInt32, buttons: UInt32)
    case scroll(VideoPoint, h: Float, v: Float, buttons: UInt32)
    case backOrScreenOn(down: Bool)
    case getClipboard
    case setClipboard(sequence: UInt64, paste: Bool, text: String)
    case displayPower(Bool)
    case uhidCreate(id: UInt16, vendor: UInt16, product: UInt16, name: String, descriptor: [UInt8])
    case uhidInput(id: UInt16, data: [UInt8])
    case uhidDestroy(id: UInt16)
    case openHardKeyboardSettings
    case startApp(String)
    case resetVideo
    case resizeDisplay(PixelSize)
    case scanFile(String)
    // DX Manager extensions
    case setBitRate(Int)
    case requestKeyFrame
    case ping(Int64)
    case mouse(MotionAction, VideoPoint, actionButton: MouseButtons, buttons: MouseButtons, meta: Int32 = 0)
    case wheel(VideoPoint, h: Float, v: Float, buttons: MouseButtons, meta: Int32)
    /// Replace the display: true = virtual device display (independent power), false = desktop display.
    case switchHost(independent: Bool)
    case releasePreviousDisplay
    /// Two-finger trackpad scrolling as a touchpad gesture: the position is the moving virtual finger, dx/dy its last step in pixels.
    case touchpadScroll(MotionAction, VideoPoint, dx: Float, dy: Float)
    /// Interface scale of DeX: density of the display, applied live.
    case setDensity(Int)

    public static let pointerMouse = UInt64(bitPattern: -1)
    public static let pointerFinger = UInt64(bitPattern: -2)
    public static let pointerVirtualFinger = UInt64(bitPattern: -3)

    /// Motion that may be replaced by a newer one still waiting in the queue.
    public var isCoalescableMotion: Bool {
        switch self {
        case .mouse(let a, _, _, _, _): return a == .move || a == .hoverMove
        case .touch(let a, _, _, _, _, _): return a == .hoverMove
        default: return false
        }
    }

    public func encode() -> Data {
        var d = Data()
        func position(_ p: VideoPoint) {
            d.appendBE(Int32(p.x)); d.appendBE(Int32(p.y)); d.appendBE(UInt16(clamping: p.size.width)); d.appendBE(UInt16(clamping: p.size.height))
        }
        func string(_ s: String, max: Int) {
            let b = Self.truncate(s, max); d.appendBE(UInt32(b.count)); d.append(b)
        }
        switch self {
        case let .key(down, code, rep, meta):
            d.append(0); d.append(down ? 0 : 1); d.appendBE(code); d.appendBE(rep); d.appendBE(meta)
        case let .text(s): d.append(1); string(s, max: 300)
        case let .touch(a, pointer, p, pressure, ab, b):
            d.append(2); d.append(a.rawValue); d.appendBE(pointer); position(p); d.appendBE(Self.u16fp(pressure)); d.appendBE(ab); d.appendBE(b)
        case let .scroll(p, h, v, b):
            d.append(3); position(p); d.appendBE(Self.i16fp(h / 16)); d.appendBE(Self.i16fp(v / 16)); d.appendBE(b)
        case let .backOrScreenOn(down): d.append(4); d.append(down ? 0 : 1)
        case .getClipboard: d.append(8); d.append(0)
        case let .setClipboard(seq, paste, s):
            d.append(9); d.appendBE(seq); d.append(paste ? 1 : 0); string(s, max: (1 << 18) - 14)
        case let .displayPower(on): d.append(10); d.append(on ? 1 : 0)
        case let .uhidCreate(id, vendor, product, name, desc):
            d.append(12); d.appendBE(id); d.appendBE(vendor); d.appendBE(product)
            let n = Self.truncate(name, 127); d.append(UInt8(n.count)); d.append(n)
            d.appendBE(UInt16(desc.count)); d.append(contentsOf: desc)
        case let .uhidInput(id, data): d.append(13); d.appendBE(id); d.appendBE(UInt16(data.count)); d.append(contentsOf: data)
        case let .uhidDestroy(id): d.append(14); d.appendBE(id)
        case .openHardKeyboardSettings: d.append(15)
        case let .startApp(name): d.append(16); let n = Self.truncate(name, 255); d.append(UInt8(n.count)); d.append(n)
        case .resetVideo: d.append(17)
        case let .resizeDisplay(s): d.append(21); d.appendBE(UInt16(clamping: s.width)); d.appendBE(UInt16(clamping: s.height))
        case let .scanFile(p): d.append(22); string(p, max: 1024)
        case let .setBitRate(b): d.append(100); d.appendBE(Int32(clamping: b))
        case .requestKeyFrame: d.append(101)
        case let .ping(t): d.append(102); d.appendBE(t)
        case let .mouse(a, p, ab, b, m): d.append(103); d.append(a.rawValue); position(p); d.appendBE(ab.rawValue); d.appendBE(b.rawValue); d.appendBE(m)
        case let .switchHost(i): d.append(105); d.append(i ? 1 : 0)
        case .releasePreviousDisplay: d.append(106)
        case let .setDensity(dpi): d.append(108); d.appendBE(Int32(clamping: dpi))
        case let .touchpadScroll(a, p, dx, dy):
            d.append(107); d.append(a.rawValue); position(p)
            d.appendBE(Int32(clamping: Int((Double(dx) * 1000).rounded()))); d.appendBE(Int32(clamping: Int((Double(dy) * 1000).rounded())))
        case let .wheel(p, h, v, b, m): d.append(104); position(p); d.appendBE(Self.i16fp(h / 16)); d.appendBE(Self.i16fp(v / 16)); d.appendBE(b.rawValue); d.appendBE(m)
        }
        return d
    }

    /// Truncates on a UTF-8 character boundary.
    static func truncate(_ s: String, _ max: Int) -> Data {
        let d = Data(s.utf8)
        guard d.count > max else { return d }
        var n = max
        while n > 0 && d[d.startIndex + n] & 0xC0 == 0x80 { n -= 1 }
        return d.prefix(n)
    }
    static func u16fp(_ f: Float) -> UInt16 { UInt16(min(0xFFFF, max(0, Int(f * 65536)))) }
    static func i16fp(_ f: Float) -> Int16 { Int16(max(-32768, min(32767, Int(max(-1, min(1, f)) * 32768)))) }
}

public enum DeviceMessage: Equatable {
    case clipboard(String)
    case ackClipboard(UInt64)
    case uhidOutput(id: UInt16, data: Data)
    case pong(client: Int64, device: Int64)
    /// DX Manager: wakefulness and lock of the phone, sent by the server when they change.
    case phoneStatus(interactive: Bool, locked: Bool)

    public static func read(_ read: (Int) throws -> Data) throws -> DeviceMessage {
        let type = try read(1).first!
        switch type {
        case 0:
            let n = Int(try read(4).readBE(0, as: UInt32.self))
            guard n <= 1 << 18 else { throw DXError.protocolError("clipboard size") }
            return .clipboard(String(decoding: try read(n), as: UTF8.self))
        case 1: return .ackClipboard(try read(8).readBE(0))
        case 2:
            let h = try read(4)
            return .uhidOutput(id: h.readBE(0), data: try read(Int(h.readBE(2, as: UInt16.self))))
        case 100:
            let b = try read(16)
            return .pong(client: b.readBE(0), device: b.readBE(8))
        case 101:
            let f = try read(1).first!
            return .phoneStatus(interactive: f & 1 != 0, locked: f & 2 != 0)
        default: throw DXError.protocolError("device message \(type)")
        }
    }
}

/// Video packet header.
public enum PacketHeader: Equatable {
    case session(PixelSize, clientResize: Bool)
    case packet(size: Int, pts: Int64, config: Bool, key: Bool)

    public static let length = 12

    public static func parse(_ d: Data) -> PacketHeader {
        let v: UInt64 = d.readBE(0)
        if v >> 63 != 0 {
            let flags: UInt32 = d.readBE(0)
            return .session(PixelSize(Int(d.readBE(4, as: UInt32.self)), Int(d.readBE(8, as: UInt32.self))), clientResize: flags & 1 != 0)
        }
        return .packet(size: Int(d.readBE(8, as: UInt32.self)), pts: Int64(v & ((1 << 61) - 1)), config: v >> 62 & 1 != 0, key: v >> 61 & 1 != 0)
    }
}

/// Outgoing control queue: input has priority over everything else, pending pointer motion is coalesced.
public final class ControlQueue {
    private let condition = NSCondition()
    private var input: [ControlMessage] = []
    private var background: [ControlMessage] = []
    private var closed = false
    public private(set) var coalesced = 0
    public private(set) var sent = 0

    public init() {}

    public var depth: Int { condition.lock(); defer { condition.unlock() }; return input.count + background.count }

    public func push(_ m: ControlMessage) {
        condition.lock(); defer { condition.unlock() }
        guard !closed else { return }
        switch m {
        case .setClipboard, .getClipboard, .setBitRate, .requestKeyFrame, .resetVideo, .scanFile, .startApp, .switchHost, .releasePreviousDisplay, .setDensity:
            background.append(m)
        default:
            if m.isCoalescableMotion, let last = input.last, last.isCoalescableMotion {
                input[input.count - 1] = m
                coalesced += 1
            } else {
                input.append(m)
            }
        }
        condition.signal()
    }

    public func pop() -> ControlMessage? {
        condition.lock(); defer { condition.unlock() }
        while input.isEmpty && background.isEmpty && !closed { condition.wait() }
        if closed { return nil }
        sent += 1
        return input.isEmpty ? background.removeFirst() : input.removeFirst()
    }

    /// Like `pop`, for tests and draining.
    public func tryPop() -> ControlMessage? {
        condition.lock(); defer { condition.unlock() }
        guard !(input.isEmpty && background.isEmpty) else { return nil }
        return input.isEmpty ? background.removeFirst() : input.removeFirst()
    }

    public func close() { condition.lock(); closed = true; condition.broadcast(); condition.unlock() }
}
