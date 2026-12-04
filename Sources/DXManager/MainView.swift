import SwiftUI
import DXCore
import DXEngine

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) var openWindow

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    devices
                    if let d = model.selectedDevice { details(d) }
                    profiles
                }
                .padding(22)
            }
            Divider()
            footer
        }
        .toolbar {
            ToolbarItem { Button { openWindow(id: "settings") } label: { Label(tr("Settings", "Настройки"), systemImage: "gearshape") } }
        }
        .alert(tr("DX Manager", "DX Manager"), isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Devices", "Устройства")).font(.headline)
            if let e = model.adbError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if model.devices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.slash").font(.largeTitle).foregroundStyle(.secondary)
                    Text(tr("No phone connected", "Телефон не подключён")).font(.title3)
                    Text(tr("Connect it by USB with USB debugging enabled, or pair it over Wi-Fi.", "Подключите его по USB с включённой отладкой или выполните сопряжение по Wi-Fi."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(tr("Wi-Fi pairing…", "Сопряжение по Wi-Fi…")) { model.settingsSection = "connection"; openWindow(id: "settings") }
                }
                .frame(maxWidth: .infinity).padding(24).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(model.devices) { d in
                let info = model.infos[d.serial], on = model.selected == d.serial
                Button { model.selected = d.serial } label: {
                    HStack(spacing: 14) {
                        Image(systemName: d.transport == .usb ? "cable.connector" : "wifi").font(.title2).frame(width: 30).foregroundStyle(on ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info?.displayName ?? (d.model.isEmpty ? d.serial : d.model)).font(.headline)
                            Text(subtitle(d, info)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .background(on ? Color.accentColor.opacity(0.12) : Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func subtitle(_ d: ADBDevice, _ i: DeviceInfo?) -> String {
        switch d.state {
        case "device": break
        case "unauthorized": return tr("Allow USB debugging on the phone", "Разрешите отладку по USB на телефоне")
        case "offline": return tr("Offline", "Нет связи")
        default: return d.state
        }
        guard let i else { return tr("Reading…", "Чтение…") }
        return "\(i.model) · Android \(i.androidVersion)\(i.oneUI.isEmpty ? "" : " · One UI \(i.oneUI)") · \(d.transport.rawValue)"
    }

    private func details(_ d: ADBDevice) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
            GridRow { Text("DeX").foregroundStyle(.secondary); HStack(spacing: 6) { Circle().fill(color).frame(width: 8, height: 8); Text(model.state.text) } }
            GridRow { Text(tr("Phone screen", "Экран телефона")).foregroundStyle(.secondary); Text(model.state == .running ? (model.phoneScreenOff ? tr("Off", "Выключен") : tr("On", "Включён")) : "—") }
            if let s = model.session?.stats.snapshot(now: nowMicros()), model.state == .running {
                GridRow { Text(tr("Image", "Изображение")).foregroundStyle(.secondary); Text("\(s.size.text) · \(s.codec) · \(Int(s.fps)) fps · \(String(format: "%.1f", s.bitRate / 1e6)) Mbps").monospacedDigit() }
            }
            ForEach(model.notes, id: \.self) { n in GridRow { Image(systemName: "info.circle").foregroundStyle(.secondary); Text(n).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) } }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
    private var color: Color {
        switch model.state {
        case .running: return .green
        case .paused, .reconnecting, .preparing: return .orange
        case .failed: return .red
        default: return .gray
        }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Performance", "Производительность")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                ForEach(PerformanceProfile.allCases) { p in
                    let on = model.profile == p
                    Button { model.profile = p } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.localized).font(.subheadline.weight(.semibold))
                            Text(p.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10).frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading).contentShape(Rectangle())
                        .background(on ? Color.accentColor.opacity(0.14) : Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.accentColor : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            if model.session != nil {
                Button(model.phoneScreenOff ? tr("Phone Screen On", "Включить экран") : tr("Phone Screen Off", "Выключить экран")) { model.togglePhoneScreen() }.disabled(model.state != .running)
                Button(tr("Reconnect", "Переподключить")) { model.reconnect() }
            }
            Spacer()
            if model.session == nil {
                Button { model.connect() } label: { Text(tr("Connect", "Подключить")).frame(minWidth: 110) }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(model.selectedDevice?.isReady != true)
            } else {
                Button { model.disconnect() } label: { Text(tr("Disconnect", "Отключить")).frame(minWidth: 110) }.controlSize(.large)
            }
        }
        .padding(16)
    }
}
