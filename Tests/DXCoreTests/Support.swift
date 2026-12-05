import XCTest
@testable import DXCore
@testable import DXEngine

/// Simulated phone: `settings` store, command log, scripted failures.
/// Each test drives it from one thread.
final class FakeADB: ADBShell, @unchecked Sendable {
    var settings: [String: String] = [:]
    var log: [String] = []
    var offline = false
    var responses: [(String, ShellResult)] = []
    func shell(_ serial: String, _ command: String, timeout: Double) throws -> ShellResult {
        if offline { throw DXError.connectionClosed }
        log.append(command)
        if let r = responses.first(where: { command.contains($0.0) }) { return r.1 }
        let f = command.split(separator: " ").map(String.init)
        if f.first == "settings", f.count >= 4 {
            let k = f[2] + "/" + f[3]
            switch f[1] {
            case "get": return ShellResult(exitCode: 0, stdout: (settings[k] ?? "null") + "\n", stderr: "")
            case "put": settings[k] = f[4].trimmingCharacters(in: CharacterSet(charactersIn: "'")); return ShellResult(exitCode: 0, stdout: "", stderr: "")
            case "delete": settings[k] = nil; return ShellResult(exitCode: 0, stdout: "Deleted 1 rows", stderr: "")
            default: break
            }
        }
        return ShellResult(exitCode: 0, stdout: "", stderr: "")
    }
}
func temp(_ name: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent(name) }
func s25() -> DeviceInfo {
    var d = DeviceInfo(serial: "R5TEST")
    d.hardwareSerial = "R5TEST"; d.model = "SM-S938B"; d.sdk = 37; d.androidVersion = "17"; d.oneUI = "9.0"
    var h264 = EncoderInfo(codec: .h264, name: "c2.qti.avc.encoder", hardware: true, maxBitRate: 220_000_000, maxSize: 8192); h264.profiles = ["High/6"]
    var h265 = EncoderInfo(codec: .h265, name: "c2.qti.hevc.encoder", hardware: true, maxBitRate: 160_000_000, maxSize: 8192); h265.profiles = ["Main10/High 6.2"]
    let cq = EncoderInfo(codec: .h265, name: "c2.qti.hevc.encoder.cq", hardware: true, maxBitRate: 160_000_000, maxSize: 512)
    let av1 = EncoderInfo(codec: .av1, name: "c2.android.av1.encoder", hardware: false, maxBitRate: 20_000_000, maxSize: 1920)
    d.encoders = [h264, cq, h265, av1]
    return d
}
