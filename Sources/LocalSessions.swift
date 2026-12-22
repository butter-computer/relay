import Foundation
import SQLite3

// These are optional, read-only adapters. An absent or changed store should
// never stop the other providers from loading.
struct ReadStore {
    let file: URL
    func query(_ sql: String, _ id: String? = nil, row: ([String]) throws -> Void) throws {
        do {
            try read(sql, id, flags: SQLITE_OPEN_READONLY, row: row)
        } catch ReadFailure.cannotOpen {
            // A closed Conductor WAL can lack its -wal and -shm files. Let SQLite
            // initialize them under its own locks, without creating a database or
            // allowing data changes. Never ignore a live WAL with immutable=1.
            guard file.lastPathComponent == "conductor.db" else { throw Self.failure }
            try read(sql, id, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, row: row)
        }
    }

    private enum ReadFailure: Error { case cannotOpen }
    private static let failure = Problem("Can’t read this chat. Try dropping an exported transcript.")

    private func read(_ sql: String, _ id: String?, flags: Int32, row: ([String]) throws -> Void) throws {
        let error = Self.failure
        func check(_ status: Int32) throws {
            if status == SQLITE_CANTOPEN && flags == SQLITE_OPEN_READONLY { throw ReadFailure.cannotOpen }
            guard status == SQLITE_OK else { throw error }
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try check(sqlite3_open_v2(file.path, &db, flags, nil))
        sqlite3_busy_timeout(db, 250)
        if flags & SQLITE_OPEN_READWRITE != 0 {
            try check(sqlite3_exec(db, "PRAGMA query_only=ON", nil, nil, nil))
        }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil))
        guard sqlite3_stmt_readonly(stmt) != 0 else { throw error }
        if let id {
            guard sqlite3_bind_text(stmt, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw error }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return
            case SQLITE_ROW:
                try autoreleasepool {
                    try row(
                        (0..<sqlite3_column_count(stmt)).map { i in
                            sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
                        })
                }
            default: throw error
            }
        }
    }
}

enum LocalSessions {
    static func catalog(base: URL = home) -> [Chat] {
        let support = base.appendingPathComponent("Library/Application Support")
        let paths: [(Client, URL)] = [
            (.conductor, support.appendingPathComponent("com.conductor.app/conductor.db")),
            (.t3, base.appendingPathComponent(".t3/userdata/statev2.sqlite")),
        ]
        return paths.flatMap { list($0.0, file: $0.1) }
    }

