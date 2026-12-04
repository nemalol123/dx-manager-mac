import SwiftUI
import AppKit
import DXCore

/// Stand-in for the DeX taskbar while the phone is locked: One UI stops drawing its own there, the strip stays empty.
/// Only what the owner already allowed by keeping DeX running when locked: open windows, apps, home, back.
struct LockedTaskbarView: View {
    @ObservedObject var model: AppModel
    @State private var showApps = false
    @State private var showRecents = false

    var body: some View {
        GeometryReader { g in
            let h = g.size.height, icon = max(18, h * 0.72)
            HStack(spacing: h * 0.25) {
                HStack(spacing: h * 0.1) {
                    // Same order as the DeX taskbar: recents, home, back
                    // Recents and Home act on the DeX display itself: their keys go to the lock screen while the phone is locked
                    Button { showRecents.toggle() } label: {
                        Image(systemName: "line.3.horizontal").font(.system(size: h * 0.4, weight: .semibold)).rotationEffect(.degrees(90))
                            .frame(width: h * 0.95, height: h * 0.95).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(tr("Recent apps", "Недавние")).accessibilityLabel(tr("Recent apps", "Недавние"))
                    .popover(isPresented: $showRecents, arrowEdge: .top) { RecentWindows(model: model) { showRecents = false } }
                    Button { model.showDesktop() } label: {
                        Image(systemName: "circle").font(.system(size: h * 0.4, weight: .semibold)).frame(width: h * 0.95, height: h * 0.95).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(tr("Home", "Домой")).accessibilityLabel(tr("Home", "Домой"))
                    key("chevron.backward", 4, tr("Back", "Назад"), h)
                }
                Divider().frame(height: h * 0.6)
                HStack(spacing: h * 0.18) {
                    Button { showApps.toggle() } label: {
                        Image(systemName: "square.grid.3x3.fill").font(.system(size: h * 0.42)).frame(width: icon, height: icon)
                    }
                    .buttonStyle(.plain).help(tr("All apps", "Все приложения")).accessibilityLabel(tr("All apps", "Все приложения"))
                    .popover(isPresented: $showApps, arrowEdge: .top) { AppGrid(model: model) { showApps = false } }
                    ForEach(model.runningApps) { app in
                        Button { model.focus(app) } label: {
                            VStack(spacing: 1) {
                                AppIcon(image: model.icon(for: app.package), size: icon)
                                Capsule().fill(app.visible ? Color.accentColor : Color.white.opacity(0.45)).frame(width: app.visible ? h * 0.32 : h * 0.12, height: 2)
                            }
                        }
                        .buttonStyle(.plain).help(model.label(for: app.package)).accessibilityLabel(model.label(for: app.package))
                    }
                }
                Spacer(minLength: 0)
                Label(tr("Phone locked", "Телефон заблокирован"), systemImage: "lock.fill")
                    .font(.system(size: max(10, h * 0.36), weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    .help(tr("One UI hides the DeX taskbar while the phone is locked; DX Manager shows this one instead.",
                             "One UI прячет панель задач DeX, пока телефон заблокирован; DX Manager показывает эту вместо неё."))
            }
            .padding(.horizontal, h * 0.4)
            .frame(width: g.size.width, height: h)
            .background(Color.black.opacity(0.72))
            .foregroundStyle(.white)
        }
    }

    private func key(_ symbol: String, _ code: Int32, _ help: String, _ h: CGFloat, rotated: Bool = false) -> some View {
        Button { model.pressKey(code) } label: {
            Image(systemName: symbol).font(.system(size: h * 0.4, weight: .semibold)).rotationEffect(.degrees(rotated ? 90 : 0))
                .frame(width: h * 0.95, height: h * 0.95).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

private struct AppIcon: View {
    let image: NSImage?
    let size: CGFloat
    var body: some View {
        if let image { Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size) }
        else { RoundedRectangle(cornerRadius: size * 0.25).fill(Color.white.opacity(0.25)).frame(width: size, height: size) }
    }
}

private struct AppGrid: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    @State private var query = ""

    var body: some View {
        let apps = model.launcherApps.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || $0.package.localizedCaseInsensitiveContains(query) }
        VStack(spacing: 10) {
            TextField(tr("Search apps", "Поиск приложений"), text: $query).textFieldStyle(.roundedBorder)
            if model.launcherApps.isEmpty && model.launcherAppsFailed {
                VStack(spacing: 8) {
                    Text(tr("Could not read the apps from the phone.", "Не удалось получить список приложений с телефона.")).foregroundStyle(.secondary)
                    Button(tr("Try again", "Повторить")) { model.reloadLauncherApps() }
                }.frame(maxWidth: .infinity, minHeight: 120)
            } else if model.launcherApps.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120).onAppear { model.reloadLauncherApps() }
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 6), count: 6), spacing: 12) {
                        ForEach(apps) { app in
                            Button { model.open(app); close() } label: {
                                VStack(spacing: 5) {
                                    AppIcon(image: app.icon.flatMap { NSImage(data: $0) }, size: 44)
                                    Text(app.label).font(.caption).lineLimit(2).multilineTextAlignment(.center).frame(width: 80, height: 30, alignment: .top)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 380)
            }
        }
        .padding(14)
        .frame(width: 560)
    }
}

/// Shown at the top edge when the app in front is in full immersive mode: One UI would reveal its header there.
struct ImmersiveBar: View {
    let app: String
    let exit: () -> Void
    let close: () -> Void
    let hover: (Bool) -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(app).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            Button(action: exit) { Label(tr("Show header", "Показать заголовок"), systemImage: "macwindow") }
            Button(role: .destructive, action: close) { Label(tr("Close", "Закрыть"), systemImage: "xmark") }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: Capsule())
        .onHover(perform: hover)
    }
}


/// Open windows of the DeX display, minimized ones included: the recents of the Mac-side taskbar.
private struct RecentWindows: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.runningApps.isEmpty {
                Text(tr("No open windows", "Нет открытых окон")).foregroundStyle(.secondary).padding(8)
            } else {
                ForEach(model.runningApps) { app in
                    Button { model.focus(app); close() } label: {
                        HStack(spacing: 10) {
                            AppIcon(image: model.icon(for: app.package), size: 28)
                            Text(model.label(for: app.package)).lineLimit(1)
                            Spacer()
                            if !app.visible { Text(tr("minimized", "свёрнуто")).font(.caption).foregroundStyle(.secondary) }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(8).frame(width: 300)
    }
}
