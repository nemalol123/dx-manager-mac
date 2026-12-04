import XCTest
import CoreMedia
import CoreVideo
@testable import DXCore
@testable import DXEngine

// MARK: Device manager
final class DeviceTests: XCTestCase {
    func testDeviceList() {
        let l = ADBDevice.parse("R5CY0000000            device usb:0-1 product:pa3qxxx model:SM_S938B device:pa3q transport_id:1\n192.168.1.5:41234 device model:SM_S938B\nadb-R5-x._adb-tls-connect._tcp offline\nX unauthorized usb:1\n")
        XCTAssertEqual(l.map(\.transport), [.usb, .wifi, .wifi, .usb])
        XCTAssertEqual(l[0].model, "SM-S938B")
        XCTAssertEqual(l.map(\.isReady), [true, true, false, false])
        XCTAssertTrue(ADBDevice.parse("").isEmpty)
    }
    func testOneUI() { XCTAssertEqual(DeviceInfo.oneUIVersion("90000"), "9.0"); XCTAssertEqual(DeviceInfo.oneUIVersion("80500"), "8.5"); XCTAssertEqual(DeviceInfo.oneUIVersion(""), "") }
    func testLoadProperties() throws {
        let a = FakeADB()
        a.responses = [("getprop", ShellResult(exitCode: 0, stdout: "SER\nSM-S938B\n\nGalaxy S25 Ultra\n17\n37\n90000\n", stderr: ""))]
        let d = try DeviceInfo.load(a, serial: "x", encoders: false)
        XCTAssertEqual(d.displayName, "Galaxy S25 Ultra"); XCTAssertEqual(d.hardwareSerial, "SER"); XCTAssertEqual(d.oneUI, "9.0"); XCTAssertTrue(d.supportsDesktopDisplay)
    }
    func testEncoders() {
        let dump = """
        Media type 'video/hevc':
          Encoder "c2.qti.hevc.encoder" supports
            attributes: 0xb: [
              encoder: 1,
              hw-accelerated: 1 ]
            profile/levels: [
                  1/33554432 (Main/High 6.2),
                  2/33554432 (Main10/High 6.2) ]
            details: AMessage(what = 0x00000000) = {
                string bitrate-range = "1-160000000"
                string performance-point-1920x1080-range = "240-240"
                string performance-point-3840x2160-range = "120-120"
                string size-range = "96x96-8192x8192"
        Media type 'video/av01':
          Encoder "c2.android.av1.encoder" supports
              hw-accelerated: 0 ]
        """
        let e = EncoderInfo.parse(dump)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].maxBitRate, 160_000_000); XCTAssertEqual(e[0].maxSize, 8192); XCTAssertTrue(e[0].hardware); XCTAssertTrue(e[0].supports10Bit)
        XCTAssertEqual(e[0].maxFPS(width: 3024, height: 1890), 120); XCTAssertEqual(e[0].maxFPS(width: 1600, height: 900), 240); XCTAssertNil(e[0].maxFPS(width: 7680, height: 4320))
        XCTAssertFalse(e[1].hardware)
    }
    func testPhoneStatus() {
        let s = PhoneStatus.parse("  mWakefulness=Dozing\n User \"x\" (id=0): trustState=UNTRUSTED, deviceLocked=1, x=0\n  USB powered: true\n  AC powered: false\n  level: 96\n  temperature: 347\nThermal Status: 2\n")
        XCTAssertEqual(s.wakefulness, .dozing); XCTAssertEqual(s.locked, true); XCTAssertEqual(s.batteryLevel, 96); XCTAssertEqual(s.batteryTemperature, 34.7); XCTAssertEqual(s.thermalStatus, 2); XCTAssertEqual(s.plugged, true)
        XCTAssertNil(PhoneStatus.parse("garbage").locked)
    }
    func testMDNS() { XCTAssertEqual(MDNSService.parse("adb-R5-abc\t_adb-tls-connect._tcp\t192.168.1.7:37001\nbad line").map(\.endpoint), ["192.168.1.7:37001"]) }
}

