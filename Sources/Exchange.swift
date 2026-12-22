import Foundation

extension Transcript {
    static func openCodeLine(_ item: Object, role: String) -> Line? {
        if role == "user", let text = item["text"] as? String { return clean(role, text) }
        guard role == "assistant", let parts = item["content"] as? [Object] else { return nil }
        return clean(
            role,
            parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n"))
    }

    static func markdown(_ lines: [Line]) -> String {
        // Quoting every line makes a heading in the chat distinct from a turn.
        lines.map { line in
            let label = line.role == "user" ? "User" : "Assistant"
            let text = line.text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            return "## " + label + "\n\n" + text
        }.joined(separator: "\n\n") + "\n"
    }

    static func plain(_ text: String) -> [Line] {
        var role: String?
        var body = [String]()
        var lines = [Line]()
        func flush() {
            guard let role else { return }
            let quoted = body.filter { !$0.isEmpty }
            let value =
                quoted.allSatisfy { $0.hasPrefix("> ") }
                ? quoted.map { String($0.dropFirst(2)) }.joined(separator: "\n")
                : body.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if let line = clean(role, value) { lines.append(line) }
        }
        for row in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let tag = row.trimmingCharacters(in: .whitespaces).lowercased()
            switch tag {
            case "## user", "**user**", "user:", "## you":
                flush()
                role = "user"
                body = []
            case "## assistant", "**assistant**", "**cursor**", "assistant:", "## claude":
                flush()
                role = "assistant"
                body = []
            default: body.append(row)
            }
        }
        flush()
        return lines.contains { $0.role == "user" } ? lines : [Line(role: "user", text: text)]
    }

    static func exchange(_ data: Data, format: String, title: String) throws -> Chat {
        let bad = Problem("Unsupported transcript. Try a Markdown or plain text export.")
        guard !data.isEmpty, data.count < 32 * 1024 * 1024 else {
            throw Problem("Drop a nonempty transcript under 32 MB.")
        }
        var lines = [Line]()
        switch format {
        case "md", "markdown", "txt":
            guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw bad }
            lines = plain(text)
        case "json", "jsonl":
            let items: [Object]
            if format == "jsonl" {
                items = try data.split(separator: 10).map { row in
                    guard let record = try JSONSerialization.jsonObject(with: row) as? Object else { throw bad }
                    return record
                }
            } else {
                let json = try JSONSerialization.jsonObject(with: data)
                let object = json as? Object
                if let requests = object?["requests"] as? [Object] {
                    // VS Code chat exports pair each request with response parts.
                    for request in requests {
                        let message = request["message"] as? Object
                        guard let prompt = message?["text"] as? String ?? request["message"] as? String,
                            let user = clean("user", prompt)
                        else { continue }
                        lines.append(user)
                        let text = (request["response"] as? [Object] ?? []).compactMap { part -> String? in
                            guard part["kind"] == nil || part["kind"] as? String == "markdownContent" else {
                                return nil
                            }
                            return part["value"] as? String ?? (part["content"] as? Object)?["value"] as? String
                        }.joined(separator: "\n")
                        if let reply = clean("assistant", text) { lines.append(reply) }
                    }
                    items = []
                } else if let rows = object?["messages"] as? [Object] ?? json as? [Object] {
                    items = rows
                } else {
                    throw bad
                }
            }
            for item in items {
                let kind = item["type"] as? String
                if kind == "response_item" {
                    if let line = codexLine(item) { lines.append(line) }
                } else if item["message"] != nil {
                    if let line = claudeLine(item) { lines.append(line) }
                } else if let role = item["role"] as? String ?? kind,
                    ["user", "assistant", "gemini", "model"].contains(role),
                    item["isMeta"] as? Bool != true
                {
                    let name = role == "user" ? "user" : "assistant"
                    if let value = item["content"] as? String ?? item["text"] as? String,
                        let line = clean(name, value)
                    {
                        lines.append(line)
                    } else if let parts = item["content"] as? [Object] {
                        let text = parts.compactMap { block -> String? in
                            guard (block["type"] as? String ?? "text") == "text", block["thought"] as? Bool != true
                            else { return nil }
                            return block["text"] as? String
                        }.joined(separator: "\n")
                        if let line = clean(name, text) { lines.append(line) }
                    }
                }
            }
        default: throw bad
        }
        return Chat(
            source: .external, id: UUID().uuidString, alias: nil, title: Library.title(title), cwd: "",
            file: URL(fileURLWithPath: "/dev/null"), date: Date(), imported: try validated(lines))
    }
}

// Only a file object explicitly supplied by AppKit can reach this reader.
// A dropped string, JSON path or web link never causes a file or URL fetch.
struct DropContent {
    var hints: [String] = []
    var text: String?
    var file: URL?

    func transcript() throws -> Chat? {
        if let file {
            let ext = file.pathExtension.lowercased()
            guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost",
                ["md", "markdown", "txt", "json", "jsonl"].contains(ext),
                let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                size < 32 * 1024 * 1024
            else { throw Problem("Drop a local .md, .txt, .json or .jsonl transcript under 32 MB.") }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 32 * 1024 * 1024) ?? Data()
            return try Transcript.exchange(data, format: ext, title: file.deletingPathExtension().lastPathComponent)
        }
        guard let text, !text.isEmpty else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains("\n")
            && (URL(string: trimmed)?.scheme != nil || UUID(uuidString: trimmed) != nil || trimmed.hasPrefix("ses_")
                || trimmed.hasPrefix("local_"))
        {
            return nil
        }
        let data = Data(text.utf8)
        let json =
            (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) && (try? JSONSerialization.jsonObject(with: data)) != nil
        let name = json ? "Dropped transcript" : String(trimmed.prefix(80).prefix(while: { !$0.isNewline }))
        return try Transcript.exchange(data, format: json ? "json" : "txt", title: name)
    }
}
