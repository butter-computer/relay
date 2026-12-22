import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum DragPayload {
    static let drag = NSPasteboard(name: .drag)
    static let types: [NSPasteboard.PasteboardType] = [.string, .URL, .fileURL, .html, .rtf, .init("public.utf8-plain-text"),
        .init("org.chromium.web-custom-data"), .init("com.apple.WebKit.custom-pasteboard-data"), .init("public.json")]
    static func read(_ board: NSPasteboard) -> DropContent {
        if board.types?.contains(.fileURL) == true,
           let files = board.readObjects(forClasses:[NSURL.self], options:[.urlReadingFileURLsOnly:true]) as? [URL],
           !files.isEmpty {
            return files.count == 1 ? DropContent(file:files[0]) : DropContent()
        }
        let plain = board.string(forType:.string)
        var result = [String]()
        for item in board.pasteboardItems ?? [] {
            for type in item.types {
                let name = type.rawValue.lowercased()
                let metadata = ["custom", "thread", "session", "conversation", "codex", "claude", "json", "sidebar", "t3code", "conductor"].contains(where: name.contains)
                guard types.contains(type) || metadata else { continue }
                guard let data = item.data(forType: type), data.count < 65536 else { continue }
                if let value = item.string(forType: type) { result.append(value) }
                // Chromium stores custom drag fields as length-prefixed UTF-16.
                if metadata {
                    result.append(String(decoding: data.filter { $0 != 0 }, as: UTF8.self))
                }
            }
        }
        return DropContent(hints:result,text:plain)
    }
}

final class RelayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum DragSource {
    static func client(bundleID: String?) -> Client? {
        Client.supported.first { $0.bundle == bundleID }
    }

    // Use the window under the original press. The frontmost app may still be
    // the previous one, or change as a drag crosses windows.
    static func client(at point: NSPoint) -> Client? {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0,
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]],
              let pid = windows.first?[kCGWindowOwnerPID as String] as? pid_t
        else { return nil }
        return client(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
    }
}

final class DropView: NSHostingView<RelayView> {
    var canAccept: () -> Bool = { false }
    var accept: ((DropContent) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept() else { return [] }
        rootView.model.hovering = true
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { canAccept() ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { rootView.model.hovering = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { canAccept() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard canAccept(), let accept else { return false }
        accept(DragPayload.read(sender.draggingPasteboard))
        return true
    }
}

final class App: NSObject, NSApplicationDelegate {
    let model = Model()
    let panel = RelayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var start: NSPoint?
    var origin: Client?
    var lastChange = 0
    var dragActive = false
    var accepted = false
    var monitors: [Any] = []
    var timer: Timer?
    private var transition = 0
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var showing: Bool { panel.isVisible && model.notch != .hidden }
    var anchor: NSScreen?
    private var pressID = 0
    var canAcceptDrop: Bool { dragActive && origin != nil && !accepted && model.page == .drop }
    var rowTask: Task<[String], Never>?
    private var projectTask: Task<String?, Never>?
    var captureProject: (Client, CGPoint) -> Task<String?, Never>? = Sidebar.captureProject(client:at:)
    var captureRow: (Client, CGPoint) -> Task<[String], Never>? = Sidebar.capture(client:point:)
    var nativePayload = DropContent()
    var cachedChange = -1
    var screen: NSScreen? { NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        Model.report("sidebar access=\(Sidebar.ready)")
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Relay")
            button.toolTip = "Relay · Move a conversation"
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let view = DropView(rootView: RelayView(model: model))
        view.sizingOptions = []
        view.registerForDraggedTypes(DragPayload.types)
        view.canAccept = { [weak self] in self?.canAcceptDrop == true }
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
            if event.type == .leftMouseDown {
                let down = event.cgEvent?.location
                let top = NSScreen.screens.first?.frame.maxY ?? 0
                let point = down.map { NSPoint(x: $0.x, y: top - $0.y) } ?? NSEvent.mouseLocation
                self.begin(at: point, down: down, from: DragSource.client(at: point))
            }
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
        let size = NSSize(width: 438, height: model.panelHeight)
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
        guard let chat = model.active, let destination = model.destination else { return }
        if !chat.cwd.isEmpty { dialog.directoryURL = URL(fileURLWithPath:chat.cwd).deletingLastPathComponent() }
        dialog.message = "Choose the project for this new \(destination.name) session."
        dialog.prompt = "Copy Here"
        model.selectingFolder = true
        dialog.beginSheetModal(for: panel) { [weak self] result in
            self?.model.selectingFolder = false
            if result == .OK, let path = dialog.url?.path { self?.model.copy(to:destination, folder:path) }
        }
    }
    func begin(at point: NSPoint, down: CGPoint? = nil, from client: Client?) {
        pressID += 1
        timer?.invalidate()
        timer = nil
        rowTask?.cancel()
        rowTask = nil
        projectTask?.cancel()
        projectTask = nil
        if dragActive && model.page == .drop { hide(animated: false) }
        start = nil
        origin = nil
        dragActive = false
        accepted = false
        nativePayload = DropContent()
        cachedChange = -1

        // Never start tracking halfway through an unrelated app's drag.
        guard let client, Client.supported.contains(client), !model.selectingFolder, model.page != .copying else { return }
        start = point
        origin = client
        lastChange = DragPayload.drag.changeCount
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        rowTask = captureRow(client, down ?? CGPoint(x: point.x, y: top - point.y))
        let tracking = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(tracking, forMode: .common)
        timer = tracking
    }
    func receive(_ values: DropContent) {
        guard canAcceptDrop, let client = origin else { return }
        accepted = true
        dragActive = false
        let catching = model.notch == .target
        let captured = rowTask
        let project = projectTask
        projectTask = nil
        rowTask = nil
        origin = nil
        let payload = DropContent(hints:values.hints + nativePayload.hints,
                                  text:values.text ?? nativePayload.text,file:values.file ?? nativePayload.file)
        nativePayload = DropContent()
        DispatchQueue.main.async {
            self.model.receive(payload, from: client, row: captured, project: project)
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
                let press = pressID
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    if self.pressID == press { self.receive(DropContent()) }
                }
            } else {
                if dragActive && model.page == .drop { hide() }
                dragActive = false
                rowTask?.cancel()
                rowTask = nil
                projectTask?.cancel()
                projectTask = nil
                origin = nil
                nativePayload = DropContent()
            }
            start = nil
            return
        }
        guard !accepted, !model.selectingFolder, model.page != .copying else { return }
        guard let start, let screen, let origin else { return }
        let distance = hypot(start.x - point.x, start.y - point.y)
        guard dragActive || distance > 4 else { return }
        let change = DragPayload.drag.changeCount
        let native = change != lastChange
        let nearTop = point.y > screen.frame.maxY - 204
        if native && (nearTop || dragActive) && cachedChange != change {
            let fields = DragPayload.read(DragPayload.drag)
            nativePayload = fields; cachedChange = change
        }
        if dragActive {
            if screen != anchor { anchor = screen; show(drop: true) }
            follow(point)
            return
        }
        guard !showing, distance > 9 else { return }
        let rising = point.y - start.y > 30 && point.y > screen.frame.midY
        guard native || nearTop || rising else { return }
        if rowTask != nil {
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            projectTask = captureProject(origin, CGPoint(x: start.x, y: top - start.y))
        }
        dragActive = true
        anchor = screen
        model.dragSource = origin
        model.page = .drop
        show(drop: true)
        follow(point)
    }
}
