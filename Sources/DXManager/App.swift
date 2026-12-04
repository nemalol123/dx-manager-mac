import SwiftUI
import AppKit
import DXCore
import DXEngine

@main
struct DXManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var model = AppModel.shared

    var body: some Scene {
        Window("DX Manager", id: "main") {
            MainView().environmentObject(model).frame(minWidth: 620, minHeight: 460)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 720, height: 520)
        .commands { AppCommands(model: model) }

        Window(tr("Settings", "Настройки"), id: "settings") {
            SettingsView().environmentObject(model).frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 860, height: 600)

        MenuBarExtra(isInserted: Binding(get: { model.settings.showMenuBar }, set: { if model.settings.showMenuBar != $0 { model.settings.showMenuBar = $0 } })) {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.state == .running ? "display.and.arrow.down" : "display")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminating = false
    private var signals: [DispatchSourceSignal] = []

    func applicationWillFinishLaunching(_ n: Notification) {
        // DXM_LOG=1: the session log also goes to stderr (diagnostics from a terminal)
        if ProcessInfo.processInfo.environment["DXM_LOG"] == "1" { LogStore.shared.onAppend = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) } }
        // One instance only: a second one would fight over the phone and overwrite the settings
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me }) {
            other.activate()
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        // A terminated application still puts the phone back
        for s in [SIGTERM, SIGINT, SIGHUP] {
            signal(s, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
            // Not from inside the main-queue callout: terminate waits in a nested run loop for replies that also go through the main queue
            src.setEventHandler { RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) } }
            src.resume(); signals.append(src)
        }
    }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating, AppModel.shared.session != nil else { return .terminateNow }
        terminating = true
        AppModel.shared.quitting = true
        AppModel.shared.disconnect { DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { app.reply(toApplicationShouldTerminate: true) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { app.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(tr("Settings…", "Настройки…")) { openWindow(id: "settings") }.keyboardShortcut(",")
        }
        CommandMenu("DeX") {
            Button(tr("Connect", "Подключить")) { model.connect() }.keyboardShortcut("k", modifiers: [.command, .option]).disabled(model.session != nil)
            Button(tr("Disconnect", "Отключить")) { model.disconnect() }.keyboardShortcut("d", modifiers: [.command, .option]).disabled(model.session == nil)
            Button(tr("Reconnect", "Переподключить")) { model.reconnect() }.keyboardShortcut("r", modifiers: [.command, .option])
            Button(tr("Switch USB / Wi-Fi", "Переключить USB / Wi-Fi")) { model.switchTransport() }.keyboardShortcut("w", modifiers: [.command, .option])
            Divider()
            Button(model.phoneScreenOff ? tr("Turn Phone Screen On", "Включить экран телефона") : tr("Turn Phone Screen Off", "Выключить экран телефона")) { model.togglePhoneScreen() }
                .keyboardShortcut("p", modifiers: [.command, .option]).disabled(model.state != .running)
            Button(tr("Screenshot", "Снимок экрана")) { model.screenshot() }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(model.state != .running)
            Button(model.recording ? tr("Stop Recording", "Остановить запись") : tr("Record", "Записать")) { model.toggleRecording() }
                .keyboardShortcut("v", modifiers: [.command, .option]).disabled(model.state != .running)
            Button(tr("Show App Window Header", "Показать заголовок окна приложения")) { model.exitImmersive() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(model.state != .running)
            Button(tr("Close App in Front", "Закрыть приложение на переднем плане")) { model.closeFrontApp() }
                .keyboardShortcut(.delete, modifiers: [.command, .option]).disabled(model.state != .running)
            Picker(tr("Taskbar and Desktop Size", "Размер панели задач DeX"), selection: model.interfaceScale) {
                ForEach(DisplayMath.interfaceScales, id: \.self) { Text("\($0) %").tag($0) }
            }
            Toggle(tr("Always on Top", "Поверх всех окон"), isOn: $model.settings.alwaysOnTop).keyboardShortcut("t", modifiers: [.command, .option])
            Toggle(tr("Show Diagnostics", "Показывать диагностику"), isOn: $model.settings.showHUD).keyboardShortcut("i", modifiers: [.command, .option])
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Text(model.state.text)
        Divider()
        Button(tr("Connect", "Подключить")) { model.connect() }.disabled(model.session != nil)
        Button(tr("Disconnect", "Отключить")) { model.disconnect() }.disabled(model.session == nil)
        Button(tr("Reconnect", "Переподключить")) { model.reconnect() }
        Button(tr("Switch USB / Wi-Fi", "Переключить USB / Wi-Fi")) { model.switchTransport() }
        Divider()
        Button(model.phoneScreenOff ? tr("Turn Phone Screen On", "Включить экран телефона") : tr("Turn Phone Screen Off", "Выключить экран телефона")) { model.togglePhoneScreen() }
            .disabled(model.state != .running)
        Picker(tr("Performance Mode", "Режим производительности"), selection: Binding(get: { model.profile }, set: { model.profile = $0 })) {
            ForEach(PerformanceProfile.allCases) { Text($0.localized).tag($0) }
        }
        Button(tr("Fullscreen", "Во весь экран")) { model.window?.window?.toggleFullScreen(nil) }.keyboardShortcut("f", modifiers: [.command, .control]).disabled(model.session == nil)
        Divider()
        Button(tr("Open DX Manager", "Открыть DX Manager")) { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button(tr("Settings…", "Настройки…")) { openWindow(id: "settings"); NSApp.activate(ignoringOtherApps: true) }
        Divider()
        Button(tr("Quit", "Завершить")) { NSApp.terminate(nil) }
    }
}
