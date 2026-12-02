import Foundation

public struct TaskRect: Equatable {
    public var l: Int, t: Int, r: Int, b: Int
    public init(_ l: Int, _ t: Int, _ r: Int, _ b: Int) { self.l = l; self.t = t; self.r = r; self.b = b }
    public var width: Int { r - l }
    public var height: Int { b - t }
}

public struct AndroidTask: Equatable {
    public var id: Int
    public var description: String
    public var mode: String
    public var visible: Bool
    public var bounds: TaskRect?
    public var isHomeChooser = false
    /// Root task containing this one (nil for a root task).
    public var rootID: Int?

    /// Parses the block of one display in `dumpsys activity activities`.
    public static func parse(_ dump: String, display: Int) -> [AndroidTask] {
        var result: [AndroidTask] = [], mine = false
        for line in dump.split(separator: "\n") {
            if line.hasPrefix("Display #") {
                mine = line.hasPrefix("Display #\(display) ") || line == "Display #\(display)"
                continue
            }
            guard mine else { continue }
            if let r = line.range(of: #"\* Task\{[0-9a-f]+ #\d+"#, options: .regularExpression), let id = Int(line[r].split(separator: "#").last ?? "") {
                func field(_ name: String) -> String { line.range(of: name + "=").map { String(line[$0.upperBound...].prefix { !" }".contains($0) }) } ?? "" }
                var t = AndroidTask(id: id, description: String(line[r.upperBound...]), mode: field("mode"), visible: field("visible") == "true", bounds: nil)
                t.rootID = Int(field("rootTaskId"))
                result.append(t)
            } else if !result.isEmpty {
                let i = result.count - 1
                if result[i].bounds == nil, let r = line.range(of: #"^ *mBounds=Rect\([-\d, ]+\)"#, options: .regularExpression) {
                    let n = line[r].split(whereSeparator: { !("-0123456789".contains($0)) }).compactMap { Int($0) }
                    // "Rect(l, t - r, b)": the separator is a lone dash
                    if n.count == 4 { result[i].bounds = TaskRect(n[0], n[1], n[2], n[3]) }
                }
                if line.contains("SECONDARY_HOME") && result[i].description.contains("ResolverActivity") { result[i].isHomeChooser = true }
            }
        }
        return result
    }

    /// Root of a desktop of the system shell ("Desk"); its id is the desk id.
    public var isDesk: Bool { description.contains("name=Desk ") }
    /// Package of the task (`A=uid:package` or `I=package/activity`).
    public var package: String {
        for key in ["I=", "A="] {
            guard let r = description.range(of: key) else { continue }
            var v = String(description[r.upperBound...].prefix { $0 != " " && $0 != "}" })
            if key == "A=", let c = v.firstIndex(of: ":") { v = String(v[v.index(after: c)...]) }
            if key == "I=", let s = v.firstIndex(of: "/") { v = String(v[..<s]) }
            return v
        }
        return ""
    }
    /// A task of an application (not a desk, not the home, not the chooser).
    public var isApp: Bool { description.contains("type=standard") && !description.contains("name=") && !description.contains("ResolverActivity") }
    public var isAppWindow: Bool { mode == "freeform" && !description.contains("name=") && bounds != nil }
}

public enum DisplayList {
    /// Ids of the displays known to the window manager (`dumpsys activity activities`).
    public static func windowManager(_ dump: String) -> [Int] {
        dump.split(separator: "\n").compactMap { l in l.hasPrefix("Display #") ? Int(l.dropFirst(9).prefix { $0.isNumber }) : nil }
    }
}

public enum WindowFit {
    /// Bounds that keep a window entirely on the display, or nil when nothing has to change.
    public static func fix(_ r: TaskRect, display: PixelSize, bottomInset: Int) -> TaskRect? {
        let W = display.width, H = max(1, display.height - bottomInset)
        guard r.width > 0, r.height > 0 else { return nil }
        if r.l >= 0 && r.t >= 0 && r.r <= W && r.b <= display.height { return nil }
        let w = min(r.width, W), h = min(r.height, H)
        let l = min(max(r.l, 0), W - w), t = min(max(r.t, 0), H - h)
        let f = TaskRect(l, t, l + w, t + h)
        return f == r ? nil : f
    }
    /// Height of the DeX taskbar (48 dp).
    public static func taskbar(dpi: Int) -> Int { 48 * dpi / 160 }
}
