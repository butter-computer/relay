import AppKit

// Claude Code exposes a link and a sibling actions button for each session.
// Two sessions and a neighboring pane can all be inside the same AX group.
@main
struct ClaudeRows {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = fm.temporaryDirectory.appendingPathComponent("Relay-Claude-" + UUID().uuidString)
        let dest = root.appendingPathComponent("codex")
        let desktop = root.appendingPathComponent("desktop")
        let account = desktop.appendingPathComponent("account/workspace")
        try fm.createDirectory(at: account, withIntermediateDirectories: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        setenv("CODEX_HOME",dest.path,1)
        setenv("CLAUDE_CONFIG_DIR",root.path,1)
        let titles = ["calendar filters", "weekly summary", "calendar filters"]
        let lines = titles.indices.map { [Line(role:"user",text:"Fixture question \($0)"),Line(role:"assistant",text:"Answer \($0)")] }
        let links = titles.map { _ in "local_" + UUID().uuidString.lowercased() }
        var ids = [String]()
        for i in titles.indices {
            let (receipt, _) = try Transfer.writeClaude(lines[i], title:titles[i], cwd:fm.currentDirectoryPath, root:root)
            ids.append(receipt.id)
            let metadata: Object = ["sessionId":links[i],"cliSessionId":receipt.id,"title":titles[i],"cwd":fm.currentDirectoryPath]
            try JSONSerialization.data(withJSONObject:metadata).write(to:account.appendingPathComponent(links[i]+".json"))
        }
        let chats = Library.claude(root:root,desktop:desktop)
        precondition(chats.count == 3)
        let window = NSWindow(contentRect:NSRect(x:70,y:200,width:510,height:290),
                              styleMask:[.borderless],backing:.buffered,defer:false)
        func group(_ frame: NSRect, in parent:NSView, role:NSAccessibility.Role = .group) -> NSView {
            let view = NSView(frame:frame)
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(role)
            parent.addSubview(view)
            return view
        }
        let list = group(NSRect(x:0,y:150,width:510,height:68),in:window.contentView!)
        for i in titles.indices {
            let row = group(NSRect(x:i==2 ? 255 : 0,y:i==1 ? 0 : 34,width:248,height:32),in:list)
            let link = group(NSRect(x:10,y:0,width:190,height:32),in:row,role:.link)
            let titleContainer: NSView
            if i == 0 {
                titleContainer = group(link.bounds, in: link)
                titleContainer.setAccessibilityLabel("title-" + links[i])
            } else {
                titleContainer = link
                link.setAccessibilityURL(URL(string:"https://claude.ai/epitaxy/" + links[i]))
            }
            link.setAccessibilityLabel(titles[i])
            let field = NSTextField(labelWithString:titles[i])
            field.frame = NSRect(x:10,y:4,width:165,height:23)
            titleContainer.addSubview(field)
            let menu = group(NSRect(x:205,y:3,width:35,height:25),in:row,role:.popUpButton)
            menu.setAccessibilityLabel("More options for " + titles[i])
        }
        // Exercise the same selection logic directly on our own test views
        // even when the login screen prevents WindowServer hit testing.
        func fieldsAt(_ point: CGPoint) -> [String] {
            func rect(_ view: NSView) -> CGRect { view.convert(view.bounds, to: list) }
            func deepest(_ view: NSView, _ point: CGPoint) -> NSView? {
                guard rect(view).contains(point) else { return nil }
                for child in view.subviews {
                    if let hit = deepest(child, point) { return hit }
                }
                return view
            }
            return Sidebar.claudeRow(at:point,hit:{deepest(list,$0)},
                role:{$0.accessibilityRole()?.rawValue ?? ""},frame:rect,parent:{$0.superview},children:{$0.subviews},
                attributes:{ node in
                    Set([node.accessibilityLabel(),node.accessibilityURL()?.absoluteString,
                         (node as? NSTextField)?.stringValue].compactMap { $0 })
                })
        }
        let systemHit = CommandLine.arguments.contains("--system-hit")
        if systemHit { window.orderFrontRegardless() }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 160_000_000)
            var failures = 0
            for (x, index) in [(72,0),(5,0),(217,0),(245,0),(80,1),(300,2)] {
                let down = window.convertPoint(toScreen:NSPoint(x:x,y:index==1 ? 166 : 200))
                let ax = CGPoint(x:down.x,y:NSScreen.screens[0].frame.maxY-down.y)
                let fields = systemHit ? await Sidebar.capture(pid:getpid(),point:ax,client:.claude).value
                    : fieldsAt(CGPoint(x:x,y:index==1 ? 16 : 50))
                let match = Library.resolve(fields,in:chats,source:.claude)
                let ok = match?.id == ids[index]
                print("Claude Code row \(index) at x=\(x):",ok ? "correct" : "failed: \(fields)")
                if !ok { failures += 1 }
            }
            if CommandLine.arguments.contains("--integration") {
                let model = Model()
                model.loadChats = { chats }
                let fields = fieldsAt(CGPoint(x:217,y:50))
                model.receive([], from:.claude, row:Task { fields })
                for _ in 0..<250 {
                    if model.page != .loading { break }
                    try? await Task.sleep(nanoseconds:10_000_000)
                }
                precondition(model.page == .choosing && Library.codex(root:dest).isEmpty)
                model.copy(to:.session(.codex))
                for _ in 0..<1600 {
                    if model.page == .saved || model.notice != nil { break }
                    try? await Task.sleep(nanoseconds:20_000_000)
                }
                let copy = Library.codex(root:dest).first { $0.id == model.receipt?.id }
                let actual = copy.flatMap { try? Transcript.read($0) }
                let ok = model.active?.id == ids[0] && model.page == .saved &&
                    model.receipt?.client == .codex && actual == lines[0]
                if !ok { failures += 1 }
                print("Claude sidebar → choose Codex → saved Codex messages:",ok ? "passed" : model.notice ?? "wrong session")
            }
            window.orderOut(nil)
            try? fm.removeItem(at:root)
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }
}