// MARK: ADB protocol and commands
final class CommandTests: XCTestCase {
    func testFraming() { XCTAssertEqual(String(decoding: ADBClient.encode("host:version"), as: UTF8.self), "000chost:version") }
    private func cmd(_ f: (inout SessionConfig) -> Void = { _ in }, wifi: Bool = false, overlay: Int? = nil) -> ServerCommand {
        var c = SessionConfig(); f(&c)
        return ServerCommand(config: c, scid: 0x1234, size: PixelSize(1921, 1081), dpi: 160, overlayDisplayID: overlay, wifi: wifi)
    }
    func testDesktop() {
        let a = cmd().arguments
        XCTAssertEqual(a.first, "5.0.1")
        for x in ["scid=00001234", "new_display=1920x1080/160", "dxm_desktop_mode=true", "flex_display=true", "dxm_ext=true", "keep_active=true", "power_on=false", "vd_destroy_content=false"] { XCTAssertTrue(a.contains(x), x) }
        XCTAssertFalse(a.contains { $0.contains("always_unlocked") }, "the keyguard is respected unless the owner opts in")
        XCTAssertTrue(cmd { $0.power.keepRunningWhenLocked = true }.arguments.contains("dxm_always_unlocked=true"))
    }
    func testOverlay() {
        let a = cmd({ $0.display.mode = .overlay }, overlay: 7).arguments
        XCTAssertTrue(a.contains("display_id=7")); XCTAssertFalse(a.contains { $0.hasPrefix("new_display") })
        XCTAssertEqual(OverlayDisplayController.value(size: PixelSize(1600, 900), dpi: 150), "1600x900/150,hdmi")
    }
    func testVirtualDeviceArgument() {
        var c = cmd(); c.vdmAssociation = 6
        XCTAssertTrue(c.arguments.contains("dxm_vdm_association=6")); XCTAssertFalse(cmd().arguments.contains { $0.contains("vdm") })
        XCTAssertFalse(c.arguments.contains("dxm_start_vdm=true")); c.startIndependent = true; XCTAssertTrue(c.arguments.contains("dxm_start_vdm=true"))
        var a = cmd { $0.power.autoSwitch = true }; a.vdmAssociation = 6
        XCTAssertFalse(a.arguments.contains("keep_active=true"), "the phone must be able to fall asleep"); XCTAssertTrue(a.arguments.contains("dxm_auto_switch=true"))
        XCTAssertEqual([UInt8](ControlMessage.switchHost(independent: true).encode()), [105, 1]); XCTAssertEqual([UInt8](ControlMessage.releasePreviousDisplay.encode()), [106])
    }
    func testScreenGuard() {
        let a = cmd().arguments
        XCTAssertTrue(a.contains("dxm_screen_guard=true"), "the power button never stops DeX")
        XCTAssertTrue(a.contains("dxm_screen_guard_hidden=false") && a.contains("dxm_screen_guard_idle=false"), "by default the owner switches the phone screen off himself")
        let auto = cmd { $0.power.turnScreenOff = true }.arguments
        XCTAssertTrue(auto.contains("dxm_screen_guard=true")); XCTAssertFalse(auto.contains("dxm_screen_guard_hidden=false")); XCTAssertFalse(auto.contains("dxm_screen_guard_idle=false"))
        XCTAssertTrue(cmd { $0.power.keepActive = false }.arguments.contains("keep_active=true"), "the guard needs an awake phone")
        XCTAssertFalse(cmd { $0.power.turnScreenOff = false; $0.power.powerButtonKeepsDeX = false }.arguments.contains("dxm_screen_guard=true"))
        XCTAssertFalse(cmd({ $0.display.mode = .overlay }, overlay: 3).arguments.contains("dxm_screen_guard=true"))
    }
    func testStayOnSettingIsNotTouchedByDefault() {
        XCTAssertFalse(cmd().arguments.contains("stay_awake=true"), "keep_active is enough, no global setting changed")
        XCTAssertTrue(cmd { $0.power.keepActive = false; $0.power.turnScreenOff = false; $0.power.powerButtonKeepsDeX = false }.arguments.contains("stay_awake=true"))
        XCTAssertFalse(cmd({ $0.power.keepActive = false; $0.power.turnScreenOff = false; $0.power.powerButtonKeepsDeX = false }, wifi: true).arguments.contains("stay_awake=true"))
        XCTAssertFalse(cmd().arguments.contains("dxm_own_power_group=true"))
    }
    func testPowerOptions() {
        let a = cmd { $0.power.keepActive = false; $0.power.turnScreenOff = false; $0.power.powerButtonKeepsDeX = false; $0.power.preventSleep = false; $0.power.restoreScreen = false; $0.power.restorePowerSettings = false }.arguments
        XCTAssertFalse(a.contains("keep_active=true")); XCTAssertFalse(a.contains("stay_awake=true")); XCTAssertTrue(a.contains("cleanup=false"))
    }
    func testCodecOptions() {
        let o = cmd { $0.video.tenBit = true; $0.video.codec = .h265; $0.video.bitRateMode = .cbr; $0.video.maxFPS = 60 }.codecOptions
        for x in ["bitrate-mode:int=2", "profile:int=2", "vendor.qti-ext-enc-low-latency.enable:int=1", "color-standard:int=1", "color-range:int=2", "operating-rate:int=480"] { XCTAssertTrue(o.contains(x), x) }
        XCTAssertFalse(cmd { $0.video.lowLatencyEncoder = false }.codecOptions.contains { $0.contains("vendor") })
    }
    func testOperatingRate() {
        XCTAssertEqual(ServerCommand.operatingRate(size: PixelSize(1920, 1080), fps: 60), 480)
        XCTAssertEqual(ServerCommand.operatingRate(size: PixelSize(3840, 2160), fps: 60), 120)
        XCTAssertEqual(ServerCommand.operatingRate(size: PixelSize(7680, 4320), fps: 60), 60)
    }
    func testAudioFollowsTheApp() {
        let a = cmd().arguments
        XCTAssertTrue(a.contains("audio_source=playback")); XCTAssertTrue(a.contains("dxm_audio_follow_dex=true")); XCTAssertFalse(a.contains("audio_dup=true"))
        XCTAssertTrue(cmd { $0.audio.source = .output }.arguments.contains("audio_source=output"))
    }
    func testAudio() {
        XCTAssertTrue(cmd { $0.audio.source = .off }.arguments.contains("audio=false"))
        XCTAssertTrue(cmd { $0.audio.source = .playback; $0.audio.alsoOnPhone = true }.arguments.contains("audio_dup=true"))
    }
    func testStreamSizeIsIndependent() {
        XCTAssertTrue(cmd { $0.display.resolutionMode = .fixed; $0.video.maxStreamSide = 1280 }.arguments.contains("max_size=1280"))
        XCTAssertFalse(cmd { $0.display.resolutionMode = .matchWindow; $0.video.maxStreamSide = 1280 }.arguments.contains("max_size=1280"))
    }
    func testQuoting() { XCTAssertEqual(ServerCommand.quote("a b'c;rm"), "'a b'\\''c;rm'"); XCTAssertEqual(ServerCommand.quote("x=1,y/2"), "x=1,y/2") }
    func testNewDisplayLine() {
        let d = ServerCommand.parseNewDisplay("[server] INFO: New display: 1920x1080/160 (id=36)")
        XCTAssertEqual(d?.id, 36); XCTAssertEqual(d?.size, PixelSize(1920, 1080)); XCTAssertNil(ServerCommand.parseNewDisplay("nope"))
    }
    func testLaunchCommands() {
        XCTAssertEqual(AppLauncher.command(component: "a.b/.C", display: 3, profile: .fullscreen), "am start --display 3 --windowingMode 1 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n a.b/.C")
        XCTAssertFalse(AppLauncher.command(component: "a.b/.C", display: 3, profile: .standard).contains("windowingMode"))
        XCTAssertTrue(AppLauncher.command(component: "a.b/.C$(reboot)", display: 3, profile: .desktop).contains("'a.b/.C$(reboot)'"))
        let b = AppLauncher.bounds(profile: .phone, display: PixelSize(1920, 1080), dpi: 160)!
        XCTAssertGreaterThanOrEqual(b.t, 0); XCTAssertLessThanOrEqual(b.b, 1080); XCTAssertGreaterThan(b.b - b.t, b.r - b.l)
        XCTAssertNil(AppLauncher.bounds(profile: .standard, display: PixelSize(10, 10), dpi: 160))
    }
    func testLaunchers() { XCTAssertEqual(AppEntry.parseLaunchers("3 activities found:\n  Activity #0:\n    priority=0 x\n    com.a/.M\n").map(\.package), ["com.a"]) }
    // Excerpt captured on an S25 Ultra, One UI 9
    let dump = """
    Display #0 (activities from top to bottom):
      * Task{aaa #11 type=standard I=android/com.android.internal.app.ResolverActivity U=0 visible=true mode=fullscreen sz=1}
            Intent { act=android.intent.action.MAIN cat=[android.intent.category.SECONDARY_HOME] }
    Display #40 (activities from top to bottom):
      * Task{2d6cf5b #8426 name=Desk type=undefined U=0 visible=true visibleRequested=true mode=freeform translucent=true sz=2}
        * Task{cc21693 #8423 type=standard A=1000:com.android.settings.root U=0 rootTaskId=8426 visible=true visibleRequested=true mode=freeform translucent=false sz=2}
          mBounds=Rect(694, 206 - 2329, 1434)
            mBounds=Rect(1348, 206 - 2329, 1434)
        * Task{bb #8430 type=standard A=1:com.y U=0 rootTaskId=8426 visible=true visibleRequested=true mode=freeform sz=1}
          mBounds=Rect(-30, 5 - 400, 300)
      * Task{eb26708 #8428 type=standard I=android/com.android.internal.app.ResolverActivity U=0 visible=true visibleRequested=true mode=fullscreen translucent=true sz=1}
            Intent { act=android.intent.action.MAIN cat=[android.intent.category.SECONDARY_HOME] cmp=android/com.android.internal.app.ResolverActivity }
      * Task{43533cd #8424 type=home U=0 visible=true visibleRequested=true mode=fullscreen translucent=false sz=1}
            Intent { act=android.intent.action.MAIN cat=[android.intent.category.SECONDARY_HOME] }
    """
    func testTasks() {
        let t = AndroidTask.parse(dump, display: 40)
        XCTAssertEqual(t.map(\.id), [8426, 8423, 8430, 8428, 8424])
        XCTAssertEqual(t.filter(\.isHomeChooser).map(\.id), [8428], "never another task, never another display")
        XCTAssertEqual(t[1].bounds, TaskRect(694, 206, 2329, 1434)); XCTAssertEqual(t[2].bounds, TaskRect(-30, 5, 400, 300))
        XCTAssertEqual(t.filter(\.isAppWindow).map(\.id), [8423, 8430]); XCTAssertTrue(AndroidTask.parse(dump, display: 4).isEmpty); XCTAssertEqual(t.filter(\.isDesk).map(\.id), [8426]); XCTAssertEqual(t[1].rootID, 8426); XCTAssertNil(t[0].rootID); XCTAssertEqual(t.filter(\.isApp).map(\.id), [8423, 8430])
        XCTAssertEqual(DisplayList.windowManager(dump), [0, 40])
    }
    func testWindowsStayOnScreen() {
        let d = PixelSize(1920, 1080)
        XCTAssertEqual(WindowFit.fix(TaskRect(694, 206, 2329, 1434), display: d, bottomInset: 48), TaskRect(285, 0, 1920, 1032))
        XCTAssertEqual(WindowFit.fix(TaskRect(-30, 5, 400, 300), display: d, bottomInset: 48), TaskRect(0, 5, 430, 300))
        XCTAssertNil(WindowFit.fix(TaskRect(10, 10, 800, 600), display: d, bottomInset: 48)); XCTAssertNil(WindowFit.fix(TaskRect(0, 0, 1920, 1080), display: d, bottomInset: 48), "maximized windows are left alone")
        XCTAssertEqual(WindowFit.fix(TaskRect(0, 0, 5000, 5000), display: d, bottomInset: 48), TaskRect(0, 0, 1920, 1032))
    }
}

