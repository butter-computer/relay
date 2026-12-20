import AppKit
import SwiftUI

enum DragPayload {
    static let drag = NSPasteboard(name: .drag)
    static let types: [NSPasteboard.PasteboardType] = [.string, .URL, .fileURL, .html, .rtf, .init("public.utf8-plain-text"),
        .init("org.chromium.web-custom-data"), .init("com.apple.WebKit.custom-pasteboard-data"), .init("public.json")]
    static func read(_ board: NSPasteboard) -> [String] {
        var result = [String]()
        for item in board.pasteboardItems ?? [] {
            for type in item.types {
                let name = type.rawValue.lowercased()
                let metadata = ["custom", "thread", "session", "conversation", "codex", "claude", "json", "sidebar"].contains(where: name.contains)
                guard types.contains(type) || metadata else { continue }
                guard let data = item.data(forType: type), data.count < 65536 else { continue }
                if let value = item.string(forType: type) { result.append(value) }
                // Chromium stores custom drag fields as length-prefixed UTF-16.
                if metadata {
                    result.append(String(decoding: data.filter { $0 != 0 }, as: UTF8.self))
                }
            }
        }
        return result
    }
}

final class RelayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class DropView: NSHostingView<RelayView> {
    var accept: (([String]) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        rootView.model.hovering = true
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { rootView.model.hovering = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        accept?(DragPayload.read(sender.draggingPasteboard))
        return true
    }
}

final class App: NSObject, NSApplicationDelegate {
    let model = Model()
    let panel = RelayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var start: NSPoint?
    var origin: Client?
    var lastChange = DragPayload.drag.changeCount
    var dragActive = false
    var accepted = false
    var monitors: [Any] = []
    var timer: Timer?
    private var transition = 0
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var showing: Bool { panel.isVisible && model.notch != .hidden }
    var anchor: NSScreen?
    var downPoint: CGPoint?
    var rowTask: Task<[String], Never>?
    var captureRow: (Client, CGPoint) -> Task<[String], Never>? = Sidebar.capture(client:point:)
    var nativePayload: [String] = []
    var cachedChange = -1
    var screen: NSScreen? { NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        Model.report("sidebar access=\(Sidebar.ready)")
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Relay")
            button.toolTip = "Relay · Copy between Codex and Claude"
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let view = DropView(rootView: RelayView(model: model))
        view.sizingOptions = []
        view.registerForDraggedTypes(DragPayload.types)
        view.accept = { [weak self] values in self?.receive(values) }
        panel.contentView = view
        model.layoutChanged = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.showing, self.model.notch == .open else { return }
                self.fitPanel()
            }
        }
        model.dismiss = { [weak self] in self?.hide() }
        model.reveal = { [weak self] in self?.show() }
        model.chooseFolder = { [weak self] in self?.chooseFolder() }
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return }
            if self.showing && !self.model.selectingFolder && self.model.page != .drop { self.hide() }
            if event.type == .leftMouseDown { self.begin(at: NSEvent.mouseLocation, down: event.cgEvent?.location) }
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow, !self.model.selectingFolder else { return event }
            if event.keyCode == 53 {
                self.hide()
                return nil
            }
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               let key = event.charactersIgnoringModifiers {
                if key == "q" { NSApp.terminate(nil); return nil }
                if key == "v" && self.model.page == .library {
                    self.model.receive(DragPayload.read(.general), from: nil)
                    return nil
                }
                if let action = ["c":"copy:", "a":"selectAll:", "x":"cut:"][key] {
                    NSApp.sendAction(Selector(action), to: nil, from: nil)
                    return nil
                }
            }
            return event
        } as Any)
        // AppKit can stop delivering drag events to other apps mid-drag.
        // Check the mouse state without installing a keyboard or event tap.
        let watchdog = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.timer == nil, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            self.begin(at: NSEvent.mouseLocation)
        }
        watchdog.tolerance = 0.05
        RunLoop.main.add(watchdog, forMode: .common)
        if CommandLine.arguments.contains("--show") { toggle() }
        if CommandLine.arguments.contains("--setup-sidebar") && !Sidebar.ready {
            Sidebar.requestAccess()
        }
    }

    @objc func toggle() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Quit Relay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
            return
        }
        if showing { hide(); return }
        anchor = screen
        if model.page != .copying && model.page != .saved {
            model.reset()
            model.query = ""
            model.source = nil
            model.refresh()
        }
        show()
    }

    func fitPanel() {
        guard let screen = anchor ?? screen else { return }
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let size = NSSize(width: 438, height: model.page == .drop || model.page.compact ? 164 : 432)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func show(drop: Bool = false, catching: Bool = false) {
        guard let screen = anchor ?? screen else { return }
        transition += 1
        let version = transition
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            model.notchWidth = min(300, max(140, right.minX - left.maxX))
        } else {
            model.notchWidth = 185
        }
        // Keep the native drag surface stationary while the clipped content unfolds.
        panel.ignoresMouseEvents = false
        fitPanel()
        if drop { panel.orderFrontRegardless() }
        else {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        if catching && !reduceMotion {
            model.notch = .caught
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.105) {
                guard version == self.transition else { return }
                self.fitPanel()
                self.model.notch = .open
            }
        } else {
            model.notch = drop ? .target : .open
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if version == self.transition { self.panel.invalidateShadow() }
        }
    }

    func hide(animated: Bool = true) {
        transition += 1
        let version = transition
        panel.ignoresMouseEvents = true
        model.notch = .hidden
        let finish = {
            guard version == self.transition else { return }
            self.panel.orderOut(nil)
            if self.model.page != .copying { self.model.reset() }
        }
        if animated && !reduceMotion && panel.isVisible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.165, execute: finish)
        } else { finish() }
    }

    // The physical cutout itself is also a drop target for internal drags.
    func overTarget(_ point: NSPoint) -> Bool {
        if panel.frame.insetBy(dx: 14, dy: 0).contains(point) { return true }
        return point.y >= panel.frame.maxY && point.y <= (anchor?.frame.maxY ?? panel.frame.maxY)
            && abs(point.x - panel.frame.midX) <= model.notchWidth * 0.5
    }

    func follow(_ point: NSPoint) {
        let over = overTarget(point)
        if model.hovering != over { model.hovering = over }
        let delta = min(1, max(-1, (point.x - panel.frame.midX) / 200))
        if abs(delta - model.pointer) > 0.012 { model.pointer = delta }
    }

    func chooseFolder() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.allowsMultipleSelection = false
        guard let chat = model.active else { return }
        dialog.directoryURL = URL(fileURLWithPath: chat.cwd).deletingLastPathComponent()
        dialog.prompt = "Copy Here"
        model.selectingFolder = true
        dialog.beginSheetModal(for: panel) { [weak self] result in
            self?.model.selectingFolder = false
            if result == .OK, let path = dialog.url?.path { self?.model.select(chat, folder: path) }
        }
    }
    func begin(at point: NSPoint, down: CGPoint? = nil, from client: Client? = nil) {
        if timer == nil {
            let tracking = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(tracking, forMode: .common)
            timer = tracking
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        downPoint = down ?? CGPoint(x: point.x, y: top - point.y)
        start = down.map { NSPoint(x: $0.x, y: top - $0.y) } ?? point
        origin = client ?? Client.allCases.first { $0.bundle == NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        rowTask?.cancel()
        rowTask = nil
        if let origin, let downPoint, !model.selectingFolder, model.page != .copying {
            rowTask = captureRow(origin,downPoint)
            self.downPoint = nil
        }
        nativePayload = []
        cachedChange = -1
        accepted = false
    }
    func receive(_ values: [String]) {
        guard model.page != .copying else { return }
        accepted = true
        dragActive = false
        let catching = model.notch == .target
        let client = origin
        let captured = rowTask
        rowTask = nil
        origin = nil
        let payload = values + nativePayload
        nativePayload = []
        DispatchQueue.main.async {
            self.model.receive(payload, from: client, row: captured)
            self.show(catching: catching)
        }
    }

    func tick() {
        track(point: NSEvent.mouseLocation, pressed: NSEvent.pressedMouseButtons & 1 != 0, on: screen)
    }

    func track(point: NSPoint, pressed: Bool, on screen: NSScreen?) {
        if !pressed {
            timer?.invalidate()
            timer = nil
            if dragActive && !accepted && overTarget(point) {
                // End of an internal drag. Keep the original app and row until the
                // native drop callback has also had a chance to deliver its data.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    if self.dragActive && !self.accepted && self.model.page == .drop { self.receive([]) }
                }
            } else {
                if dragActive && model.page == .drop { hide() }
                dragActive = false
                rowTask?.cancel()
                rowTask = nil
                origin = nil
                nativePayload = []
            }
            lastChange = DragPayload.drag.changeCount
            start = nil
            return
        }
        guard !accepted, !model.selectingFolder, model.page != .copying else { return }
        guard let start, let screen else { return }
        let distance = hypot(start.x - point.x, start.y - point.y)
        guard dragActive || distance > 4 else { return }
        if origin == nil {
            origin = Client.allCases.first { $0.bundle == NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        }
        if let origin, rowTask == nil, let downPoint {
            rowTask = captureRow(origin, downPoint)
            self.downPoint = nil
        }
        let change = DragPayload.drag.changeCount
        let native = change != lastChange
        let nearTop = point.y > screen.frame.maxY - 204
        if native && (nearTop || dragActive) && cachedChange != change {
            let fields = DragPayload.read(DragPayload.drag)
            if !fields.isEmpty { nativePayload = fields; cachedChange = change }
        }
        if dragActive {
            if screen != anchor { anchor = screen; show(drop: true) }
            follow(point)
            return
        }
        guard !showing, distance > 9 else { return }
        let rising = point.y - start.y > 30 && point.y > screen.frame.midY
        guard (origin != nil && (native || nearTop || rising)) || (nearTop && native) else { return }
        dragActive = true
        anchor = screen
        model.dragSource = origin
        model.page = .drop
        show(drop: true)
        follow(point)
    }
}
