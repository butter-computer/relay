import AppKit

@main
struct DropTest {
    @MainActor static func main() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("Relay-Drop-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        setenv("CLAUDE_CONFIG_DIR", root.path, 1)
        setenv("CODEX_HOME", root.path, 1)
        let title = "Test sidebar row identification"
        let lines = [Line(role:"user",text:"Sample question"), Line(role:"assistant",text:"Sample reply")]
        let (receipt, _) = try Transfer.writeClaude(lines, title:title, cwd:fm.currentDirectoryPath, root:root)
        let model = Model()
        var launched = [String]()
        var dismissed = false
        model.launch = { value, finish in launched.append(value.id); finish(true) }
        model.dismiss = { dismissed = true }
        model.loadChats = { Library.claude(root:root,desktop:root.appendingPathComponent("missing")) }
        model.writeCopy = { chat, messages, cwd, target in
            precondition(target == .session(.codex))
            precondition(chat.id == receipt.id && messages == lines)
            return Receipt(client:.codex,id:UUID().uuidString,cwd:cwd)
        }
        func check(_ payload: [String], row: Task<[String], Never>?) async throws {
            model.receive(payload, from: .claude, row: row)
            for _ in 0..<200 {
                if model.page != .loading { break }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            precondition(model.page == .choosing && model.receipt == nil && model.destination == nil)
            precondition(!model.choices.contains(.session(.claude)))
            model.copy(to:.session(.codex))
            var sawCopy = false
            for _ in 0..<200 {
                if model.page == .copying { sawCopy = true }
                if model.page == .saved || model.notice != nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            precondition(model.page == .saved && model.active?.id == receipt.id)
            precondition(sawCopy || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            precondition(model.receipt?.client == .codex && launched.isEmpty && !dismissed)
        }
        try await check([], row: Task { ["More options for " + title] })
        try await check(["unrelated internal drag field"], row: Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            return ["claude.ai/epitaxy/local_" + receipt.id]
        })
        try await check([receipt.link!.absoluteString], row: nil)
        try await Task.sleep(nanoseconds: 1_550_000_000)
        precondition(model.page == .saved && !dismissed && launched.isEmpty)
        model.openSaved()
        precondition(launched == [model.receipt!.id] && dismissed)
        model.reset()
        model.writeCopy = { _,_,_,_ in throw Problem("Copy failed") }
        model.select(Library.claude(root:root,desktop:root.appendingPathComponent("missing"))[0])
        model.copy(to:.session(.codex))
        for _ in 0..<100 {
            if model.page != .copying { break }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        precondition(model.notice == "Copy failed" && model.page == .choosing && model.receipt == nil)
        print("Explicit destination, persistent Done, explicit Open and failed copy passed")
    }
}
