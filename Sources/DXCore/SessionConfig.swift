import Foundation

public enum VideoCodec: String, Codable, CaseIterable, Identifiable, Sendable {
    case h264, h265, av1
    public var id: String { rawValue }
    public var title: String { self == .h264 ? "H.264" : self == .h265 ? "H.265 (HEVC)" : "AV1" }
    /// Codec id sent by the server in the stream header.
    public var wireID: UInt32 { self == .h264 ? 0x68323634 : self == .h265 ? 0x68323635 : 0x00617631 }
    public init?(wireID: UInt32) { guard let c = Self.allCases.first(where: { $0.wireID == wireID }) else { return nil }; self = c }
    public init?(mime: String) {
        switch mime { case "video/avc": self = .h264; case "video/hevc": self = .h265; case "video/av01": self = .av1; default: return nil }
    }
    public init?(encoderName n: String) {
        if n.contains(".mvhevc") || n.contains("heic") { return nil }
        if n.contains(".avc.") { self = .h264 } else if n.contains(".hevc.") { self = .h265 } else if n.contains(".av1.") { self = .av1 } else { return nil }
    }
}

public enum DisplayMode: String, Codable, CaseIterable, Identifiable {
    /// Virtual display flagged as content-mode-switch capable (Android 17 desktop windowing).
    case desktop
    /// DX Manager v2.0.1 mechanism: `overlay_display_devices`.
    case overlay
    /// Stock scrcpy virtual display.
    case virtual
    public var id: String { rawValue }
}

public enum BitRateMode: String, Codable, CaseIterable, Identifiable {
    case vbr, cbr
    public var id: String { rawValue }
    var androidValue: Int { self == .vbr ? 1 : 2 }
}

public enum PerformanceProfile: String, Codable, CaseIterable, Identifiable {
    case ultraLowLatency, balanced, retinaQuality, ultraQuality, adaptive, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ultraLowLatency: return "Ultra Low Latency"
        case .balanced: return "Balanced"
        case .retinaQuality: return "Retina Quality"
        case .ultraQuality: return "Maximum Quality"
        case .adaptive: return "Adaptive Quality"
        case .custom: return "Custom"
        }
    }
}

public struct PixelSize: Codable, Equatable, Hashable {
    public var width: Int
    public var height: Int
    public init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    public var text: String { "\(width)×\(height)" }
    /// The hardware encoders need even dimensions (alignment 2x2).
    public var even: PixelSize { PixelSize(max(2, width & ~1), max(2, height & ~1)) }
    public func fitting(maxSide: Int) -> PixelSize {
        let m = max(width, height)
        guard m > maxSide, maxSide > 0 else { return even }
        return PixelSize(width * maxSide / m, height * maxSide / m).even
    }
    public static let presets = [PixelSize(1280, 720), PixelSize(1920, 1080), PixelSize(1920, 1200), PixelSize(2560, 1440),
                                 PixelSize(2560, 1600), PixelSize(3024, 1890), PixelSize(3840, 2160)]
}

public enum ResolutionMode: String, Codable, CaseIterable, Identifiable {
    /// The Android display always has exactly the pixels of the Mac window (pixel-perfect).
    case matchWindow
    case fixed
    public var id: String { rawValue }
}

public enum MouseMode: String, Codable, CaseIterable, Identifiable {
    /// Absolute position, genuine mouse events; the Mac pointer is the pointer (no pointer latency).
    case absolute
    /// scrcpy "sdk" mode: the primary button is a finger.
    case touch
    /// Relative HID mouse with captured pointer, drawn by the phone.
    case uhid
    public var id: String { rawValue }
}

public enum KeyboardMode: String, Codable, CaseIterable, Identifiable {
    /// Physical HID keyboard; the layout is the one selected on the phone.
    case uhid
    /// Injected Android key codes.
    case sdk
    /// The text produced by the current Mac layout (Cyrillic goes through the clipboard).
    case macLayout
    public var id: String { rawValue }
}

public enum PinchMode: String, Codable, CaseIterable, Identifiable {
    case ctrlScroll, twoFingers, off
    public var id: String { rawValue }
}

public enum ScalingFilter: String, Codable, CaseIterable, Identifiable {
    case automatic, nearest, bilinear, bicubic, lanczos
    public var id: String { rawValue }
}

