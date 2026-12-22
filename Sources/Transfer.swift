import Foundation

enum Transfer {
    static func canonicalPath(_ path: String) -> String {
        guard let pointer = realpath(path,nil) else { return path }
        defer { free(pointer) }
        return String(cString:pointer)
    }

    static func copy(_ chat: Chat, lines: [Line], cwd: String, destination: Destination) throws -> Receipt {
        try copy(chat,lines:lines,cwd:cwd,destination:destination,
                 output:home.appendingPathComponent("Library/Application Support/Relay/Transcripts"))
    }

    static func copy(_ chat: Chat, lines: [Line], cwd: String, destination: Destination, output: URL) throws -> Receipt {
        switch destination {
        case .clipboard, .paste:
            return Receipt(destination:destination,id:UUID().uuidString,cwd:cwd,clipboard:Transcript.markdown(lines))
        case .editor, .markdown:
            let file = try document(lines,in:output)
            return Receipt(destination:destination,id:UUID().uuidString,cwd:cwd,document:file)
        case .session: break
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
            throw Problem("The original project folder is missing. Choose another folder.")
        }
        let cwd = canonicalPath(cwd)
        switch destination {
        case .session(let client) where client == .conductor || client == .t3:
            return try Native.save(client, lines, title:chat.title, cwd:cwd,
                store:client == .t3 ? Native.t3 : Native.conductor,root:claudeHome,
                model:Library.claudeModel() ?? "claude-sonnet-4-6")
        case .session(.opencode):
            guard let cli = openCodeCLI else { throw Problem("Install OpenCode CLI v2 to import a session.") }
            return try importOpenCode(lines,title:chat.title,cwd:cwd,cli:cli)
        case .session(.claude):
            return try writeClaude(lines, title: chat.title, cwd: cwd, root: claudeHome, model: Library.claudeModel()).0
        case .session(.codex): return try importCodex(lines,title:chat.title,cwd:cwd)
        default: throw Problem("This app only supports Markdown transcripts.")
        }
    }

    // Produce only fresh message records, with no inherited tool permissions, IDs or hooks.
    static func writeClaude(_ lines: [Line], title: String, cwd: String, root: URL, model: String? = nil) throws -> (Receipt, URL) {
        let key = cwd.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        guard key.utf8.count <= 200 else { throw Problem("Choose a folder with a shorter path for Claude Code.") }
        let dir = root.appendingPathComponent("projects").appendingPathComponent(key)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID().uuidString.lowercased()
        let file = dir.appendingPathComponent(id + ".jsonl")
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = Date()
        var data = Data()
        func append(_ obj: Object) throws {
            data.append(try JSONSerialization.data(withJSONObject: obj, options: .withoutEscapingSlashes))
            data.append(10)
        }
        var parent: Any = NSNull()
        for (index, line) in lines.enumerated() {
            let uuid = UUID().uuidString.lowercased()
            var msg: Object = ["role": line.role, "content": line.text]
            if line.role == "assistant" {
                msg = ["role": line.role, "type": "message", "id": "msg_" + uuid,
                       "content": [["type":"text", "text":line.text]], "stop_reason":"end_turn",
                       "stop_sequence":NSNull(), "usage":["input_tokens":0,"output_tokens":0]]
                if let model { msg["model"] = model }
            }
            try append(["type":line.role, "message":msg, "parentUuid":parent, "uuid":uuid, "sessionId":id,
                        "cwd":cwd, "isSidechain":false, "userType":"external", "version":"2.1.332",
                        "timestamp":date.string(from: now.addingTimeInterval(Double(index - lines.count) / 1000))])
            parent = uuid
        }
        try append(["type":"custom-title", "customTitle":title, "sessionId":id])
        let temp = dir.appendingPathComponent("." + id + ".tmp")
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Problem("Couldn’t create the session file.")
        }
        defer { try? fm.removeItem(at: temp) }
        let output = try FileHandle(forWritingTo: temp)
        try output.write(contentsOf: data)
        try output.close()
        try fm.moveItem(at: temp, to: file)
        return (Receipt(client: .claude, id: id, cwd: cwd), file)
    }

    static func executable(_ client: Client) throws -> URL {
        let tool = client.rawValue.lowercased()
        let bundled = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                       "/Applications/Codex.app/Contents/Resources/codex"]
        let paths = (client == .codex ? bundled : []) + [home.path + "/.local/bin/", "/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + tool }
        guard let path = paths.first(where: fm.isExecutableFile) else { throw Problem("Install the \(client.rawValue) CLI to open this chat.") }
        return URL(fileURLWithPath: path)
    }

    static func run(_ process: Process) throws {
        var env = process.environment ?? ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
    }

    static func importCodex(_ lines: [Line], title: String, cwd: String, root: URL = codexHome) throws -> Receipt {
        // Codex only accepts detected Claude sessions. Give its importer an isolated
        // Claude directory containing just the selected chat text, while keeping the real Codex home.
        let temp = fm.temporaryDirectory.appendingPathComponent("Relay-" + UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let staging = temp.appendingPathComponent(".claude")
        let (_, file) = try writeClaude(lines, title: title, cwd: cwd, root: staging, model: "imported")
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = try executable(.codex)
        p.arguments = ["app-server"]
        p.currentDirectoryURL = temp
        p.environment = ProcessInfo.processInfo.environment.merging(["HOME":temp.path, "CODEX_HOME":root.path,
                                                                     "CLAUDE_CONFIG_DIR":staging.path]) { _, new in new }
        p.standardInput = input
        p.standardOutput = output
        try run(p)
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            p.waitUntilExit()
        }
        func send(_ method: String, _ params: Object, _ id: Int? = nil) throws {
            var request: Object = ["method": method, "params": params]
            if let id { request["id"] = id }
            var data = try JSONSerialization.data(withJSONObject: request)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        try send("initialize", ["clientInfo":["name":"relay","title":"Relay","version":"1.0"],
                                "capabilities":["experimentalApi":true]], 1)
        var buffer = Data()
        let failure = Problem("Codex couldn’t confirm the import. Check recent threads before retrying.")
        while true {
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { break }
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                let value = try JSONSerialization.jsonObject(with: buffer[..<end]) as? Object
                buffer.removeSubrange(...end)
                guard let value else { continue }
                if value["error"] != nil { throw failure }
                if value["id"] as? Int == 1 {
                    try send("initialized", [:])
                    let session = ["path":file.path, "cwd":cwd, "title":title]
                    let item: Object = ["itemType":"SESSIONS","description":"Relay","cwd":cwd,"details":["sessions":[session]]]
                    try send("externalAgentConfig/import", ["migrationItems":[item]], 2)
                }
                if value["method"] as? String == "externalAgentConfig/import/completed" {
                    guard let params = value["params"] as? Object, let results = params["itemTypeResults"] as? [Object],
                          let success = (results.first?["successes"] as? [Object])?.first,
                          let id = success["target"] as? String, UUID(uuidString: id) != nil else { throw failure }
                    return Receipt(client: .codex, id: id, cwd: cwd)
                }
            }
        }
        throw failure
    }
}
