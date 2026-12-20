import AppKit
import SwiftUI

enum NotchStage { case hidden, target, caught, open }

enum Screen {
    case library, drop, loading, copying, saved
    var compact: Bool { self == .loading || self == .copying || self == .saved }
}

final class Model: ObservableObject {
    @Published var page: Screen = .library {
        didSet { if page.compact != oldValue.compact { layoutChanged() } }
    }
    @Published var chats: [Chat] = []
    @Published var loading = false
    @Published var source: Client?
    @Published var query = ""
    @Published var notice: String?
    @Published var active: Chat?
    @Published var opening = false
    @Published var needsFolder = false
    var destination: Client? { receipt?.client ?? active?.source.other ?? source?.other }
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
    var writeCopy: (Chat, [Line], String) throws -> Receipt = Transfer.copy
    var dismiss: () -> Void = {}
    var chooseFolder: () -> Void = {}
    var reveal: () -> Void = {}
    var selectingFolder = false
    private var generation = 0
    private var scan = 0
    private let worker = DispatchQueue(label: "dev.nihal.relay.io", qos: .userInitiated)
    var filtered: [Chat] {
        chats.filter { chat in
            (source == nil || chat.source == source) && (query.isEmpty ||
                [chat.title, chat.project, chat.id, chat.source.rawValue].contains { $0.localizedStandardContains(query) })
        }
    }

    func reset() {
        generation += 1
        opening = false
        needsFolder = false
        active = nil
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
        reset()
        query = ""
        source = client
        page = .loading
        Self.report("drop: source=\(client?.rawValue ?? "external") payload=\(values.count) capture=\(row != nil) access=\(Sidebar.ready)")
        let version = generation
        refresh {
            guard version == self.generation else { return }
            if let chat = Library.resolve(values, in: self.chats, source: client) {
                row?.cancel()
                Self.report("matched native drag")
                self.select(chat)
                return
            }
            Task { @MainActor in
                let labels = await row?.value ?? []
                guard version == self.generation else { return }
                let candidates = self.chats.filter { client == nil || $0.source == client }
                Self.report("row: fields=\(labels.count) candidates=\(candidates.count)")
                if let chat = Library.resolve(labels, in: candidates, source: client) {
                    Self.report("matched sidebar")
                    self.select(chat)
                    return
                }
                self.page = .library
                self.needsAccess = client != nil && !Sidebar.ready
                if self.needsAccess {
                    self.notice = "Allow Relay in Privacy & Security to read the sidebar row."
                } else if client == .claude && (!labels.isEmpty || !values.isEmpty) {
                    let linked = Library.hasClaudeSessionLink(labels + values)
                    Self.report("Claude Code: session link=\(linked)")
                    self.notice = linked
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

    func select(_ chat: Chat, folder: String? = nil) {
        guard page != .copying, !opening else { return }
        generation += 1
        let version = generation
        let cwd = folder ?? chat.cwd
        active = chat
        receipt = nil
        notice = nil
        needsFolder = false
        needsAccess = false
        page = .copying
        let write = writeCopy
        // Start I/O immediately. Keep quick copies readable for one pass of the dots.
        let firstFrame = DispatchTime.now()
        let earliestFinish = firstFrame + (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.57)
        worker.async {
            let result = Result { try write(chat, Transcript.read(chat), cwd) }
            DispatchQueue.main.asyncAfter(deadline: earliestFinish) {
                guard version == self.generation else { return }
                switch result {
                case .success(let receipt):
                    self.receipt = receipt
                    self.page = .saved
                    Self.report("copy saved")
                case .failure(let error):
                    self.needsFolder = !fm.fileExists(atPath: cwd) || cwd.utf8.count > 200
                    self.notice = error.localizedDescription
                    self.page = .library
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
                self.notice = receipt.client == .claude
                    ? "Saved. Use /resume in Claude’s Code tab."
                    : "Saved. Open this chat from Recents in Codex."
                self.reveal()
            }
        }
    }
}