// MARK: Display configuration
final class DisplayTests: XCTestCase {
    func testDPI() { XCTAssertEqual(DisplayMath.dpi(base: 160, backingScale: 2, retina: true), 320); XCTAssertEqual(DisplayMath.dpi(base: 160, backingScale: 2, retina: false), 160); XCTAssertEqual(DisplayMath.dpi(base: 160, backingScale: 2, retina: true), 320) }
    func testSize() {
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3024, 1891), retina: true, scale: 2, maxSide: 0), PixelSize(3024, 1890))
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3024, 1890), retina: false, scale: 2, maxSide: 0), PixelSize(1512, 944))
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3840, 2160), retina: true, scale: 2, maxSide: 1920), PixelSize(1920, 1080))
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(10, 10), retina: true, scale: 2, maxSide: 0), PixelSize(640, 360))
    }
    func testFit() {
        let r = DisplayMath.aspectFit(video: PixelSize(1920, 1080), view: PixelSize(1920, 1200)); XCTAssertEqual(r.y, 60); XCTAssertEqual(r.w, 1920)
        let one = DisplayMath.aspectFit(video: PixelSize(3024, 1890), view: PixelSize(3024, 1891)); XCTAssertEqual(one.h, 1890, "1:1, never resampled"); XCTAssertEqual(one.x, 0)
    }
    func testMapping() {
        let v = PixelSize(1920, 1080), w = PixelSize(960, 600)
        XCTAssertEqual(DisplayMath.mapToVideo(x: 480, y: 300, video: v, view: w)?.x, 960)
        XCTAssertNil(DisplayMath.mapToVideo(x: 10, y: 5, video: v, view: w), "letterbox")
        XCTAssertEqual(DisplayMath.mapToVideo(x: 10, y: -50, video: v, view: w, clamp: true)?.y, 0)
    }
    func testDumpsys() {
        let d = AndroidDisplay.parse("mBase=DisplayInfo{\"Встроенный экран\", displayId 0, FLAG_SECURE, real 1440 x 3120, type INTERNAL, state ON}\n x DisplayInfo{\"Наложение № 1\", displayId 41, FLAG_TRUSTED, FLAG_ALLOWS_CONTENT_MODE_SWITCH, real 1600 x 900, type OVERLAY, state ON}\n")
        XCTAssertEqual(d.map(\.id), [0, 41]); XCTAssertEqual(d[1].type, "OVERLAY"); XCTAssertEqual(d[1].size, PixelSize(1600, 900)); XCTAssertTrue(d[1].flags.contains("FLAG_ALLOWS_CONTENT_MODE_SWITCH"))
    }
    func testCapabilities() {
        var c = SessionConfig(); c.video.codec = .av1
        XCTAssertEqual(CapabilityResolver.resolve(c, device: s25(), wifi: false).config.video.codec, .h265, "AV1 is software-only on this phone")
        c.video.codec = .h265; c.video.bitRate = 200_000_000; c.video.adaptiveBitRate = false
        let r = CapabilityResolver.resolve(c, device: s25(), wifi: false)
        XCTAssertEqual(r.config.video.bitRate, 160_000_000); XCTAssertFalse(r.notes.isEmpty)
        c.video.codec = .h264; c.video.tenBit = true
        XCTAssertFalse(CapabilityResolver.resolve(c, device: s25(), wifi: false).config.video.tenBit)
        var old = s25(); old.sdk = 36
        XCTAssertEqual(CapabilityResolver.resolve(SessionConfig(), device: old, wifi: false).config.display.mode, .virtual)
        let hot = CapabilityResolver.resolve(SessionConfig().applyingProfile(.adaptive), device: s25(), wifi: false, thermalStatus: 3).config
        XCTAssertEqual(hot.video.maxFPS, 30)
        var w = SessionConfig().applyingProfile(.retinaQuality); w.video.adaptiveBitRate = true
        XCTAssertEqual(CapabilityResolver.resolve(w, device: s25(), wifi: true).config.video.bitRate, 40_000_000)
    }
    func testProfilesAreSupported() {
        for p in PerformanceProfile.allCases where p != .custom {
            let c = SessionConfig().applyingProfile(p)
            XCTAssertEqual(CapabilityResolver.resolve(c, device: s25(), wifi: false).config.video.codec, c.video.codec, p.rawValue)
            XCTAssertNotEqual(c.video.codec, .av1)
        }
    }
    func testColorMatrix() {
        // Limited range BT.709: black and white land exactly on 0 and 1, neutral stays neutral
        func rgb(_ c: (m: [[Double]], offset: [Double]), _ v: [Double]) -> [Double] {
            c.m.map { (row: [Double]) -> Double in
                var r = 0.0
                for i in 0..<3 { r += row[i] * (v[i] - c.offset[i]) }
                return r
            }
        }
        let e8: [Double] = [16.0 / 255, 235.0 / 255, 128.0 / 255]
        let e10: [Double] = [64.0 * 64 / 65535, 940.0 * 64 / 65535, 512.0 * 64 / 65535]
        for (bits, e) in [(8, e8), (10, e10)] {
            let c = ColorConversion.matrix(.init(kr: 0.2126, kb: 0.0722, fullRange: false, bits: bits))
            for v in rgb(c, [e[0], e[2], e[2]]) { XCTAssertEqual(v, 0, accuracy: 1e-6) }
            for v in rgb(c, [e[1], e[2], e[2]]) { XCTAssertEqual(v, 1, accuracy: 1e-6) }
        }
        // Pure red in 8-bit BT.709 limited is (63, 102, 240)
        let red = rgb(ColorConversion.matrix(.init(kr: 0.2126, kb: 0.0722, fullRange: false, bits: 8)), [63.0 / 255, 102.0 / 255, 240.0 / 255])
        XCTAssertEqual(red[0], 1, accuracy: 0.01); XCTAssertEqual(red[1], 0, accuracy: 0.01); XCTAssertEqual(red[2], 0, accuracy: 0.01)
    }
    func testScalingFilterSelection() {
        XCTAssertEqual(VideoRenderer.resolve(.lanczos, video: PixelSize(100, 50), w: 100, h: 50), 0, "1:1 is never filtered")
        XCTAssertEqual(VideoRenderer.resolve(.automatic, video: PixelSize(100, 50), w: 50, h: 25), 3); XCTAssertEqual(VideoRenderer.resolve(.automatic, video: PixelSize(100, 50), w: 150, h: 75), 2)
    }
}

