import AppKit
import SwiftUI

enum NotchStage { case hidden, target, caught, open }

enum Screen {
    case library, drop, loading, choosing, copying, saved
    var compact: Bool { self == .loading || self == .copying || self == .saved }
}

final class Model: ObservableObject {
    @Published var page: Screen = .library {
        didSet { if page != oldValue { layoutChanged() } }
    }
    @Published var chats: [Chat] = []
    @Published var loading = false
    @Published var source: Client?
    @Published var query = ""
    @Published var notice: String?
    @Published var active: Chat?
    @Published var opening = false
    @Published var needsFolder = false
    @Published var destination: Destination?
    @Published var choices = [Destination]()
    var discover: (Client) -> [Destination] = Desktop.destinations
    @Published var workspaces: [Workspace]?
    var findWorkspaces: () throws -> [Workspace] = { try Workspace.available(in: Native.conductor) }
    var pickerWidth: CGFloat {
        if workspaces != nil || notice != nil || choices.count > 3 { return 410 }
        return choices.count == 3 ? 341 : 240
    }
    var panelHeight: CGFloat {
        if page == .drop || page.compact { return 164 }
        if page == .choosing {
            if workspaces != nil { return 294 }
            if choices.isEmpty { return 96 }
            return notice == nil ? 149 : 222
        }
        return 432
    }
    var putClipboard: (String) -> Bool = Desktop.clipboard
    @Published var receipt: Receipt?
    @Published var hovering = false
    @Published var notch: NotchStage = .hidden
    @Published var pointer: CGFloat = 0
    @Published var dragSource: Client?
    @Published var notchWidth: CGFloat = 185
    @Published var needsAccess = false
    // Optional local smoke-test output contains no titles, IDs or message content.
    static func report(_ status: String) {
        guard CommandLine.arguments.contains("--verify-drop") else { return }
        try? FileHandle.standardOutput.write(contentsOf: Data((status + "\n").utf8))
    }

    var loadChats: () -> [Chat] = Library.load
    var layoutChanged: () -> Void = {}
    var launch: (Receipt, @escaping (Bool) -> Void) -> Void = Desktop.open
    var writeCopy: (Chat, [Line], String, Destination) throws -> Receipt = Transfer.copy
    var dismiss: () -> Void = {}
    var chooseFolder: () -> Void = {}
    var reveal: () -> Void = {}
    var selectingFolder = false
    private var generation = 0
    private var scan = 0
    private let worker = DispatchQueue(label: "dev.nihal.relay.io", qos: .userInitiated)
    var filtered: [Chat] {
        chats.filter { chat in
            (source == nil || chat.source == source)
                && (query.isEmpty
                    || [chat.title, chat.project, (chat.cwd as NSString).lastPathComponent, chat.id, chat.source.rawValue].contains {
                        $0.localizedStandardContains(query)
                    })
        }
    }

    func reset() {
        generation += 1
        opening = false
        needsFolder = false
        active = nil
        workspaces = nil
        choices = []
        destination = nil
        receipt = nil
        notice = nil
        page = .library
        hovering = false
        needsAccess = false
    }

    func refresh(then: (() -> Void)? = nil) {
        scan += 1
        let version = scan
        loading = true
        worker.async {
            let result = self.loadChats()
            DispatchQueue.main.async {
                guard version == self.scan else { return }
                self.chats = result
                self.loading = false
                then?()
            }
        }
    }

    func receive(_ values: [String], from client: Client?, row: Task<[String], Never>? = nil) {
        guard page != .copying, !opening else { return }
        receive(DropContent(hints: values), from: client, row: row)
    }

    func receive(_ content: DropContent, from client: Client?, row: Task<[String], Never>? = nil,
                 project: Task<String?, Never>? = nil) {
        guard page != .copying, !opening else { return }
        let values = content.hints
        reset()
        query = ""
        source = client
        page = .loading
        Self.report(
            "drop: source=\(client?.rawValue ?? "external") payload=\(values.count) capture=\(row != nil) access=\(Sidebar.ready)"
        )
        let version = generation
        if content.file != nil || (client == nil && (content.text?.contains("\n") == true || content.text?.hasPrefix("{") == true)) {
            project?.cancel()
            row?.cancel()
            readDrop(content, version: version)
            return
        }
        refresh {
            guard version == self.generation else { return }
            Task { @MainActor in
                let heading = await project?.value
                guard version == self.generation else { return }
                if let chat = Library.resolve(values, in: self.chats, source: client,
                                              decorated: client != nil, projectName: heading) {
                    row?.cancel()
                    Self.report("matched native drag")
                    self.select(chat)
                    return
                }
                let labels = await row?.value ?? []
                guard version == self.generation else { return }
                let candidates = self.chats.filter { client == nil || $0.source == client }
                Self.report("row: fields=\(labels.count) candidates=\(candidates.count)")
                if heading != nil { Self.report("captured project context") }
                if let chat = Library.resolve(labels, in: candidates, source: client, projectName: heading) {
                    Self.report("matched sidebar")
                    self.select(chat)
                    return
                }
                if let text = content.text, !text.isEmpty, client == nil || (labels.isEmpty && text.contains("\n")),
                    !candidates.contains(where: { $0.title.caseInsensitiveCompare(text) == .orderedSame })
                {
                    self.readDrop(content, version: version)
                    return
                }
                self.page = .library
                self.needsAccess = client != nil && !Sidebar.ready
                if self.needsAccess {
                    self.notice = "Allow Relay in Privacy & Security to read the sidebar row."
                } else if client == .claude && (!labels.isEmpty || !values.isEmpty) {
                    let linked = Library.hasClaudeSessionLink(labels + values)
                    Self.report("Claude Code: session link=\(linked)")
                    self.notice =
                        linked
                        ? "Couldn’t find a unique local transcript for that Claude Code link. Only sessions saved on this Mac can be copied."
                        : "No unique Claude Code match. Drag the session title or choose its local transcript below."
                } else if labels.isEmpty, let client {
                    self.notice = "\(client.rawValue) didn’t expose a chat title. Try dragging from the title text."
                } else {
                    self.notice = "Couldn’t match one local conversation. Paste its link or choose it below."
                }
                Self.report("unresolved")
            }
        }
    }

