import Foundation

public struct KeyModifiers: OptionSet, Equatable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    // HID modifier byte
    public static let leftControl = KeyModifiers(rawValue: 1), leftShift = KeyModifiers(rawValue: 2), leftAlt = KeyModifiers(rawValue: 4), leftGui = KeyModifiers(rawValue: 8)
    public static let rightControl = KeyModifiers(rawValue: 16), rightShift = KeyModifiers(rawValue: 32), rightAlt = KeyModifiers(rawValue: 64), rightGui = KeyModifiers(rawValue: 128)

    public var androidMeta: Int32 {
        var m: Int32 = 0
        if contains(.leftShift) { m |= 0x41 }; if contains(.rightShift) { m |= 0x81 }
        if contains(.leftAlt) { m |= 0x12 }; if contains(.rightAlt) { m |= 0x22 }
        if contains(.leftControl) { m |= 0x3000 }; if contains(.rightControl) { m |= 0x5000 }
        if contains(.leftGui) { m |= 0x30000 }; if contains(.rightGui) { m |= 0x50000 }
        return m
    }
}

/// macOS virtual key code → USB HID usage / Android key code.
public enum KeyMap {
    public static let modifierKeys: [UInt16: KeyModifiers] = [
        0x3B: .leftControl, 0x38: .leftShift, 0x3A: .leftAlt, 0x37: .leftGui, 0x3E: .rightControl, 0x3C: .rightShift, 0x3D: .rightAlt, 0x36: .rightGui,
    ]
    /// With "Command acts as Control", ⌘C/⌘V/⌘T… do what a Mac user expects; Control then plays the Meta (Android) key.
    public static func remap(_ m: KeyModifiers, commandAsControl: Bool) -> KeyModifiers {
        guard commandAsControl else { return m }
        var r = m
        r.subtract([.leftGui, .rightGui, .leftControl, .rightControl])
        if m.contains(.leftGui) { r.insert(.leftControl) }; if m.contains(.rightGui) { r.insert(.rightControl) }
        if m.contains(.leftControl) { r.insert(.leftGui) }; if m.contains(.rightControl) { r.insert(.rightGui) }
        return r
    }

    private struct K { let hid: UInt8, android: Int32 }
    private static let table: [UInt16: K] = {
        var t: [UInt16: K] = [:]
        func a(_ mac: UInt16, _ hid: UInt8, _ android: Int32) { t[mac] = K(hid: hid, android: android) }
        // letters: mac codes in A–Z order
        for (i, m) in ([0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E, 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06] as [UInt16]).enumerated() {
            a(m, UInt8(0x04 + i), Int32(29 + i))
        }
        for (i, m) in ([0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19] as [UInt16]).enumerated() { a(m, UInt8(0x1E + i), Int32(8 + i)) }
        a(0x1D, 0x27, 7)
        a(0x24, 0x28, 66); a(0x35, 0x29, 111); a(0x33, 0x2A, 67); a(0x30, 0x2B, 61); a(0x31, 0x2C, 62)
        a(0x1B, 0x2D, 69); a(0x18, 0x2E, 70); a(0x21, 0x2F, 71); a(0x1E, 0x30, 72); a(0x2A, 0x31, 73)
        a(0x29, 0x33, 74); a(0x27, 0x34, 75); a(0x32, 0x35, 68); a(0x2B, 0x36, 55); a(0x2F, 0x37, 56); a(0x2C, 0x38, 76)
        a(0x39, 0x39, 115); a(0x0A, 0x64, 0) // ISO section key
        for (i, m) in ([0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F] as [UInt16]).enumerated() { a(m, UInt8(0x3A + i), Int32(131 + i)) }
        a(0x72, 0x49, 124); a(0x73, 0x4A, 122); a(0x74, 0x4B, 92); a(0x75, 0x4C, 112); a(0x77, 0x4D, 123); a(0x79, 0x4E, 93)
        a(0x7C, 0x4F, 22); a(0x7B, 0x50, 21); a(0x7D, 0x51, 20); a(0x7E, 0x52, 19)
        a(0x47, 0x53, 143); a(0x4B, 0x54, 154); a(0x43, 0x55, 155); a(0x4E, 0x56, 156); a(0x45, 0x57, 157); a(0x4C, 0x58, 160)
        for (i, m) in ([0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C] as [UInt16]).enumerated() { a(m, UInt8(0x59 + i), Int32(145 + i)) }
        a(0x52, 0x62, 144); a(0x41, 0x63, 158)
        return t
    }()
    public static func hid(_ mac: UInt16) -> UInt8? { table[mac]?.hid }
    public static func android(_ mac: UInt16) -> Int32? { table[mac].flatMap { $0.android == 0 ? nil : $0.android } }
    public static var count: Int { table.count }
}

