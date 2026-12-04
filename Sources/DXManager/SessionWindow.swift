import AppKit
import SwiftUI
import DXCore
import DXEngine

/// Displays the phone and turns Mac input into Android input.
final class VideoView: NSView {
    weak var session: Session?
    var input = InputConfig()
    var onDropFiles: (([URL]) -> Void)?
    var onResize: ((PixelSize, Double) -> Void)?
    /// The pointer reached the top edge of the picture (where DeX would reveal a hidden window header).
    var onTopEdge: (() -> Void)?
    var onBottomEdge: (() -> Void)?
    private var buttons: MouseButtons = []
    private var modifiers: KeyModifiers = []
    private var keyboard = HIDKeyboard()
    private var sdkDown: [UInt16: Int32] = [:]
    private var captured = false
    private var scrollX = 0.0, scrollY = 0.0
    private var pinch: (scale: Double, center: VideoPoint)?
    /// Virtual finger of a two-finger trackpad scroll, in video pixels.
    private var swipe: (x: Double, y: Double, size: PixelSize)?
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    func install(_ l: CALayer) { layer = l; wantsLayer = true; updateSize() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { true }

    // MARK: Geometry

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); updateSize() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateSize() }
    var scale: Double { Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) }
    var pixelSize: PixelSize { PixelSize(Int((bounds.width * scale).rounded()), Int((bounds.height * scale).rounded())) }
    private func updateSize() {
        session?.renderer.resize(pixelSize, scale: scale)
        onResize?(pixelSize, scale)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t); tracking = t
    }
    private func point(_ e: NSEvent, clamp: Bool) -> VideoPoint? {
        guard let video = session?.renderer.videoSize, video.width > 0 else { return nil }
        let p = convert(e.locationInWindow, from: nil)
        guard let m = DisplayMath.mapToVideo(x: p.x * scale, y: (bounds.height - p.y) * scale, video: video, view: pixelSize, clamp: clamp) else { return nil }
        return VideoPoint(x: m.x, y: m.y, size: video)
    }

    // MARK: Mouse

    private var meta: Int32 { KeyMap.remap(modifiers, commandAsControl: input.commandAsControl).androidMeta }

    private func button(_ b: MouseButtons, down: Bool, _ e: NSEvent) {
        if input.mouse == .uhid && !captured { if down { capture() }; return }
        if down { buttons.insert(b) } else { buttons.remove(b) }
        switch input.mouse {
        case .uhid:
            HIDMouse.reports(buttons: buttons.hid, dx: 0, dy: 0).forEach { session?.send(.uhidInput(id: HIDMouse.id, data: $0)) }
        case .absolute:
            guard let p = point(e, clamp: true) else { return }
            session?.send(.mouse(down ? .down : .up, p, actionButton: b, buttons: buttons, meta: meta))
        case .touch:
            guard let p = point(e, clamp: true) else { return }
            session?.send(.touch(down ? .down : .up, pointer: ControlMessage.pointerMouse, p, pressure: down ? 1 : 0, actionButton: b.rawValue, buttons: buttons.rawValue))
        }
    }
    private func motion(_ e: NSEvent) {
        if buttons.isEmpty {
            let y = convert(e.locationInWindow, from: nil).y
            if y >= bounds.height - 4 { onTopEdge?() } else if y <= 4 { onBottomEdge?() }
        }
        switch input.mouse {
        case .uhid:
            guard captured else { return }
            HIDMouse.reports(buttons: buttons.hid, dx: Int(e.deltaX), dy: Int(e.deltaY)).forEach { session?.send(.uhidInput(id: HIDMouse.id, data: $0)) }
        case .absolute:
            guard let p = point(e, clamp: !buttons.isEmpty) else { return }
            session?.send(.mouse(buttons.isEmpty ? .hoverMove : .move, p, actionButton: [], buttons: buttons, meta: meta))
        case .touch:
            guard let p = point(e, clamp: !buttons.isEmpty) else { return }
            session?.send(.touch(buttons.isEmpty ? .hoverMove : .move, pointer: ControlMessage.pointerMouse, p, pressure: 1, actionButton: 0, buttons: buttons.rawValue))
        }
    }
    private func other(_ e: NSEvent) -> MouseButtons { e.buttonNumber == 2 ? .tertiary : e.buttonNumber == 3 ? .back : .forward }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); button(.primary, down: true, e) }
    override func mouseUp(with e: NSEvent) { button(.primary, down: false, e) }
    override func rightMouseDown(with e: NSEvent) { button(.secondary, down: true, e) }
    override func rightMouseUp(with e: NSEvent) { button(.secondary, down: false, e) }
    override func otherMouseDown(with e: NSEvent) { button(other(e), down: true, e) }
    override func otherMouseUp(with e: NSEvent) { button(other(e), down: false, e) }
    override func mouseMoved(with e: NSEvent) { motion(e) }
    override func mouseDragged(with e: NSEvent) { motion(e) }
    override func rightMouseDragged(with e: NSEvent) { motion(e) }
    override func otherMouseDragged(with e: NSEvent) { motion(e) }

    override func scrollWheel(with e: NSEvent) {
        if input.mouse != .uhid, e.hasPreciseScrollingDeltas, !e.phase.isEmpty || swipe != nil || !e.momentumPhase.isEmpty {
            trackpadScroll(e); return
        }
        let acc = ScrollAccumulator(speed: input.scrollSpeed)
        // macOS already applied its own direction preference to the deltas
        let u = acc.units(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas, natural: input.naturalScroll)
        guard u.h != 0 || u.v != 0 else { return }
        if input.mouse == .uhid {
            guard captured else { return }
            scrollX += Double(u.h); scrollY += Double(u.v)
            let w = Int(scrollY), p = Int(scrollX)
            guard w != 0 || p != 0 else { return }
            scrollY -= Double(w); scrollX -= Double(p)
            HIDMouse.reports(buttons: buttons.hid, dx: 0, dy: 0, wheel: w, pan: p).forEach { session?.send(.uhidInput(id: HIDMouse.id, data: $0)) }
        } else if let p = point(e, clamp: false) {
            session?.send(.wheel(p, h: u.h, v: u.v, buttons: buttons, meta: meta))
        }
    }

    /// Trackpad scrolling becomes the two-finger swipe of a real Android touchpad: apps scroll it like a finger and fling it themselves,
    /// so the inertia from macOS is skipped.
    private func trackpadScroll(_ e: NSEvent) {
        if !e.momentumPhase.isEmpty { return }
        switch e.phase {
        case .began:
            if swipe != nil { endSwipe(.up) }
            guard let p = point(e, clamp: true) else { return }
            swipe = (Double(p.x), Double(p.y), p.size)
            sendSwipe(.down, 0, 0)
            moveSwipe(e)
        case .changed:
            if swipe == nil, let p = point(e, clamp: true) { swipe = (Double(p.x), Double(p.y), p.size); sendSwipe(.down, 0, 0) }
            moveSwipe(e)
        case .ended: endSwipe(.up)
        case .cancelled: endSwipe(.cancel)
        default: break
        }
    }
    private func moveSwipe(_ e: NSEvent) {
        guard let s = swipe, s.size.width > 0, pixelSize.width > 0 else { return }
        // points → view pixels → video pixels (the video is fitted into the view)
        let r = max(Double(s.size.width) / Double(pixelSize.width), Double(s.size.height) / Double(pixelSize.height))
        let k = scale * r * input.scrollSpeed * (input.naturalScroll ? 1 : -1)
        let dx = e.scrollingDeltaX * k, dy = e.scrollingDeltaY * k
        guard dx != 0 || dy != 0 else { return }
        swipe!.x += dx; swipe!.y += dy
        sendSwipe(.move, dx, dy)
    }
    private func sendSwipe(_ a: MotionAction, _ dx: Double, _ dy: Double) {
        guard let s = swipe else { return }
        session?.send(.touchpadScroll(a, VideoPoint(x: Int(s.x.rounded()), y: Int(s.y.rounded()), size: s.size), dx: Float(dx), dy: Float(dy)))
    }
    private func endSwipe(_ a: MotionAction) {
        guard swipe != nil else { return }
        sendSwipe(a, 0, 0); swipe = nil
    }

    override func magnify(with e: NSEvent) {
        switch input.pinch {
        case .off: return
        case .ctrlScroll:
            guard let p = point(e, clamp: false), abs(e.magnification) > 0.0005 else { return }
            session?.send(.wheel(p, h: 0, v: Float(e.magnification * 12), buttons: [], meta: KeyModifiers.leftControl.androidMeta))
        case .twoFingers:
            // Two synthetic touch points around the pointer: an emulation, not raw multitouch from the trackpad
            switch e.phase {
            case .began:
                guard let p = point(e, clamp: false) else { return }
                pinch = (1, p); fingers(.down)
            case .changed:
                guard pinch != nil else { return }
                pinch!.scale = max(0.2, min(5, pinch!.scale * (1 + e.magnification))); fingers(.move)
            case .ended, .cancelled: fingers(.up); pinch = nil
            default: break
            }
        }
    }
    private func fingers(_ a: MotionAction) {
        guard let z = pinch else { return }
        let d = Int(Double(min(z.center.size.width, z.center.size.height)) * 0.10 * z.scale)
        for (id, s) in [(ControlMessage.pointerFinger, -1), (ControlMessage.pointerVirtualFinger, 1)] {
            let x = max(0, min(z.center.size.width - 1, z.center.x + s * d))
            session?.send(.touch(a, pointer: id, VideoPoint(x: x, y: z.center.y, size: z.center.size), pressure: a == .up ? 0 : 1, actionButton: 0, buttons: 0))
        }
    }
    override func swipe(with e: NSEvent) { // three-finger swipe, when enabled in System Settings
        guard e.deltaX != 0 else { return }
        press(android: e.deltaX > 0 ? 4 : 125)
    }
    private func press(android code: Int32) {
        session?.send(.key(down: true, code: code, repeat: 0, meta: 0)); session?.send(.key(down: false, code: code, repeat: 0, meta: 0))
    }

    // MARK: Pointer capture (HID mouse only)

    private func capture() {
        guard !captured else { return }
        captured = true
        CGAssociateMouseAndMouseCursorPosition(0); NSCursor.hide()
    }
    func release() {
        guard captured else { return }
        captured = false
        CGAssociateMouseAndMouseCursorPosition(1); NSCursor.unhide()
    }
    var isCaptured: Bool { captured }

    // MARK: Keyboard

    /// Combinations that always belong to the Mac.
    static func isReserved(_ e: NSEvent) -> Bool {
        // Globe (fn) + letter are macOS shortcuts (🌐F full screen, 🌐C Control Center…); fn alone also marks arrows and F-keys
        if e.modifierFlags.contains(.function), let c = e.charactersIgnoringModifiers?.lowercased(), c.count == 1, c.first!.isLetter { return true }
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if f.contains([.command, .option]) || f.contains([.command, .control]) { return true }
        guard f.contains(.command) else { return false }
        return ["q", "h", "m", ",", "`"].contains(e.charactersIgnoringModifiers?.lowercased() ?? "") && !f.contains(.shift)
    }

    /// Returns true when the event was consumed.
    func handleKey(_ e: NSEvent) -> Bool {
        if e.type == .flagsChanged { flags(e); return true }
        if Self.isReserved(e) && keyboard.keys.isEmpty { return false }
        let down = e.type == .keyDown
        switch input.keyboard {
        case .uhid:
            guard let k = KeyMap.hid(e.keyCode) else { return false }
            if down { if e.isARepeat { return true }; keyboard.press(k) } else { keyboard.release(k) }
            sendKeyboard()
        case .sdk: return sdk(e, down)
        case .macLayout:
            let mods = e.modifierFlags.intersection([.command, .control])
            if mods.isEmpty, let c = e.characters, let u = c.unicodeScalars.first, u.value >= 0x20, u.value != 0x7F, !(0xF700...0xF8FF).contains(u.value) {
                if down { if c.allSatisfy({ $0.isASCII }) { session?.send(.text(c)) } else { session?.sendClipboard(c, paste: true) } }
                return true
            }
            return sdk(e, down)
        }
        return true
    }
    private func sdk(_ e: NSEvent, _ down: Bool) -> Bool {
        guard let k = KeyMap.android(e.keyCode) else { return false }
        if down { sdkDown[e.keyCode] = k } else { sdkDown[e.keyCode] = nil }
        session?.send(.key(down: down, code: k, repeat: e.isARepeat ? 1 : 0, meta: meta))
        return true
    }
    private func flags(_ e: NSEvent) {
        guard let m = KeyMap.modifierKeys[e.keyCode] else {
            if e.keyCode == 0x39 && input.keyboard == .uhid { // Caps Lock toggles: a press and a release
                keyboard.press(0x39); sendKeyboard(); keyboard.release(0x39); sendKeyboard()
            }
            return
        }
        let raw = e.modifierFlags.rawValue
        let masks: [UInt16: UInt] = [0x3B: 0x1, 0x38: 0x2, 0x3C: 0x4, 0x37: 0x8, 0x36: 0x10, 0x3A: 0x20, 0x3D: 0x40, 0x3E: 0x2000]
        let down = raw & (masks[e.keyCode] ?? 0) != 0
        if down { modifiers.insert(m) } else { modifiers.remove(m) }
        if captured && modifiers.contains(.leftControl) && modifiers.contains(.leftAlt) { release() } // ⌃⌥ frees the pointer
        switch input.keyboard {
        case .uhid: sendKeyboard()
        default:
            let remapped = KeyMap.remap(m, commandAsControl: input.commandAsControl)
            let codes: [(KeyModifiers, Int32)] = [(.leftControl, 113), (.rightControl, 114), (.leftShift, 59), (.rightShift, 60), (.leftAlt, 57), (.rightAlt, 58), (.leftGui, 117), (.rightGui, 118)]
            if let c = codes.first(where: { $0.0 == remapped })?.1 { session?.send(.key(down: down, code: c, repeat: 0, meta: meta)) }
        }
    }
    private func sendKeyboard() {
        keyboard.set(KeyMap.remap(modifiers, commandAsControl: input.commandAsControl))
        session?.send(.uhidInput(id: HIDKeyboard.id, data: keyboard.report))
    }
    /// Nothing may stay pressed on the phone when the window loses the keyboard.
    func releaseAll() {
        release()
        if !keyboard.keys.isEmpty || !modifiers.isEmpty {
            keyboard.releaseAll(); modifiers = []
            if input.keyboard == .uhid { session?.send(.uhidInput(id: HIDKeyboard.id, data: keyboard.report)) }
        }
        for (_, k) in sdkDown { session?.send(.key(down: false, code: k, repeat: 0, meta: 0)) }
        sdkDown = [:]
        if pinch != nil { fingers(.up); pinch = nil }
        endSwipe(.cancel)
        buttons = []
    }

    // MARK: Files

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }
}

