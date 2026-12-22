import AppKit
import SQLite3

// An actual AppKit list, served by the macOS Accessibility APIs in this test
// process. No user permission, external application or synthetic input events.
@main
struct SidebarRows {
    static let titles = ["Build macOS calendar widget", "music[recently played]"]
    static let ids = [UUID().uuidString, UUID().uuidString]

    static func seed(_ root: URL) throws {
        let sessions = root.appendingPathComponent("sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        var db: OpaquePointer?
        precondition(sqlite3_open(root.appendingPathComponent("state_5.sqlite").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ text: String) { precondition(sqlite3_exec(db,text,nil,nil,nil) == SQLITE_OK) }
        sql("CREATE TABLE threads(id, rollout_path, cwd, name, title, updated_at, archived, source)")
        sql("CREATE TABLE projects(id, name)")
        sql("CREATE TABLE project_roots(project_id, path)")
        sql("INSERT INTO projects VALUES ('a','Renamed project'),('b','Other project')")
        sql("INSERT INTO project_roots VALUES ('a','/tmp'),('b','/other')")
        for i in titles.indices {
            let file = sessions.appendingPathComponent(ids[i]+".jsonl")
            let row: Object = ["type":"response_item","payload":["type":"message","role":"user",
                "content":[["type":"input_text","text":"Message for test row \(i)"]]]]
            try JSONSerialization.data(withJSONObject:row).write(to:file)
            sql("INSERT INTO threads VALUES ('\(ids[i])','\(file.path)','/tmp','\(titles[i])','',\(i),0,'vscode')")
        }
        sql("ALTER TABLE threads ADD COLUMN project_id")
        sql("INSERT INTO threads SELECT 'other-thread',rollout_path,cwd,name,title,updated_at,archived,source,'b' FROM threads WHERE id='\(ids[0])'")
    }

    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = fm.temporaryDirectory.appendingPathComponent("Relay-AX-"+UUID().uuidString)
        setenv("CODEX_HOME",root.path,1)
        setenv("CLAUDE_CONFIG_DIR",root.path,1)
        try seed(root)
        let window = NSWindow(contentRect:NSRect(x:80,y:200,width:340,height:285),
                              styleMask:[.borderless],backing:.buffered,defer:false)
        let list = NSView(frame:window.contentView!.bounds)
        list.setAccessibilityElement(true)
        list.setAccessibilityRole(.group)
        window.contentView!.addSubview(list)
        let heading = NSTextField(labelWithString: "Renamed project")
        heading.frame = NSRect(x: 44, y: 254, width: 244, height: 24)
        list.addSubview(heading)
        var fields: [NSTextField] = []
        for (i,title) in titles.enumerated() {
            let field = NSTextField(labelWithString:title)
            field.frame = NSRect(x:50,y:220-i*34,width:244,height:24)
            list.addSubview(field)
            fields.append(field)
        }
        let controller = App()
        controller.panel.isReleasedWhenClosed = false
        controller.model.launch = { _,_ in fatalError("Opened the destination without a click") }
        controller.model.loadChats = { Library.codex(root:root) }
        controller.model.writeCopy = { chat, lines, cwd, target in
            precondition(target == .session(.claude))
            return try Transfer.writeClaude(lines, title: chat.title, cwd: cwd, root: root).0
        }
        controller.captureRow = { _, point in Sidebar.capture(pid: getpid(), point: point) }
        let projects = Library.CodexProjects(root: root)
        let chats = Library.codex(root: root)
        precondition(chats.first { $0.id == ids[0] }?.project == "Renamed project")
        precondition(chats.first { $0.id == "other-thread" }?.project == "Other project")
        precondition(Library.resolve([titles[0]], in: chats, source: .codex) == nil)
        controller.captureProject = { _, point in
            Task.detached { Sidebar.projectHeading(pid: getpid(), point: point, names: Set(projects.names.values)) }
        }
        window.orderFrontRegardless()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            let model = controller.model
            var failures = 0
            for (x, index) in [(100,0),(20,0),(20,1),(312,1),(100,1),(90,1),(115,0)] {
                let down = window.convertPoint(toScreen:NSPoint(x:x,y:232-34*index))
                let ax = CGPoint(x:down.x, y:NSScreen.screens[0].frame.maxY-down.y)
                if x == 90 { fields[index].stringValue = titles[index] + "2m" }
                if x == 115 {
                    // The original row and heading can both disappear during reordering.
                    list.setAccessibilityRole(.list)
                    list.setAccessibilityLabel("Chats in Renamed project")
                    heading.isHidden = true
                }
                controller.begin(at: down, down: ax, from: .codex)
                controller.timer?.invalidate()
                controller.timer = nil
                // Internal sorting can hide the row as soon as the pointer moves.
                if x == 115 {
                    try? await Task.sleep(nanoseconds: 110_000_000)
                    fields[index].isHidden = true
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
                let screen = NSScreen.screens[0]
                let target = NSPoint(x:screen.frame.midX, y:screen.frame.maxY-100)
                controller.track(point:target, pressed:true, on:screen)
                controller.track(point:target, pressed:false, on:screen)
                for _ in 0..<250 {
                    if model.page == .choosing && model.notice == nil { model.copy(to:.session(.claude)) }
                    if model.page == .saved || model.notice != nil { break }
                    try? await Task.sleep(nanoseconds:10_000_000)
                }
                let copies = Library.claude(root: root, desktop: root.appendingPathComponent("missing"))
                let copy = copies.first { $0.id == model.receipt?.id }
                let actual = copy.flatMap { try? Transcript.read($0) }
                let ok = model.page == .saved && model.active?.id == ids[index] && actual?.first?.text == "Message for test row \(index)"
                if !ok { failures += 1 }
                print("Row \(index) at x=\(x):",ok ? "correct copy" : model.notice ?? "wrong conversation")
                controller.hide(animated: false)
            }
            // Drag into the physical notch, back out, then quickly reopen. An
            // earlier hide completion must not order the new panel off screen.
            let screen = NSScreen.screens[0]
            let outside = NSPoint(x:screen.frame.minX+40,y:screen.frame.midY)
            let center = NSPoint(x:screen.frame.midX,y:screen.frame.maxY-10)
            controller.begin(at: outside,from:.codex)
            controller.timer?.invalidate()
            controller.timer = nil
            controller.track(point:center,pressed:true,on:screen)
            precondition(model.notch == .target && model.hovering)
            controller.track(point:outside,pressed:true,on:screen)
            precondition(!model.hovering)
            controller.track(point:outside,pressed:false,on:screen)
            precondition(model.notch == .hidden)
            model.reset()
            controller.show()
            try? await Task.sleep(nanoseconds: 260_000_000)
            precondition(model.notch == .open && controller.panel.isVisible)
            controller.hide(animated:false)
            print("Notch hit area, drag exit, cancellation and rapid reopen passed")
            window.orderOut(nil)
            try? fm.removeItem(at:root)
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }
}