/// State of the emulated HID keyboard (6-key rollover).
public struct HIDKeyboard {
    public static let id: UInt16 = 1
    public private(set) var keys: [UInt8] = []
    public private(set) var modifiers: KeyModifiers = []
    public init() {}
    public mutating func press(_ k: UInt8) { if !keys.contains(k) { keys.append(k) } }
    public mutating func release(_ k: UInt8) { keys.removeAll { $0 == k } }
    public mutating func set(_ m: KeyModifiers) { modifiers = m }
    public mutating func releaseAll() { keys = []; modifiers = [] }
    public var report: [UInt8] {
        var r = [modifiers.rawValue, 0]
        // 7+ keys: phantom state, as required by the HID specification
        r += keys.count > 6 ? [UInt8](repeating: 1, count: 6) : keys + [UInt8](repeating: 0, count: 6 - keys.count)
        return r
    }
    /// Boot keyboard (HID 1.11 appendix B.1/E.6), 102 keys.
    public static let descriptor: [UInt8] = [
        0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x75, 0x01, 0x95, 0x05, 0x91, 0x02, 0x75, 0x03, 0x95, 0x01, 0x91, 0x01,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65, 0x75, 0x08, 0x95, 0x06, 0x81, 0x00, 0xC0,
    ]
}

public enum HIDMouse {
    public static let id: UInt16 = 2
    /// 5 buttons, 8-bit relative X/Y/wheel, AC pan (HID 1.11 appendix E.10 + consumer page).
    public static let descriptor: [UInt8] = [
        0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x09, 0x01, 0xA1, 0x00, 0x05, 0x09, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01, 0x95, 0x05, 0x75, 0x01, 0x81, 0x02,
        0x95, 0x01, 0x75, 0x03, 0x81, 0x01, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
        0x05, 0x0C, 0x0A, 0x38, 0x02, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06, 0xC0, 0xC0,
    ]
    /// Splits a large motion into as many reports as needed: no movement is ever lost.
    public static func reports(buttons: UInt8, dx: Int, dy: Int, wheel: Int = 0, pan: Int = 0) -> [[UInt8]] {
        var out: [[UInt8]] = [], x = dx, y = dy, w = wheel, p = pan
        repeat {
            func take(_ v: inout Int) -> UInt8 { let t = max(-127, min(127, v)); v -= t; return UInt8(bitPattern: Int8(t)) }
            out.append([buttons, take(&x), take(&y), take(&w), take(&p)])
        } while x != 0 || y != 0 || w != 0 || p != 0
        return out
    }
}

/// Converts trackpad/wheel deltas into Android scroll units, keeping the sub-unit remainder.
public struct ScrollAccumulator {
    public var pointsPerUnit: Double
    public var speed: Double
    public init(pointsPerUnit: Double = 60, speed: Double = 1) { self.pointsPerUnit = pointsPerUnit; self.speed = speed }
    /// Precise (trackpad) deltas are points and stay fractional; wheel deltas are notches.
    public func units(dx: Double, dy: Double, precise: Bool, natural: Bool) -> (h: Float, v: Float) {
        let k = (precise ? 1 / pointsPerUnit : 1) * speed * (natural ? 1 : -1)
        func clamp(_ v: Double) -> Float { Float(max(-16, min(16, v))) }
        return (clamp(-dx * k), clamp(dy * k))
    }
}
