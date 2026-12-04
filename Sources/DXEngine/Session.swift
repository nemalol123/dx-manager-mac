import AppKit
import AVFoundation
import DXCore

public enum SessionState: Equatable {
    case idle
    case preparing(String)
    case running
    case paused(PauseReason)
    case reconnecting(attempt: Int)
    case failed(String)
    case stopped

    public enum PauseReason: Equatable { case phoneLocked, phoneAsleep }
    public var isActive: Bool { switch self { case .idle, .failed, .stopped: return false; default: return true } }
}

/// Pure transition rules, kept apart from the I/O so that they can be tested.
public enum SessionRules {
    public enum StartBlocker: Equatable { case locked, asleep, unauthorized, offline }

    /// A session is never started over the keyguard: it would show an unlocked desktop of a locked phone.
    /// `independent`: the display has its own power state. `overLock`: the owner allowed DeX over the keyguard.
    public static func blocker(device: ADBDevice?, phone: PhoneStatus, independent: Bool = false, overLock: Bool = false) -> StartBlocker? {
        guard let device else { return .offline }
        if device.state == "unauthorized" { return .unauthorized }
        if !device.isReady { return .offline }
        if independent && overLock { return nil }
        if phone.locked == true { return .locked }
        if !independent && (phone.wakefulness == .asleep || phone.wakefulness == .dozing) { return .asleep }
        return nil
    }

    public static func afterPoll(_ state: SessionState, phone: PhoneStatus, keepRunningWhenLocked: Bool = false, independent: Bool = false) -> SessionState {
        guard state == .running || { if case .paused = state { return true } else { return false } }() else { return state }
        if independent && keepRunningWhenLocked { return .running }
        if independent { return phone.locked == true ? .paused(.phoneLocked) : .running }
        if phone.wakefulness == .asleep || phone.wakefulness == .dozing { return .paused(.phoneAsleep) }
        if phone.locked == true && !keepRunningWhenLocked { return .paused(.phoneLocked) }
        return phone.wakefulness == .unknown ? state : .running
    }

    /// Display wanted by automatic switching: the windowed desktop needs an awake, unlocked phone.
    public static func wantsIndependent(_ p: PhoneStatus) -> Bool? {
        guard p.wakefulness != .unknown, let locked = p.locked else { return nil }
        return !(p.wakefulness == .awake && !locked)
    }

    public enum LockAction: Equatable { case none, wake, blankPanel }

    /// While DeX runs over the keyguard: a sleeping phone is woken up (its lock screen shows), a locked phone whose lock screen has been
    /// lit for `delay` seconds gets its panel switched off. An unlocked phone is never touched: it is being used.
    /// `sinceWake`: seconds since the phone was last woken up by us. Falling asleep again right away means that its owner turned it off
    /// on purpose (power button pressed again, phone in a pocket): it is left asleep and DeX pauses until the phone wakes up.
    public static func lockAction(phone: PhoneStatus, panelOff: Bool, lockedFor: Double?, sinceWake: Double? = nil, delay: Double = 10) -> LockAction {
        if phone.wakefulness == .asleep || phone.wakefulness == .dozing { return (sinceWake ?? .infinity) < 20 ? .none : .wake }
        if phone.locked == true, !panelOff, let t = lockedFor, t >= delay { return .blankPanel }
        return .none
    }

    /// USB first when allowed, then the known Wi-Fi endpoints of the same phone.
    public static func pickTransport(candidates: [ADBDevice], preferUSB: Bool) -> ADBDevice? {
        let ready = candidates.filter { $0.isReady }
        let preferred: ADBDevice.Transport = preferUSB ? .usb : .wifi
        return ready.first { $0.transport == preferred } ?? ready.first
    }
}

/// One DeX session: connection, decoding, rendering, audio, input, power and recovery.
public final class Session {
    public let adb: ADBClient
    public let state: DeviceStateManager
    public let serverData: Data
    public private(set) var config: SessionConfig
    public private(set) var info: DeviceInfo
    public private(set) var serial: String
    public let stats = SessionStats()
    public let renderer: VideoRenderer
    public private(set) var displayID: Int?
    public private(set) var displayDPI = 160
    public private(set) var displaySize: PixelSize
    public private(set) var phoneScreenOff = false
    public private(set) var phone = PhoneStatus()
    public private(set) var notes: [String] = []

    // Always called on the main queue
    public var onState: ((SessionState) -> Void)?
    public var onClipboard: ((String) -> Void)?
    public var onInfo: (() -> Void)?
    /// Display switch in progress (the window dims meanwhile).
    public var onSwitching: ((Bool) -> Void)?
    /// The DeX desktop is in place (the One UI launcher chooser removed): the picture can be shown.
    public var onDesktopReady: (() -> Void)?
    private var desktopReady = false, displayCreated = Date.distantPast, chooserRemoved = false

    private let work = DispatchQueue(label: "session", qos: .userInitiated)
    private var connection: ScrcpyConnection?
    private var queue = ControlQueue()
    private var decoder: VideoDecoder?
    private var audio: AudioPlayer?
    private var recorder: Recorder?
    private var abr: BitRateController?
    private var policy: ReconnectPolicy
    private var current: SessionState = .idle
    private var generation = 0
    private var timers: [DispatchSourceTimer] = []
    private var wantedSize: PixelSize
    private var activity: NSObjectProtocol?
    private var hidDevices: [UInt16] = []
    private var lastSynced: String?
    private var lastKeyRequest = 0.0
    private var backing: Double
    fileprivate var frameObserver: ((DecodedFrame) -> Void)?

    public init(adb: ADBClient, state: DeviceStateManager, serverData: Data, info: DeviceInfo, serial: String, config: SessionConfig,
                size: PixelSize, backingScale: Double) throws {
        self.adb = adb; self.state = state; self.serverData = serverData; self.info = info; self.serial = serial; self.config = config
        wantedSize = size; displaySize = size; backing = backingScale
        policy = ReconnectPolicy(maxAttempts: config.connection.maxReconnectAttempts)
        renderer = try VideoRenderer(stats: stats, vsync: config.video.vsync)
        renderer.set(filter: config.video.filter); renderer.set(metalFX: config.video.metalFX)
    }