    static func list(_ source: Client, file: URL) -> [Chat] {
        let sql: String
        switch source {
        case .cursor:
            sql = """
                SELECT json_extract(value,'$.composerId'),json_extract(value,'$.name'),'',
                  coalesce(json_extract(value,'$.lastUpdatedAt'),json_extract(value,'$.createdAt'))/1000
                FROM cursorDiskKV WHERE key GLOB 'composerData:*' AND json_valid(value)
                  AND json_array_length(value,'$.fullConversationHeadersOnly')>0
                  AND NOT coalesce(json_extract(value,'$.isArchived'),0)
                """
        case .t3:
            sql = """
                SELECT t.thread_id,t.title,coalesce(json_extract(t.payload_json,'$.worktreePath'),p.workspace_root),
                  strftime('%s',t.updated_at),p.project_id,p.workspace_root FROM orchestration_v2_projection_threads t
                  JOIN projection_projects p ON t.project_id=p.project_id
                  WHERE t.deleted_at IS NULL AND t.archived_at IS NULL AND p.deleted_at IS NULL
                """
        case .conductor:
            sql = """
                SELECT s.id,s.title,r.root_path,strftime('%s',s.updated_at),
                  CASE WHEN w.active_session_id=s.id THEN w.id END,
                  CASE WHEN w.active_session_id=s.id THEN coalesce(nullif(w.workspace_name,''),replace(w.branch,'-',' ')) END,
                  w.workspace_path,w.id FROM sessions s
                JOIN workspaces w ON w.id=s.workspace_id JOIN repos r ON r.id=w.repository_id
                WHERE w.state!='archived' AND coalesce(s.is_hidden,0)=0
                """
        case .opencode:
            sql = """
                SELECT id,title,directory,time_updated/1000 FROM session_v2
                WHERE time_archived IS NULL AND parent_id IS NULL
                """
        default: return []
        }
        var projectTitles = [String: String]()
        if source == .t3 {
            // Older T3 databases may only expose a root path.
            try? ReadStore(file: file).query("SELECT project_id,title FROM projection_projects WHERE deleted_at IS NULL") {
                if !$0[1].isEmpty { projectTitles[$0[0]] = $0[1] }
            }
        }
        var chats = [Chat]()
        do {
            try ReadStore(file: file).query(sql) { r in
                guard r[0].count >= 8 else { return }
                var cwd = r[2].hasPrefix("/") ? r[2] : ""
                if source == .conductor, r[6].hasPrefix("/"), fm.fileExists(atPath:r[6]) { cwd = r[6] }
                chats.append(
                    Chat(
                        source: source, id: r[0], alias: source == .conductor && !r[4].isEmpty ? r[4] : nil,
                        title: Library.title(r[1]), cwd: cwd, file: file,
                        date: Date(timeIntervalSince1970: Double(r[3]) ?? 0),
                        workspaceTitle: source == .conductor && !r[5].isEmpty ? r[5] : nil,
                        workspaceID: source == .conductor ? r[7] : nil,
                        projectName: source == .t3 ? projectTitles[r[4]] ?? (r[5] as NSString).lastPathComponent : nil))
            }
        } catch { return [] }
        return chats
    }

    static func read(_ chat: Chat) throws -> [Line] {
        let sql: String
        switch chat.source {
        case .cursor:
            // Header order, not timestamp order, follows the active conversation.
            sql = """
                SELECT json_extract(b.value,'$.type'),json_extract(b.value,'$.text')
                FROM cursorDiskKV c, json_each(c.value,'$.fullConversationHeadersOnly') h
                JOIN cursorDiskKV b ON b.key='bubbleId:'||?1||':'||json_extract(h.value,'$.bubbleId')
                WHERE c.key='composerData:'||?1 AND json_valid(b.value)
                ORDER BY cast(h.key AS INTEGER)
                """
        case .t3:
            sql = """
                SELECT role,json_extract(payload_json,'$.text') FROM orchestration_v2_projection_messages
                WHERE thread_id=?1 AND role IN ('user','assistant') AND streaming=0 ORDER BY created_at,rowid
                """
        case .conductor:
            sql = """
                SELECT role,content FROM session_messages WHERE session_id=?1 AND cancelled_at IS NULL AND sent_at IS NOT NULL
                AND role IN ('user','assistant') ORDER BY created_at,rowid
                """
        case .opencode:
            sql = """
                SELECT type,data FROM session_message WHERE session_id=?1 AND type IN ('user','assistant') ORDER BY seq
                """
        default: throw Problem("Unsupported session format.")
        }
        var lines = [Line]()
        var bytes = 0
        try ReadStore(file: chat.file).query(sql, chat.id) { r in
            let line: Line?
            switch chat.source {
            case .cursor:
                line = r[0] == "1" || r[0] == "2" ? Line(role: r[0] == "1" ? "user" : "assistant", text: r[1]) : nil
            case .conductor where r[0] == "assistant":
                let message = try JSONSerialization.jsonObject(with: Data(r[1].utf8)) as? Object
                line = message.flatMap(Transcript.claudeLine)
            case .opencode:
                let item = try JSONSerialization.jsonObject(with: Data(r[1].utf8)) as? Object
                line = item.flatMap { Transcript.openCodeLine($0, role: r[0]) }
            default: line = Line(role: r[0], text: r[1])
            }
            guard let line, !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            bytes += line.text.utf8.count
            guard bytes < 32 * 1024 * 1024 else { throw Problem("This chat exceeds 32 MB of message text.") }
            lines.append(line)
        }
        return lines
    }
}