public struct VideoConfig: Codable, Equatable {
    public var codec: VideoCodec = .h265
    public var encoder: String?
    public var bitRate = 40_000_000
    public var adaptiveBitRate = true
    public var bitRateMode: BitRateMode = .vbr
    public var maxFPS = 60
    /// 0 = same as the Android display.
    public var maxStreamSide = 0
    public var keyFrameInterval = 10
    public var tenBit = false
    /// Qualcomm vendor key; ignored by other encoders.
    public var lowLatencyEncoder = true
    /// 0 = automatic. Asks the encoder to run faster than the frame rate.
    public var operatingRate = 0
    public var vsync = false
    public var filter: ScalingFilter = .automatic
    /// Apple MetalFX spatial upscaler when the picture is enlarged (sharper edges than the filters, ~1 ms on the GPU). On in every profile.
    public var metalFX = true
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = VideoConfig()
        func v<T: Decodable>(_ k: CodingKeys, _ f: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? f }
        codec = v(.codec, d.codec); encoder = (try? c.decodeIfPresent(String.self, forKey: .encoder)) ?? nil
        bitRate = v(.bitRate, d.bitRate); adaptiveBitRate = v(.adaptiveBitRate, d.adaptiveBitRate); bitRateMode = v(.bitRateMode, d.bitRateMode)
        maxFPS = v(.maxFPS, d.maxFPS); maxStreamSide = v(.maxStreamSide, d.maxStreamSide); keyFrameInterval = v(.keyFrameInterval, d.keyFrameInterval)
        tenBit = v(.tenBit, d.tenBit); lowLatencyEncoder = v(.lowLatencyEncoder, d.lowLatencyEncoder); operatingRate = v(.operatingRate, d.operatingRate)
        vsync = v(.vsync, d.vsync); filter = v(.filter, d.filter); metalFX = v(.metalFX, d.metalFX)
    }
}

public struct DisplayConfig: Codable, Equatable {
    public var mode: DisplayMode = .desktop
    public var resolutionMode: ResolutionMode = .matchWindow
    public var size = PixelSize(2560, 1440)
    /// Density at 1x; multiplied by `retinaScale` when the display has Retina pixels.
    public var dpi = 160
    /// Multiply the density by the backing scale of the Mac window (Retina-friendly).
    public var retinaScaling = true
    public var keepAppsOnClose = true
    /// Size of the DeX taskbar and desktop in percent. One UI draws them in fixed pixels (a 56 px taskbar): fewer pixels per Mac
    /// point make them bigger; the density follows, so apps keep their size. 100 % = Retina 1:1.
    public var shellScale = 100
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = DisplayConfig()
        mode = (try? c.decodeIfPresent(DisplayMode.self, forKey: .mode)) ?? nil ?? d.mode
        resolutionMode = (try? c.decodeIfPresent(ResolutionMode.self, forKey: .resolutionMode)) ?? nil ?? d.resolutionMode
        size = (try? c.decodeIfPresent(PixelSize.self, forKey: .size)) ?? nil ?? d.size
        dpi = (try? c.decodeIfPresent(Int.self, forKey: .dpi)) ?? nil ?? d.dpi
        retinaScaling = (try? c.decodeIfPresent(Bool.self, forKey: .retinaScaling)) ?? nil ?? d.retinaScaling
        keepAppsOnClose = (try? c.decodeIfPresent(Bool.self, forKey: .keepAppsOnClose)) ?? nil ?? d.keepAppsOnClose
        shellScale = (try? c.decodeIfPresent(Int.self, forKey: .shellScale)) ?? nil ?? d.shellScale
    }
}

