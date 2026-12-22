import Foundation

struct Line: Equatable {
    let role: String
    let text: String
}

struct Transcript {
    static func claudeLine(_ item: Object) -> Line? {
        guard item["isSidechain"] as? Bool != true, item["isMeta"] as? Bool != true,
              item["isCompactSummary"] as? Bool != true,
              let role = item["type"] as? String, ["user","assistant"].contains(role),
              let message = item["message"] as? Object, message["role"] as? String == role,
              message["model"] as? String != "<synthetic>" else { return nil }
        let text = message["content"] as? String ?? (message["content"] as? [Object] ?? [])
            .compactMap { block in block["type"] as? String == "text" ? block["text"] as? String : nil }
            .joined(separator: "\n")
        if role == "user" && ["<local-command-", "<command-name>", "<task-notification>", "<system-reminder>", "<teammate-message"].contains(where: text.hasPrefix) { return nil }
        return clean(role, text)
    }

    static func codexLine(_ item: Object) -> Line? {
        guard item["type"] as? String == "response_item", let p = item["payload"] as? Object,
              p["type"] as? String == "message", let role = p["role"] as? String,
              ["user","assistant"].contains(role), let blocks = p["content"] as? [Object] else { return nil }
        let kinds = (p["internal_chat_message_metadata_passthrough"] as? Object)?["content_item_kinds"] as? [String]
        let text = blocks.enumerated().compactMap { index, block -> String? in
            guard ["input_text","output_text","text"].contains(block["type"] as? String ?? ""),
                  let text = block["text"] as? String else { return nil }
            if role == "user" {
                if let kinds, index < kinds.count { return kinds[index] == "user.text" ? text : nil }
                if ["# AGENTS.md instructions", "<environment_context>", "<turn_aborted>", "<permissions instructions>",
                    "<subagent_notification>", "<skill>", "<collaboration_mode>", "<app-context>"].contains(where: text.hasPrefix) { return nil }
            }
            return text
        }.joined(separator: "\n")
        return clean(role, text)
    }

    static func clean(_ role: String, _ text: String) -> Line? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Line(role: role, text: text)
    }

    static func read(_ chat: Chat) throws -> [Line] {
        if let lines = chat.imported { return try validated(lines) }
        if chat.source != .claude && chat.source != .codex {
            return try validated(LocalSessions.read(chat))
        }
        let handle: FileHandle
        var decoder: Process?
        if chat.file.pathExtension == "zst" {
            guard let binary = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].first(where: fm.isExecutableFile) else {
                throw Problem("This chat is compressed. Install zstd with Homebrew to open it.")
            }
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["-dc", "--", chat.file.path]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            decoder = process
            handle = pipe.fileHandleForReading
        } else {
            handle = try FileHandle(forReadingFrom: chat.file)
        }
        defer {
            try? handle.close()
            if let decoder, decoder.isRunning { decoder.terminate() }
        }
        var lines = [Line](), pending = Data(), size = 0
        func consume(_ data: Data) throws {
            guard !data.isEmpty else { return }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? Object else { return }
            let line = chat.source == .codex ? codexLine(obj) : claudeLine(obj)
            if let line {
                size += line.text.utf8.count
                guard size < 32 * 1024 * 1024 else { throw Problem("This chat exceeds 32 MB of message text.") }
                lines.append(line)
            }
        }
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            var start = data.startIndex
            for end in data.indices where data[end] == 10 {
                pending.append(data[start..<end])
                try autoreleasepool { try consume(pending) }
                pending.removeAll(keepingCapacity: true)
                start = end + 1
            }
            pending.append(data[start...])
            if pending.count > 128 * 1024 * 1024 { throw Problem("A transcript entry is too large to read.") }
        }
        try consume(pending)
        if let decoder {
            decoder.waitUntilExit()
            guard decoder.terminationStatus == 0 else { throw Problem("Couldn’t decompress this chat.") }
        }
        return try validated(lines)
    }

    static func validated(_ lines: [Line]) throws -> [Line] {
        guard lines.reduce(0, { $0 + $1.text.utf8.count }) < 32 * 1024 * 1024 else {
            throw Problem("This chat exceeds 32 MB of message text.")
        }
        guard lines.contains(where: { $0.role == "user" }) else { throw Problem("No user messages found in this local session.") }
        return lines
    }
}
