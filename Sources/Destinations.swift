import Foundation

enum Destination: Hashable, Identifiable {
    case session(Client)
    case editor(URL)
    case paste(URL)
    case markdown
    case clipboard

    var id: Self { self }
    var name: String {
        switch self {
        case .session(let client): return client.displayName
        case .editor(let url), .paste(let url): return url.deletingPathExtension().lastPathComponent
        case .markdown: return "Markdown file"
        case .clipboard: return "Clipboard"
        }
    }
    var needsPaste: Bool {
        if case .paste = self { return true }
        return false
    }
    var detail: String {
        switch self {
        case .session(.opencode): return "Session · CLI v2"
        case .session: return "New session"
        case .editor: return "Markdown"
        case .paste: return "Paste in chat"
        case .markdown: return "Finder"
        case .clipboard: return "Paste anywhere"
        }
    }
    var action: String {
        switch self {
        case .session(.opencode): return "Copy resume command"
        case .clipboard: return "Close"
        case .markdown: return "Show in Finder"
        default: return "Open in " + name
        }
    }
}

struct Receipt {
    let destination: Destination
    let id: String
    let cwd: String
    var refreshPID: Int32?
    var workspaceID: String?
    var sessionTitle: String?
    var action: String {
        refreshPID == nil ? destination.action : "Restart & Open Conductor"
    }
    var document: URL?
    var clipboard: String?

    init(destination: Destination, id: String, cwd: String, document: URL? = nil, clipboard: String? = nil) {
        self.destination = destination
        self.id = id
        self.cwd = cwd
        self.document = document
        self.clipboard = clipboard
    }
    init(client: Client, id: String, cwd: String) {
        self.init(destination: .session(client), id: id, cwd: cwd)
    }
    var client: Client? {
        if case .session(let client) = destination { return client }
        return nil
    }
    func t3Link(environment: String) -> URL? {
        let prefix = "import:claudeAgent:"
        guard client == .t3, UUID(uuidString:environment) != nil, id.hasPrefix(prefix),
            UUID(uuidString:String(id.dropFirst(prefix.count))) != nil,
            let encoded = id.addingPercentEncoding(withAllowedCharacters:.alphanumerics) else { return nil }
        return URL(string:"t3code://threads/\(environment)/\(encoded)")
    }
    var link: URL? {
        if client == .t3 {
            let environment = Native.t3.deletingLastPathComponent().appendingPathComponent("environment-id")
            guard let value = try? String(contentsOf:environment,encoding:.utf8) else { return nil }
            return t3Link(environment:value.trimmingCharacters(in:.whitespacesAndNewlines))
        }
        guard UUID(uuidString: id) != nil else { return nil }
        switch client {
        case .claude: return URL(string: "claude://resume?session=\(id)")
        case .codex: return URL(string: "codex://threads/\(id)")
        default: return nil
        }
    }
}

extension Transfer {
    static func document(_ lines: [Line], in directory: URL) throws -> URL {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("Relay-\(UUID().uuidString).md")
        guard
            fm.createFile(
                atPath: url.path, contents: Data(Transcript.markdown(lines).utf8),
                attributes: [.posixPermissions: 0o600])
        else { throw Problem("Couldn’t save this transcript.") }
        return url
    }

    static var openCodeCLI: URL? {
        [
            home.path + "/.opencode/bin/opencode", home.path + "/.local/bin/opencode",
            "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode", home.path + "/.bun/bin/opencode",
        ]
        .first(where: fm.isExecutableFile).map { URL(fileURLWithPath: $0) }
    }

    // Use the v2 importer, with fresh IDs and text only. Never write into the
    // application's live database or import tools, credentials or permissions.
    static func importOpenCode(
        _ lines: [Line], title: String, cwd: String, cli: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Receipt {
        func identifier(_ prefix: String) -> String {
            prefix + "_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(26)
        }
        let id = identifier("ses")
        let end = Int(Date().timeIntervalSince1970 * 1000)
        let start = end - lines.count
        let tokens: Object = ["input": 0, "output": 0, "reasoning": 0, "cache": ["read": 0, "write": 0]]
        let info: Object = [
            "id": id, "title": title, "projectID": "global", "location": ["directory": cwd],
            "time": ["created": start, "updated": end], "tokens": tokens, "cost": 0,
        ]
        let messages: [Object] = lines.enumerated().map { index, line in
            let time = start + index
            var data: Object = ["type": line.role, "id": identifier("msg"), "time": ["created": time]]
            if line.role == "user" {
                data["text"] = line.text
                data["files"] = []
                data["agents"] = []
            } else {
                data["time"] = ["created": time, "completed": time]
                data["content"] = [["type": "text", "text": line.text]]
                data["model"] = ["id": "imported", "providerID": "relay"]
                data["agent"] = "build"
                data["finish"] = "stop"
                data["tokens"] = tokens
                data["cost"] = 0
            }
            return data
        }
        let temp = fm.temporaryDirectory.appendingPathComponent("Relay-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let file = temp.appendingPathComponent("session.json")
        try JSONSerialization.data(withJSONObject: ["info": info, "messages": messages]).write(to: file)
        let p = Process()
        p.executableURL = cli
        p.arguments = ["session", "import", file.path, "--directory", cwd, "--standalone"]
        p.environment = environment.merging(["OPENCODE_DISABLE_AUTOUPDATE": "1", "OPENCODE_DISABLE_MODELS_FETCH": "1"])
        { _, v in v }
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardInput = FileHandle.nullDevice
        try run(p)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, String(decoding: output, as: UTF8.self).contains(id)
        else { throw Problem("OpenCode couldn’t confirm the import. Check your sessions and use OpenCode CLI v2.") }
        return Receipt(client: .opencode, id: id, cwd: cwd)
    }
}