public struct PowerConfig: Codable, Equatable {
    /// Automatic: the panel is switched off at connect and after the phone's own idle timeout (truly black); DeX keeps every feature.
    /// Off by default: the owner switches the phone screen off himself.
    public var turnScreenOff = false
    /// The power button only switches the phone panel off and on: the phone stays awake, DeX never stops.
    public var powerButtonKeepsDeX = true
    /// The DeX display lives on a virtual device with its own power state: the phone sleeps, locks and uses its screen normally.
    /// One UI 9 shows no desktop windows and no taskbar on such a display (apps are full screen).
    public var independentFromPhone = false
    /// DeX keeps running while the phone is locked (the virtual display is shown without the keyguard; the phone itself stays locked).
    /// Opt-in: whoever uses the Mac then controls the phone apps while the phone is locked.
    public var keepRunningWhenLocked = false
    /// Full DeX while the phone is awake and unlocked; the independent display (same apps, full screen) while it sleeps or is locked.
    /// Needs `keepRunningWhenLocked`.
    public var autoSwitch = false
    /// Wake a sleeping locked phone and switch its lit lock screen off. Off: the phone screen is never touched by the application.
    public var manageLockedScreen = false
    public var keepActive = true
    public var preventSleep = true
    public var restoreScreen = true
    public var restorePowerSettings = true
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = PowerConfig()
        func v(_ k: CodingKeys, _ f: Bool) -> Bool { ((try? c.decodeIfPresent(Bool.self, forKey: k)) ?? nil) ?? f }
        turnScreenOff = v(.turnScreenOff, d.turnScreenOff); powerButtonKeepsDeX = v(.powerButtonKeepsDeX, d.powerButtonKeepsDeX); independentFromPhone = v(.independentFromPhone, d.independentFromPhone)
        keepRunningWhenLocked = v(.keepRunningWhenLocked, d.keepRunningWhenLocked); autoSwitch = v(.autoSwitch, d.autoSwitch); manageLockedScreen = v(.manageLockedScreen, d.manageLockedScreen); keepActive = v(.keepActive, d.keepActive)
        preventSleep = v(.preventSleep, d.preventSleep); restoreScreen = v(.restoreScreen, d.restoreScreen)
        restorePowerSettings = v(.restorePowerSettings, d.restorePowerSettings)
    }
}

public struct AudioConfig: Codable, Equatable {
    public enum Source: String, Codable, CaseIterable, Identifiable {
        /// Apps shown in DeX play on the Mac, apps on the phone screen play on the phone.
        case dex, output, playback, off
        public var id: String { rawValue }
    }
    public var source: Source = .dex
    public var alsoOnPhone = false
    public var bufferMs = 40
    public var volume = 1.0
    public init() {}
}

public struct InputConfig: Codable, Equatable {
    public var mouse: MouseMode = .absolute
    public var keyboard: KeyboardMode = .uhid
    public var commandAsControl = true
    public var naturalScroll = true
    public var scrollSpeed = 1.0
    public var pinch: PinchMode = .ctrlScroll
    public var clipboardSync = true
    public init() {}
}

public struct ConnectionConfig: Codable, Equatable {
    public var autoReconnect = true
    public var maxReconnectAttempts = 8
    public var preferUSB = true
    public init() {}
}

public struct SessionConfig: Codable, Equatable {
    public var profile: PerformanceProfile = .balanced
    public var video = VideoConfig()
    public var display = DisplayConfig()
    public var power = PowerConfig()
    public var audio = AudioConfig()
    public var input = InputConfig()
    public var connection = ConnectionConfig()
    public init() { self = applyingProfile(.balanced) }

    private init(raw: Void) {}

    /// Returns the configuration with the parameters of a performance profile. `custom` leaves everything untouched.
    public func applyingProfile(_ p: PerformanceProfile) -> SessionConfig {
        var c = self
        c.profile = p
        switch p {
        case .ultraLowLatency:
            c.video.codec = .h264; c.video.bitRate = 25_000_000; c.video.adaptiveBitRate = true; c.video.bitRateMode = .cbr
            c.video.maxFPS = 120; c.video.maxStreamSide = 1920; c.video.vsync = false; c.video.tenBit = false
            c.video.filter = .automatic; c.audio.bufferMs = 20; c.video.lowLatencyEncoder = true
        case .balanced:
            c.video.codec = .h265; c.video.bitRate = 40_000_000; c.video.adaptiveBitRate = true; c.video.bitRateMode = .vbr
            c.video.maxFPS = 60; c.video.maxStreamSide = 0; c.video.vsync = false; c.video.tenBit = false
            c.video.filter = .automatic; c.audio.bufferMs = 40; c.video.lowLatencyEncoder = true
        case .retinaQuality:
            c.video.codec = .h265; c.video.bitRate = 80_000_000; c.video.adaptiveBitRate = true; c.video.bitRateMode = .vbr
            c.video.maxFPS = 60; c.video.maxStreamSide = 0; c.video.vsync = false; c.video.tenBit = false
            c.video.filter = .automatic; c.audio.bufferMs = 40; c.video.lowLatencyEncoder = true
            c.display.retinaScaling = true; c.display.resolutionMode = .matchWindow
        case .ultraQuality:
            c.video.codec = .h265; c.video.bitRate = 150_000_000; c.video.adaptiveBitRate = false; c.video.bitRateMode = .vbr
            c.video.maxFPS = 60; c.video.maxStreamSide = 0; c.video.vsync = true; c.video.tenBit = true
            c.video.filter = .lanczos; c.audio.bufferMs = 60; c.video.lowLatencyEncoder = true
            c.display.retinaScaling = true
        case .adaptive:
            c.video.codec = .h265; c.video.bitRate = 60_000_000; c.video.adaptiveBitRate = true; c.video.bitRateMode = .vbr
            c.video.maxFPS = 60; c.video.maxStreamSide = 0; c.video.vsync = false; c.video.tenBit = false
            c.video.filter = .automatic; c.audio.bufferMs = 50; c.video.lowLatencyEncoder = true
        case .custom: break
        }
        return c
    }
}

