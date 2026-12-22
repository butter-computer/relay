import Foundation
import SQLite3

typealias Object = [String: Any]
let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].map(URL.init(fileURLWithPath:)) ?? home.appendingPathComponent(".codex")
let claudeHome = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map(URL.init(fileURLWithPath:)) ?? home.appendingPathComponent(".claude")

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum Client: String, CaseIterable {
    case codex = "Codex", claude = "Claude", cursor = "Cursor", t3 = "T3 Code"
    case conductor = "Conductor", opencode = "OpenCode", external = "Transcript"

    static let supported: [Client] = [.codex, .claude, .t3, .conductor]
    var displayName: String { self == .claude ? "Claude Code" : rawValue }

    var bundle: String {
        switch self {
        case .codex: return "com.openai.codex"
        case .claude: return "com.anthropic.claudefordesktop"
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        case .t3: return "com.t3tools.t3code"
        case .conductor: return "com.conductor.app"
        case .opencode: return "ai.opencode.desktop"
        case .external: return ""
        }
    }
}

struct Chat: Identifiable {
    let source: Client
    let id: String
    let alias: String?
    let title: String
    let cwd: String
    let file: URL
    let date: Date
    var imported: [Line]? = nil
    var workspaceTitle: String? = nil
    var workspaceID: String? = nil
    var projectName: String? = nil
    var key: String { source.rawValue + "/" + id }
    var project: String { projectName ?? (cwd.isEmpty ? "No project" : (cwd as NSString).lastPathComponent) }
}

struct Library {
    static let desktopRoot = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    static func desktopFiles(_ root: URL) -> [URL] {
        func children(_ dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        }
        return children(root).flatMap(children).flatMap(children).filter { $0.pathExtension == "json" }
    }

