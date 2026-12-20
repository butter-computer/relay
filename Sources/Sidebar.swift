import AppKit

enum Sidebar {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "matchSidebar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "matchSidebar") }
    }
    static var ready: Bool { enabled && AXIsProcessTrusted() }

    static func requestAccess() {
        enabled = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func capture(client: Client, point: CGPoint) -> Task<[String], Never>? {
        guard ready else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: client.bundle)
        guard let app = apps.first(where: { $0.isActive }) ?? apps.first else { return nil }
        return capture(pid: app.processIdentifier, point: point, client: client)
    }

    // The first snapshot starts on mouse-down. The dragged row can disappear
    // from its original position as soon as the source starts reordering it.
    static func capture(pid: pid_t, point: CGPoint, client: Client = .codex) -> Task<[String], Never> {
        Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [] }
            let source = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(source, 0.25)
            if pid != getpid() {
                AXUIElementSetAttributeValue(source, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
            var best = [String]()
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 65_000_000) }
                guard !Task.isCancelled else { return [] }
                let hints = client == .claude ? claudeLabels(source: source, point: point) : labels(source: source, point: point)
                if hints.contains(where: { $0.count >= 4 }) { return hints }
                if !hints.isEmpty { best = hints }
            }
            return best
        }
    }

    private static func field(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(node,key as CFString,&value)
        return value
    }
    private static func frame(_ node: AXUIElement) -> CGRect? {
        guard let raw = field(node,"AXFrame"), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(raw as! AXValue,.cgRect,&rect) else { return nil }
        return rect
    }

    private static func attributes(_ node: AXUIElement) -> Set<String> {
        var hints = Set<String>()
        let keys = [kAXURLAttribute,kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute,
                    kAXIdentifierAttribute,"AXDOMIdentifier",kAXHelpAttribute,"AXLabel"]
        var raw: CFArray?
        if AXUIElementCopyMultipleAttributeValues(node,keys as CFArray,[],&raw) == .success,
           let fields = raw as? [Any] {
            for value in fields {
                if let url = value as? URL { hints.insert(url.absoluteString) }
                if let text = value as? String, !text.isEmpty, text.utf8.count < 1024 { hints.insert(text) }
            }
        }
        return hints
    }

    // Claude's split panes share a web area. Its URL belongs to the focused
    // session, which can differ from the link under the pointer.
    private static func claudeLabels(source: AXUIElement, point: CGPoint) -> [String] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        return claudeRow(at: point, hit: { position in
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            var hit: AXUIElement?
            AXUIElementCopyElementAtPosition(source,Float(position.x),Float(position.y),&hit)
            return hit
        }, role: { field($0,kAXRoleAttribute) as? String ?? "" }, frame: frame, parent: { node in
            guard let raw = field(node,kAXParentAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }, children: { field($0,kAXChildrenAttribute) as? [AXUIElement] ?? [] }, attributes: attributes)
    }

    static func claudeRow<Node>(at point: CGPoint, hit: (CGPoint) -> Node?, role: (Node) -> String,
                                frame: (Node) -> CGRect?, parent: (Node) -> Node?, children: (Node) -> [Node],
                                attributes: (Node) -> Set<String>) -> [String] {
        let stop = ["AXApplication","AXWindow","AXWebArea","AXScrollArea","AXList","AXTable","AXOutline"]
        func linkFields(_ link: Node, _ hints: Set<String>) -> [String] {
            let fields = attributes(link)
            let urls = fields.filter { $0.contains("/epitaxy/") || $0.contains("/code/session_") }
            if !urls.isEmpty { return Array(urls) }
            var names = fields.union(hints)
            // Some Electron builds give the link a label only on its child.
            for child in children(link).prefix(6) where role(child) == "AXStaticText" {
                names.formUnion(attributes(child))
            }
            return Array(names)
        }
        var bounds: CGRect?
        var fallback = Set<String>()
        for dx: CGFloat in [0,-32,32,-84,84,-146,146] {
            let probe = CGPoint(x: point.x+dx, y: point.y)
            if let bounds, !bounds.contains(probe) { continue }
            guard var node = hit(probe) else { continue }
            var hints = Set<String>()
            for _ in 0..<8 {
                let kind = role(node)
                if ["AXTextArea","AXTextField","AXComboBox"].contains(kind) {
                    if dx == 0 { return [] }
                    break
                }
                guard !stop.contains(kind) else { break }
                // The direct hit remains useful even when Electron omits AXFrame.
                if kind == "AXLink" { return linkFields(node, hints) }
                guard let rect = frame(node) else {
                    if kind == "AXStaticText" { hints.formUnion(attributes(node)) }
                    guard let next = parent(node) else { break }
                    node = next
                    continue
                }
                guard rect.contains(probe) else { break }
                if rect.height > 56 {
                    if dx == 0 && bounds == nil { bounds = rect }
                    break
                }
                // A padding or menu hit belongs to the link in this same row.
                // Stop before reaching a multi-row group or another split pane.
                if dx == 0, rect.width >= 96, kind == "AXGroup" { bounds = rect }
                if kind == "AXStaticText" || kind == "AXPopUpButton" {
                    hints.formUnion(attributes(node))
                }
                if kind == "AXGroup" {
                    let links = children(node).prefix(16).filter { child in
                        guard role(child) == "AXLink", let box = frame(child) else { return false }
                        return box.height <= 56 && box.minY <= point.y && point.y < box.maxY
                    }
                    if links.count == 1 { return linkFields(links[0], hints) }
                    if links.count > 1 { break }
                }
                guard let next = parent(node) else { break }
                node = next
            }
            if !hints.isEmpty && fallback.isEmpty { fallback = hints }
        }
        return Array(fallback)
    }

    static func labels(source: AXUIElement, point: CGPoint) -> [String] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.50
        var hints = Set<String>()
        var seen = Set<AXUIElement>()
        let stopRoles: Set<String> = ["AXWebArea","AXWindow","AXApplication","AXScrollArea","AXList","AXTable","AXOutline"]
        let editorRoles: Set<String> = ["AXTextField","AXTextArea","AXComboBox"]
        func available() -> Bool {
            !Task.isCancelled && seen.count < 45 && ProcessInfo.processInfo.systemUptime < deadline
        }
        func inspect(_ node: AXUIElement, depth: Int) {
            guard available(), seen.insert(node).inserted else { return }
            let role = field(node,kAXRoleAttribute) as? String ?? ""
            guard !stopRoles.contains(role), !editorRoles.contains(role) else { return }
            if let rect = frame(node), rect.height > 82 || rect.maxY < point.y - 5 || rect.minY > point.y + 5 { return }
            hints.formUnion(attributes(node))
            if depth < 4, let children = field(node,kAXChildrenAttribute) as? [AXUIElement], children.count <= 16 {
                for child in children { inspect(child,depth:depth+1) }
            }
        }

        // A hit in the padding frequently returns the entire group or web area.
        // Probe across that exact scanline. Never step up or down into a different row.
        var bounds: CGRect?
        for dx: CGFloat in [0,48,-48,100,-100,156,-156] {
            guard available() else { break }
            let probe = CGPoint(x:point.x+dx,y:point.y)
            if let bounds, !bounds.contains(probe) { continue }
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(source,Float(probe.x),Float(probe.y),&hit) == .success,
                  var node = hit else { continue }
            for _ in 0..<8 {
                guard available() && !seen.contains(node) else { break }
                let role = field(node,kAXRoleAttribute) as? String ?? ""
                if editorRoles.contains(role) {
                    if dx == 0 { return [] }
                    break
                }
                let rect = frame(node)
                if stopRoles.contains(role) || (rect?.height ?? 0) > 82 {
                    if dx == 0, let rect, rect.contains(point) { bounds = rect }
                    break
                }
                inspect(node,depth:0)
                guard let parent = field(node,kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                node = parent as! AXUIElement
            }
        }
        return Array(hints)
    }
}