/// Clamps a configuration to what the connected phone can really do.
public struct CapabilityResolver {
    public struct Resolution: Equatable {
        public var config: SessionConfig
        public var notes: [String]
    }

    public static func resolve(_ config: SessionConfig, device: DeviceInfo, wifi: Bool, thermalStatus: Int? = nil) -> Resolution {
        var c = config
        var notes: [String] = []
        let hw = device.encoders.filter { $0.hardware }
        if !device.encoders.isEmpty {
            if !hw.contains(where: { $0.codec == c.video.codec }) {
                notes.append("\(c.video.codec.title): no hardware encoder on this phone, using \(hw.contains { $0.codec == .h265 } ? "H.265" : "H.264")")
                c.video.codec = hw.contains { $0.codec == .h265 } ? .h265 : .h264
                c.video.encoder = nil
            }
            if let name = c.video.encoder, !device.encoders.contains(where: { $0.name == name && $0.codec == c.video.codec }) {
                c.video.encoder = nil
            }
            let candidates = hw.filter { $0.codec == c.video.codec && (c.video.encoder == nil || $0.name == c.video.encoder) }
            // Constrained variants (e.g. the 512x512 "cq" encoder) must not limit the main one
            if let e = candidates.max(by: { ($0.maxSize ?? 0) < ($1.maxSize ?? 0) }) {
                if let max = e.maxBitRate, c.video.bitRate > max {
                    notes.append("Bit rate limited to \(max / 1_000_000) Mbps by \(e.name)")
                    c.video.bitRate = max
                }
                if c.video.tenBit && !e.supports10Bit { c.video.tenBit = false; notes.append("10-bit is not supported by \(e.name)") }
            }
            if c.video.tenBit && c.video.codec != .h265 { c.video.tenBit = false; notes.append("10-bit needs H.265") }
        }
        if device.sdk > 0 && c.display.mode == .desktop && !device.supportsDesktopDisplay {
            c.display.mode = .virtual
            notes.append("Desktop virtual display needs Android 17; using a standard virtual display")
        }
        if wifi && c.video.adaptiveBitRate && c.video.bitRate > 40_000_000 {
            // Starting point only: the controller raises it again when the link is clean.
            c.video.bitRate = 40_000_000
        }
        if let t = thermalStatus, t >= 3, c.profile == .adaptive {
            c.video.maxFPS = min(c.video.maxFPS, 30)
            c.video.bitRate = min(c.video.bitRate, 20_000_000)
            notes.append("Phone is hot: reduced frame rate and bit rate")
        }
        return Resolution(config: c, notes: notes)
    }
}

/// Builds the command line of the (modified) scrcpy server.
public struct ServerCommand {
    public static let version = "5.0.1"
    public static let remotePrefix = "/data/local/tmp/dx-manager-server"

    public var config: SessionConfig
    public var scid: UInt32
    public var size: PixelSize
    public var dpi: Int
    public var overlayDisplayID: Int?
    public var wifi: Bool
    public var extensions = true
    /// Companion association hosting the display on a virtual device.
    public var vdmAssociation: Int?
    /// Start on the virtual device display.
    public var startIndependent = false