// MARK: Input mapping
final class InputTests: XCTestCase {
    let p = VideoPoint(x: 100, y: 200, size: PixelSize(1920, 1080))
    func testWireFormat() {
        XCTAssertEqual([UInt8](ControlMessage.key(down: true, code: 66, repeat: 0, meta: 0x41).encode()), [0, 0, 0, 0, 0, 66, 0, 0, 0, 0, 0, 0, 0, 0x41])
        let t = ControlMessage.touch(.down, pointer: ControlMessage.pointerMouse, p, pressure: 1, actionButton: 1, buttons: 1).encode()
        XCTAssertEqual(t.count, 32); XCTAssertEqual([UInt8](t[2..<10]), [UInt8](repeating: 0xFF, count: 8)); XCTAssertEqual([UInt8](t[22..<24]), [0xFF, 0xFF])
        XCTAssertEqual(ControlMessage.scroll(p, h: 0, v: 1, buttons: 0).encode().count, 21)
        XCTAssertEqual(ControlMessage.mouse(.move, p, actionButton: [], buttons: .primary).encode().count, 26)
        XCTAssertEqual(ControlMessage.wheel(p, h: 0, v: 1, buttons: [], meta: 0).encode().count, 25)
        let tp = ControlMessage.touchpadScroll(.move, p, dx: -1.5, dy: 12.25).encode()
        XCTAssertEqual(tp.count, 22)
        XCTAssertEqual(Array(tp.prefix(2)), [107, 2])
        XCTAssertEqual(Array(tp.suffix(8)), [0xFF, 0xFF, 0xFA, 0x24, 0, 0, 0x2F, 0xDA])
        XCTAssertEqual([UInt8](ControlMessage.resizeDisplay(PixelSize(1920, 1080)).encode()), [21, 7, 128, 4, 56])
        XCTAssertEqual([UInt8](ControlMessage.setBitRate(0x01020304).encode()), [100, 1, 2, 3, 4])
        XCTAssertEqual([UInt8](ControlMessage.uhidInput(id: 1, data: [9, 8]).encode()), [13, 0, 1, 0, 2, 9, 8])
        XCTAssertEqual([UInt8](ControlMessage.displayPower(false).encode()), [10, 0])
    }
    func testUTF8Truncation() { let d = ControlMessage.text(String(repeating: "я", count: 200)).encode(); XCTAssertEqual(d.count, 305); XCTAssertNotNil(String(data: d.dropFirst(5), encoding: .utf8)) }
    func testScrollClamp() { XCTAssertEqual(ControlMessage.i16fp(5), 32767); XCTAssertEqual(ControlMessage.i16fp(-5), -32768) }
    func testDeviceMessages() throws {
        var d = Data([100]); d.appendBE(Int64(5)); d.appendBE(Int64(9)); d.append(0); d.appendBE(UInt32(2)); d.append(contentsOf: "hi".utf8)
        var o = 0
        func read(_ n: Int) throws -> Data { guard o + n <= d.count else { throw DXError.connectionClosed }; defer { o += n }; return d.subdata(in: o..<o + n) }
        XCTAssertEqual(try DeviceMessage.read(read), .pong(client: 5, device: 9)); XCTAssertEqual(try DeviceMessage.read(read), .clipboard("hi")); XCTAssertThrowsError(try DeviceMessage.read(read))
    }
    func testPacketHeader() {
        var s = Data(); s.appendBE(UInt32(0x8000_0001)); s.appendBE(UInt32(1920)); s.appendBE(UInt32(1080))
        XCTAssertEqual(PacketHeader.parse(s), .session(PixelSize(1920, 1080), clientResize: true))
        var k = Data(); k.appendBE(UInt64(1) << 61 | 777); k.appendBE(UInt32(42))
        XCTAssertEqual(PacketHeader.parse(k), .packet(size: 42, pts: 777, config: false, key: true))
    }
    func testQueueCoalescesMotionOnly() {
        let q = ControlQueue()
        func m(_ x: Int, _ a: MotionAction) -> ControlMessage { .mouse(a, VideoPoint(x: x, y: 0, size: p.size), actionButton: [], buttons: []) }
        q.push(m(1, .hoverMove)); q.push(m(2, .hoverMove)); q.push(m(3, .down)); q.push(m(4, .move)); q.push(m(5, .move)); q.push(m(6, .up))
        XCTAssertEqual(q.coalesced, 2)
        var r: [ControlMessage] = []; while let x = q.tryPop() { r.append(x) }
        XCTAssertEqual(r, [m(2, .hoverMove), m(3, .down), m(5, .move), m(6, .up)], "presses and releases are never lost or reordered")
    }
    func testInputPriority() {
        let q = ControlQueue()
        q.push(.setClipboard(sequence: 0, paste: false, text: "x")); q.push(.setBitRate(1)); q.push(.key(down: true, code: 1, repeat: 0, meta: 0))
        guard case .key = q.tryPop() else { return XCTFail("input first") }
    }
    func testClosedQueue() { let q = ControlQueue(); q.close(); XCTAssertNil(q.pop()); q.push(.resetVideo); XCTAssertEqual(q.depth, 0) }
    func testKeyMap() {
        XCTAssertEqual(KeyMap.hid(0x00), 0x04); XCTAssertEqual(KeyMap.hid(0x06), 0x1D); XCTAssertEqual(KeyMap.hid(0x1D), 0x27); XCTAssertEqual(KeyMap.hid(0x24), 0x28)
        XCTAssertEqual(KeyMap.android(0x00), 29); XCTAssertEqual(KeyMap.android(0x06), 54); XCTAssertEqual(KeyMap.android(0x7E), 19)
        XCTAssertEqual(KeyMap.count, 93, "26 letters, 10 digits, 5 editing, 11 symbols, Caps+ISO, F1–F12, 6 navigation, 4 arrows, 17 keypad")
    }
    func testCommandAsControl() {
        XCTAssertEqual(KeyMap.remap([.leftGui, .leftShift], commandAsControl: true), [.leftControl, .leftShift])
        XCTAssertEqual(KeyMap.remap([.leftControl], commandAsControl: true), [.leftGui]); XCTAssertEqual(KeyMap.remap([.leftGui], commandAsControl: false), [.leftGui])
        XCTAssertEqual(KeyModifiers.leftControl.androidMeta, 0x3000)
    }
    func testKeyboardReport() {
        var k = HIDKeyboard(); k.set(.leftControl); k.press(4); k.press(4); k.press(5)
        XCTAssertEqual(k.report, [1, 0, 4, 5, 0, 0, 0, 0]); k.release(4); XCTAssertEqual(k.report, [1, 0, 5, 0, 0, 0, 0, 0])
        for i in 10..<17 { k.press(UInt8(i)) }; XCTAssertEqual(Array(k.report[2...]), [UInt8](repeating: 1, count: 6)); k.releaseAll(); XCTAssertEqual(k.report, [UInt8](repeating: 0, count: 8))
    }
    func testMouseReportsLoseNothing() {
        let r = HIDMouse.reports(buttons: 1, dx: 300, dy: -200)
        XCTAssertEqual(r.reduce(0) { $0 + Int(Int8(bitPattern: $1[1])) }, 300); XCTAssertEqual(r.reduce(0) { $0 + Int(Int8(bitPattern: $1[2])) }, -200); XCTAssertEqual(HIDMouse.reports(buttons: 0, dx: 0, dy: 0).count, 1)
    }
    func testScroll() {
        let a = ScrollAccumulator(); let u = a.units(dx: 0, dy: 6, precise: true, natural: true); XCTAssertEqual(u.v, 0.1, accuracy: 1e-6)
        XCTAssertEqual(a.units(dx: 0, dy: 6, precise: true, natural: false).v, -0.1, accuracy: 1e-6); XCTAssertEqual(a.units(dx: 0, dy: 1, precise: false, natural: true).v, 1); XCTAssertEqual(a.units(dx: 0, dy: 99999, precise: true, natural: true).v, 16)
    }
}