    private func readDrop(_ content: DropContent, version: Int) {
        worker.async {
            let result = Result { try content.transcript() }
            DispatchQueue.main.async {
                guard version == self.generation else { return }
                do {
                    guard let chat = try result.get() else {
                        throw Problem("Drop a local session, selected text or an exported transcript.")
                    }
                    self.select(chat)
                } catch {
                    self.notice = error.localizedDescription
                    self.page = .library
                    self.refresh()
                }
            }
        }
    }

    func select(_ chat: Chat) {
        guard page != .copying, !opening else { return }
        generation += 1
        active = chat
        receipt = nil
        destination = nil
        notice = nil
        needsAccess = false
        needsFolder = false
        workspaces = nil
        choices = discover(chat.source)
        if choices.isEmpty { notice = "Install another supported app to continue." }
        layoutChanged()
        page = .choosing
        Self.report("choosing destination")
    }

    func copy(to target: Destination, folder: String? = nil) {
        guard page == .choosing, let chat = active, !opening, case .session(let client) = target,
            Client.supported.contains(client), client != chat.source else { return }
        destination = target
        notice = nil
        needsFolder = false
        var cwd = folder ?? chat.cwd
        if target == .session(.conductor), folder == nil {
            let options: [Workspace]
            do {
                options = try findWorkspaces()
            } catch {
                workspaces = []
                notice = "Couldn’t read Conductor’s database. Open Conductor and refresh workspaces."
                layoutChanged()
                return
            }
            let original = cwd.isEmpty ? "" : Transfer.canonicalPath(cwd)
            // A single ready local workspace is the destination even for chats without a project.
            let matches = options.count == 1 ? options : options.filter {
                $0.path == original || $0.repository == original
            }
            guard matches.count == 1 else {
                workspaces = options
                notice = options.isEmpty ? "Create or restore a local workspace in Conductor, then try again." : nil
                layoutChanged()
                return
            }
            cwd = matches[0].path
        }
        workspaces = nil
        beginCopy(to: target, chat: chat, cwd: cwd)
    }

    private func beginCopy(to target: Destination, chat: Chat, cwd: String) {
        if case .session(let client) = target {
            guard client != chat.source else { return }
            var directory: ObjCBool = false
            if !cwd.hasPrefix("/") || !fm.fileExists(atPath: cwd, isDirectory: &directory) || !directory.boolValue {
                chooseFolder()
                return
            }
        }
        generation += 1
        let version = generation
        page = .copying
        let write = writeCopy
        let conductorPID = target == .session(.conductor) ?
            NSRunningApplication.runningApplications(withBundleIdentifier:Client.conductor.bundle).first?.processIdentifier : nil
        // Start I/O immediately. Keep quick copies readable for one pass of the dots.
        let firstFrame = DispatchTime.now()
        let earliestFinish = firstFrame + (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.57)
        worker.async {
            let result = Result { try write(chat, Transcript.read(chat), cwd, target) }
            DispatchQueue.main.asyncAfter(deadline: earliestFinish) {
                guard version == self.generation else { return }
                switch result {
                case .success(var receipt):
                    if let text = receipt.clipboard {
                        guard self.putClipboard(text) else {
                            self.notice = "Couldn’t write to the clipboard."
                            self.page = .choosing
                            return
                        }
                        receipt.clipboard = nil
                    }
                    receipt.refreshPID = conductorPID
                    self.receipt = receipt
                    self.page = .saved
                    Self.report("copy saved")
                case .failure(let error):
                    self.needsFolder = !fm.fileExists(atPath: cwd) || cwd.utf8.count > 200
                    self.notice = error.localizedDescription
                    self.page = .choosing
                    self.reveal()
                }
            }
        }
    }

    func openSaved() {
        guard page == .saved, let receipt, !opening else { return }
        opening = true
        notice = nil
        launch(receipt) { success in
            guard self.receipt?.id == receipt.id else { return }
            self.opening = false
            if success {
                self.dismiss()
            } else {
                switch receipt.destination {
                case .session(.conductor):
                    var saved = receipt
                    saved.refreshPID = nil
                    self.receipt = saved
                    self.notice = "Saved in " + (receipt.cwd as NSString).lastPathComponent + ". Reopen Conductor and select the chat tab."
                case .session(.claude): self.notice = "Saved. Use /resume in Claude’s Code tab."
                case .session(.codex): self.notice = "Saved. Check Recents in Codex."
                case .session(let client): self.notice = "Saved. Check \(client.displayName)’s session list."
                case .paste: self.notice = "Copied. Open the app and paste into a new chat."
                case .editor:
                    self.receipt = Receipt(
                        destination: .markdown, id: receipt.id, cwd: receipt.cwd, document: receipt.document)
                    self.notice = "Saved. The editor couldn’t open it."
                default: self.notice = "Couldn’t open the saved transcript."
                }
                self.reveal()
            }
        }
    }
}
