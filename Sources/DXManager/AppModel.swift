import SwiftUI
import AppKit
import DXCore
import DXEngine
import UserNotifications

struct Bundled {
    static var resources: URL {
        if let r = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: r.appendingPathComponent("scrcpy-server").path) { return r }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
    }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static func adbPath(_ custom: String) -> String? {
        let home = NSHomeDirectory()
        return [custom, resources.appendingPathComponent("adb").path, "/opt/homebrew/bin/adb", "/usr/local/bin/adb", home + "/Library/Android/sdk/platform-tools/adb"]
            .first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var settings: AppSettings { didSet { settingsChanged(oldValue) } }
    @Published var devices: [ADBDevice] = []
    @Published var infos: [String: DeviceInfo] = [:]
    @Published var selected: String?
    @Published var state: SessionState = .idle
    @Published var phoneScreenOff = false
    @Published var alert: String?
    @Published var metrics: [Metric] = []
    @Published var apps: [AppEntry] = []
    @Published var launchers: [String: String] = [:]
    @Published var pending: [SettingChange] = []
    @Published var adbError: String?
    @Published var mdns: [MDNSService] = []
    @Published var recording = false
    @Published var notes: [String] = []
    /// Mac-side taskbar while the phone is locked (One UI hides the DeX taskbar over the keyguard)
    /// Quitting: macOS takes windows out of full screen on the way out, which is not the person's choice
    var quitting = false
    @Published var phoneLocked = false
    @Published var launcherApps: [LauncherApp] = []
    /// The list of apps could not be read from the phone (the grid offers to try again instead of spinning)
    @Published var launcherAppsFailed = false
    /// Section the settings window opens on (e.g. Connection from "Wi-Fi pairing…")
    @Published var settingsSection: String?
    @Published var runningApps: [RunningApp] = []
    private var runningTimer: Timer?

    let store = SettingsStore(url: SettingsStore.defaultDirectory.appendingPathComponent("settings.json"))
    let journal = StateJournal(url: SettingsStore.defaultDirectory.appendingPathComponent("journal.json"))
    private(set) var adb: ADBClient
    private(set) var deviceState: DeviceStateManager
    private(set) var session: Session?
    private(set) var window: SessionWindowController?
    private var metricTimer: Timer?
    private var tracker: SocketStream?
    private var autoConnected = false

    private init() {
        let s = store.load()
        settings = s
        L10n.language = s.language
        adb = ADBClient(adbPath: Bundled.adbPath(s.adbPath))
        deviceState = DeviceStateManager(adb: adb, journal: journal)
        applyTheme()
        track()
    }

    // MARK: Settings

    private func settingsChanged(_ old: AppSettings) {
        guard old != settings else { return }
        L10n.language = settings.language
        try? store.save(settings)
        if old.theme != settings.theme { applyTheme() }
        if old.session != settings.session { session?.apply(settings.session); notes = session?.notes ?? [] }
        // Applied at once, also while the DeX window is not the key window (its clipboard timer is paused then)
        if old.session.input != settings.session.input { window?.updateInput(settings.session.input) }
        if old.alwaysOnTop != settings.alwaysOnTop { window?.setAlwaysOnTop(settings.alwaysOnTop) }
        if old.showHUD != settings.showHUD { window?.setHUD(settings.showHUD) }
        if old.adbPath != settings.adbPath { adb = ADBClient(adbPath: Bundled.adbPath(settings.adbPath)); deviceState = DeviceStateManager(adb: adb, journal: journal) }
    }
    private func applyTheme() {
        NSApplication.shared.appearance = settings.theme == .light ? NSAppearance(named: .aqua) : settings.theme == .dark ? NSAppearance(named: .darkAqua) : nil
    }
    var profile: PerformanceProfile {
        get { settings.session.profile }
        set { settings.session = settings.session.applyingProfile(newValue) }
    }
    /// Any manual change of a video parameter switches to the Custom profile.
    func customize(_ change: (inout SessionConfig) -> Void) {
        var c = settings.session
        change(&c)
        if c.video != settings.session.video { c.profile = .custom }
        settings.session = c
    }

    // MARK: Devices

    private func track() {
        let adb = self.adb
        Thread.detachNewThread { [weak self] in
            while true {
                do {
                    try adb.ensureServer()
                    DispatchQueue.main.async { self?.adbError = nil }
                    try adb.trackDevices({ s in DispatchQueue.main.async { self?.tracker = s } }) { list in
                        DispatchQueue.main.async { self?.update(list) }
                    }
                } catch {
                    let missing = adb.adbPath == nil
                    DispatchQueue.main.async {
                        guard case DXError.adbServerUnavailable = error else { return }
                        self?.adbError = missing
                            ? tr("adb not found. Install it with “brew install android-platform-tools”, then restart DX Manager.",
                                 "adb не найден. Установите его командой «brew install android-platform-tools» и перезапустите DX Manager.")
                            : error.localizedDescription
                        self?.update([])
                    }
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private func update(_ list: [ADBDevice]) {
        devices = list
        if selected == nil || !list.contains(where: { $0.serial == selected }) { selected = (list.first { $0.isReady } ?? list.first)?.serial }
        for d in list where d.isReady && infos[d.serial] == nil {
            let adb = self.adb, state = deviceState
            DispatchQueue.global(qos: .userInitiated).async {
                guard let i = try? DeviceInfo.load(adb, serial: d.serial) else { return }
                let id = i.hardwareSerial.isEmpty ? d.serial : i.hardwareSerial
                DispatchQueue.main.async {
                    self.infos[d.serial] = i
                    self.settings.remember(i, serial: d.serial)
                    self.pending = self.journal.pending(id)
                    // Values left behind by a crash are put back as soon as the phone is seen again, unless a session is using them
                    if self.session == nil, self.pending.contains(where: { $0.temporary }) {
                        DispatchQueue.global().async {
                            let r = state.restore(device: id, serial: d.serial)
                            DispatchQueue.main.async {
                                self.pending = self.journal.pending(id)
                                if !r.restored.isEmpty { dxlog("restored \(r.restored.count) phone setting(s) after an abnormal exit") }
                            }
                        }
                    }
                    if self.settings.connectOnLaunch && !self.autoConnected { self.autoConnected = true; self.connect() }
                }
            }
        }
    }

    var selectedDevice: ADBDevice? { devices.first { $0.serial == selected } }
    var selectedInfo: DeviceInfo? { selected.flatMap { infos[$0] } }

    // MARK: Session

    func connect() {
        guard session == nil else { window?.showWindow(nil); return }
        guard let d = selectedDevice else { alert = tr("No phone found. Connect it by USB or Wi-Fi.", "Телефон не найден. Подключите его по USB или Wi-Fi."); return }
        guard d.isReady else {
            alert = d.state == "unauthorized" ? tr("Allow USB debugging on the phone screen.", "Разрешите отладку по USB на экране телефона.") : tr("The phone is not ready (\(d.state)).", "Телефон не готов (\(d.state)).")
            return
        }
        if let info = infos[d.serial] { open(d, info); return }
        let adb = self.adb
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try DeviceInfo.load(adb, serial: d.serial) }
            DispatchQueue.main.async {
                switch r {
                case .success(let i): self.infos[d.serial] = i; self.open(d, i)
                case .failure(let e): self.alert = e.localizedDescription
                }
            }
        }
    }

    private func open(_ d: ADBDevice, _ info: DeviceInfo) {
        guard session == nil else { return }
        do {
            let server = try Data(contentsOf: Bundled.resources.appendingPathComponent("scrcpy-server"))
            let w = SessionWindowController(model: self, title: info.displayName)
            let s = try Session(adb: adb, state: deviceState, serverData: server, info: info, serial: d.serial, config: settings.session,
                                size: w.backingSize, backingScale: w.backingScale)
            session = s; window = w
            s.onState = { [weak self] st in self?.stateChanged(st) }
            s.onInfo = { [weak self] in
                self?.phoneScreenOff = self?.session?.phoneScreenOff ?? false; self?.notes = self?.session?.notes ?? []
                self?.updateLockedTaskbar()
            }
            s.onClipboard = { [weak w] text in w?.receiveClipboard(text) }
            s.onSwitching = { [weak w] on in w?.setSwitching(on) }
            s.onDesktopReady = { [weak w] in w?.desktopReady() }
            w.attach(s)
            w.showWindow(nil)
            w.setAlwaysOnTop(settings.alwaysOnTop)
            w.setHUD(settings.showHUD)
            // Opens the way it was left: in full screen if the last DeX window was
            if settings.fullscreenOnConnect { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak w] in w?.enterFullScreen() } }
            _ = ProcessMetrics.cpuPercent()
            metricTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshMetrics() } }
            s.start()
        } catch { alert = error.localizedDescription; session = nil; window = nil }
    }

    private func stateChanged(_ s: SessionState) {
        state = s
        window?.show(state: s)
        updateLockedTaskbar()
        if case .failed(let m) = s {
            alert = m
            endSession()
        }
    }

    func disconnect(_ done: (() -> Void)? = nil) {
        guard let s = session else { done?(); return }
        s.stop { [weak self] in self?.endSession(); done?() }
    }

    private func endSession() {
        metricTimer?.invalidate(); metricTimer = nil
        runningTimer?.invalidate(); runningTimer = nil; phoneLocked = false; runningApps = []
        window?.detachAndClose(); window = nil
        session?.onState = nil
        session?.renderer.stop()
        session = nil
        metrics = []; phoneScreenOff = false; recording = false
        if case .failed = state {} else { state = .stopped }
        if let d = selectedInfo { pending = journal.pending(d.hardwareSerial) }
    }

    func reconnect() { if let session { session.reconnect() } else { connect() } }
    func togglePhoneScreen() { session?.setPhoneScreen(on: phoneScreenOff) }

    /// Moves the running session to the other transport of the same phone.
    func switchTransport() {
        guard let info = session?.info ?? selectedInfo, let serial = session?.serial ?? selected else { return }
        let adb = self.adb, currentWiFi = ADBDevice(serial: serial, state: "device", model: "").transport == .wifi
        let id = info.hardwareSerial, endpoint = settings.trusted.first { $0.id == id }?.lastEndpoint
        DispatchQueue.global(qos: .userInitiated).async {
            func other() -> ADBDevice? {
                ((try? adb.devices()) ?? []).first { d in
                    d.isReady && (d.transport == .wifi) != currentWiFi && (d.serial == id || ((try? adb.output(d.serial, "getprop ro.serialno")) == id))
                }
            }
            var target = other()
            if target == nil && !currentWiFi {
                for s in ((try? adb.mdnsServices()) ?? []) where s.type.contains("connect") && s.name.contains(id) { _ = try? adb.connectWireless(s.endpoint) }
                target = other()
                if target == nil, let endpoint { _ = try? adb.connectWireless(endpoint); target = other() }
            }
            DispatchQueue.main.async {
                guard let target else {
                    self.alert = currentWiFi ? tr("Plug the phone in by USB first.", "Сначала подключите телефон по USB.")
                        : tr("The phone was not found over Wi-Fi. Pair it in Settings → Connection.", "Телефон не найден по Wi-Fi. Выполните сопряжение: Настройки → Подключение.")
                    return
                }
                self.selected = target.serial
                self.session?.reconnect(to: target.serial)
            }
        }
    }

    // MARK: Wireless

    func pair(_ endpoint: String, code: String, done: @escaping (String) -> Void) {
        let adb = self.adb
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try adb.ensureServer(); return try adb.pair(endpoint, code: code) }
            DispatchQueue.main.async { switch r { case .success: done(tr("Paired. Now connect.", "Сопряжено. Теперь подключитесь.")); case .failure(let e): done(e.localizedDescription) } }
        }
    }
    func connectWireless(_ endpoint: String, done: @escaping (String) -> Void) {
        let adb = self.adb
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try adb.ensureServer(); return try adb.connectWireless(endpoint) }
            DispatchQueue.main.async { switch r { case .success: done(tr("Connected.", "Подключено.")); self.selected = endpoint; case .failure(let e): done(e.localizedDescription) } }
        }
    }
    func refreshMDNS() {
        let adb = self.adb
        DispatchQueue.global().async { let m = (try? adb.mdnsServices()) ?? []; DispatchQueue.main.async { self.mdns = m } }
    }

    // MARK: Apps

    func loadApps() {
        guard let serial = session?.serial ?? selected else { return }
        let adb = self.adb
        DispatchQueue.global(qos: .userInitiated).async {
            let out = (try? adb.shell(serial, "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER", timeout: 20).stdout) ?? ""
            let third = Set(((try? adb.shell(serial, "pm list packages -3").stdout) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "package:", with: "") })
            var seen = Set<String>(), list: [AppEntry] = [], comps: [String: String] = [:]
            for l in AppEntry.parseLaunchers(out) where seen.insert(l.package).inserted {
                list.append(AppEntry(package: l.package, label: l.package, system: !third.contains(l.package))); comps[l.package] = l.activity
            }
            list.sort { ($0.system ? 1 : 0, $0.package) < ($1.system ? 1 : 0, $1.package) }
            DispatchQueue.main.async { self.apps = list; self.launchers = comps }
        }
    }
    func launch(_ app: AppEntry) {
        guard let c = launchers[app.package] else { return }
        guard let session else { alert = tr("Start DeX first.", "Сначала запустите DeX."); return }
        session.launch(component: c, profile: settings.appProfiles[app.package] ?? .standard) { [weak self] e in
            if let e { self?.alert = e.localizedDescription }
            if let i = self?.session?.info { self?.pending = self?.journal.pending(i.hardwareSerial) ?? [] }
        }
    }
    // MARK: Taskbar while the phone is locked

    private func updateLockedTaskbar() {
        let on = state == .running && session?.phone.locked == true
        guard on != phoneLocked else { return }
        phoneLocked = on
        window?.setLockedTaskbar(on)
        runningTimer?.invalidate(); runningTimer = nil
        guard on else { return }
        if launcherApps.isEmpty { reloadLauncherApps() }
        refreshRunningApps()
        runningTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pollRunningApps() } }
    }
    /// Size of the DeX taskbar and desktop in percent (DeX reconnects to apply it).
    var interfaceScale: Binding<Int> {
        Binding(get: { self.settings.session.display.shellScale }, set: { self.settings.session.display.shellScale = $0 })
    }
    /// Metrics are only computed while someone can see them (diagnostics overlay or the main window): every update re-lays out SwiftUI.
    private func refreshMetrics() {
        let mainVisible = NSApp.windows.contains { $0.identifier?.rawValue == "main" && $0.isVisible && $0.occlusionState.contains(.visible) }
        guard settings.showHUD || mainVisible else { return }
        let m = session?.metrics() ?? []
        if m != metrics { metrics = m }
    }
    /// Timer tick: two shell commands on the phone, so only while the Mac-side taskbar is wanted and the DeX window can be seen.
    private func pollRunningApps() {
        guard phoneLocked, window?.isDeXVisible == true else { return }
        refreshRunningApps()
    }
    private var loadingLauncherApps = false
    func reloadLauncherApps() {
        guard !loadingLauncherApps, let session else { return }
        loadingLauncherApps = true; launcherAppsFailed = false
        session.loadLauncherApps { [weak self] apps in
            guard let self else { return }
            self.loadingLauncherApps = false
            if apps.isEmpty { self.launcherAppsFailed = true } else { self.launcherApps = apps }
        }
    }
    func refreshRunningApps() {
        session?.runningApps { [weak self] apps in if self?.runningApps != apps { self?.runningApps = apps } }
        // Like the DeX taskbar: out of the way while an app shows something in full screen
        if phoneLocked { session?.deXTaskbarHidden { [weak self] hidden in self?.window?.setLockedTaskbarSuppressed(hidden) } }
    }
    func open(_ app: LauncherApp) { start(app.component, profile: settings.appProfiles[app.package] ?? .standard) }
    /// Brings an app window to the front (a minimized one comes back).
    func focus(_ app: RunningApp) { start(app.component, profile: .standard) }
    private func start(_ component: String, profile: AppProfile) {
        session?.launch(component: component, profile: profile) { [weak self] e in
            if let e { self?.alert = e.localizedDescription }
            self?.refreshRunningApps()
        }
    }
    /// Header of an app window in full immersive mode shown again (normal window).
    func exitImmersive() {
        session?.immersiveApp { [weak self] task in
            guard let task else { return }
            self?.session?.exitImmersive(task) { self?.refreshRunningApps() }
        }
    }
    func closeFrontApp() { session?.closeFrontApp { [weak self] in self?.refreshRunningApps() } }
    func icon(for package: String) -> NSImage? { launcherApps.first { $0.package == package }?.icon.flatMap { NSImage(data: $0) } }
    func label(for package: String) -> String {
        if let l = launcherApps.first(where: { $0.package == package })?.label { return l }
        // A task may be named by its affinity ("com.android.settings.root"): the app whose package starts it, longest first
        if let l = launcherApps.filter({ package.hasPrefix($0.package + ".") }).max(by: { $0.package.count < $1.package.count })?.label { return l }
        if launcherApps.isEmpty, session != nil, !launcherAppsFailed { reloadLauncherApps() }
        return package
    }
    /// Home of the Mac-side taskbar: minimizes every window, like the DeX taskbar.
    func showDesktop() { session?.minimizeAll { [weak self] in self?.refreshRunningApps() } }
    func pressKey(_ code: Int32) { session?.press(keycode: code); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshRunningApps() } }

    func restorePhone() {
        guard let i = selectedInfo, let serial = selected else { return }
        let st = deviceState
        DispatchQueue.global().async {
            let r = st.restore(device: i.hardwareSerial, serial: serial, includePersistent: true)
            DispatchQueue.main.async {
                self.pending = self.journal.pending(i.hardwareSerial)
                self.alert = r.failed.isEmpty ? tr("Phone settings restored: \(r.restored.count)", "Настройки телефона восстановлены: \(r.restored.count)") : tr("Could not restore \(r.failed.count) setting(s).", "Не удалось восстановить: \(r.failed.count)")
            }
        }
    }

    // MARK: Tools

    private func stamp() -> String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; return f.string(from: Date()) }
    private func folder(_ d: FileManager.SearchPathDirectory) -> URL { FileManager.default.urls(for: d, in: .userDomainMask)[0] }
    func screenshot() {
        guard let session else { return }
        let u = folder(.picturesDirectory).appendingPathComponent("DeX \(stamp()).png")
        do { try session.screenshot(to: u); NSWorkspace.shared.activateFileViewerSelecting([u]) } catch { alert = error.localizedDescription }
    }
    func toggleRecording() {
        guard let session else { return }
        if session.isRecording {
            session.stopRecording { [weak self] u in self?.recording = false; if let u { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
        } else {
            do { try session.startRecording(to: folder(.moviesDirectory).appendingPathComponent("DeX \(stamp()).mp4")); recording = true } catch { alert = error.localizedDescription }
        }
    }
    func report() -> String {
        DiagnosticsReport.build(appVersion: Bundled.version, os: ProcessInfo.processInfo.operatingSystemVersionString, device: session?.info ?? selectedInfo,
                                config: settings.session, stats: session?.stats.snapshot(now: nowMicros()), metrics: metrics, phone: session?.phone, log: LogStore.shared.text)
    }
    func exportReport() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "DX Manager \(stamp()).md"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try report().write(to: u, atomically: true, encoding: .utf8) } catch { alert = error.localizedDescription }
    }
}