// MARK: State restoration and power management
final class StateTests: XCTestCase {
    func testRestoreOriginal() throws {
        let a = FakeADB(), j = StateJournal(url: temp("j.json")), m = DeviceStateManager(adb: a, journal: j)
        a.settings["system/screen_off_timeout"] = "120000"
        try m.set(device: "D", serial: "s", namespace: "system", key: "screen_off_timeout", value: "600000")
        try m.set(device: "D", serial: "s", namespace: "global", key: "overlay_display_devices", value: "1600x900/150")
        XCTAssertEqual(j.pending("D").count, 2)
        XCTAssertEqual(m.restore(device: "D", serial: "s").restored.count, 2)
        XCTAssertEqual(a.settings["system/screen_off_timeout"], "120000"); XCTAssertNil(a.settings["global/overlay_display_devices"], "a missing setting is deleted again"); XCTAssertTrue(j.pending("D").isEmpty)
    }
    func testJournalSurvivesCrash() throws {
        let a = FakeADB(), url = temp("j.json")
        try DeviceStateManager(adb: a, journal: StateJournal(url: url)).set(device: "D", serial: "s", namespace: "global", key: "k", value: "1")
        let r = DeviceStateManager(adb: a, journal: StateJournal(url: url)).restore(device: "D", serial: "other-transport")
        XCTAssertEqual(r.restored.count, 1); XCTAssertNil(a.settings["global/k"])
    }
    func testJournalIsWrittenBeforeTheChange() {
        let a = FakeADB(), j = StateJournal(url: temp("j.json"))
        a.responses = [("settings put", ShellResult(exitCode: 1, stdout: "", stderr: "denied"))]
        XCTAssertThrowsError(try DeviceStateManager(adb: a, journal: j).set(device: "D", serial: "s", namespace: "global", key: "k", value: "1")); XCTAssertEqual(j.pending("D").count, 1)
    }
    func testUserChangeIsRespected() throws {
        let a = FakeADB(), m = DeviceStateManager(adb: a, journal: StateJournal(url: temp("j.json")))
        try m.set(device: "D", serial: "s", namespace: "global", key: "k", value: "1"); a.settings["global/k"] = "user"
        _ = m.restore(device: "D", serial: "s"); XCTAssertEqual(a.settings["global/k"], "user")
    }
    func testOfflineKeepsJournal() throws {
        let a = FakeADB(), j = StateJournal(url: temp("j.json")), m = DeviceStateManager(adb: a, journal: j)
        try m.set(device: "D", serial: "s", namespace: "global", key: "k", value: "1"); a.offline = true
        XCTAssertEqual(m.restore(device: "D", serial: "s").failed.count, 1); XCTAssertEqual(j.pending("D").count, 1)
        a.offline = false; XCTAssertEqual(m.restore(device: "D", serial: "s").restored.count, 1)
    }
    func testSameValueIsNotTouched() throws {
        let a = FakeADB(), j = StateJournal(url: temp("j.json")); a.settings["global/force_resizable_activities"] = "1"
        try DeviceStateManager(adb: a, journal: j).set(device: "D", serial: "s", namespace: "global", key: "force_resizable_activities", value: "1")
        XCTAssertTrue(j.pending("D").isEmpty); XCTAssertFalse(a.log.contains { $0.contains("put") })
    }
    func testRepeatedChangeKeepsFirstOriginal() throws {
        let a = FakeADB(), m = DeviceStateManager(adb: a, journal: StateJournal(url: temp("j.json"))); a.settings["global/k"] = "0"
        for v in ["1", "2"] { try m.set(device: "D", serial: "s", namespace: "global", key: "k", value: v) }
        _ = m.restore(device: "D", serial: "s"); XCTAssertEqual(a.settings["global/k"], "0")
    }
    func testCompatIsPersistentUntilAsked() throws {
        let a = FakeADB(), j = StateJournal(url: temp("j.json")), m = DeviceStateManager(adb: a, journal: j)
        try m.setCompat(device: "D", serial: "s", change: AppLauncher.forceResizeChange, package: "com.x", enabled: true)
        XCTAssertTrue(m.restore(device: "D", serial: "s").restored.isEmpty); XCTAssertEqual(m.restore(device: "D", serial: "s", includePersistent: true).restored.count, 1)
        XCTAssertTrue(a.log.contains("am compat reset FORCE_RESIZE_APP com.x")); XCTAssertThrowsError(try m.setCompat(device: "D", serial: "s", change: "X; reboot", package: "com.x", enabled: true))
    }
    func testDeviceIsolation() throws {
        let a = FakeADB(), j = StateJournal(url: temp("j.json")), m = DeviceStateManager(adb: a, journal: j)
        try m.set(device: "A", serial: "s", namespace: "global", key: "k", value: "1"); XCTAssertTrue(m.restore(device: "B", serial: "t").restored.isEmpty); XCTAssertEqual(j.pending("A").count, 1)
    }
    func testInvalidKeys() { let m = DeviceStateManager(adb: FakeADB(), journal: StateJournal(url: temp("j.json"))); XCTAssertThrowsError(try m.set(device: "D", serial: "s", namespace: "global; rm", key: "k", value: "1")); XCTAssertThrowsError(try m.set(device: "D", serial: "s", namespace: "global", key: "k;x", value: "1")) }
}

