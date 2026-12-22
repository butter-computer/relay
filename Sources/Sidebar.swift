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
                if client == .conductor, let fields = conductorRow(source:source,point:point) { return fields }
                let hints = client == .claude ? claudeLabels(source: source, point: point) : labels(source: source, point: point)
                if hints.contains(where: { $0.count >= 4 }) { return hints }
                if hints.isEmpty, attempt == 0, client == .codex || client == .t3,
                   let window = field(source, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
                   let bounds = frame(window as! AXUIElement), point.x - bounds.minX < 500,
                   let row = enclosing(window as! AXUIElement, point: point, deadline: ProcessInfo.processInfo.systemUptime + 0.15,
                                       matching: { _, role, rect in role == "AXButton" && rect.width >= 96 && rect.height <= 54 }) {
                    let fields = attributes(row)
                    if !fields.isEmpty { return Array(fields) }
                }
                if !hints.isEmpty { best = hints }
            }
            return best
        }
    }

    // A horizontal strip can contain several chat tabs at the same Y.
    // Match just the tab under the mouse, or the sidebar's workspace link.
    private static func conductorRow(source: AXUIElement, point: CGPoint) -> [String]? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(source,Float(point.x),Float(point.y),&hit) == .success,
              var node = hit else { return nil }
        for _ in 0..<7 {
            let role = field(node,kAXRoleAttribute) as? String ?? ""
            if ["AXLink","AXRadioButton","AXTab"].contains(role) {
                let fields = attributes(node)
                if !fields.isEmpty { return Array(fields) }
            }
            if ["AXTabGroup","AXWebArea","AXWindow"].contains(role) { return nil }
            guard let parent = field(node,kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            node = parent as! AXUIElement
        }
        return nil
    }

    // Conductor has no public URL to an existing tab. Use the accessibility
    // link for this workspace and a unique chat tab inside it. Never press
    // child buttons (including Close) or send text/keyboard events.
    static func showConductorTab(app: NSRunningApplication, workspace: String, session: String, title: String,
                                 completion: @escaping (Bool) -> Void) {
        let pid = app.processIdentifier
        DispatchQueue.global(qos:.userInitiated).async {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root,0.15)
            let deadline = ProcessInfo.processInfo.systemUptime + 7
            var pressedWorkspace = false
            var pressedTab = false
            var opened = false
            defer { let success = opened; DispatchQueue.main.async { completion(success) } }
            while ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval:0.25)
                guard let window = field(root,kAXFocusedWindowAttribute),
                    CFGetTypeID(window) == AXUIElementGetTypeID() else { continue }
                var queue = [window as! AXUIElement]
                var index = 0
                var onWorkspace = false
                var link: AXUIElement?
                var tabs = [AXUIElement]()
                while index < min(250,queue.count), ProcessInfo.processInfo.systemUptime < deadline {
                    let node = queue[index]
                    index += 1
                    let role = field(node,kAXRoleAttribute) as? String ?? ""
                    if role == "AXWebArea" || role == "AXLink" {
                        if let url = field(node,kAXURLAttribute) as? URL, url.scheme == "tauri",
                           url.host == "localhost", url.path.hasSuffix("/workspace/" + workspace) {
                            if role == "AXLink" { link = node }
                            else {
                                onWorkspace = true
                                if URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.contains(where:{
                                    $0.name == "sessionId" && $0.value == session
                                }) == true { opened = true; return }
                            }
                        }
                    }
                    if role == "AXRadioButton" || role == "AXTab" {
                        if attributes(node).contains(where:{ $0 == title || $0 == "Close chat " + title }) {
                            tabs.append(node)
                        }
                        continue
                    }
                    if ["AXWindow","AXGroup","AXScrollArea","AXWebArea","AXTabGroup","AXList","AXSplitGroup"].contains(role),
                       let children = field(node,kAXChildrenAttribute) as? [AXUIElement] {
                        queue.append(contentsOf:children.prefix(90))
                    }
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { continue }
                if onWorkspace {
                    if !pressedTab, tabs.count == 1 {
                        pressedTab = AXUIElementPerformAction(tabs[0],kAXPressAction as CFString) == .success
                    }
                } else if let link, !pressedWorkspace {
                    pressedWorkspace = AXUIElementPerformAction(link,kAXPressAction as CFString) == .success
                }
            }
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
            // Nested Claude sessions can expose their local ID only on the
            // title group inside the link. Stay within that specific link.
            var sessions = Set<String>()
            for child in children(link).prefix(6) {
                switch role(child) {
                case "AXStaticText": names.formUnion(attributes(child))
                case "AXGroup":
                    sessions.formUnion(attributes(child).filter { Library.hasClaudeSessionLink([$0]) })
                default: break
                }
            }
            if !sessions.isEmpty { return Array(sessions) }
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

    static func captureProject(client: Client, at point: CGPoint) -> Task<String?, Never>? {
        guard ready else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: client.bundle)
        guard let app = apps.first(where: { $0.isActive }) ?? apps.first else { return nil }
        let pid = app.processIdentifier
        return Task.detached(priority: .userInitiated) {
            let names: Set<String>
            switch client {
            case .codex:
                names = Set(Library.CodexProjects().names.values)
            case .claude:
                names = Set(Library.desktopFiles(Library.desktopRoot).compactMap { file -> String? in
                    guard !Task.isCancelled, let data = try? Data(contentsOf: file),
                          let meta = try? JSONSerialization.jsonObject(with: data) as? Object,
                          meta["isArchived"] as? Bool != true else { return nil }
                    return Library.claudeProject(meta)
                })
            case .t3:
                names = Set(LocalSessions.list(.t3, file: Native.t3).compactMap(\.projectName))
            case .conductor:
                return conductorWorkspace(pid: pid, point: point)
            default: return nil
            }
            return projectHeading(pid: pid, point: point, names: names, client: client)
        }
    }

    // The web area identifies the workspace. Its sessionId belongs to the
    // selected tab, which may be a different tab from the one being dragged.
    static func workspaceID(in url: URL) -> String? {
        let path = url.pathComponents
        guard url.scheme == "tauri", url.host == "localhost",
              path.count >= 5, path[1] == "repository", path[3] == "workspace",
              UUID(uuidString: path[4]) != nil else { return nil }
        return path[4]
    }

    private static func conductorWorkspace(pid: pid_t, point: CGPoint) -> String? {
        let source = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(source, 0.12)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(source, Float(point.x), Float(point.y), &hit) == .success,
              var node = hit else { return nil }
        for _ in 0..<16 {
            let role = field(node, kAXRoleAttribute) as? String
            if role == "AXLink" || role == "AXWindow" || Task.isCancelled { return nil }
            if role == "AXWebArea" {
                for value in attributes(node) {
                    if let url = URL(string: value), let id = workspaceID(in: url) { return id }
                }
                return nil
            }
            guard let parent = field(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
        }
        return nil
    }

    // Electron may return its entire window for a hit while a drag is in progress.
    // Only visit containers enclosing the original press, with a bounded lookup.
    private static func enclosing(_ window: AXUIElement, point: CGPoint, deadline: TimeInterval,
                                  matching: (AXUIElement, String?, CGRect) -> Bool) -> AXUIElement? {
        var visited = Set<AXUIElement>()
        func find(_ node: AXUIElement) -> AXUIElement? {
            guard visited.count < 160, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline,
                  visited.insert(node).inserted, let rect = frame(node), rect.contains(point) else { return nil }
            let role = field(node, kAXRoleAttribute) as? String
            if matching(node, role, rect) { return node }
            if role == "AXTextArea" || role == "AXTextField" { return nil }
            guard let children = field(node, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            for child in children.prefix(80) {
                if let match = find(child) { return match }
            }
            return nil
        }
        return find(window)
    }

    // Keep the heading separate so a neighboring row never becomes a title hint.
    static func projectHeading(pid: pid_t, point: CGPoint, names: Set<String>, client: Client = .codex) -> String? {
        guard !names.isEmpty, !Task.isCancelled else { return nil }
        let source = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(source, 0.12)
        func hit(_ x: CGFloat, _ y: CGFloat) -> AXUIElement? {
            var node: AXUIElement?
            guard AXUIElementCopyElementAtPosition(source, Float(x), Float(y), &node) == .success else { return nil }
            return node
        }
        let rowWindow = hit(point.x, point.y).flatMap { field($0, kAXWindowAttribute) }
        guard let raw = rowWindow ?? field(source, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),
              let window = frame(raw as! AXUIElement), window.contains(point),
              point.x - window.minX < min(500, window.width) else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        // Codex names the list even when its project heading is scrolled out of view.
        if client == .codex {
            let prefix = "Chats in "
            if let list = enclosing(raw as! AXUIElement, point: point, deadline: deadline - 0.2, matching: { node, role, _ in
                role == "AXList" && attributes(node).contains { $0.hasPrefix(prefix) }
            }) {
                let projects = attributes(list).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                let matches = names.intersection(projects)
                return matches.count == 1 ? matches.first : nil
            }
        }
        var visited = Set<AXUIElement>()
        let x = window.minX + 60
        var y = point.y - 18
        let limit = max(window.minY, point.y - 680)
        while y > limit, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
            defer { y -= 12 }
            guard var node = hit(x, y) else { continue }
            for _ in 0..<4 {
                guard visited.insert(node).inserted, let rect = frame(node), rect.height <= 54,
                      rect.maxY <= point.y + 1 else { break }
                let fields = attributes(node)
                let matches = names.intersection(fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
                if fields.contains("Pinned") || fields.contains("Recents") { return nil }
                guard let parent = field(node, kAXParentAttribute),
                      CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                node = parent as! AXUIElement
            }
        }
        return nil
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