    public init(config: SessionConfig, scid: UInt32, size: PixelSize, dpi: Int, overlayDisplayID: Int? = nil, wifi: Bool) {
        self.config = config; self.scid = scid; self.size = size; self.dpi = dpi; self.overlayDisplayID = overlayDisplayID; self.wifi = wifi
    }

    public var remotePath: String { Self.remotePrefix + "-" + String(format: "%08x", scid) + ".jar" }
    public var socketName: String { "scrcpy_" + String(format: "%08x", scid) }

    public var codecOptions: [String] {
        let v = config.video
        var o = ["bitrate-mode:int=\(v.bitRateMode.androidValue)", "i-frame-interval:int=\(v.keyFrameInterval)",
                 "frame-rate:int=\(v.maxFPS)",
                 // BT.709 limited range is what VideoToolbox and the shader expect for SDR
                 "color-standard:int=1", "color-transfer:int=3", "color-range:int=2"]
        if v.lowLatencyEncoder {
            o.append("vendor.qti-ext-enc-low-latency.enable:int=1")
            o.append("operating-rate:int=\(v.operatingRate > 0 ? v.operatingRate : Self.operatingRate(size: size.even, fps: v.maxFPS))")
        }
        if v.tenBit && v.codec == .h265 { o.append("profile:int=2") }
        return o
    }

    /// Highest rate the block throughput of the hardware encoder allows (3 916 800 blocks/s, at most 480 fps): the encoder clock follows it.
    public static func operatingRate(size: PixelSize, fps: Int) -> Int {
        let blocks = ((size.width + 15) / 16) * ((size.height + 15) / 16)
        return max(fps, min(480, 3_916_800 / max(1, blocks)))
    }

    public var arguments: [String] {
        let v = config.video, d = config.display, p = config.power, a = config.audio
        var r = [Self.version, "scid=" + String(format: "%08x", scid), "log_level=info", "tunnel_forward=true",
                 "send_device_meta=false", "send_dummy_byte=true", "video=true", "control=true",
                 "video_codec=\(v.codec.rawValue)", "video_bit_rate=\(v.bitRate)", "max_fps=\(v.maxFPS)",
                 "video_codec_options=" + codecOptions.joined(separator: ",")]
        if extensions { r.append("dxm_ext=true") }
        if let e = v.encoder { r.append("video_encoder=\(e)") }
        if v.maxStreamSide > 0 && !(d.resolutionMode == .matchWindow && d.mode != .overlay) { r.append("max_size=\(v.maxStreamSide)") }
        if let id = overlayDisplayID {
            r.append("display_id=\(id)")
        } else {
            let s = size.even
            r.append("new_display=\(s.width)x\(s.height)/\(dpi)")
            r.append("dxm_desktop_mode=\(d.mode == .desktop)")
            if let a = vdmAssociation { r.append("dxm_vdm_association=\(a)"); if startIndependent { r.append("dxm_start_vdm=true") }; if config.power.autoSwitch { r.append("dxm_auto_switch=true") } }
            if p.keepRunningWhenLocked { r.append("dxm_always_unlocked=true") }
            r.append("dxm_refresh_rate=\(v.maxFPS)")
            if d.resolutionMode == .matchWindow { r.append("flex_display=true") }
            if d.keepAppsOnClose { r.append("vd_destroy_content=false") }
        }
        if a.source == .off {
            r.append("audio=false")
        } else {
            r.append("audio_codec=raw")
            if a.source == .dex { r.append("audio_source=playback"); r.append("dxm_audio_follow_dex=true") } else { r.append("audio_source=\(a.source.rawValue)") }
            if a.source == .playback && a.alsoOnPhone { r.append("audio_dup=true") }
        }
        // With automatic switching the phone must be able to fall asleep: keep_active would keep it awake for ever
        // The screen guard needs an awake phone: keep_active is implied
        let screenGuard = (p.turnScreenOff || p.powerButtonKeepsDeX) && vdmAssociation == nil && overlayDisplayID == nil
        if (p.keepActive || screenGuard) && !(p.autoSwitch && vdmAssociation != nil) { r.append("keep_active=true") }
        if screenGuard {
            r.append("dxm_screen_guard=true")
            // Manual: the panel goes off only with the power button, never at connect nor when the phone is idle
            if !p.turnScreenOff { r.append("dxm_screen_guard_hidden=false"); r.append("dxm_screen_guard_idle=false") }
        }
        // stay_on_while_plugged_in only has an effect while charging
        // `keep_active` already keeps the phone awake; `stay_on_while_plugged_in` (a global setting) is only changed if explicitly asked
        if p.preventSleep && !p.keepActive && !wifi { r.append("stay_awake=true") }
        // Never wake a locked phone by ourselves
        r.append("power_on=false")
        if !config.input.clipboardSync { r.append("clipboard_autosync=false") }
        if !(p.restorePowerSettings || p.restoreScreen) { r.append("cleanup=false") }
        return r
    }

