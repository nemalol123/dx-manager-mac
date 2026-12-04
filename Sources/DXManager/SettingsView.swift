import SwiftUI
import VideoToolbox
import DXCore
import DXEngine

enum Section_: String, CaseIterable, Identifiable {
    case general, devices, display, performance, audio, keyboard, trackpad, connection, power, apps, diagnostics, advanced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return tr("General", "Основные")
        case .devices: return tr("Devices", "Устройства")
        case .display: return tr("Display", "Дисплей")
        case .performance: return tr("Performance", "Производительность")
        case .audio: return tr("Audio", "Звук")
        case .keyboard: return tr("Keyboard & Mouse", "Клавиатура и мышь")
        case .trackpad: return tr("Trackpad", "Трекпад")
        case .connection: return tr("Connection", "Подключение")
        case .power: return tr("Power Management", "Питание")
        case .apps: return tr("App Compatibility", "Совместимость приложений")
        case .diagnostics: return tr("Diagnostics", "Диагностика")
        case .advanced: return tr("Advanced", "Дополнительно")
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"; case .devices: return "iphone"; case .display: return "display"; case .performance: return "speedometer"
        case .audio: return "speaker.wave.2"; case .keyboard: return "keyboard"; case .trackpad: return "hand.draw"; case .connection: return "wifi"
        case .power: return "battery.75percent"; case .apps: return "square.grid.2x2"; case .diagnostics: return "waveform.path.ecg"; case .advanced: return "wrench.and.screwdriver"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var section: Section_? = .general
    @State private var endpoint = ""
    @State private var code = ""
    @State private var address = ""
    @State private var message = ""
    @State private var search = ""
    @State private var customW = ""
    @State private var customH = ""
    @State private var customMbps = ""

    private func openRequestedSection() {
        guard let name = model.settingsSection else { return }
        if let s = Section_(rawValue: name) { section = s }
        model.settingsSection = nil
    }

    var body: some View {
        NavigationSplitView {
            List(Section_.allCases, selection: $section) { s in Label(s.title, systemImage: s.icon).tag(s) }.navigationSplitViewColumnWidth(270)
        } detail: {
            Form { content }.formStyle(.grouped).navigationTitle((section ?? .general).title)
        }
        .onAppear(perform: openRequestedSection)
        .onChange(of: model.settingsSection) { _ in openRequestedSection() }
    }