@MainActor
final class SessionWindowController: NSWindowController, NSWindowDelegate {
    private unowned let model: AppModel
    private let video: VideoView
    private let overlay = NSHostingView(rootView: AnyView(EmptyView()))
    private let switchView = NSHostingView(rootView: AnyView(EmptyView()))
    private let hud: NSHostingView<AnyView>
    private let taskbar: NSHostingView<AnyView>
    private let immersiveBar = NSHostingView(rootView: AnyView(EmptyView()))
    private var immersiveQuery = Date.distantPast
    private var pointerMonitor: Any?
    private var immersiveHide: DispatchWorkItem?
    private var monitor: Any?
    private weak var session: Session?
    private var clipboardTimer: Timer?
    private var clipboardCount = NSPasteboard.general.changeCount
    private var closing = false
    private var toast: String?

    init(model: AppModel, title: String) {
        self.model = model
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let k = screen.backingScaleFactor
        let cfg = model.settings.session.display
        var size = NSSize(width: visible.width * 0.86, height: visible.height * 0.86)
        if cfg.resolutionMode == .fixed || cfg.mode == .overlay {
            let w = Double(cfg.size.width) / k, h = Double(cfg.size.height) / k
            let f = min(1, visible.width * 0.95 / w, visible.height * 0.92 / h)
            size = NSSize(width: (w * f).rounded(), height: (h * f).rounded())
        } else {
            size.height = min(size.height, (size.width * 10 / 16).rounded())
        }
        size = NSSize(width: size.width.rounded(), height: size.height.rounded())
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        video = VideoView(frame: NSRect(origin: .zero, size: size))
        hud = NSHostingView(rootView: AnyView(HUDView(model: model)))
        taskbar = NSHostingView(rootView: AnyView(LockedTaskbarView(model: model)))
        super.init(window: w)
        w.title = "DeX — \(title)"
        w.center()
        if let f = model.settings.windowFrame {
            let r = NSRectFromString(f)
            if let s = NSScreen.screens.first(where: { $0.visibleFrame.intersects(r) }), r.width > 300 {
                let v = s.visibleFrame
                let filled = abs(r.width - v.width) < 4 && abs(r.height - v.height) < 4
                w.setFrame(filled ? v.insetBy(dx: v.width * 0.07, dy: v.height * 0.07) : r, display: false)
            }
        }
        w.delegate = self
        normalFrame = w.frame
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.collectionBehavior = [.fullScreenPrimary]
        w.contentMinSize = NSSize(width: 480, height: 300)
        w.acceptsMouseMovedEvents = true
        // Layers above the video: state message and diagnostics
        let root = NSView(frame: video.frame)
        root.wantsLayer = true
        for v in [video, switchView, overlay, hud] as [NSView] { v.frame = root.bounds; v.autoresizingMask = [.width, .height]; root.addSubview(v) }
        overlay.isHidden = true; hud.isHidden = true; switchView.isHidden = true; switchView.alphaValue = 0
        taskbar.isHidden = true; root.addSubview(taskbar, positioned: .below, relativeTo: switchView)
        immersiveBar.isHidden = true; immersiveBar.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        root.addSubview(immersiveBar, positioned: .below, relativeTo: switchView)
        video.onTopEdge = { [weak self] in self?.topEdge() }
        // Full screen: macOS slides its title bar over the top of the picture and takes the mouse there, so the top edge is
        // watched for the whole application, by pointer position
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] e in
            guard let self, let w = self.window, w.styleMask.contains(.fullScreen), w.isOnActiveSpace, NSApp.isActive else { return e }
            let p = NSEvent.mouseLocation
            if p.y >= w.frame.maxY - 6, p.x >= w.frame.minX, p.x <= w.frame.maxX { self.topEdge() }
            return e
        }
        video.onBottomEdge = { [weak self] in self?.bottomEdge() }
        w.contentView = root
        w.makeFirstResponder(video)
        video.onResize = { [weak self] s, k in self?.session?.windowResized(s, scale: k) }
        video.onDropFiles = { [weak self] in self?.drop($0) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let self, self.window?.isKeyWindow == true, self.window?.firstResponder === self.video, self.session != nil else { return e }
            return self.video.handleKey(e) ? nil : e
        }
        // The clipboard timer runs only while this window is the key window (see windowDidBecomeKey)
    }
    required init?(coder: NSCoder) { fatalError() }

    var backingScale: Double { video.scale }
    var backingSize: PixelSize { video.pixelSize }

    func attach(_ s: Session) {
        session = s
        video.session = s
        video.input = model.settings.session.input
        video.install(s.renderer.layer)
        s.renderer.resize(video.pixelSize, scale: video.scale)
        show(state: .preparing("Checking the phone"))
    }

    func show(state: SessionState) {
        video.input = model.settings.session.input
        switch state {
        case .running: break
        case .paused: break
        default: veil = true; veilTimeout?.cancel()
        }
        if state == .running, veil {
            // Until the DeX desktop is ready: the launcher chooser and the desk name One UI shows stay under the curtain
            let item = DispatchWorkItem { [weak self] in self?.desktopReady() }
            veilTimeout = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: item)
        }
        let visible = state != .running || veil
        overlay.isHidden = !visible
        if visible { overlay.rootView = AnyView(StateOverlay(state: state == .running ? .preparing("Starting DeX") : state, opaque: state == .running)) }
        lastState = state
    }
    private var veil = true, lastState: SessionState = .idle
    private var veilTimeout: DispatchWorkItem?
    /// The DeX desktop is in place: the picture is shown a moment later (the desk name One UI flashes is gone by then).
    func desktopReady() {
        guard veil else { return }
        veilTimeout?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.veil else { return }
            self.veil = false
            if self.lastState == .running { self.overlay.isHidden = true }
        }
    }
    /// Smooth dimming while DeX moves between the desktop and the independent display.
    func setSwitching(_ on: Bool) {
        if on {
            switchView.rootView = AnyView(SwitchingOverlay())
            switchView.isHidden = false
        }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = on ? 0.18 : 0.35
            switchView.animator().alphaValue = on ? 1 : 0
        }, completionHandler: { [weak self] in if !on { self?.switchView.isHidden = true } })
    }

    /// Mac-side taskbar over the empty strip One UI leaves at the bottom of DeX while the phone is locked.
    func setLockedTaskbar(_ on: Bool) {
        lockedTaskbar = on
        if !on { taskbarSuppressed = false }
        updateTaskbar()
    }
    /// An app hid the system bars (full screen): the bar hides like the DeX one; the pointer at the bottom edge shows it a moment.
    func setLockedTaskbarSuppressed(_ hidden: Bool) {
        guard hidden != taskbarSuppressed else { return }
        taskbarSuppressed = hidden
        updateTaskbar()
    }
    private var lockedTaskbar = false, taskbarSuppressed = false, taskbarPeek = false
    private var peekHide: DispatchWorkItem?
    private func updateTaskbar() {
        let show = lockedTaskbar && (!taskbarSuppressed || taskbarPeek)
        taskbar.isHidden = !show
        if show { layoutTaskbar() }
    }
    private func bottomEdge() {
        guard lockedTaskbar, taskbarSuppressed else { return }
        taskbarPeek = true; updateTaskbar()
        peekHide?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Stays while the pointer is over it
            if let w = self.window, self.taskbar.frame.contains(w.contentView?.convert(w.mouseLocationOutsideOfEventStream, from: nil) ?? .zero) {
                self.bottomEdge(); return
            }
            self.taskbarPeek = false; self.updateTaskbar()
        }
        peekHide = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }
    private func layoutTaskbar() {
        guard let root = window?.contentView, let s = session else { return }
        // The video is fitted into the window: the bar follows its bottom edge and width
        let b = root.bounds, d = s.displaySize
        guard d.width > 0, d.height > 0, b.width > 0 else { return }
        let k = min(b.width / CGFloat(d.width), b.height / CGFloat(d.height))
        let w = CGFloat(d.width) * k, h = CGFloat(d.height) * k
        let bar = max(24, CGFloat(LockedTaskbar.heightPx) * k)
        taskbar.frame = NSRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: bar)
    }
    // MARK: App in full immersive mode (its header with the window buttons is hidden)

    private func topEdge() {
        guard immersiveBar.isHidden, Date().timeIntervalSince(immersiveQuery) > 1.5, let s = session else { return }
        immersiveQuery = Date()
        s.immersiveApp { [weak self] task in
            guard let self, let task else { return }
            let name = self.model.label(for: task.package)
            self.immersiveBar.rootView = AnyView(ImmersiveBar(app: name, exit: { [weak self] in self?.hideImmersive(); self?.model.exitImmersive() },
                                                              close: { [weak self] in self?.hideImmersive(); self?.model.closeFrontApp() },
                                                              hover: { [weak self] inside in self?.keepImmersive(inside) }))
            let b = self.window?.contentView?.bounds ?? .zero, w: CGFloat = 430, h: CGFloat = 40
            // Below the title bar macOS shows at the top in full screen
            let top: CGFloat = self.window?.styleMask.contains(.fullScreen) == true ? 52 : 8
            self.immersiveBar.frame = NSRect(x: (b.width - w) / 2, y: b.height - h - top, width: w, height: h)
            self.immersiveBar.isHidden = false
            self.keepImmersive(false)
        }
    }
    private func keepImmersive(_ inside: Bool) {
        immersiveHide?.cancel()
        guard !inside else { return }
        let item = DispatchWorkItem { [weak self] in self?.hideImmersive() }
        immersiveHide = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }
    private func hideImmersive() { immersiveHide?.cancel(); immersiveBar.isHidden = true }

    func windowDidResize(_ n: Notification) {
        if !taskbar.isHidden { layoutTaskbar() }
        guard let w = window, !transitioning, !w.styleMask.contains(.fullScreen), !w.inLiveResize else { return }
        if isFilled(w) {
            // The green button gives "Fill" on this macOS: the window was stretched over the screen, DeX goes full screen instead
            frameWork?.cancel()
            if let f = normalFrame { w.setFrame(f, display: false) }
            DispatchQueue.main.async { [weak self] in self?.enterFullScreen() }
        } else {
            rememberFrame()
        }
    }
    func windowDidMove(_ n: Notification) { rememberFrame() }
    /// The last frame that stayed put for half a second: animations (Fill) pass through intermediate frames
    private func rememberFrame() {
        frameWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let w = self.window, !self.transitioning, !w.styleMask.contains(.fullScreen), !self.isFilled(w) else { return }
            self.normalFrame = w.frame
        }
        frameWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }
    private var frameWork: DispatchWorkItem?
    private var normalFrame: NSRect?
    private var transitioning = false
    private func isFilled(_ w: NSWindow) -> Bool {
        guard let v = w.screen?.visibleFrame else { return false }
        let f = w.frame
        return abs(f.minX - v.minX) < 4 && abs(f.maxX - v.maxX) < 4 && abs(f.minY - v.minY) < 4 && abs(f.maxY - v.maxY) < 4
    }
    func enterFullScreen() { if window?.styleMask.contains(.fullScreen) == false { window?.toggleFullScreen(nil) } }

    func setAlwaysOnTop(_ on: Bool) { if window?.styleMask.contains(.fullScreen) == true { return }; window?.level = on ? .floating : .normal }
    func setHUD(_ on: Bool) { hud.isHidden = !on }
    func updateInput(_ i: InputConfig) { video.releaseAll(); video.input = i }

    // MARK: Clipboard (only while this window is the key window)

    /// Not minimized and at least partly on screen.
    var isDeXVisible: Bool { guard let w = window else { return false }; return w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible) }

    func windowDidBecomeKey(_ n: Notification) {
        // A copy made in another app while this window was in the background is sent right away
        syncClipboard()
        guard !closing, clipboardTimer == nil else { return }
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.syncClipboard() } }
    }

    private func syncClipboard() {
        if video.input != model.settings.session.input { updateInput(model.settings.session.input) }
        guard model.settings.session.input.clipboardSync, window?.isKeyWindow == true, let session else { return }
        let pb = NSPasteboard.general
        guard pb.changeCount != clipboardCount else { return }
        clipboardCount = pb.changeCount
        // Passwords copied from a password manager are never sent
        let types = pb.types ?? []
        if types.contains(where: { ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].contains($0.rawValue) }) { return }
        if let t = pb.string(forType: .string) { session.sendClipboard(t) }
    }
    func receiveClipboard(_ text: String) {
        guard model.settings.session.input.clipboardSync, NSPasteboard.general.string(forType: .string) != text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        clipboardCount = NSPasteboard.general.changeCount
    }

    private func drop(_ urls: [URL]) {
        for u in urls {
            window?.subtitle = tr("Sending ", "Отправка ") + u.lastPathComponent
            session?.pushFile(u, folder: model.settings.downloadFolder, progress: { [weak self] p in
                self?.window?.subtitle = "\(u.lastPathComponent) \(Int(p * 100))%"
            }, done: { [weak self] e in
                self?.window?.subtitle = e.map { $0.localizedDescription } ?? tr("Sent to \(self?.model.settings.downloadFolder ?? "")", "Отправлено в \(self?.model.settings.downloadFolder ?? "")")
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.window?.subtitle = "" }
            })
        }
    }

    // MARK: Window

    func windowDidResignKey(_ n: Notification) { video.releaseAll(); clipboardTimer?.invalidate(); clipboardTimer = nil }
    // A floating window cannot enter full screen: "always on top" pauses while full screen
    func windowWillEnterFullScreen(_ n: Notification) { transitioning = true; window?.level = .normal }
    func windowWillExitFullScreen(_ n: Notification) { transitioning = true }
    /// Zoom (double-click on the title bar, ⌥-click on the green button) means "bigger": DeX goes full screen instead
    func windowShouldZoom(_ w: NSWindow, toFrame f: NSRect) -> Bool { enterFullScreen(); return false }
    func windowDidEnterFullScreen(_ n: Notification) { transitioning = false; layoutTaskbarIfShown() }
    func windowDidExitFullScreen(_ n: Notification) {
        transitioning = false
        // Back from full screen to a normal window, never to one stretched over the screen (that would go full screen again)
        if let w = window, isFilled(w), let v = w.screen?.visibleFrame {
            w.setFrame(normalFrame ?? v.insetBy(dx: v.width * 0.07, dy: v.height * 0.07), display: true, animate: true)
        }
        setAlwaysOnTop(model.settings.alwaysOnTop)
        layoutTaskbarIfShown()
    }
    private func layoutTaskbarIfShown() { if !taskbar.isHidden { layoutTaskbar() } }
    func windowWillClose(_ n: Notification) {
        if let w = window, !w.styleMask.contains(.fullScreen) { model.settings.windowFrame = NSStringFromRect(isFilled(w) ? (normalFrame ?? w.frame) : w.frame) }
        if !closing { closing = true; model.disconnect() }
    }
    func detachAndClose() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let m = pointerMonitor { NSEvent.removeMonitor(m); pointerMonitor = nil }
        clipboardTimer?.invalidate(); clipboardTimer = nil
        video.releaseAll()
        video.session = nil
        let wasClosing = closing
        closing = true
        if !wasClosing { window?.close() }
    }
}

