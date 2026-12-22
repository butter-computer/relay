import AppKit

@main
struct PickerTest {
    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = fm.temporaryDirectory.appendingPathComponent("RelayPicker-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let testLines = [Line(role: "user", text: "What's next?"), Line(role: "assistant", text: "Next step")]
        let chatFile = try Transfer.document(testLines, in: root)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = Model()
        model.loadChats = { [] }
        var prompts = 0
        model.chooseFolder = { prompts += 1 }
        model.findWorkspaces = { [] }
        model.writeCopy = { _, _, _, _ in fatalError("Unexpected write") }
        precondition(board.writeObjects([chatFile as NSURL]))
        model.receive(DragPayload.read(board), from: nil)
        for _ in 0..<200 where model.page != .choosing { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(model.active?.imported == testLines)
        model.copy(to: .session(.claude))
        precondition(prompts == 1 && model.receipt == nil)
        model.copy(to: .session(.conductor))
        precondition(model.workspaces?.isEmpty == true && model.page == .choosing && model.notice != nil)
        let emptyNotice = model.notice
        model.findWorkspaces = { throw Problem("Unreadable store") }
        model.copy(to: .session(.conductor))
        precondition(model.workspaces?.isEmpty == true && model.page == .choosing)
        precondition(model.notice != nil && model.notice != emptyNotice)
        model.findWorkspaces = { [] }
        model.copy(to: .session(.conductor))
        precondition(model.notice == emptyNotice)
        model.reset()
        let workspace = Workspace(id: "only", path: root.path, repository: root.appendingPathComponent("repo").path)
        let other = Workspace(id: "other", path: root.appendingPathComponent("other").path, repository: "/other")
        let sibling = Workspace(id: "sibling", path: other.path, repository: workspace.repository)
        func selectSource(_ source: Client, _ cwd: String) {
            model.select(Chat(source: source, id: UUID().uuidString, alias: nil, title: "Test",
                              cwd: cwd, file: chatFile, date: Date(), imported: testLines))
        }
        // Multiple unrelated workspaces, or two worktrees of the same repository, need a choice.
        for (options, cwd) in [([workspace, other], ""), ([workspace, sibling], workspace.repository)] {
            model.findWorkspaces = { options }
            selectSource(.codex, cwd)
            model.copy(to: .session(.conductor))
            precondition(model.page == .choosing && model.workspaces?.count == 2 && model.notice == nil)
        }
        model.writeCopy = { _, lines, folder, target in
            precondition(lines == testLines && target == .session(.conductor) && folder == workspace.path)
            return Receipt(client: .conductor, id: UUID().uuidString, cwd: folder)
        }
        let cases: [(Client, String, [Workspace])] = [
            (.codex, root.deletingLastPathComponent().path, [workspace]),
            (.claude, "/different/project", [workspace]),
            (.t3, "", [workspace]),
            (.external, "", [workspace]),
            (.codex, workspace.repository, [other, workspace]),
        ]
        for (source, cwd, options) in cases {
            model.findWorkspaces = { options }
            selectSource(source, cwd)
            model.copy(to: .session(.conductor))
            precondition(model.page == .copying && model.workspaces == nil && model.notice == nil)
            for _ in 0..<200 where model.page == .copying { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(model.page == .saved && model.receipt?.cwd == workspace.path && prompts == 1)
        }
        model.reset()
        print("Conductor single workspace, unique match and ambiguous workspace selection passed")
        let screen = NSScreen.screens[0]
        let notch = NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 10)
        let controller = App()
        controller.panel.isReleasedWhenClosed = false
        let start = NSPoint(x: 100, y: 200)
        let allowed: [String: Client] = [
            "com.openai.codex": .codex, "com.anthropic.claudefordesktop": .claude,
            "com.t3tools.t3code": .t3, "com.conductor.app": .conductor,
        ]
        for (bundle, client) in allowed { precondition(DragSource.client(bundleID: bundle) == client) }
        for id in [nil, "", "com.apple.finder", "com.apple.Safari", "com.google.Chrome", "com.openai.codex.helper"] {
            precondition(DragSource.client(bundleID: id) == nil)
        }
        controller.captureRow = { _, _ in fatalError("Unexpected sidebar read") }
        for source: Client? in [nil, .external, .cursor, .opencode] {
            controller.begin(at: start, from: source)
            controller.lastChange = -1 // Simulate a native pasteboard change near the notch.
            controller.track(point: notch, pressed: true, on: screen)
            precondition(controller.timer == nil && controller.origin == nil && !controller.canAcceptDrop)
            precondition(!controller.dragActive && controller.model.notch == .hidden)
            controller.receive(DropContent(file: chatFile))
            controller.track(point: notch, pressed: false, on: screen)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(controller.model.page == .library && controller.model.notch == .hidden)
        print("Finder, browsers, unknown and unsupported sources ignored")
        let installed = Desktop.destinations(excluding: .external)
        print("Installed destinations:", installed.map(\.name))
        for source in Client.supported {
            let workspaceID = UUID().uuidString
            let tabURL = URL(string: "tauri://localhost/repository/repo/workspace/\(workspaceID)?activeTabType=session&sessionId=\(UUID().uuidString)")!
            let fixture = Chat(
                source: source, id: UUID().uuidString, alias: nil, title: "Calendar navigation",
                cwd: root.path, file: chatFile, date: Date(), imported: testLines,
                workspaceID: source == .conductor ? workspaceID : nil)
            let target: Client = source == .claude ? .codex : .claude
            let otherChat = Chat(source: source, id: UUID().uuidString, alias: nil, title: fixture.title,
                                 cwd: source == .conductor ? root.path : "/tmp/different-project",
                                 file: chatFile, date: Date(), imported: testLines,
                                 workspaceID: source == .conductor ? UUID().uuidString : nil)
            controller.model.loadChats = { [otherChat, fixture] }
            controller.captureProject = { client, _ in
                precondition(client == source)
                return Task { client == .conductor ? Sidebar.workspaceID(in: tabURL) : fixture.project }
            }
            controller.captureRow = { client, _ in
                precondition(client == source)
                return Task { [fixture.title] }
            }
            var writes = 0
            controller.model.writeCopy = { chat, lines, _, destination in
                precondition(chat.id == fixture.id && lines == testLines && destination == .session(target))
                writes += 1
                return Receipt(client: target, id: UUID().uuidString, cwd: root.path)
            }
            controller.begin(at: NSPoint(x: 100, y: 200), from: source)
            controller.timer?.invalidate()
            controller.timer = nil
            controller.track(point: notch, pressed: true, on: screen)
            precondition(controller.model.notch == .target && controller.canAcceptDrop)
            controller.track(point: notch, pressed: false, on: screen)
            for _ in 0..<250 where controller.model.page != .choosing {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            precondition(controller.model.page == .choosing && controller.model.active?.id == fixture.id)
            precondition(controller.model.choices == installed.filter { $0 != .session(source) })
            precondition(writes == 0 && controller.model.destination == nil)
            controller.model.copy(to: .session(target))
            controller.model.copy(to: .session(target))
            for _ in 0..<250 where controller.model.page != .saved {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            precondition(controller.model.page == .saved && writes == 1)
            controller.hide(animated: false)
            print("Simulated", source.displayName, "sidebar → notch → choose → saved passed")
        }
    }
}