// MARK: Session, reconnection, errors
final class SessionTests: XCTestCase {
    let ready = ADBDevice(serial: "R5", state: "device", model: ""), wifi = ADBDevice(serial: "1.2.3.4:5", state: "device", model: "")
    func status(_ w: PhoneStatus.Wakefulness, locked: Bool?) -> PhoneStatus { var p = PhoneStatus(); p.wakefulness = w; p.locked = locked; return p }
    func testNeverStartsOverTheKeyguard() {
        XCTAssertEqual(SessionRules.blocker(device: ready, phone: status(.awake, locked: true)), .locked); XCTAssertEqual(SessionRules.blocker(device: ready, phone: status(.dozing, locked: false)), .asleep)
        XCTAssertNil(SessionRules.blocker(device: ready, phone: status(.awake, locked: false))); XCTAssertEqual(SessionRules.blocker(device: nil, phone: PhoneStatus()), .offline)
        XCTAssertEqual(SessionRules.blocker(device: ADBDevice(serial: "x", state: "unauthorized", model: ""), phone: PhoneStatus()), .unauthorized)
    }
    func testKeepRunningWhenLocked() {
        XCTAssertEqual(SessionRules.afterPoll(.running, phone: status(.awake, locked: true), keepRunningWhenLocked: true), .running)
        XCTAssertEqual(SessionRules.afterPoll(.running, phone: status(.dozing, locked: true), keepRunningWhenLocked: true), .paused(.phoneAsleep))
        XCTAssertEqual(SessionRules.lockAction(phone: status(.asleep, locked: true), panelOff: false, lockedFor: nil), .wake)
        XCTAssertEqual(SessionRules.lockAction(phone: status(.awake, locked: true), panelOff: false, lockedFor: 4), .none, "the lock screen stays visible for a moment")
        XCTAssertEqual(SessionRules.lockAction(phone: status(.awake, locked: true), panelOff: false, lockedFor: 10), .blankPanel)
        XCTAssertEqual(SessionRules.lockAction(phone: status(.awake, locked: true), panelOff: true, lockedFor: 60), .none)
        XCTAssertEqual(SessionRules.lockAction(phone: status(.awake, locked: false), panelOff: false, lockedFor: nil), .none, "an unlocked phone is being used")
        XCTAssertEqual(SessionRules.lockAction(phone: status(.asleep, locked: true), panelOff: false, lockedFor: 3, sinceWake: 5), .none, "turned off again on purpose: no fight")
        XCTAssertEqual(SessionRules.lockAction(phone: status(.asleep, locked: true), panelOff: true, lockedFor: 90, sinceWake: 90), .wake)
    }
    func testIndependentDisplay() {
        let p = status(.dozing, locked: true)
        XCTAssertNil(SessionRules.blocker(device: ready, phone: p, independent: true, overLock: true), "starts while the phone sleeps, locked")
        XCTAssertEqual(SessionRules.blocker(device: ready, phone: p, independent: true, overLock: false), .locked)
        XCTAssertNil(SessionRules.blocker(device: ready, phone: status(.dozing, locked: false), independent: true), "a sleeping phone does not matter")
        XCTAssertEqual(SessionRules.afterPoll(.running, phone: p, keepRunningWhenLocked: true, independent: true), .running)
        XCTAssertEqual(SessionRules.afterPoll(.running, phone: status(.asleep, locked: false), independent: true), .running)
        XCTAssertEqual(SessionRules.afterPoll(.running, phone: status(.awake, locked: true), independent: true), .paused(.phoneLocked))
    }
    func testAutomaticSwitching() {
        XCTAssertEqual(SessionRules.wantsIndependent(status(.awake, locked: false)), false, "full DeX while the phone is in use")
        XCTAssertEqual(SessionRules.wantsIndependent(status(.awake, locked: true)), true)
        XCTAssertEqual(SessionRules.wantsIndependent(status(.dozing, locked: true)), true)
        XCTAssertEqual(SessionRules.wantsIndependent(status(.asleep, locked: false)), true)
        XCTAssertNil(SessionRules.wantsIndependent(PhoneStatus()), "unknown state: no switch")
    }
    func testAssociationsOfOtherAppsAreIgnored() throws {
        let list = """
        Max ID: 6
        Association{mId=2, mUserId=0, mPackageName='com.samsung.android.smartmirroring', mDeviceMacAddress=null, mDeviceProfile='android.app.role.COMPANION_DEVICE_APP_STREAMING'}
        Association{mId=5, mUserId=0, mPackageName='com.android.shell', mDeviceMacAddress=aa:bb:cc:dd:ee:ff, mDeviceProfile='x'}
        Association{mId=6, mUserId=0, mPackageName='com.android.shell', mDeviceMacAddress=02:44:58:4d:00:01, mDisplayName='null'}
        """
        XCTAssertEqual(CompanionAssociation.parse(list), [6])
        let a = FakeADB(), j = StateJournal(url: temp("j.json"))
        a.responses = [("companiondevice list", ShellResult(exitCode: 0, stdout: list, stderr: ""))]
        XCTAssertEqual(try CompanionAssociation.ensure(a, journal: j, device: "D", serial: "s"), 6)
        XCTAssertFalse(a.log.contains { $0.contains("associate 0") }, "an existing association is reused")
        XCTAssertEqual(j.pending("D").first?.kind, .association, "and still recorded for undo")
        let b = FakeADB(); b.responses = [("companiondevice list", ShellResult(exitCode: 0, stdout: "Max ID: 1", stderr: ""))]
        XCTAssertThrowsError(try CompanionAssociation.ensure(b, journal: j, device: "D", serial: "s"))
        XCTAssertEqual(j.pending("D").first?.kind, .association, "journaled before the change")
        XCTAssertTrue(b.log.contains("cmd companiondevice associate 0 com.android.shell 02:44:58:4d:00:01 android.app.role.COMPANION_DEVICE_APP_STREAMING"))
    }
    func testPowerSettingsMigration() throws {
        let p = try JSONDecoder().decode(PowerConfig.self, from: Data(#"{"turnScreenOff":false}"#.utf8))
        XCTAssertFalse(p.turnScreenOff); XCTAssertFalse(p.keepRunningWhenLocked, "never enabled by a migration")
    }
    func testPauseAndResume() {
        XCTAssertEqual(SessionRules.afterPoll(.running, phone: status(.dozing, locked: true)), .paused(.phoneAsleep)); XCTAssertEqual(SessionRules.afterPoll(.running, phone: status(.awake, locked: true)), .paused(.phoneLocked))
        XCTAssertEqual(SessionRules.afterPoll(.paused(.phoneLocked), phone: status(.awake, locked: false)), .running); XCTAssertEqual(SessionRules.afterPoll(.paused(.phoneLocked), phone: PhoneStatus()), .paused(.phoneLocked))
        XCTAssertEqual(SessionRules.afterPoll(.reconnecting(attempt: 1), phone: status(.awake, locked: false)), .reconnecting(attempt: 1))
    }
    func testTransportChoice() {
        XCTAssertEqual(SessionRules.pickTransport(candidates: [wifi, ready], preferUSB: true), ready); XCTAssertEqual(SessionRules.pickTransport(candidates: [wifi, ready], preferUSB: false), wifi)
        XCTAssertEqual(SessionRules.pickTransport(candidates: [wifi], preferUSB: true), wifi); XCTAssertNil(SessionRules.pickTransport(candidates: [ADBDevice(serial: "x", state: "offline", model: "")], preferUSB: true))
    }
    func testBackoff() { var p = ReconnectPolicy(maxAttempts: 6); XCTAssertEqual((0..<6).compactMap { _ in p.next() }, [0.5, 1, 2, 4, 8, 8]); XCTAssertNil(p.next()); p.reset(); XCTAssertEqual(p.next(), 0.5) }
    func testActiveStates() { XCTAssertTrue(SessionState.running.isActive); XCTAssertTrue(SessionState.paused(.phoneLocked).isActive); XCTAssertFalse(SessionState.failed("x").isActive); XCTAssertFalse(SessionState.idle.isActive) }
    func testErrorsAreReadable() { for e: DXError in [.adbServerUnavailable("x"), .adb("x"), .connectionClosed, .timeout("x"), .protocolError("x"), .device("x"), .unsupported("x"), .cancelled] { XCTAssertFalse(e.localizedDescription.isEmpty) } }
    func testNoServer() { XCTAssertThrowsError(try ADBClient(adbPath: "/nonexistent", port: 1).ensureServer()); XCTAssertFalse(ADBClient(adbPath: nil, port: 1).isServerRunning) }
}

// MARK: Process and stream lifecycle over a real local socket
final class StreamTests: XCTestCase {
    func pair() -> (SocketStream, SocketStream) { var f: [Int32] = [0, 0]; socketpair(AF_UNIX, SOCK_STREAM, 0, &f); return (SocketStream(fd: f[0]), SocketStream(fd: f[1])) }
    func testReadWrite() throws { let (a, b) = pair(); try a.write(Data([1, 2, 3])); XCTAssertEqual(try b.read(3), Data([1, 2, 3])) }
    func testShutdownWakesReader() { let (a, _b) = pair(); let e = expectation(description: "woken"); Thread.detachNewThread { do { _ = try a.read(1); XCTFail("must fail") } catch {}; e.fulfill() }; Thread.sleep(forTimeInterval: 0.05); a.shutdown(); wait(for: [e], timeout: 2); _ = _b }
    func testPeerClose() { let (a, b) = pair(); b.close(); XCTAssertThrowsError(try a.read(1)) { XCTAssertEqual($0 as? DXError, .connectionClosed) }; XCTAssertThrowsError(try a.write(Data(count: 1 << 20)), "no SIGPIPE") }
    func testTimeout() { let (a, _b) = pair(); a.setReadTimeout(0.05); XCTAssertThrowsError(try a.read(1)); _ = _b }
    func testDoubleClose() { let (a, b) = pair(); a.close(); a.close(); b.close() }
    func testNALUnits() {
        let d = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 0, 0, 3, 9])
        XCTAssertEqual(VideoDecoder.nalUnits(d), [4..<7, 10..<12, 16..<21]); XCTAssertTrue(VideoDecoder.nalUnits(Data()).isEmpty); XCTAssertTrue(VideoDecoder.nalUnits(Data([1, 2, 3])).isEmpty)
    }
    func testDecoderSurvivesGarbage() {
        let s = SessionStats(), d = VideoDecoder(codec: .h265, stats: s); var asked = 0; d.onNeedKeyFrame = { asked += 1 }
        d.configure(Data([0, 0, 0, 1, 0x40, 1, 0xFF])); d.decode(Data((0..<500).map { UInt8($0 & 0xFF) }), key: false, timing: FrameTiming(pts: 0, encoded: nil, received: 0)); d.invalidate()
    }
    func testMailboxKeepsNewest() {
        let s = SessionStats(), m = FrameMailbox(stats: s); var b: CVPixelBuffer?; CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &b)
        for i in 1...3 { m.put(DecodedFrame(buffer: b!, timing: FrameTiming(pts: Int64(i), encoded: nil, received: 0))) }
        XCTAssertEqual(m.take()?.timing.pts, 3); XCTAssertNil(m.take()); XCTAssertEqual(s.snapshot(now: 0).droppedStale, 2)
    }
}