    public var shellCommand: String {
        "CLASSPATH=\(remotePath) app_process / com.genymobile.scrcpy.Server " + arguments.map(Self.quote).joined(separator: " ")
    }

    static func quote(_ s: String) -> String {
        s.allSatisfy { $0.isLetter || $0.isNumber || "._-=/:,@%+".contains($0) } ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Parses `[server] INFO: New display: 1920x1080/160 (id=36)`.
    public static func parseNewDisplay(_ line: String) -> (size: PixelSize, dpi: Int, id: Int)? {
        guard let r = line.range(of: #"New display: (\d+)x(\d+)/(\d+) \(id=(\d+)\)"#, options: .regularExpression) else { return nil }
        let n = line[r].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return n.count == 4 ? (PixelSize(n[0], n[1]), n[2], n[3]) : nil
    }
}

public enum DisplayMath {
    /// Android density for a window: the base density scaled by the Retina factor.
    /// Interface scales offered for DeX (base density 160 = 100 %).
    public static let interfaceScales = [100, 125, 150, 200]
    public static func baseDPI(scale: Int) -> Int { 160 * scale / 100 }
    public static func scale(baseDPI: Int) -> Int { Int((Double(baseDPI) * 100 / 160).rounded()) }
    public static func dpi(base: Int, backingScale: Double, retina: Bool) -> Int {
        max(72, min(640, Int((Double(base) * (retina ? backingScale : 1)).rounded())))
    }

    /// Size of the Android display for a window whose backing store is `backing` pixels.
    public static func displaySize(backing: PixelSize, retina: Bool, scale: Double, maxSide: Int, shellScale: Int = 100) -> PixelSize {
        var s = backing
        // Pixels per Mac point: the backing scale (Retina 1:1), divided by the DeX shell scale, never below 1
        let r = retina ? max(1, scale * 100 / Double(max(100, shellScale))) : 1
        if scale > r { s = PixelSize(Int(Double(s.width) * r / scale), Int(Double(s.height) * r / scale)) }
        s = PixelSize(max(640, s.width), max(360, s.height))
        return maxSide > 0 ? s.fitting(maxSide: maxSide) : s.even
    }

    /// Destination rectangle preserving the aspect ratio: (x, y, w, h) in view pixels.
    public static func aspectFit(video: PixelSize, view: PixelSize) -> (x: Double, y: Double, w: Double, h: Double) {
        guard video.width > 0, video.height > 0, view.width > 0, view.height > 0 else { return (0, 0, 0, 0) }
        // Within a few pixels of an exact match: draw 1:1, never resample
        if abs(video.width - view.width) <= 2 && abs(video.height - view.height) <= 2 {
            return (0, 0, Double(video.width), Double(video.height))
        }
        let s = min(Double(view.width) / Double(video.width), Double(view.height) / Double(video.height))
        let w = (Double(video.width) * s).rounded(), h = (Double(video.height) * s).rounded()
        return (((Double(view.width) - w) / 2).rounded(), ((Double(view.height) - h) / 2).rounded(), w, h)
    }

    /// View pixel → video pixel, or nil outside of the image.
    public static func mapToVideo(x: Double, y: Double, video: PixelSize, view: PixelSize, clamp: Bool = false) -> (x: Int, y: Int)? {
        let r = aspectFit(video: video, view: view)
        guard r.w > 0, r.h > 0 else { return nil }
        var vx = (x - r.x) * Double(video.width) / r.w, vy = (y - r.y) * Double(video.height) / r.h
        if clamp {
            vx = min(max(vx, 0), Double(video.width - 1)); vy = min(max(vy, 0), Double(video.height - 1))
        } else if vx < 0 || vy < 0 || vx >= Double(video.width) || vy >= Double(video.height) { return nil }
        return (Int(vx), Int(vy))
    }
}
