import Foundation

/// A launchable app with its label and icon, as read by the server's `AppInfo` tool (read only).
public struct LauncherApp: Identifiable, Equatable, Hashable {
    public var package: String
    public var component: String
    public var label: String
    public var icon: Data?
    public var id: String { package }
    public init(package: String, component: String, label: String, icon: Data? = nil) {
        self.package = package; self.component = component; self.label = label; self.icon = icon
    }

    public static let remotePath = "/data/local/tmp/dx-manager-appinfo.jar"

    /// Shell command that lists the apps with a copy of the server jar.
    public static func command(serverPath: String, iconSize: Int = 64) -> String {
        "CLASSPATH=\(ServerCommand.quote(serverPath)) app_process / com.genymobile.scrcpy.AppInfo \(iconSize)"
    }

    /// One app per line: `package \t component \t label \t base64 PNG`.
    public static func parse(_ text: String) -> [LauncherApp] {
        var seen = Set<String>()
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, !f[0].isEmpty, f[1].contains("/"), seen.insert(f[0]).inserted else { return nil }
            let label = f[2].trimmingCharacters(in: .whitespaces)
            return LauncherApp(package: f[0], component: f[1], label: label.isEmpty ? f[0] : label, icon: f.count > 3 && !f[3].isEmpty ? Data(base64Encoded: f[3]) : nil)
        }
        .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }
}

/// An app window on the DeX display (`am stack list`), shown on the Mac-side taskbar.
public struct RunningApp: Identifiable, Equatable {
    public var taskID: Int
    public var component: String
    public var visible: Bool
    public var id: Int { taskID }
    public var package: String { String(component.split(separator: "/").first ?? "") }
    public init(taskID: Int, component: String, visible: Bool) { self.taskID = taskID; self.component = component; self.visible = visible }

    public static let command = "am stack list"

    public static func parse(_ text: String, display: Int) -> [RunningApp] {
        var mine = false, result: [RunningApp] = [], seen = Set<String>()
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("RootTask id=") { mine = line.contains(" displayId=\(display) "); continue }
            guard mine, line.hasPrefix("taskId="), let colon = line.firstIndex(of: ":"), let id = Int(line.dropFirst(7).prefix { $0.isNumber }) else { continue }
            let component = String(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).prefix { $0 != " " })
            guard component.contains("/"), !component.contains("SecondaryLauncher"), !component.contains("ResolverActivity"),
                  !component.hasPrefix("com.sec.android.app.launcher/") else { continue }
            let r = RunningApp(taskID: id, component: component, visible: line.contains("visible=true"))
            // One button per app, like the DeX taskbar
            if seen.insert(r.package).inserted { result.append(r) }
        }
        return result
    }
}

public enum LockedTaskbar {
    /// Height of the DeX taskbar in display pixels: One UI 9 draws it 56 px high whatever the density (measured at 320 and 400 dpi).
    public static let heightPx = 56
}