// MARK: Performance control and diagnostics
final class MetricsTests: XCTestCase {
    func testClock() { var c = ClockSync(); c.add(sent: 0, device: 1_000_500, received: 1000); c.add(sent: 2000, device: 1_002_100, received: 2200); c.add(sent: 9000, device: 1_020_000, received: 19000); XCTAssertTrue(c.isReady); XCTAssertEqual(c.offset!, 1_000_000, accuracy: 1); XCTAssertEqual(c.uncertaintyMs!, 0.1, accuracy: 1e-6) }
    func testBitRateFallsOnQueueingAndRecovers() {
        var c = BitRateController(ceiling: 40_000_000); var now = 0.0
        for _ in 0..<10 { XCTAssertNil(c.update(delay: 5, queue: 0, now: now)); now += 0.5 }
        XCTAssertEqual(c.update(delay: 120, queue: 0, now: now), 20_000_000); XCTAssertNil(c.update(delay: 120, queue: 0, now: now + 0.5), "not twice in a second")
        for _ in 0..<60 { now += 0.5; _ = c.update(delay: 5, queue: 0, now: now) }
        XCTAssertGreaterThan(c.target, 25_000_000); XCTAssertLessThanOrEqual(c.target, 40_000_000)
        for _ in 0..<200 { now += 1.1; _ = c.update(delay: 500, queue: 20, now: now) }
        XCTAssertGreaterThanOrEqual(c.target, 4_000_000)
    }
    func testBitRateIgnoresMissingData() { var c = BitRateController(ceiling: 10_000_000); XCTAssertNil(c.update(delay: nil, queue: 99, now: 0)) }
    func testStats() {
        let s = SessionStats(); for i in 0..<5 { s.pong(sent: Int64(i * 1000), device: Int64(i * 1000 + 50), received: Int64(i * 1000 + 100)) }
        var t = FrameTiming(pts: 10_000, encoded: 18_000, received: 20_000); t.decoded = 22_000; t.presented = 30_000
        s.received(bytes: 1000, at: 20_000); s.decodedFrame(); s.presented(t); let r = s.snapshot(now: 30_000)
        XCTAssertEqual(r.encode!, 8, accuracy: 0.01); XCTAssertEqual(r.transport!, 2, accuracy: 0.01); XCTAssertEqual(r.decode!, 2, accuracy: 0.01); XCTAssertEqual(r.present!, 8, accuracy: 0.01); XCTAssertEqual(r.total!, 20, accuracy: 0.01); XCTAssertEqual(r.decodeQueue, 0)
    }
    func testUnavailableMetric() { XCTAssertEqual(Metric("GPU", nil, "%", .measured).kind, .unavailable); XCTAssertEqual(Metric("GPU", nil, "%", .measured).text, "—") }
    func testSanitizer() {
        let t = Sanitizer.clean("R5CY52AAAAA at 192.168.1.20:5555 mac 82:8a:bd:0e:69:3e me@x.com /Users/bob/x adb-R5CY-abc._adb-tls-connect._tcp pairing code 123456 \(NSHomeDirectory())/y", secrets: ["R5CY52AAAAA"])
        for s in ["R5CY52AAAAA", "192.168", "82:8a", "me@x.com", "bob", "adb-R5CY", "123456", NSUserName() + "/y"] { XCTAssertFalse(t.contains(s), s + " in " + t) }
    }
    func testReport() {
        var d = s25(); d.serial = "R5SECRET"; d.hardwareSerial = "R5SECRET"
        let r = DiagnosticsReport.build(appVersion: "1", os: "27", device: d, config: SessionConfig(), stats: nil, metrics: [Metric("x", 1, "ms", .estimated)], phone: nil, log: "serial R5SECRET ip 10.0.0.1")
        XCTAssertFalse(r.contains("R5SECRET")); XCTAssertFalse(r.contains("10.0.0.1")); XCTAssertTrue(r.contains("estimated")); XCTAssertTrue(r.contains("SM-S938B"))
    }
}