    private func bind<T>(_ k: WritableKeyPath<SessionConfig, T>) -> Binding<T> {
        Binding(get: { model.settings.session[keyPath: k] }, set: { v in model.customize { $0[keyPath: k] = v } })
    }
    private func note(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var content: some View {
        switch section ?? .general {
        case .general: general
        case .devices: devices
        case .display: display
        case .performance: performance
        case .audio: audio
        case .keyboard: keyboard
        case .trackpad: trackpad
        case .connection: connection
        case .power: power
        case .apps: apps
        case .diagnostics: diagnostics
        case .advanced: advanced
        }
    }

    @ViewBuilder private var general: some View {
        Picker(tr("Language", "Язык"), selection: $model.settings.language) { Text(tr("System", "Как в системе")).tag(AppLanguage.system); Text("English").tag(AppLanguage.en); Text("Русский").tag(AppLanguage.ru) }
        Picker(tr("Appearance", "Оформление"), selection: $model.settings.theme) { Text(tr("System", "Как в системе")).tag(AppTheme.system); Text(tr("Light", "Светлое")).tag(AppTheme.light); Text(tr("Dark", "Тёмное")).tag(AppTheme.dark) }
        Toggle(tr("Connect when the application starts", "Подключаться при запуске приложения"), isOn: $model.settings.connectOnLaunch)
        Toggle(tr("Open DeX in full screen", "Открывать DeX во весь экран"), isOn: $model.settings.fullscreenOnConnect)
        Toggle(tr("Always on top", "Поверх всех окон"), isOn: $model.settings.alwaysOnTop)
        Toggle(tr("Show in the menu bar", "Показывать в строке меню"), isOn: $model.settings.showMenuBar)
        TextField(tr("Folder for files dropped on DeX", "Папка для файлов, брошенных на DeX"), text: $model.settings.downloadFolder)
    }

    @ViewBuilder private var devices: some View {
        Section(tr("Known phones", "Известные телефоны")) {
            if model.settings.trusted.isEmpty { note(tr("None yet", "Пока нет")) }
            ForEach(model.settings.trusted) { t in
                HStack {
                    VStack(alignment: .leading) { Text(t.name); Text(t.lastEndpoint ?? "USB").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button(tr("Forget", "Забыть")) { model.settings.trusted.removeAll { $0.id == t.id } }
                }
            }
            note(tr("Only the name and the address are stored. Pairing keys are managed by ADB; pairing codes are never saved.", "Хранятся только имя и адрес. Ключами сопряжения управляет ADB, коды сопряжения не сохраняются."))
        }
        if let i = model.selectedInfo {
            Section(tr("Encoders of this phone", "Кодировщики этого телефона")) {
                ForEach(i.encoders) { e in
                    LabeledContent(e.name) {
                        Text("\(e.codec.title) · \(e.hardware ? tr("hardware", "аппаратный") : tr("software", "программный")) · ≤ \((e.maxBitRate ?? 0) / 1_000_000) Mbps · ≤ \(e.maxSize ?? 0) px\(e.supports10Bit ? " · 10-bit" : "")").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var display: some View {
        let fixed = model.settings.session.display.resolutionMode == .fixed
        Section(tr("1. Android display", "1. Дисплей Android")) {
            Picker(tr("Type", "Тип"), selection: bind(\.display.mode)) {
                Text(tr("Desktop (Android 17)", "Рабочий стол (Android 17)")).tag(DisplayMode.desktop)
                Text(tr("Overlay (DX Manager 2.0.1)", "Overlay (DX Manager 2.0.1)")).tag(DisplayMode.overlay)
                Text(tr("Virtual (scrcpy)", "Виртуальный (scrcpy)")).tag(DisplayMode.virtual)
            }
            Picker(tr("Resolution", "Разрешение"), selection: bind(\.display.resolutionMode)) {
                Text(tr("Same pixels as the window", "Как у окна, пиксель в пиксель")).tag(ResolutionMode.matchWindow)
                Text(tr("Fixed", "Фиксированное")).tag(ResolutionMode.fixed)
            }
            .disabled(model.settings.session.display.mode == .overlay)
            if fixed || model.settings.session.display.mode == .overlay {
                Picker(tr("Size", "Размер"), selection: bind(\.display.size)) {
                    ForEach(PixelSize.presets, id: \.self) { Text($0.text).tag($0) }
                    if !PixelSize.presets.contains(model.settings.session.display.size) { Text(model.settings.session.display.size.text).tag(model.settings.session.display.size) }
                }
                HStack {
                    TextField(tr("Custom width", "Своя ширина"), text: $customW); TextField(tr("Height", "Высота"), text: $customH)
                    Button(tr("Set", "Задать")) { if let w = Int(customW), let h = Int(customH), (640...8192).contains(w), (360...8192).contains(h) { model.customize { $0.display.size = PixelSize(w, h).even } } }
                }
            }
        }
        Section(tr("2. Interface scale (DPI)", "2. Масштаб интерфейса (DPI)")) {
            Picker(tr("DeX taskbar and desktop", "Панель задач и рабочий стол DeX"), selection: model.interfaceScale) {
                ForEach(DisplayMath.interfaceScales, id: \.self) { Text("\($0) %").tag($0) }
            }
            .pickerStyle(.segmented)
            note(tr("One UI draws its taskbar and desktop in fixed pixels, so on Retina they are small. A bigger size uses fewer pixels per point (slightly softer picture); apps keep their size. DeX reconnects to apply it.",
                    "One UI рисует панель задач и рабочий стол в фиксированных пикселях, поэтому на Retina они мелкие. Больший размер — меньше пикселей на точку (картинка чуть мягче); приложения сохраняют свой размер. Для смены DeX переподключается."))
            Stepper(value: bind(\.display.dpi), in: 96...320, step: 8) { LabeledContent("DPI (1×)", value: "\(model.settings.session.display.dpi)") }
            Toggle(tr("Retina: render the interface with twice the pixels", "Retina: рисовать интерфейс с удвоенными пикселями"), isOn: bind(\.display.retinaScaling))
        }
        Section(tr("3. Video stream", "3. Видеопоток")) {
            Picker(tr("Longest side", "Длинная сторона"), selection: bind(\.video.maxStreamSide)) {
                Text(tr("Same as the display", "Как у дисплея")).tag(0); ForEach([1280, 1600, 1920, 2560, 3024, 3840], id: \.self) { Text("\($0)").tag($0) }
            }
            note(tr("With the window resolution, this limits the Android display itself so that nothing is scaled twice.", "В режиме «как у окна» это ограничивает сам дисплей Android, чтобы изображение не масштабировалось дважды."))
        }
        Section(tr("4. Scaling on the Mac", "4. Масштабирование на Mac")) {
            // Its own switch, the same in every profile: changing it does not turn the profile into "Custom"
            Toggle(tr("MetalFX upscaler", "Апскейлер MetalFX"), isOn: Binding(get: { model.settings.session.video.metalFX }, set: { model.settings.session.video.metalFX = $0 }))
            note(tr("When the picture is enlarged (DeX renders fewer pixels than the window, e.g. a bigger taskbar), Apple MetalFX makes edges of text, video and games sharper. About 1 ms of GPU time per frame; off: the filter below is used.",
                    "Когда картинка увеличивается (DeX рисует меньше пикселей, чем окно, например при крупной панели задач), Apple MetalFX делает края текста, видео и игр чётче. Около 1 мс работы видеокарты на кадр; если выключить, работает фильтр ниже."))
            Picker(tr("Filter", "Фильтр"), selection: bind(\.video.filter)) {
                Text(tr("Automatic", "Автоматически")).tag(ScalingFilter.automatic); Text("Nearest").tag(ScalingFilter.nearest); Text("Bilinear").tag(ScalingFilter.bilinear)
                Text("Bicubic").tag(ScalingFilter.bicubic); Text("Lanczos").tag(ScalingFilter.lanczos)
            }
            Toggle(tr("Vertical sync", "Вертикальная синхронизация"), isOn: bind(\.video.vsync))
            note(tr("When the stream has exactly the pixels of the window, no filter is used at all.", "Если поток совпадает с окном пиксель в пиксель, фильтр не применяется вовсе."))
        }
        if model.session != nil { note(tr("Display type, DPI and fixed size are applied by a short reconnection; open apps stay on the phone.", "Тип дисплея, DPI и фиксированный размер применяются коротким переподключением; открытые приложения остаются на телефоне.")) }
    }

    @ViewBuilder private var performance: some View {
        let e = model.selectedInfo?.encoders.filter { $0.hardware } ?? []
        let codecs = e.isEmpty ? [VideoCodec.h264, .h265] : VideoCodec.allCases.filter { c in c != .av1 && e.contains { $0.codec == c } }
        let maxRate = e.filter { $0.codec == model.settings.session.video.codec }.compactMap { $0.maxBitRate }.max() ?? 160_000_000
        Picker(tr("Profile", "Профиль"), selection: Binding(get: { model.profile }, set: { model.profile = $0 })) { ForEach(PerformanceProfile.allCases) { Text($0.localized).tag($0) } }
        Section(tr("Video", "Видео")) {
            Picker(tr("Codec", "Кодек"), selection: bind(\.video.codec)) { ForEach(codecs) { Text($0.title).tag($0) } }
            Picker(tr("Bit rate", "Битрейт"), selection: bind(\.video.bitRate)) {
                let v = [8, 16, 25, 40, 60, 80, 100, 150, 200].map { $0 * 1_000_000 }.filter { $0 <= maxRate }
                ForEach(v, id: \.self) { Text("\($0 / 1_000_000) Mbps").tag($0) }
                if !v.contains(model.settings.session.video.bitRate) { Text("\(model.settings.session.video.bitRate / 1_000_000) Mbps").tag(model.settings.session.video.bitRate) }
            }
            HStack { TextField(tr("Custom, Mbps", "Свой, Мбит/с"), text: $customMbps); Button(tr("Set", "Задать")) { if let m = Int(customMbps), (2...(maxRate / 1_000_000)).contains(m) { model.customize { $0.video.bitRate = m * 1_000_000 } } } }
            Toggle(tr("Adaptive bit rate", "Адаптивный битрейт"), isOn: bind(\.video.adaptiveBitRate))
            Picker(tr("Rate control", "Управление битрейтом"), selection: bind(\.video.bitRateMode)) { Text("VBR").tag(BitRateMode.vbr); Text("CBR").tag(BitRateMode.cbr) }
            Picker(tr("Frame rate", "Частота кадров"), selection: bind(\.video.maxFPS)) { ForEach([30, 60, 90, 120], id: \.self) { Text("\($0) fps").tag($0) } }
            Toggle(tr("Low-latency encoder", "Кодировщик с низкой задержкой"), isOn: bind(\.video.lowLatencyEncoder))
            Toggle(tr("10-bit (H.265 Main10)", "10 бит (H.265 Main10)"), isOn: bind(\.video.tenBit)).disabled(model.settings.session.video.codec != .h265 || !e.contains { $0.codec == .h265 && $0.supports10Bit })
            Stepper(value: bind(\.video.keyFrameInterval), in: 1...30) { LabeledContent(tr("Key frame interval", "Интервал ключевых кадров"), value: "\(model.settings.session.video.keyFrameInterval) s") }
        }
        note(tr("Not offered, because the phone has no hardware for it: AV1 encoding (software only, ≤ 1920 px), 4:2:2 and 4:4:4 chroma, lossless. Changes other than the bit rate and the filter reconnect for an instant.",
                "Не предлагается, потому что у телефона нет такого оборудования: кодирование AV1 (только программное, ≤ 1920 px), цвет 4:2:2 и 4:4:4, режим без потерь. Всё, кроме битрейта и фильтра, применяется мгновенным переподключением."))
    }

    @ViewBuilder private var audio: some View {
        Picker(tr("Source", "Источник"), selection: bind(\.audio.source)) {
            Text(tr("Apps in DeX on the Mac, apps on the phone on the phone", "Приложения DeX — на Mac, приложения телефона — на телефоне")).tag(AudioConfig.Source.dex)
            Text(tr("All system sound on the Mac (muted on the phone)", "Весь системный звук на Mac (на телефоне выключен)")).tag(AudioConfig.Source.output)
            Text(tr("Application playback", "Воспроизведение приложений")).tag(AudioConfig.Source.playback)
            Text(tr("Off", "Выключено")).tag(AudioConfig.Source.off)
        }
        Toggle(tr("Also play on the phone", "Играть и на телефоне"), isOn: bind(\.audio.alsoOnPhone)).disabled(model.settings.session.audio.source != .playback)
        Slider(value: bind(\.audio.volume), in: 0...1) { Text(tr("Volume", "Громкость")) }
        Stepper(value: bind(\.audio.bufferMs), in: 10...200, step: 10) { LabeledContent(tr("Buffer", "Буфер"), value: "\(model.settings.session.audio.bufferMs) ms") }
        note(tr("Sound is uncompressed (48 kHz PCM, 1.5 Mbps). The buffer is bounded: audio cannot drift away from the image.", "Звук без сжатия (PCM 48 кГц, 1,5 Мбит/с). Буфер ограничен: звук не может «уплыть» от изображения."))
    }

    @ViewBuilder private var keyboard: some View {
        Section(tr("Keyboard", "Клавиатура")) {
            Picker(tr("Mode", "Режим"), selection: bind(\.input.keyboard)) {
                Text(tr("Physical keyboard (UHID)", "Физическая клавиатура (UHID)")).tag(KeyboardMode.uhid)
                Text(tr("Android key codes (SDK)", "Коды клавиш Android (SDK)")).tag(KeyboardMode.sdk)
                Text(tr("Text in the Mac layout", "Текст в раскладке Mac")).tag(KeyboardMode.macLayout)
            }
            Toggle(tr("Command acts as Control (⌘C, ⌘V, ⌘T…)", "Command работает как Control (⌘C, ⌘V, ⌘T…)"), isOn: bind(\.input.commandAsControl))
            Button(tr("Choose keyboard layouts on the phone…", "Выбрать раскладки на телефоне…")) { model.session?.send(.openHardKeyboardSettings) }.disabled(model.session == nil)
            note(tr("UHID is a real keyboard for Android: add Russian and English layouts on the phone and switch them there (Ctrl+Space). “Text in the Mac layout” follows the Mac input source; non-Latin characters go through the phone clipboard.",
                    "UHID — настоящая клавиатура для Android: добавьте русскую и английскую раскладки на телефоне и переключайте их там (Ctrl+Пробел). «Текст в раскладке Mac» следует за раскладкой Mac; кириллица идёт через буфер обмена телефона."))
        }
        Section(tr("Mouse", "Мышь")) {
            Picker(tr("Mode", "Режим"), selection: bind(\.input.mouse)) {
                Text(tr("Absolute (Mac pointer, no capture)", "Абсолютная (курсор Mac, без захвата)")).tag(MouseMode.absolute)
                Text(tr("Captured HID mouse (UHID)", "Захваченная HID-мышь (UHID)")).tag(MouseMode.uhid)
                Text(tr("Touch (scrcpy SDK)", "Касание (scrcpy SDK)")).tag(MouseMode.touch)
            }
            note(tr("Absolute mode sends genuine mouse events and has no pointer latency. ⌃⌥ releases a captured pointer.", "Абсолютный режим передаёт настоящие события мыши, задержки курсора нет. ⌃⌥ освобождает захваченный курсор."))
        }
        Section(tr("Clipboard", "Буфер обмена")) { Toggle(tr("Synchronize both ways", "Синхронизировать в обе стороны"), isOn: bind(\.input.clipboardSync)) }
        Section(tr("Shortcuts", "Сочетания")) {
            ForEach([("⌥⌘K", tr("Connect", "Подключить")), ("⌥⌘D", tr("Disconnect", "Отключить")), ("⌥⌘R", tr("Reconnect", "Переподключить")), ("⌥⌘W", "USB / Wi-Fi"), ("⌥⌘P", tr("Phone screen", "Экран телефона")),
                     ("⌥⌘S", tr("Screenshot", "Снимок экрана")), ("⌥⌘V", tr("Record", "Запись")), ("⌥⌘T", tr("Always on top", "Поверх всех окон")), ("⌥⌘I", tr("Diagnostics", "Диагностика")), ("⌃⌘F", tr("Full screen", "Во весь экран")),
                     ("⌥⌘↑", tr("Show app window header", "Показать заголовок окна приложения")), ("⌥⌘⌫", tr("Close app in front", "Закрыть приложение на переднем плане"))], id: \.0) { LabeledContent($0.1, value: $0.0) }
            note(tr("Rename any of them in System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts.", "Любое сочетание можно сменить: Системные настройки → Клавиатура → Сочетания клавиш → Сочетания приложений."))
        }
    }

    @ViewBuilder private var trackpad: some View {
        Toggle(tr("Same scroll direction as macOS", "Направление прокрутки как в macOS"), isOn: bind(\.input.naturalScroll))
        Slider(value: bind(\.input.scrollSpeed), in: 0.25...3) { Text(tr("Scroll speed", "Скорость прокрутки")) }
        Picker(tr("Pinch", "Щипок"), selection: bind(\.input.pinch)) {
            Text(tr("Zoom as Ctrl + wheel", "Масштаб как Ctrl + колесо")).tag(PinchMode.ctrlScroll)
            Text(tr("Two emulated fingers", "Два эмулированных пальца")).tag(PinchMode.twoFingers)
            Text(tr("Off", "Выключено")).tag(PinchMode.off)
        }
        note(tr("Scrolling is fractional and keeps the macOS inertia, horizontally too. Pinch is an emulation with two synthetic touch points, not raw Android multitouch from the trackpad.",
                "Прокрутка дробная, с инерцией macOS, в том числе горизонтальная. Щипок — эмуляция двумя синтетическими касаниями, а не настоящий мультитач Android с трекпада."))
    }

    @ViewBuilder private var connection: some View {
        Section(tr("Pair over Wi-Fi (once)", "Сопряжение по Wi-Fi (один раз)")) {
            note(tr("Phone: Settings → Developer options → Wireless debugging → Pair device with pairing code.", "Телефон: Настройки → Параметры разработчика → Отладка по Wi-Fi → Подключить с помощью кода."))
            HStack { TextField(tr("Pairing address IP:port", "Адрес сопряжения IP:порт"), text: $endpoint); SecureField(tr("Code", "Код"), text: $code).frame(width: 120)
                Button(tr("Pair", "Связать")) { let c = code; code = ""; message = "…"; model.pair(endpoint.trimmingCharacters(in: .whitespaces), code: c) { message = $0 } }.disabled(endpoint.isEmpty || code.count != 6) }
        }
        Section(tr("Connect over Wi-Fi", "Подключение по Wi-Fi")) {
            HStack { TextField(tr("Address IP:port", "Адрес IP:порт"), text: $address); Button(tr("Connect", "Подключить")) { message = "…"; model.connectWireless(address.trimmingCharacters(in: .whitespaces)) { message = $0 } }.disabled(address.isEmpty) }
            ForEach(model.mdns, id: \.name) { s in HStack { Text(s.name); Text(s.endpoint).foregroundStyle(.secondary); Spacer()
                if s.type.contains("pairing") { Button(tr("Use for pairing", "Для сопряжения")) { endpoint = s.endpoint } } else { Button(tr("Connect", "Подключить")) { model.connectWireless(s.endpoint) { message = $0 } } } } }
            Button(tr("Search the network", "Искать в сети")) { model.refreshMDNS() }
            if !message.isEmpty { note(message) }
        }
        Section(tr("Recovery", "Восстановление")) {
            Toggle(tr("Reconnect automatically", "Переподключаться автоматически"), isOn: bind(\.connection.autoReconnect))
            Stepper(value: bind(\.connection.maxReconnectAttempts), in: 1...50) { LabeledContent(tr("Attempts", "Попыток"), value: "\(model.settings.session.connection.maxReconnectAttempts)") }
            Toggle(tr("Prefer USB when both are available", "Предпочитать USB, если доступны оба"), isOn: bind(\.connection.preferUSB))
            note(tr("Wireless debugging is never switched on by this application (no permanent “adb tcpip”). A new IP address is found by mDNS.", "Приложение не включает сетевой ADB само (никакого постоянного «adb tcpip»). Новый IP-адрес находится через mDNS."))
        }
    }

    @ViewBuilder private var power: some View {
        Toggle(tr("The power button does not stop DeX", "Кнопка питания не останавливает DeX"), isOn: bind(\.power.powerButtonKeepsDeX))
        note(tr("You switch the phone screen off and on with its power button; DeX keeps running. The application never switches it off by itself, so the phone screen stays on until you press the button.",
                "Экран телефона вы выключаете и включаете кнопкой питания, DeX при этом работает дальше. Само приложение экран не гасит: он горит, пока вы не нажмёте кнопку."))
        Toggle(tr("Switch the phone screen off automatically (at connect and when idle)", "Выключать экран телефона автоматически (при подключении и по бездействию)"), isOn: bind(\.power.turnScreenOff))
        Toggle(tr("Keep DeX running when the phone is locked", "DeX работает при заблокированном телефоне"), isOn: bind(\.power.keepRunningWhenLocked))
        Toggle(tr("When the phone is locked: wake it on its lock screen and switch the panel off after 10 s", "Если телефон заблокирован: будить его на экране блокировки и гасить панель через 10 с"), isOn: bind(\.power.manageLockedScreen))
            .disabled(!model.settings.session.power.keepRunningWhenLocked)
        DisclosureGroup(tr("Experimental: independent display", "Экспериментально: независимый экран")) {
            Toggle(tr("Switch automatically while the phone sleeps", "Автопереключение, пока телефон спит"), isOn: bind(\.power.autoSwitch))
                .disabled(!model.settings.session.power.keepRunningWhenLocked)
            Toggle(tr("Always use the independent display", "Всегда независимый экран"), isOn: bind(\.power.independentFromPhone))
        }
        note(tr("On One UI 9 a display that keeps running while the phone sleeps is only possible on a virtual device, where the system shows apps full screen, without desktop windows or taskbar. It needs a companion association owned by adb, created once and removable with “Undo everything on the phone”. The phone screen is never touched.",
                "На One UI 9 дисплей, который работает, пока телефон спит, возможен только на виртуальном устройстве, а там система показывает приложения на весь экран, без окон DeX и панели задач. Для этого нужна связь (companion association) от имени adb: создаётся один раз и удаляется кнопкой «Отменить всё на телефоне». Экран телефона приложение не трогает."))
        note(tr("⚠︎ While DeX runs, whoever uses this Mac sees and controls the phone apps, even when the phone itself is locked. The phone keeps its PIN. If you press the power button, the phone wakes up on its lock screen and its screen goes dark after 10 s.",
                "⚠︎ Пока DeX работает, тот, кто сидит за этим Mac, видит и управляет приложениями телефона, даже если сам телефон заблокирован. PIN на телефоне продолжает действовать. После нажатия кнопки питания телефон просыпается на экране блокировки, а через 10 с его экран гаснет."))
        let guardOn = model.settings.session.power.powerButtonKeepsDeX || model.settings.session.power.turnScreenOff
        Toggle(tr("Keep DeX active", "Держать DeX активным"), isOn: bind(\.power.keepActive)).disabled(guardOn)
        Toggle(tr("Prevent sleep during session", "Не давать телефону уснуть во время сеанса"), isOn: bind(\.power.preventSleep)).disabled(guardOn || model.settings.session.power.keepActive)
        if guardOn {
            note(tr("Both are always on while the power button does not stop DeX: the phone must stay awake for that. “Prevent sleep” changes a global Android setting and only applies over USB.",
                    "Оба всегда включены, пока кнопка питания не останавливает DeX: для этого телефон должен бодрствовать. «Не давать уснуть» меняет глобальную настройку Android и работает только по USB."))
        }
        Toggle(tr("Restore screen on disconnect", "Включать экран при отключении"), isOn: bind(\.power.restoreScreen))
        Toggle(tr("Restore previous power settings", "Восстанавливать настройки питания"), isOn: bind(\.power.restorePowerSettings))
        note(tr("If DX Manager switched the phone screen off, the helper process on the phone switches it on again after DeX ends, whatever “Restore screen” says: a dark phone must never be left behind.",
                "Если экран телефона погасил DX Manager, вспомогательный процесс на телефоне включит его после завершения DeX независимо от «Включать экран при отключении»: тёмный телефон не должен остаться брошенным."))
        note(tr("“Screen off” switches only the panel off: Android still counts the phone as awake. With “The power button does not stop DeX”, the power button only switches the phone screen off and on, and DeX keeps running; if the phone locks, DeX keeps running when “Keep DeX running when the phone is locked” is on (the DeX taskbar is then replaced by the one of DX Manager), otherwise it pauses until you unlock. A helper process on the phone restores the screen even if the Mac crashes or the cable is pulled.",
                "«Выключить экран» гасит только панель: Android считает телефон бодрствующим. С «Кнопка питания не останавливает DeX» кнопка питания только выключает и включает экран телефона, а DeX работает дальше; если телефон заблокировался, DeX продолжает работать при включённом «DeX работает при заблокированном телефоне» (панель задач DeX тогда заменяет панель DX Manager), иначе встаёт на паузу до разблокировки. Вспомогательный процесс на телефоне вернёт экран, даже если Mac зависнет или кабель выдернут."))
    }

    @ViewBuilder private var apps: some View {
        Section {
            HStack { TextField(tr("Search", "Поиск"), text: $search); Button(tr("Load apps", "Загрузить список")) { model.loadApps() } }
            ForEach(model.apps.filter { search.isEmpty || $0.package.localizedCaseInsensitiveContains(search) }.prefix(200)) { a in
                HStack {
                    Text(a.package).lineLimit(1).truncationMode(.middle); if a.system { Text(tr("system", "система")).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Picker("", selection: Binding(get: { model.settings.appProfiles[a.package] ?? .standard }, set: { model.settings.appProfiles[a.package] = $0 == .standard ? nil : $0 })) {
                        Text(tr("Default", "Обычный")).tag(AppProfile.standard); Text(tr("Desktop", "Компьютер")).tag(AppProfile.desktop); Text(tr("Tablet", "Планшет")).tag(AppProfile.tablet); Text(tr("Phone", "Телефон")).tag(AppProfile.phone)
                        Text(tr("Force resizable ⚠︎", "Изменяемый размер ⚠︎")).tag(AppProfile.forceResizable); Text(tr("Fixed 16:9", "Фиксированный 16:9")).tag(AppProfile.fixedAspect); Text(tr("Fullscreen", "Во весь экран")).tag(AppProfile.fullscreen)
                    }.labelsHidden().frame(width: 160)
                    Button(tr("Open", "Открыть")) { model.launch(a) }.disabled(model.state != .running)
                }
            }
        }
        Section(tr("Changes made on the phone", "Изменения на телефоне")) {
            if model.pending.isEmpty { note(tr("None", "Нет")) }
            ForEach(model.pending, id: \.key) { c in LabeledContent("\(c.namespace) / \(c.key)", value: c.applied) }
            Button(tr("Undo everything on the phone", "Отменить всё на телефоне")) { model.restorePhone() }.disabled(model.pending.isEmpty || model.selected == nil)
            note(tr("⚠︎ Force resizable changes a persistent Android compatibility flag (FORCE_RESIZE_APP) for that app; it is listed here and can be undone. Apps that refuse other sizes may still misbehave.",
                    "⚠︎ Force resizable меняет постоянный флаг совместимости Android (FORCE_RESIZE_APP) для приложения; он виден здесь и отменяется. Приложения, не терпящие других размеров, могут вести себя плохо и дальше."))
        }
    }

    @ViewBuilder private var diagnostics: some View {
        Toggle(tr("Show over the DeX image", "Показывать поверх DeX"), isOn: $model.settings.showHUD)
        Section(tr("Live", "Сейчас")) {
            if model.metrics.isEmpty { note(tr("Start DeX to see measurements.", "Запустите DeX, чтобы увидеть измерения.")) }
            ForEach(model.metrics, id: \.name) { m in
                LabeledContent(m.name) { HStack { Text(m.text).monospacedDigit(); Text(kind(m.kind)).font(.caption).foregroundStyle(.secondary) } }
            }
        }
        Section {
            Button(tr("Export report…", "Экспортировать отчёт…")) { model.exportReport() }
            note(tr("Serial numbers, addresses, e-mails and the user name are removed. Estimated values depend on the clock synchronization with the phone (see its uncertainty); the network round trip is never presented as end-to-end latency.",
                    "Серийные номера, адреса, почта и имя пользователя удаляются. Оценочные значения зависят от синхронизации часов с телефоном (см. погрешность); сетевой RTT не выдаётся за сквозную задержку."))
        }
    }
    private func kind(_ k: MetricKind) -> String {
        switch k { case .measured: return tr("measured", "измерено"); case .estimated: return tr("estimated", "оценка"); case .unavailable: return tr("unavailable", "недоступно") }
    }

    @ViewBuilder private var advanced: some View {
        TextField(tr("adb executable (empty: bundled)", "Исполняемый файл adb (пусто: встроенный)"), text: $model.settings.adbPath)
        LabeledContent("adb", value: Bundled.adbPath(model.settings.adbPath) ?? "—")
        LabeledContent(tr("Hardware decoding on this Mac", "Аппаратное декодирование на этом Mac"), value: [("H.264", kCMVideoCodecType_H264), ("H.265", kCMVideoCodecType_HEVC), ("AV1", kCMVideoCodecType_AV1)].filter { VTIsHardwareDecodeSupported($0.1) }.map { $0.0 }.joined(separator: ", "))
        Picker(tr("Encoder", "Кодировщик"), selection: bind(\.video.encoder)) {
            Text(tr("Automatic", "Автоматически")).tag(String?.none)
            ForEach((model.selectedInfo?.encoders ?? []).filter { $0.codec == model.settings.session.video.codec }) { Text($0.name).tag(String?.some($0.name)) }
        }
        Toggle(tr("Keep apps open when DeX closes", "Не закрывать приложения при закрытии DeX"), isOn: bind(\.display.keepAppsOnClose))
        Button(tr("Reset all settings", "Сбросить все настройки")) { let t = model.settings.trusted; var s = AppSettings(); s.trusted = t; model.settings = s }
        LabeledContent(tr("Version", "Версия"), value: Bundled.version)
    }
}