    static func claudeModel(in root: URL = desktopRoot) -> String? {
        let files = desktopFiles(root).map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast) }
        for (file, _) in files.sorted(by: { $0.1 > $1.1 }) {
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONSerialization.jsonObject(with: data) as? Object,
                  record["isArchived"] as? Bool != true,
                  let model = record["model"] as? String,
                  model.range(of: "^claude-[a-z0-9.-]+(\\[1m\\])?$", options: .regularExpression) != nil else { continue }
            return model
        }
        return nil
    }

    static func load() -> [Chat] {
        (codex() + claude() + LocalSessions.catalog()).sorted { $0.date > $1.date }
    }

    // A Codex project can be renamed without moving its folder. Some versions
    // leave threads.project_id empty even for chats grouped in the sidebar.
    struct CodexProjects {
        var names = [String: String]()
        var roots = [String: Set<String>]()

        init(root: URL = codexHome) {
            let db = ReadStore(file: root.appendingPathComponent("state_5.sqlite"))
            do {
                try db.query("""
                    SELECT p.id, p.name, r.path FROM projects p
                    LEFT JOIN project_roots r ON r.project_id = p.id
                    WHERE length(trim(p.name)) > 0
                    """) { row in
                    names[row[0]] = row[1]
                    if !row[2].isEmpty { roots[row[2], default: []].insert(row[0]) }
                }
            } catch {
                // Older indexes have no project tables. Title and ID matching still work.
                names = [:]
                roots = [:]
            }
        }

        func name(projectID: String, cwd: String) -> String? {
            if !projectID.isEmpty { return names[projectID] }
            guard let ids = roots[cwd], ids.count == 1, let id = ids.first else { return nil }
            return names[id]
        }
    }

    static func codex(root: URL = codexHome) -> [Chat] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("state_5.sqlite").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let projects = CodexProjects(root: root)
        let projectColumn = sqlite3_table_column_metadata(db, nil, "threads", "project_id", nil, nil, nil, nil, nil) == SQLITE_OK
            ? "project_id" : "NULL"
        let query = """
        SELECT id, rollout_path, cwd, coalesce(nullif(name,''),title), updated_at, \(projectColumn)
        FROM threads WHERE archived=0 AND source IN ('vscode','cli','appServer','app_server')
        """
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        func field(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        var chats = [Chat]()
        while sqlite3_step(statement) == SQLITE_ROW {
            var file = URL(fileURLWithPath: field(1))
            if !fm.fileExists(atPath: file.path) { file.appendPathExtension("zst") }
            guard file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().appendingPathComponent("sessions").path + "/"),
                  fm.isReadableFile(atPath: file.path) else { continue }
            chats.append(Chat(source: .codex, id: field(0), alias: nil, title: title(field(3)),
                              cwd: field(2), file: file, date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                              projectName: projects.name(projectID: field(5), cwd: field(2))))
        }
        return chats
    }

    static func title(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Untitled chat" : String(text.prefix(180)).replacingOccurrences(of: "\n", with: " ")
    }

    static func claudeProject(_ metadata: Object) -> String? {
        // Claude worktrees have their own cwd but appear under the original project.
        for key in ["originCwd", "cwd"] {
            if let path = metadata[key] as? String, path.hasPrefix("/") {
                return (path as NSString).lastPathComponent
            }
        }
        return nil
    }

    static func claude(root: URL = claudeHome, desktop: URL = desktopRoot) -> [Chat] {
        func children(_ dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        }
        var metadata = [String: Object]()
        for file in desktopFiles(desktop) {
            if let data = try? Data(contentsOf: file), let obj = try? JSONSerialization.jsonObject(with: data) as? Object,
               let id = obj["cliSessionId"] as? String { metadata[id] = obj }
        }
        var chats = [Chat]()
        for dir in children(root.appendingPathComponent("projects")) {
            for file in children(dir) where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                let meta = metadata[id] ?? [:]
                guard UUID(uuidString: id) != nil, meta["isArchived"] as? Bool != true,
                      let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
                var cwd = meta["cwd"] as? String
                var label = meta["title"] as? String
                if cwd == nil || label == nil, let handle = try? FileHandle(forReadingFrom: file) {
                    defer { try? handle.close() }
                    let head = handle.readData(ofLength: 128 * 1024)
                    let length = (try? handle.seekToEnd()) ?? 0
                    try? handle.seek(toOffset: length - min(length, 32768))
                    let tail = handle.readData(ofLength: 32768)
                    for line in (head.split(separator: 10) + tail.split(separator: 10)) {
                        guard let item = try? JSONSerialization.jsonObject(with: line) as? Object else { continue }
                        cwd = cwd ?? item["cwd"] as? String
                        if let custom = item["customTitle"] as? String { label = custom }
                        if label == nil, item["type"] as? String == "user" {
                            label = Transcript.claudeLine(item)?.text
                        }
                    }
                }
                guard let cwd, cwd.hasPrefix("/") else { continue }
                chats.append(Chat(source: .claude, id: id, alias: meta["sessionId"] as? String,
                                  title: title(label ?? ""), cwd: cwd, file: file, date: date,
                                  projectName: claudeProject(meta)))
            }
        }
        return chats
    }

    // A Claude Code URL identifies a specific session. If it has no local
    // transcript, an identical title is not sufficient evidence for a copy.
    static func hasClaudeSessionLink(_ fields: [String]) -> Bool {
        fields.contains { value in
            value.range(of: #"(?:local_[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|claude\.ai/(?:code|epitaxy)/session_[a-z0-9_-]+|claude://resume\?session=)"#,
                        options: [.regularExpression,.caseInsensitive]) != nil
        }
    }

    // Native drags can carry URLs, bare IDs or an application-specific JSON wrapper.
    // Never follow supplied links or read a path from a drag.
    static func resolve(_ values: [String], in chats: [Chat], source: Client? = nil, decorated: Bool = true, projectName: String? = nil) -> Chat? {
        let values = values.map { ($0.removingPercentEncoding ?? $0).lowercased() }
        guard !values.isEmpty else { return nil }
        // Imported T3 IDs contain the UUID of the backing Claude transcript.
        // A T3 link must resolve to the T3 row, even when pasted without an origin.
        let isT3Link = values.contains { $0.contains("t3code://threads/") || $0.contains("app.t3.codes/threads/") || $0.hasPrefix("import:claudeagent:") }
        let origin = source ?? (isT3Link ? .t3 : nil)
        let candidates = chats.filter { origin == nil || $0.source == origin }
        // A Conductor session link also contains a workspace ID. Prefer its
        // explicit chat over the workspace’s currently selected chat.
        let directIDs = candidates.filter { chat in values.contains { $0.contains(chat.id.lowercased()) } }
        if directIDs.count == 1, directIDs.first?.source == .conductor { return directIDs[0] }
        if values.contains(where: { $0.hasPrefix("tauri://localhost/repository/") && $0.contains("sessionid=") }) {
            // A missing or ambiguous tab must not fall back to the workspace's active tab.
            return nil
        }
        let matches = candidates.filter { chat in
            values.contains { value in
                if value.contains(chat.id.lowercased()) { return true }
                guard let alias = chat.alias?.lowercased(), !alias.isEmpty else { return false }
                if value.contains(alias) { return true }
                // Claude sometimes exposes just the UUID part of its desktop key.
                guard alias.hasPrefix("local_") else { return false }
                let uuid = String(alias.dropFirst(6))
                return UUID(uuidString: uuid) != nil && value.contains(uuid)
            }
        }
        if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        if isT3Link || hasClaudeSessionLink(values) { return nil }
        let pool = candidates.filter { $0.title != "Untitled chat" }
        func normalized(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: "[\\s\\p{Cf}]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let labels = Set(values.filter { $0.utf8.count < 1500 }.flatMap { $0.components(separatedBy: .newlines) + [$0] }.map(normalized))
        if !decorated {
            let raw = Set(values.map(normalized))
            let exact = pool.filter { raw.contains(normalized($0.title)) }
            return exact.count == 1 ? exact[0] : nil
        }
        // Never turn a heading into a chat title. Resolve literal session IDs
        // above, then use the nearest project to distinguish equal row labels.
        func unique(_ rows: [(Chat, String)]) -> Chat? {
            guard let origin, let projectName, !projectName.isEmpty else {
                return rows.count == 1 ? rows[0].0 : nil
            }
            let scope = normalized(projectName)
            let scoped = rows.filter { chat, _ in
                if origin == .conductor, let id = chat.workspaceID { return normalized(id) == scope }
                return normalized(chat.project) == scope
            }
            if scoped.count == 1 { return scoped[0].0 }
            // Older Codex catalogs can lack project metadata.
            if origin == .codex, rows.count == 1, rows[0].0.projectName == nil { return rows[0].0 }
            return nil
        }
        let indexed = pool.map { ($0, normalized($0.title)) }
        if source == .claude {
            // Never match a parent just because the child's label mentions it.
            let names = Set(labels.compactMap { label -> String? in
                let name = label.replacingOccurrences(of: "^more options for ", with: "", options: .regularExpression)
                    .replacingOccurrences(of: " started by claude from .+$", with: "", options: .regularExpression)
                return name == label ? nil : name
            })
            if !names.isEmpty {
                let direct = indexed.filter { names.contains($0.1) }
                return unique(direct)
            }
        }
        if origin == .t3 {
            // T3 exposes "title, status, project" even for short titles.
            let rows = indexed.filter { _, title in labels.contains { $0.hasPrefix(title + ", ") } }
            if !rows.isEmpty {
                let qualified = rows.filter { chat, title in
                    labels.contains { label in
                        label.hasPrefix(title + ", ") && label.hasSuffix(", " + normalized(chat.project))
                    }
                }
                // The project on the actual row wins over a heading higher in the sidebar.
                if !qualified.isEmpty { return qualified.count == 1 ? qualified[0].0 : nil }
                // An explicit but unknown project must not select another project's chat.
                if rows.contains(where: { _, title in
                    labels.contains { $0.hasPrefix(title + ", ") && $0.dropFirst(title.count + 2).contains(", ") }
                }) { return nil }
                return unique(rows)
            }
            // T3 also shows ungrouped rows below unrelated project sections.
            // A heading is useful only when a bare title needs disambiguation.
            let bare = indexed.filter { labels.contains($0.1) }
            if bare.count == 1 { return bare[0].0 }
        }
        if origin == .conductor {
            let workspace = candidates.filter { chat in
                guard let title = chat.workspaceTitle else { return false }
                return labels.contains(normalized(title))
            }
            let tabs = indexed.filter { labels.contains("close chat " + $0.1) }
            if !tabs.isEmpty { return unique(tabs) }
            let sessions = indexed.filter { labels.contains($0.1) }
            if workspace.isEmpty && !sessions.isEmpty { return unique(sessions) }
            let matches = Dictionary(grouping: workspace + sessions.map { $0.0 }, by: \.id)
            if !matches.isEmpty { return matches.count == 1 ? matches.values.first?.first : nil }
        }
        let exact = indexed.filter { labels.contains($0.1) }
        if !exact.isEmpty { return unique(exact) }
        // Some renderers concatenate the title and age into a single AX string.
        let ages = labels.map { $0.replacingOccurrences(
            of: #"(?:\d+\s*(?:s|m|h|d|w|mo|yr|min|sec|hr|days?|hours?|minutes?)(?: ago)?|just now)$"#,
            with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        let withoutAge = indexed.filter { $0.1.count >= 5 && ages.contains($0.1) }
        if !withoutAge.isEmpty { return unique(withoutAge) }
        // Accessibility labels can add actions, unread indicators or relative timestamps.
        let alternate = indexed.filter { _, title in
            guard title.count >= 5 else { return false }
            return labels.contains { label in
                if label.hasSuffix("…") || label.hasSuffix("...") {
                    let prefix = String(label.dropLast(label.hasSuffix("…") ? 1 : 3))
                    if prefix.count >= 10 && title.hasPrefix(prefix) { return true }
                }
                return (" " + label + " ").range(of: "(?:^|[\\s,:·])" + NSRegularExpression.escapedPattern(for: title) + "(?:$|[\\s,:·])", options: .regularExpression) != nil
            }
        }
        return unique(alternate)
    }
}