// MARK: Configuration manager and persistence
final class SettingsTests: XCTestCase {
    func testRoundTrip() throws {
        let s = SettingsStore(url: temp("s.json")); var a = AppSettings(); a.session = a.session.applyingProfile(.ultraQuality); a.theme = .dark; a.appProfiles["com.x"] = .tablet; a.session.display.size = PixelSize(3840, 2160)
        try s.save(a); XCTAssertEqual(s.load(), a)
    }
    func testDefaults() { XCTAssertEqual(SettingsStore(url: temp("none.json")).load(), AppSettings()) }
    func testPartialAndUnknown() throws {
        let u = temp("s.json"); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"theme":"dark","future":1,"language":"xx"}"#.utf8).write(to: u); let a = SettingsStore(url: u).load(); XCTAssertEqual(a.theme, .dark); XCTAssertEqual(a.language, .system)
    }
    func testCorruptedFileIsKept() throws {
        let u = temp("s.json"); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("{".utf8).write(to: u)
        XCTAssertEqual(SettingsStore(url: u).load(), AppSettings()); XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: u.deletingLastPathComponent().path).contains { $0.contains("broken") })
    }
    func testProfiles() {
        let u = SessionConfig().applyingProfile(.ultraLowLatency), q = SessionConfig().applyingProfile(.ultraQuality); XCTAssertLessThan(u.video.bitRate, q.video.bitRate); XCTAssertFalse(u.video.vsync); XCTAssertLessThan(u.audio.bufferMs, q.audio.bufferMs)
        var c = SessionConfig(); c.video.bitRate = 12_345_678; XCTAssertEqual(c.applyingProfile(.custom).video.bitRate, 12_345_678); c.input.mouse = .uhid; XCTAssertEqual(c.applyingProfile(.ultraQuality).input.mouse, .uhid, "profiles never touch input")
    }
    func testTrustedDevices() {
        var a = AppSettings(); a.remember(s25(), serial: "192.168.1.9:40000"); a.remember(s25(), serial: "R5TEST"); XCTAssertEqual(a.trusted.count, 1); XCTAssertEqual(a.trusted[0].lastEndpoint, "192.168.1.9:40000")
        a.remember(s25(), serial: "192.168.1.77:41000"); XCTAssertEqual(a.trusted[0].lastEndpoint, "192.168.1.77:41000", "new IP address")
    }
    func testNoSecretsStored() throws { let json = String(decoding: try JSONEncoder().encode(AppSettings()), as: UTF8.self).lowercased(); for w in ["code\":", "password", "secret", "pairing"] { XCTAssertFalse(json.contains(w), w) } }
}

final class TaskbarTests: XCTestCase {
    func testLauncherApps() {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let apps = LauncherApp.parse("com.android.settings\tcom.android.settings/.Settings\tНастройки\t\(png)\nbroken line\ncom.google.android.gm\tcom.google.android.gm/.Gm\t\t\ncom.android.settings\tcom.android.settings/.Other\tДубль\t\n")
        XCTAssertEqual(Set(apps.map(\.label)), ["com.google.android.gm", "Настройки"])
        XCTAssertEqual(apps.first { $0.package == "com.android.settings" }?.icon, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(apps.first { $0.package == "com.android.settings" }?.component, "com.android.settings/.Settings")
        XCTAssertNil(apps.first { $0.package == "com.google.android.gm" }?.icon)
        XCTAssertEqual(LauncherApp.command(serverPath: "/data/local/tmp/x.jar"), "CLASSPATH=/data/local/tmp/x.jar app_process / com.genymobile.scrcpy.AppInfo 64")
    }
    func testRunningApps() {
        let dump = """
        RootTask id=5 bounds=[0,0][1080,2340] displayId=0 userId=0
          taskId=6: com.google.android.gm/.Gm bounds=[0,0][1080,2340] userId=0 visible=true
        RootTask id=8893 bounds=[0,0][3024,1898] displayId=282 userId=0
         configuration={1.0 winConfig={ mBounds=Rect(0, 0 - 3024, 1898) }}
          taskId=8898: com.android.settings/com.android.settings.Settings bounds=[0,0][1920,1349] userId=0 visible=true topActivity=ComponentInfo{x/y}
          taskId=8899: com.android.settings/com.android.settings.SubSettings bounds=[0,0][900,900] userId=0 visible=true
        RootTask id=8891 bounds=[0,0][3024,1898] displayId=282 userId=0
          taskId=8892: com.sec.android.app.launcher/com.honeyspace.dexservice.SecondaryLauncher bounds=[0,0][3024,1898] userId=0 visible=true
        RootTask id=8894 bounds=[0,0][3024,1898] displayId=282 userId=0
          taskId=8894: unknown bounds=[0,0][3024,1898] userId=0 visible=false
          taskId=8901: com.pinterest/.Main bounds=[0,0][800,600] userId=0 visible=false
        """
        let apps = RunningApp.parse(dump, display: 282)
        XCTAssertEqual(apps.map(\.taskID), [8898, 8901])
        XCTAssertEqual(apps.map(\.visible), [true, false])
        XCTAssertEqual(apps.first?.package, "com.android.settings")
        XCTAssertEqual(RunningApp.parse(dump, display: 28), [])
        XCTAssertEqual(LockedTaskbar.heightPx, 56)
        let nav = """
          Display: mDisplayId=0 (organized)
                InsetsSource id=cc620001 type=navigationBars frame=[0,3064][1440,3120] visible=true flags=SUPPRESS_SCRIM sideHint=BOTTOM
          Display: mDisplayId=302 (organized)
                InsetsSource id=3c1f0001 type=navigationBars frame=[0,670][1366,726] visible=false flags= sideHint=BOTTOM
                mSource=InsetsSource id=3c1f0001 type=navigationBars frame=[0,670][1366,726] visible=true flags= sideHint=BOTTOM
        """
        XCTAssertTrue(DeXTaskbarVisibility.hidden(nav, display: 302)); XCTAssertFalse(DeXTaskbarVisibility.hidden(nav, display: 0)); XCTAssertFalse(DeXTaskbarVisibility.hidden(nav, display: 7))
        XCTAssertEqual(ImmersiveApps.parse("  activeTasks=[8658]\n  fullImmersiveTaskId=8658\n  fullImmersiveTaskId=null\n  fullImmersiveTaskId=8658"), [8658])
        XCTAssertTrue(ImmersiveApps.exitCommand(task: 8658, desk: 8985).contains("moveTaskOutOfDesk 8658") && ImmersiveApps.exitCommand(task: 8658, desk: 8985).hasSuffix("moveTaskToDesk 8658 8985 >/dev/null"))
        let vk = AndroidTask.parse("Display #299 (x):\n    * Task{1a8801 #8658 type=standard A=10390:com.vk.vkvideo U=0 rootTaskId=8985 visible=true mode=freeform sz=1}", display: 299)
        XCTAssertEqual(vk.first?.package, "com.vk.vkvideo"); XCTAssertEqual(vk.first?.rootID, 8985)
        XCTAssertEqual([UInt8](ControlMessage.setDensity(400).encode()), [108, 0, 0, 1, 144])
        // Retina window 1512×949 pt: 100 % = 1:1, 125 % = 1.6 px per point, 200 % = 1 px per point (56 px taskbar = 56 pt)
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3024, 1898), retina: true, scale: 2, maxSide: 0), PixelSize(3024, 1898))
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3024, 1898), retina: true, scale: 2, maxSide: 0, shellScale: 125), PixelSize(2418, 1518))
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3024, 1898), retina: true, scale: 2, maxSide: 0, shellScale: 200), PixelSize(1512, 948))
        XCTAssertEqual(DisplayMath.displaySize(backing: PixelSize(3024, 1898), retina: false, scale: 2, maxSide: 0, shellScale: 150), PixelSize(1512, 948))
        let video = try! JSONDecoder().decode(VideoConfig.self, from: Data(#"{"bitRate":150000000,"filter":"lanczos","tenBit":true}"#.utf8))
        XCTAssertTrue(video.metalFX, "on by default, also for settings saved before the switch existed")
        XCTAssertEqual(video.bitRate, 150_000_000); XCTAssertEqual(video.filter, .lanczos); XCTAssertTrue(video.tenBit)
        for p in PerformanceProfile.allCases { XCTAssertTrue(SessionConfig().applyingProfile(p).video.metalFX, "\(p)") }
        let old = try! JSONDecoder().decode(DisplayConfig.self, from: Data(#"{"dpi":176,"mode":"desktop"}"#.utf8))
        XCTAssertEqual(old.dpi, 176); XCTAssertEqual(old.shellScale, 100)
    }
}