struct StateOverlay: View {
    let state: SessionState
    /// Hides what One UI shows while it sets the desktop up (launcher chooser, desk name)
    var opaque = false
    var body: some View {
        VStack(spacing: 14) {
            switch state {
            case .paused: Image(systemName: "lock.iphone").font(.system(size: 40))
            case .failed: Image(systemName: "exclamationmark.triangle").font(.system(size: 40))
            default: ProgressView().controlSize(.large)
            }
            Text(state.text).font(.title2.weight(.semibold))
            if let h = state.hint { Text(h).foregroundStyle(.secondary) }
        }
        .padding(36)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(opaque ? 1 : 0.35))
        .allowsHitTesting(false)
    }
}

struct SwitchingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.78)
            VStack(spacing: 10) {
                ProgressView().controlSize(.regular)
                Text(tr("Switching the screen…", "Переключение экрана…")).foregroundStyle(.white.opacity(0.85))
            }
        }
        .allowsHitTesting(false)
    }
}

struct HUDView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .trailing) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(model.metrics.filter { $0.kind != .unavailable }.prefix(12), id: \.name) { m in
                    HStack { Text(m.name); Spacer(minLength: 16); Text((m.kind == .estimated ? "≈ " : "") + m.text).monospacedDigit() }
                }
            }
            .font(.system(size: 11)).foregroundStyle(.white).padding(10).frame(width: 300)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(12).allowsHitTesting(false)
    }
}