    private var deviceID: String { info.hardwareSerial.isEmpty ? serial : info.hardwareSerial }
    public var isWiFi: Bool { ADBDevice(serial: serial, state: "device", model: "").transport == .wifi }
    public var sessionState: SessionState { current }

    private func set(_ s: SessionState) {
        guard s != current else { return }
        current = s
        dxlog("session: \(s)")
        // A window resized while DeX was starting (full screen, Fill…) would leave black bars: the display follows it now
        if s == .running { applyWantedSize() }
        DispatchQueue.main.async { self.onState?(s) }
    }

    // MARK: Life cycle

    public func start() {
        work.async { [self] in
            guard !current.isActive else { return }
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical], reason: "DeX session")
            do { try connect() } catch { fail(error) }
        }
    }

    public func stop(completion: (() -> Void)? = nil) {
        work.async { [self] in
            if current.isActive || connection != nil {
                teardown(restore: true)
                set(.stopped)
            }
            renderer.stop()
            if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    public func reconnect(to newSerial: String? = nil) {
        work.async { [self] in
            guard current.isActive else { return }
            if let newSerial { serial = newSerial }
            teardown(restore: false)
            policy.reset()
            do { try connect() } catch { fail(error) }
        }
    }

    /// Applies a new configuration: live when possible, otherwise by a controlled reconnection.
    public func apply(_ new: SessionConfig) {
        work.async { [self] in
            let old = config
            config = new
            renderer.set(filter: new.video.filter); renderer.set(metalFX: new.video.metalFX)
            DispatchQueue.main.async { self.renderer.set(vsync: new.video.vsync) }
            audio?.volume = Float(new.audio.volume)
            if old.input.mouse != new.input.mouse || old.input.keyboard != new.input.keyboard { createHID() }
            var a = old, b = new
            a.video.filter = b.video.filter; a.video.metalFX = b.video.metalFX; a.video.vsync = b.video.vsync; a.audio.volume = b.audio.volume; a.input = b.input; a.connection = b.connection
            if a.profile != b.profile { a.profile = b.profile }
            if a.video.bitRate != b.video.bitRate || a.video.adaptiveBitRate != b.video.adaptiveBitRate {
                setBitRate(b.video.bitRate)
                abr = b.video.adaptiveBitRate ? BitRateController(ceiling: b.video.bitRate) : nil
                a.video.bitRate = b.video.bitRate; a.video.adaptiveBitRate = b.video.adaptiveBitRate
            }
            a.power.turnScreenOff = b.power.turnScreenOff
            // DeX shell scale and density: the One UI 9 launcher drops its taskbar when the density changes live, so the display is recreated
            if a != b, current == .running {
                dxlog("configuration needs a reconnection")
                teardown(restore: false)
                do { try connect() } catch { fail(error) }
            }
        }
    }

    private func fail(_ error: Error) {
        dxlog("error: \(error.localizedDescription)")
        teardown(restore: false)
        if config.connection.autoReconnect, let delay = policy.next() {
            set(.reconnecting(attempt: policy.attempt))
            let g = generation
            work.asyncAfter(deadline: .now() + delay) { [self] in
                guard g == generation, case .reconnecting = current else { return }
                findTransport()
                do { try connect() } catch { fail(error) }
            }
        } else {
            teardown(restore: true)
            set(.failed(error.localizedDescription))
            if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        }
    }

    /// The same phone may come back under another serial (cable unplugged, new IP address).
    private func findTransport() {
        try? adb.ensureServer()
        var list = (try? adb.devices()) ?? []
        if !list.contains(where: { $0.isReady && $0.serial == serial }) {
            for s in ((try? adb.mdnsServices()) ?? []) where s.type.contains("tls-connect") && s.name.contains(deviceID) {
                _ = try? adb.connectWireless(s.endpoint)
            }
            list = (try? adb.devices()) ?? []
        }
        let mine = list.filter { d in
            d.isReady && (d.serial == serial || d.serial == deviceID || ((try? adb.output(d.serial, "getprop ro.serialno")) == deviceID))
        }
        if let d = SessionRules.pickTransport(candidates: mine, preferUSB: config.connection.preferUSB), d.serial != serial {
            dxlog("transport changed to \(d.transport.rawValue)")
            serial = d.serial
        }
    }

    private func connect() throws {
        generation += 1
        let g = generation
        set(.preparing("Checking the phone"))
        try adb.ensureServer()
        let device = try adb.devices().first { $0.serial == serial }
        if let device, device.isReady { phone = PhoneStatus.parse(try adb.shell(serial, PhoneStatus.command, timeout: 12).stdout) }
        let autoSwitch = config.power.autoSwitch && config.power.keepRunningWhenLocked && info.supportsDesktopDisplay && config.display.mode == .desktop
        let independent = (config.power.independentFromPhone || autoSwitch) && info.supportsDesktopDisplay
        switch SessionRules.blocker(device: device, phone: phone, independent: independent, overLock: config.power.keepRunningWhenLocked) {
        case .locked: set(.paused(.phoneLocked)); waitForUnlock(g); return
        case .asleep: set(.paused(.phoneAsleep)); waitForUnlock(g); return
        case .unauthorized: throw DXError.device("USB debugging is not authorized: unlock the phone and allow this Mac")
        case .offline: throw DXError.device("The phone is not connected")
        case nil: break
        }
        // Anything left by a previous crash goes back first
        let r = state.restore(device: deviceID, serial: serial)
        if !r.restored.isEmpty { dxlog("restored \(r.restored.count) setting(s) from a previous session") }
        rescueOrphans()

        let resolved = CapabilityResolver.resolve(config, device: info, wifi: isWiFi, thermalStatus: phone.thermalStatus)
        notes = resolved.notes
        let c = resolved.config
        let match = c.display.resolutionMode == .matchWindow && c.display.mode != .overlay
        let cap = match && c.video.maxStreamSide > 0 ? c.video.maxStreamSide : 0
        let size = match ? DisplayMath.displaySize(backing: wantedSize, retina: c.display.retinaScaling, scale: backing, maxSide: cap, shellScale: c.display.shellScale) : c.display.size.even
        // Keep the physical size of the interface when the display is capped below the window pixels
        let k = match ? Double(size.width) / Double(max(1, wantedSize.width)) : 1
        displayDPI = match ? DisplayMath.dpi(base: c.display.dpi, backingScale: backing * k, retina: true) : c.display.dpi

        var overlay: Int?
        if c.display.mode == .overlay {
            set(.preparing("Creating the overlay display"))
            overlay = try OverlayDisplayController(adb: adb, state: state).create(device: deviceID, serial: serial, size: size, dpi: displayDPI)
            displayID = overlay
        }
        set(.preparing("Starting DeX"))
        var cmd = ServerCommand(config: c, scid: UInt32.random(in: 1...0x7FFF_FFFF), size: size, dpi: displayDPI, overlayDisplayID: overlay, wifi: isWiFi)
        if independent && overlay == nil {
            do {
                cmd.vdmAssociation = try CompanionAssociation.ensure(adb, journal: state.journalRef, device: deviceID, serial: serial)
                cmd.startIndependent = autoSwitch ? (SessionRules.wantsIndependent(phone) ?? false) : true
                hostIndependent = false; switching = false
            } catch {
                notes.append("Independent display unavailable (\(error.localizedDescription)): DeX shares the power state of the phone")
            }
        }
        let conn = ScrcpyConnection(adb: adb, serial: serial, command: cmd)
        connection = conn
        conn.onServerLine = { [weak self] line in
            dxlog("phone: " + line)
            // The phone decides the automatic switches (it sees sleep and lock at once); the client moves the apps
            guard let self, line.contains("Switching to a") || line.contains("Virtual device created") else { return }
            self.work.async {
                guard self.generation == g else { return }
                if line.contains("Switching to a virtual device display") { self.hostIndependent = true; self.switching = true }
                else if line.contains("Switching to a desktop display") { self.hostIndependent = false; self.switching = true }
                if self.switching {
                    DispatchQueue.main.async { self.onSwitching?(true) }
                    self.work.asyncAfter(deadline: .now() + 10) {
                        guard g == self.generation, self.switching else { return }
                        self.switching = false
                        dxlog("display switch did not complete")
                        DispatchQueue.main.async { self.onSwitching?(false) }
                    }
                }
                else if !self.switching { self.hostIndependent = true }
                if self.switching { dxlog(self.hostIndependent ? "phone asleep or locked: DeX moves to the independent display" : "phone unlocked: DeX moves back to the desktop") }
            }
        }
        conn.onNewDisplay = { [weak self] size, dpi, id in
            self?.work.async {
                guard let self, self.generation == g else { return }
                if let old = self.displayID, old != id, self.switching {
                    self.displayID = id; self.displayDPI = dpi; self.displaySize = size
                    self.finishSwitch(from: old, to: id, g: g)
                    return
                }
                self.displayID = id; self.displayDPI = dpi; self.displaySize = size
                DispatchQueue.main.async { self.onInfo?() }
                self.desktopReady = false; self.chooserRemoved = false; self.displayCreated = Date()
                if c.display.mode == .desktop && !self.hostIndependent { self.settle(display: id, g: g, tries: 14) } else { self.markDesktopReady() }
            }
        }
        try conn.open(server: serverData)
        displaySize = size
        queue = ControlQueue()
        stats.target(bitRate: c.video.bitRate)
        abr = c.video.adaptiveBitRate ? BitRateController(ceiling: c.video.bitRate) : nil
        if c.audio.source != .off, let a = conn.audio { startAudio(a, g) }
        startControl(conn.control!, g)
        startVideo(conn.video!, conn, g)
        hidDevices = []
        createHID()
        startTimers(g)
    }

    private func waitForUnlock(_ g: Int) {
        work.asyncAfter(deadline: .now() + 1.5) { [self] in
            guard g == generation, case .paused = current, connection == nil else { return }
            do { try connect() } catch { fail(error) }
        }
    }

    private static let taskDump = "dumpsys activity activities | grep -E '^Display #|\\* Task\\{|^ *mBounds=|SECONDARY_HOME'"

    /// Shell commands of the settle loop and of window fitting: a slow `dumpsys` must not block the session queue.
    private let shellQueue = DispatchQueue(label: "session.shell", qos: .userInitiated)

    /// Two defects of the One UI 9 shell on a new desktop are corrected while it settles:
    /// - an implicit SECONDARY_HOME intent may open an app chooser (race in the shell): exactly that task is removed, nothing is chosen;
    /// - windows restored from a display of another size may lie outside of the screen: they are moved back.
    /// Quick checks until the desktop is ready, then at most `late` slower ones for windows that appear late. On the session queue.
    /// After the desktop is ready, windows One UI opens late (a second chooser, a window off the screen) are still handled for ~3.5 s.
    private func settle(display: Int, g: Int, tries: Int, late: Int = 6) {
        guard tries > 0, g == generation else { if g == generation { markDesktopReady() }; return }
        var late = late
        if desktopReady {
            guard late > 0 else { return }
            late -= 1
        }
        // Quick at first: the chooser One UI opens on a new display is removed before it is seen
        work.asyncAfter(deadline: .now() + (desktopReady ? 0.6 : 0.1)) { [self] in
            guard g == generation else { return }
            let adb = self.adb, serial = self.serial
            shellQueue.async { [self] in
                let tasks = AndroidTask.parse((try? adb.shell(serial, Self.taskDump, timeout: 6).stdout) ?? "", display: display)
                var chooser = false
                for t in tasks where t.isHomeChooser {
                    chooser = true
                    _ = try? adb.shell(serial, "am stack remove \(t.id)", timeout: 5)
                    dxlog("removed the home chooser opened by One UI")
                }
                work.async { [self] in
                    guard g == generation else { return }
                    if chooser { chooserRemoved = true }
                    fit(tasks)
                    let launcher = tasks.contains { $0.description.contains("SecondaryLauncher") }
                    if !desktopReady, !chooser, launcher, chooserRemoved || Date().timeIntervalSince(displayCreated) > 1.6 { markDesktopReady() }
                    settle(display: display, g: g, tries: tries - 1, late: late)
                }
            }
        }
    }
    private func markDesktopReady() {
        guard !desktopReady else { return }
        desktopReady = true
        DispatchQueue.main.async { self.onDesktopReady?() }
    }

    private var fitted = Set<Int>()

    /// On the session queue; the resize commands run on the shell queue.
    private func fit(_ tasks: [AndroidTask]) {
        // Once per window: a window that the system keeps outside of the screen is not fought over
        var commands: [String] = []
        for t in tasks where t.isAppWindow && t.visible && !fitted.contains(t.id) {
            if let b = t.bounds, let f = WindowFit.fix(b, display: displaySize, bottomInset: WindowFit.taskbar(dpi: displayDPI)) {
                fitted.insert(t.id)
                commands.append("am task resize \(t.id) \(f.l) \(f.t) \(f.r) \(f.b)")
                dxlog("moved a window back on the screen: \(b) → \(f) on \(displaySize.text)")
            }
        }
        guard !commands.isEmpty else { return }
        let adb = self.adb, serial = self.serial
        shellQueue.async { for c in commands { _ = try? adb.shell(serial, c, timeout: 5) } }
    }

    /// Moves every off-screen window back, at any time.
    public func fitWindows() {
        work.async { [self] in
            guard let id = displayID else { return }
            let adb = self.adb, serial = self.serial, g = generation
            shellQueue.async { [self] in
                let tasks = AndroidTask.parse((try? adb.shell(serial, Self.taskDump, timeout: 6).stdout) ?? "", display: id)
                work.async { [self] in if g == generation { fit(tasks) } }
            }
        }
    }

    private func teardown(restore: Bool) {
        generation += 1
        timers.forEach { $0.cancel() }; timers.removeAll()
        if restore, phoneScreenOff, config.power.restoreScreen { queue.push(.displayPower(true)); Thread.sleep(forTimeInterval: 0.05) }
        queue.close()
        connection?.close(); connection = nil
        audio?.stop(); audio = nil
        decoder = nil
        displayID = nil
        stopRecording(nil)
        if restore {
            phoneScreenOff = false
            let r = state.restore(device: deviceID, serial: serial)
            if !r.failed.isEmpty { dxlog("\(r.failed.count) setting(s) will be restored when the phone is back") }
        }
    }

    // MARK: Streams

    private func lost(_ g: Int, _ error: Error) {
        work.async { [self] in
            guard g == generation else { return }
            fail(error)
        }
    }

    private func startVideo(_ s: SocketStream, _ conn: ScrcpyConnection, _ g: Int) {
        let t = Thread { [weak self] in
            do {
                let id: UInt32 = try s.readBE()
                guard id > 1 else { throw DXError.device(conn.lastError ?? "The phone could not start the video stream") }
                guard let codec = VideoCodec(wireID: id), codec != .av1 else { throw DXError.unsupported("Unsupported video codec") }
                guard let self else { return }
                let d = VideoDecoder(codec: codec, stats: self.stats)
                d.onFrame = { [weak self] f in self?.renderer.mailbox.put(f); self?.frameObserver?(f) }
                d.onSample = { [weak self] in self?.recorder?.append($0) }
                d.onNeedKeyFrame = { [weak self] in self?.requestKeyFrame() }
                self.work.async { if g == self.generation { self.decoder = d } }
                var afterConfig = false, firstFrame = true
                // Fixed-size header read into the same buffer every time; the payload goes straight into a pooled sample buffer
                var header = Data(count: PacketHeader.length)
                while true {
                    try header.withUnsafeMutableBytes { try s.read(into: $0.baseAddress!, count: PacketHeader.length) }
                    switch PacketHeader.parse(header) {
                    case .session(let size, _):
                        self.stats.stream(size: size, codec: codec.title)
                    case let .packet(size, pts, isConfig, key):
                        guard size > 0, size < 64 << 20 else { throw DXError.protocolError("packet size \(size)") }
                        let sent: Int64? = conn.command.extensions ? try s.readBE() : nil
                        if isConfig { d.configure(try s.read(size)); afterConfig = true; continue }
                        guard let packet = d.packet(size: size) else { throw DXError.protocolError("cannot allocate a packet of \(size) bytes") }
                        try s.read(into: packet.bytes, count: size)
                        let now = nowMicros()
                        self.stats.received(bytes: size + 20, at: now)
                        let timing = FrameTiming(pts: pts, encoded: sent, received: now)
                        d.decode(packet, key: key || afterConfig, timing: timing)
                        afterConfig = false
                        if firstFrame { firstFrame = false; self.firstFrame(g) }
                    }
                }
            } catch { self?.lost(g, error) }
        }
        t.name = "video"; t.qualityOfService = .userInteractive
        t.start()
    }

    private func firstFrame(_ g: Int) {
        work.async { [self] in
            guard g == generation else { return }
            policy.reset()
            stats.resetRolling()
            set(.running)
            if config.power.turnScreenOff && connection?.command.arguments.contains("dxm_screen_guard=true") != true && !(config.power.independentFromPhone && info.supportsDesktopDisplay) {
                // The stream must be established first: the phone must be awake when the display is created
                work.asyncAfter(deadline: .now() + 0.8) { [self] in if g == generation { setPhoneScreen(on: false) } }
            }
        }
    }

    private func requestKeyFrame() {
        let now = nowMicros()
        if now - lastKeyRequest > 300_000 { lastKeyRequest = now; queue.push(.requestKeyFrame) }
    }

    private func startAudio(_ s: SocketStream, _ g: Int) {
        do {
            let p = try AudioPlayer(bufferMs: config.audio.bufferMs)
            p.volume = Float(config.audio.volume)
            audio = p
            let t = Thread { // audio errors never stop the session
                guard let id: UInt32 = try? s.readBE(), id > 1 else { dxlog("audio: disabled by the phone"); return }
                // Header and payload buffers are reused from packet to packet
                var header = Data(count: PacketHeader.length)
                var payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 16384, alignment: 16)
                defer { payload.deallocate() }
                while (try? header.withUnsafeMutableBytes { try s.read(into: $0.baseAddress!, count: PacketHeader.length) }) != nil,
                      case let .packet(size, _, cfg, _) = PacketHeader.parse(header), size >= 0, size < 16 << 20 {
                    if size > payload.count {
                        payload.deallocate()
                        payload = .allocate(byteCount: size, alignment: 16)
                    }
                    guard (try? s.read(into: payload.baseAddress!, count: size)) != nil else { break }
                    if !cfg { p.push(UnsafeRawBufferPointer(rebasing: payload[..<size])) }
                }
            }
            t.name = "audio"; t.qualityOfService = .userInteractive
            t.start()
        } catch { dxlog("audio: \(error.localizedDescription)") }
    }

    private func startControl(_ s: SocketStream, _ g: Int) {
        let q = queue
        let w = Thread { [weak self] in
            while let m = q.pop() {
                do { try s.write(m.encode()) } catch { self?.lost(g, error); return }
            }
        }
        w.name = "input"; w.qualityOfService = .userInteractive
        w.start()
        let r = Thread { [weak self] in
            while let m = try? DeviceMessage.read({ try s.read($0) }) {
                guard let self else { return }
                switch m {
                case .clipboard(let text):
                    self.lastSynced = text
                    DispatchQueue.main.async { self.onClipboard?(text) }
                case let .pong(client, device): self.stats.pong(sent: client, device: device, received: Int64(nowMicros()))
                case let .phoneStatus(interactive, locked): self.phonePushed(interactive: interactive, locked: locked, g: g)
                default: break
                }
            }
        }
        r.name = "control"; r.qualityOfService = .userInteractive
        r.start()
    }

    private func createHID() {
        hidDevices.forEach { queue.push(.uhidDestroy(id: $0)) }
        hidDevices = []
        // The server associates the devices with the virtual display (it waits for it), so the pointer never appears on the phone
        if config.input.keyboard == .uhid {
            queue.push(.uhidCreate(id: HIDKeyboard.id, vendor: 0, product: 0, name: "DX Manager Keyboard", descriptor: HIDKeyboard.descriptor))
            hidDevices.append(HIDKeyboard.id)
        }
        if config.input.mouse == .uhid {
            queue.push(.uhidCreate(id: HIDMouse.id, vendor: 0, product: 0, name: "DX Manager Mouse", descriptor: HIDMouse.descriptor))
            hidDevices.append(HIDMouse.id)
        }
    }

    // MARK: Monitoring

    private func every(_ seconds: Double, _ body: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now() + seconds, repeating: seconds)
        t.setEventHandler(handler: body)
        t.resume()
        timers.append(t)
    }

    private func startTimers(_ g: Int) {
        let q = queue, stats = self.stats
        // Clock sync: 4 pings a second while video flows, one every 2 s while the stream is idle (the offset still converges)
        var lastPing = -Double.infinity
        every(0.25) {
            let now = nowMicros()
            guard now - stats.lastReceivedDate < 2_000_000 || now - lastPing >= 2_000_000 else { return }
            lastPing = now
            q.push(.ping(Int64(now)))
        }
        var lastReceived = 0
        every(0.5) { [weak self] in
            guard let self, var c = self.abr else { return }
            // Only the controller inputs (no full snapshot), and only when frames arrived since the last tick
            let x = stats.congestion()
            guard x.received != lastReceived else { return }
            lastReceived = x.received
            if let t = c.update(delay: x.delay, queue: x.queue, now: nowMicros() / 1e6) { self.setBitRate(t); dxlog("adaptive bit rate: \(t / 1_000_000) Mbps") }
            self.abr = c
        }
        // `dumpsys` runs on its own queue: a slow phone must not delay anything else
        let poll = DispatchQueue(label: "poll", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: poll)
        timer.schedule(deadline: .now() + 1.5, repeating: config.power.keepRunningWhenLocked ? 1.5 : 3)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // While the server reports wakefulness and lock itself, dumpsys only refreshes battery and temperature (every 30 s)
            let pushed = Date().timeIntervalSince(self.lastPushedStatus) < 15
            if pushed && Date().timeIntervalSince(self.lastFullPoll) < 30 { return }
            guard let out = try? self.adb.shell(self.serial, PhoneStatus.command, timeout: 8).stdout else { return }
            self.lastFullPoll = Date()
            var p = PhoneStatus.parse(out)
            self.work.async {
                guard g == self.generation else { return }
                if Date().timeIntervalSince(self.lastPushedStatus) < 15 { p.wakefulness = self.phone.wakefulness; p.locked = self.phone.locked }
                self.applyPhone(p, g: g)
            }
        }
        timer.resume()
        timers.append(timer)
    }

    private var lastPushedStatus = Date.distantPast, lastFullPoll = Date.distantPast
    /// Wakefulness and lock pushed by the server as they change (DX Manager device message 101).
    private func phonePushed(interactive: Bool, locked: Bool, g: Int) {
        work.async { [self] in
            guard g == generation else { return }
            lastPushedStatus = Date()
            var p = phone
            p.wakefulness = interactive ? .awake : .asleep
            p.locked = locked
            guard p != phone else { return }
            applyPhone(p, g: g)
        }
    }

    /// On the session queue.
    private func applyPhone(_ p: PhoneStatus, g: Int) {
                let wasLocked = self.phone.locked == true
                self.phone = p
                let guarded = self.connection?.command.arguments.contains("dxm_screen_guard=true") == true
                if self.config.power.keepRunningWhenLocked && self.config.power.manageLockedScreen && !self.config.power.independentFromPhone && !guarded { self.followLock(p, wasLocked: wasLocked) }
                let before = self.current
                let independent = (self.config.power.independentFromPhone || self.config.power.autoSwitch) && self.connection?.command.vdmAssociation != nil
                // With the screen guard a sleeping phone is woken up within a fraction of a second: never pause for that
                let after = SessionRules.afterPoll(before, phone: p, keepRunningWhenLocked: self.config.power.keepRunningWhenLocked, independent: independent || guarded)
                if after != before {
                    self.set(after)
                    if case .paused = after {
                        // Locking the phone turned its screen off; once unlocked, the screen belongs to the person using the phone again
                        self.phoneScreenOff = false
                    }
                    if after == .running { self.queue.push(.resetVideo) }
                }
                DispatchQueue.main.async { self.onInfo?() }
    }

    // MARK: Automatic switching between the desktop display and the independent display

    public private(set) var hostIndependent = false
    private var switching = false

    private static let shellDesk = "dumpsys activity service SystemUIService WMShell desktopmode "

    private func tasks(_ display: Int) -> [AndroidTask] {
        AndroidTask.parse((try? adb.shell(serial, Self.taskDump, timeout: 6).stdout) ?? "", display: display)
    }

    /// Moves the apps of the previous display to the new one, checks the result, then releases the previous display.
    private func finishSwitch(from old: Int, to new: Int, g: Int) {
        let toDesktop = !hostIndependent
        var desk: AndroidTask?
        if toDesktop {
            // The desk of the new display is created by the system shell a moment after the display
            for _ in 0..<12 {
                desk = tasks(new).first { $0.isDesk }
                if desk != nil { break }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        func move(_ t: AndroidTask) {
            if toDesktop, let desk {
                // Straight into the desk, whatever the task was nested in
                _ = try? adb.shell(serial, "am stack move-task \(t.id) \(desk.id) true", timeout: 5)
            } else {
                if t.rootID != nil || t.mode == "freeform" { _ = try? adb.shell(serial, Self.shellDesk + "moveTaskOutOfDesk \(t.id)", timeout: 5) }
                _ = try? adb.shell(serial, "am display move-stack \(t.id) \(new)", timeout: 5)
            }
        }
        let apps = tasks(old).filter(\.isApp)
        apps.forEach(move)
        // Verify: the shell sometimes nests the task in a desk of the old display; one more pass, then the root itself
        var left = tasks(old).filter(\.isApp)
        if !left.isEmpty { left.forEach(move); left = tasks(old).filter(\.isApp) }
        for t in left { _ = try? adb.shell(serial, "am display move-stack \(t.rootID ?? t.id) \(new)", timeout: 5) }
        left = tasks(old).filter(\.isApp)
        if !left.isEmpty { dxlog("\(left.count) app(s) could not be moved: they go to the phone screen") }
        queue.push(.releasePreviousDisplay)
        hidDevices = []
        createHID()
        switching = false
        // The system shell may relocate a desk it does not want on the new display to the phone screen: bring those apps back
        let ids = Set(apps.map(\.id))
        for delay in [0.8, 2.0] {
            work.asyncAfter(deadline: .now() + delay) { [self] in
                guard g == generation, displayID == new, !switching else { return }
                let onPhone = tasks(0).filter { $0.isApp && ids.contains($0.id) }
                guard !onPhone.isEmpty else { return }
                let desk = toDesktop ? tasks(new).first { $0.isDesk } : nil
                for t in onPhone {
                    if let desk { _ = try? adb.shell(serial, "am stack move-task \(t.id) \(desk.id) true", timeout: 5) }
                    else { _ = try? adb.shell(serial, "am display move-stack \(t.rootID ?? t.id) \(new)", timeout: 5) }
                }
                dxlog("brought \(onPhone.count) app(s) back from the phone screen")
            }
        }
        dxlog("moved \(apps.count - left.count) app(s) to the \(toDesktop ? "desktop" : "independent display")")
        if toDesktop { settle(display: new, g: g, tries: 6) }
        let w = work
        w.asyncAfter(deadline: .now() + 0.35) { DispatchQueue.main.async { self.onSwitching?(false) } }
        DispatchQueue.main.async { self.onInfo?() }
    }

    /// Displays left in the window manager by an earlier session (released virtual device displays): their apps go back to the phone.
    private func rescueOrphans() {
        let dump = (try? adb.shell(serial, "dumpsys activity activities", timeout: 8).stdout) ?? ""
        let live = Set(AndroidDisplay.parse((try? adb.shell(serial, "dumpsys display", timeout: 8).stdout) ?? "").map(\.id))
        guard !live.isEmpty else { return }
        var done = Set<Int>()
        for d in Set(DisplayList.windowManager(dump)) where d != 0 && !live.contains(d) {
            for t in AndroidTask.parse(dump, display: d).filter(\.isApp) where done.insert(t.rootID ?? t.id).inserted {
                _ = try? adb.shell(serial, "am display move-stack \(t.rootID ?? t.id) 0", timeout: 5)
            }
        }
        if !done.isEmpty { dxlog("\(done.count) app(s) left on removed displays moved to the phone screen") }
    }

    private var lockedSince: Double?
    private var lastWake: Double?

    private func followLock(_ p: PhoneStatus, wasLocked: Bool) {
        let now = nowMicros() / 1e6
        if p.locked == true {
            if !wasLocked {
                // Locking lights the lock screen of the phone
                lockedSince = now; phoneScreenOff = false
            }
        } else { lockedSince = nil; lastWake = nil } // unlocked by its owner
        let asleep = p.wakefulness == .asleep || p.wakefulness == .dozing
        switch SessionRules.lockAction(phone: p, panelOff: phoneScreenOff, lockedFor: lockedSince.map { now - $0 }, sinceWake: lastWake.map { now - $0 }) {
        case .wake:
            lastWake = now
            // The phone went to sleep (power button): DeX can only live while it is awake. It wakes up on its lock screen.
            _ = try? adb.shell(serial, "input keyevent KEYCODE_WAKEUP", timeout: 5)
            lockedSince = now; phoneScreenOff = false
            queue.push(.resetVideo)
            dxlog("phone asleep: woken up on its lock screen to keep DeX running")
        case .none where asleep && lastWake != nil:
            dxlog("phone turned off again by its owner: DeX waits until it is switched on")
        case .blankPanel:
            queue.push(.displayPower(false)); phoneScreenOff = true
            dxlog("phone locked: panel switched off")
        case .none: break
        }
        DispatchQueue.main.async { self.onInfo?() }
    }

    private func setBitRate(_ b: Int) { queue.push(.setBitRate(b)); stats.target(bitRate: b) }

    // MARK: Commands

    public func send(_ m: ControlMessage) { queue.push(m) }
    public var controlQueueDepth: Int { queue.depth }
    public var coalescedEvents: Int { queue.coalesced }
    public var audioBufferedMs: Double? { audio?.bufferedMs }
    public var audioUnderruns: Int { audio?.underruns ?? 0 }

    public func setPhoneScreen(on: Bool) {
        work.async { [self] in
            queue.push(.displayPower(on))
            phoneScreenOff = !on
            DispatchQueue.main.async { self.onInfo?() }
        }
    }

    /// Called while the Mac window is resized; the server debounces and adapts the Android display.
    public func windowResized(_ size: PixelSize, scale: Double) {
        work.async { [self] in
            guard size != wantedSize || scale != backing else { return }
            wantedSize = size; backing = scale
            applyWantedSize()
        }
    }
    /// On the session queue: the display takes the size of the window (match-window resolution).
    private func applyWantedSize() {
        guard current == .running, config.display.resolutionMode == .matchWindow, config.display.mode != .overlay else { return }
        let s = DisplayMath.displaySize(backing: wantedSize, retina: config.display.retinaScaling, scale: backing, maxSide: config.video.maxStreamSide, shellScale: config.display.shellScale)
        if s != displaySize {
            displaySize = s; queue.push(.resizeDisplay(s))
            let g = generation
            work.asyncAfter(deadline: .now() + 1.2) { [self] in if g == generation, s == displaySize { fitWindows() } }
        }
    }

    public func sendClipboard(_ text: String, paste: Bool = false) {
        guard paste || text != lastSynced else { return }
        lastSynced = text
        queue.push(.setClipboard(sequence: 0, paste: paste, text: text))
    }

    public func setVolume(_ v: Double) { work.async { self.config.audio.volume = v; self.audio?.volume = Float(v) } }

    public func startRecording(to url: URL) throws {
        let r = try Recorder(url: url)
        work.async { self.recorder = r; self.queue.push(.requestKeyFrame) }
    }
    public var isRecording: Bool { recorder != nil }
    public func stopRecording(_ done: ((URL?) -> Void)?) {
        guard let r = recorder else { done?(nil); return }
        recorder = nil
        r.finish { u in DispatchQueue.main.async { done?(u) } }
    }

    public func screenshot(to url: URL) throws {
        guard let b = renderer.currentBuffer() else { throw DXError.device("No image yet") }
        try Screenshot.save(b, to: url)
    }

    public func pushFile(_ url: URL, folder: String, progress: @escaping (Double) -> Void, done: @escaping (Error?) -> Void) {
        let serial = self.serial, adb = self.adb
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let path = folder + url.lastPathComponent
                try adb.push(serial, file: url, to: path) { p in DispatchQueue.main.async { progress(p) } }
                self?.queue.push(.scanFile(path))
                DispatchQueue.main.async { done(nil) }
            } catch { DispatchQueue.main.async { done(error) } }
        }
    }

    // MARK: Mac-side taskbar (while One UI hides its own over the keyguard)

    /// Launchable apps with labels and icons, read with the server jar of this session.
    public func loadLauncherApps(_ done: @escaping ([LauncherApp]) -> Void) {
        // The running server deletes its jar at start: a copy is pushed for the read and removed after it
        let adb = self.adb, serial = self.serial, jar = serverData, path = LauncherApp.remotePath
        DispatchQueue.global(qos: .utility).async {
            var apps: [LauncherApp] = []
            if (try? adb.push(serial, data: jar, to: path)) != nil {
                apps = LauncherApp.parse((try? adb.shell(serial, LauncherApp.command(serverPath: path) + "; rm -f " + path, timeout: 30).stdout) ?? "")
            }
            DispatchQueue.main.async { done(apps) }
        }
    }
    /// App windows on the DeX display, minimized ones included.
    public func runningApps(_ done: @escaping ([RunningApp]) -> Void) {
        work.async { [self] in
            guard let id = displayID else { DispatchQueue.main.async { done([]) }; return }
            let adb = self.adb, serial = self.serial
            DispatchQueue.global(qos: .utility).async {
                let apps = RunningApp.parse((try? adb.shell(serial, RunningApp.command, timeout: 6).stdout) ?? "", display: id)
                DispatchQueue.main.async { done(apps) }
            }
        }
    }
    /// The app window in full immersive mode on the DeX display, if any.
    public func immersiveApp(_ done: @escaping (AndroidTask?) -> Void) {
        work.async { [self] in
            guard let id = displayID else { DispatchQueue.main.async { done(nil) }; return }
            let adb = self.adb, serial = self.serial
            DispatchQueue.global(qos: .userInitiated).async {
                let ids = ImmersiveApps.parse((try? adb.shell(serial, ImmersiveApps.shellDump, timeout: 6).stdout) ?? "")
                let tasks = ids.isEmpty ? [] : AndroidTask.parse((try? adb.shell(serial, Self.taskDump, timeout: 6).stdout) ?? "", display: id)
                let task = tasks.first { ids.contains($0.id) }
                DispatchQueue.main.async { done(task) }
            }
        }
    }
    /// Shows the header of an app window in full immersive mode again (a normal window).
    public func exitImmersive(_ task: AndroidTask, done: (() -> Void)? = nil) {
        let adb = self.adb, serial = self.serial
        DispatchQueue.global(qos: .userInitiated).async {
            if let desk = task.rootID { _ = try? adb.shell(serial, ImmersiveApps.exitCommand(task: task.id, desk: desk), timeout: 10) }
            DispatchQueue.main.async { done?() }
        }
    }
    /// Closes the app window in front on the DeX display (like its close button).
    public func closeFrontApp(done: (() -> Void)? = nil) {
        work.async { [self] in
            guard let id = displayID else { DispatchQueue.main.async { done?() }; return }
            let adb = self.adb, serial = self.serial
            DispatchQueue.global(qos: .userInitiated).async {
                let tasks = AndroidTask.parse((try? adb.shell(serial, Self.taskDump, timeout: 6).stdout) ?? "", display: id)
                if let front = tasks.first(where: { $0.isApp && $0.visible }) { _ = try? adb.shell(serial, "am stack remove \(front.id)") }
                DispatchQueue.main.async { done?() }
            }
        }
    }

    /// Whether DeX hides its own taskbar right now (an app in front hid the system bars).
    public func deXTaskbarHidden(_ done: @escaping (Bool) -> Void) {
        work.async { [self] in
            guard let id = displayID else { DispatchQueue.main.async { done(false) }; return }
            let adb = self.adb, serial = self.serial
            DispatchQueue.global(qos: .utility).async {
                let hidden = DeXTaskbarVisibility.hidden((try? adb.shell(serial, DeXTaskbarVisibility.command, timeout: 6).stdout) ?? "", display: id)
                DispatchQueue.main.async { done(hidden) }
            }
        }
    }

    /// Home of the DeX taskbar: every window of the desk is minimized (the HOME key goes to the lock screen while the phone is locked).
    public func minimizeAll(done: (() -> Void)? = nil) {
        work.async { [self] in
            guard let id = displayID else { DispatchQueue.main.async { done?() }; return }
            let adb = self.adb, serial = self.serial
            DispatchQueue.global(qos: .userInitiated).async {
                _ = try? adb.shell(serial, ImmersiveApps.desktopCommand + "minimizeAll \(id)", timeout: 6)
                DispatchQueue.main.async { done?() }
            }
        }
    }

    /// A key press for the DeX display (home, back, recents).
    public func press(keycode: Int32) {
        queue.push(.key(down: true, code: keycode, repeat: 0, meta: 0))
        queue.push(.key(down: false, code: keycode, repeat: 0, meta: 0))
    }

    public func launch(component: String, profile: AppProfile, completion: @escaping (Error?) -> Void) {
        work.async { [self] in
            do {
                guard let id = displayID else { throw DXError.device("DeX is not running") }
                let package = String(component.split(separator: "/").first ?? "")
                if profile == .forceResizable {
                    try state.setCompat(device: deviceID, serial: serial, change: AppLauncher.forceResizeChange, package: package, enabled: true)
                }
                let r = try adb.shell(serial, AppLauncher.command(component: component, display: id, profile: profile))
                guard r.ok, !r.stdout.contains("Error") else { throw DXError.device(r.stdout + r.stderr) }
                if profile != .standard {
                    Thread.sleep(forTimeInterval: 0.7)
                    let dump = try adb.shell(serial, Self.taskDump, timeout: 6).stdout
                    let tasks = AndroidTask.parse(dump, display: id)
                    let shellCommand = "dumpsys activity service SystemUIService WMShell desktopmode "
                    if let task = tasks.first(where: { $0.description.contains(package) && !$0.isDesk }) {
                        if profile == .fullscreen {
                            // `am start --windowingMode 1` is ignored by the One UI 9 desktop when the app already has a window
                            if task.mode != "fullscreen" { _ = try adb.shell(serial, shellCommand + "moveTaskOutOfDesk \(task.id)") }
                        } else {
                            if task.mode != "freeform", let desk = tasks.first(where: { $0.isDesk }) {
                                _ = try adb.shell(serial, shellCommand + "moveTaskToDesk \(task.id) \(desk.id)")
                                Thread.sleep(forTimeInterval: 0.6)
                            }
                            if let b = AppLauncher.bounds(profile: profile, display: displaySize, dpi: displayDPI) {
                                _ = try adb.shell(serial, "am task resize \(task.id) \(b.l) \(b.t) \(b.r) \(b.b)")
                            }
                        }
                    }
                }
                DispatchQueue.main.async { completion(nil) }
            } catch { DispatchQueue.main.async { completion(error) } }
        }
    }

    public func metrics() -> [Metric] {
        let s = stats.snapshot(now: nowMicros())
        return [
            Metric("Presented frame rate", s.fps, "fps", .measured), Metric("Video bit rate", s.bitRate / 1e6, "Mbps", .measured),
            Metric("Target bit rate", Double(s.targetBitRate) / 1e6, "Mbps", .measured),
            Metric("Android frame → encoder output", s.encode, "ms", .measured),
            Metric("Encoder output → Mac", s.transport, "ms", .estimated), Metric("Decoding", s.decode, "ms", .measured),
            Metric("Decoded → on screen", s.present, "ms", .measured),
            Metric("Android frame → on screen (median)", s.total, "ms", .estimated), Metric("Android frame → on screen (p95)", s.totalP95, "ms", .estimated),
            Metric("Clock uncertainty", s.clockUncertainty, "ms", .measured), Metric("Control round trip", s.rtt, "ms", .measured),
            Metric("Superseded frames", Double(s.droppedStale), "", .measured), Metric("Decode errors", Double(s.decodeErrors), "", .measured),
            Metric("Decoder queue", Double(s.decodeQueue), "", .measured), Metric("Input queue", Double(queue.depth), "", .measured),
            Metric("Audio buffer", audioBufferedMs, "ms", .measured),
            Metric("Process CPU", ProcessMetrics.cpuPercent(), "%", .measured), Metric("Process memory", ProcessMetrics.memoryMB(), "MB", .measured),
            Metric("GPU usage", nil, "%", .unavailable),
            Metric("Phone battery temperature", phone.batteryTemperature, "°C", .measured),
            Metric("Session", Date().timeIntervalSince(s.started), "s", .measured),
        ]
    }
}

public enum ProcessMetrics {
    public static func memoryMB() -> Double? {
        var i = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return r == KERN_SUCCESS ? Double(i.phys_footprint) / 1_048_576 : nil
    }
    private static var last: (cpu: Double, wall: Double)?
    public static func cpuPercent() -> Double? {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return nil }
        let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        let wall = ProcessInfo.processInfo.systemUptime
        defer { last = (cpu, wall) }
        guard let l = last, wall - l.wall > 0.05 else { return nil }
        return (cpu - l.cpu) / (wall - l.wall) * 100
    }
}

extension Session {
    /// Bench only: observe decoded frames.
    public func observeFrames(_ f: @escaping (DecodedFrame) -> Void) { frameObserver = f }
}
