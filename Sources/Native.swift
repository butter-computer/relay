import Foundation
import SQLite3

// Only existing, version-checked local stores. All identifiers in the INSERTs
// are fresh. No UPDATE, REPLACE, migrations, queued agent turns or tool state.
private final class ImportStore {
    private var db: OpaquePointer?
    let failure: Problem
    init(_ path: URL, client: Client) throws {
        failure = Problem("Couldn’t save a session in \(client.rawValue). Check the app version and try again.")
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            db = nil
            throw Problem("Open \(client.rawValue) and set up a local project first.")
        }
        sqlite3_busy_timeout(db, 1500)
        try run("PRAGMA foreign_keys = ON")
        try run("BEGIN IMMEDIATE")
        let t3 = client == .t3
        let version = try run(
            t3
                ? "SELECT max(migration_id) FROM effect_sql_migrations"
                : "SELECT max(version) FROM _sqlx_migrations WHERE success=1")
        guard version == (t3 ? "135" : "121") else {
            throw Problem("Relay hasn’t verified this version of \(client.rawValue). No session was added.")
        }
    }
    deinit { sqlite3_close(db) }  // SQLite rolls back any uncommitted transaction.

    @discardableResult func run(_ sql: String, _ values: [String] = []) throws -> String? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
            sqlite3_bind_parameter_count(stmt) == values.count
        else { throw failure }
        for (i, value) in values.enumerated() {
            guard
                sqlite3_bind_text(
                    stmt, Int32(i + 1), value, Int32(value.utf8.count),
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw failure }
        }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return sqlite3_column_text(stmt, 0).map { String(cString: $0) }
        case SQLITE_DONE: return nil
        case SQLITE_BUSY, SQLITE_LOCKED: throw Problem("The session store is busy. Try again in a moment.")
        default: throw failure
        }
    }
}

struct Workspace: Identifiable {
    let id: String
    let path: String
    let repository: String
    static func available(in file: URL) throws -> [Self] {
        var rows = [Self]()
        try ReadStore(file: file).query(
            """
            SELECT w.id,w.workspace_path,r.root_path FROM workspaces w JOIN repos r ON r.id=w.repository_id
            WHERE w.state='ready' AND w.hosting_server_url IS NULL AND w.sandbox_provider IS NULL
            ORDER BY w.updated_at DESC
            """
        ) { row in
            var dir: ObjCBool = false
            guard row[1].hasPrefix("/"), fm.fileExists(atPath: row[1], isDirectory: &dir), dir.boolValue else {
                return
            }
            rows.append(
                Self(id: row[0], path: Transfer.canonicalPath(row[1]), repository: Transfer.canonicalPath(row[2])))
        }
        return rows
    }
}

enum Native {
    static let conductor = home.appendingPathComponent(
        "Library/Application Support/com.conductor.app/conductor.db")
    static let t3 = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
    private static func uuid() -> String { UUID().uuidString.lowercased() }
    private static func json(_ object: Object) throws -> String {
        String(
            decoding: try JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes),
            as: UTF8.self)
    }

    static func save(
        _ client: Client, _ lines: [Line], title: String, cwd: String,
        store: URL, root: URL, model: String
    ) throws -> Receipt {
        guard [.t3, .conductor].contains(client),
            lines.allSatisfy({ ["user", "assistant"].contains($0.role) && !$0.text.contains("\0") })
        else { throw Problem("Unsupported session content.") }
        let db = try ImportStore(store, client: client)
        let workspace: Workspace?
        if client == .conductor {
            let options = try Workspace.available(in: store).filter { $0.path == cwd }
            guard options.count == 1 else { throw Problem("Choose a ready, local Conductor workspace.") }
            workspace = options.first
        } else {
            workspace = nil
        }
        // Both clients resume Claude Agent sessions by their local transcript UUID.
        // Reuse the generated UUIDs and times, never the originating conversation's.
        let (backing, file) = try Transfer.writeClaude(lines, title: title, cwd: cwd, root: root, model: model)
        var committed = false
        defer { if !committed { try? fm.removeItem(at: file) } }
        let records = try Data(contentsOf: file).split(separator: 10).prefix(lines.count).map { data -> Object in
            guard let record = try JSONSerialization.jsonObject(with: data) as? Object else { throw db.failure }
            return record
        }
        let times = records.compactMap { $0["timestamp"] as? String }
        guard times.count == lines.count, let start = times.first, let end = times.last else { throw db.failure }
        let native = backing.id
        let id: String
        if let workspace {
            id = uuid()
            let lastUser = lines.lastIndex { $0.role == "user" } ?? 0
            try db.run(
                """
                INSERT INTO sessions(id,workspace_id,claude_session_id,agent_type,title,status,permission_mode,
                    model,created_at,updated_at,last_user_message_at,is_hidden,feed_offset)
                VALUES(?,?,?,'claude',?,'idle','default',
                    coalesce((SELECT model FROM sessions WHERE agent_type='claude' AND model IS NOT NULL ORDER BY updated_at DESC LIMIT 1),'sonnet'),
                    ?,?,?,0,-1)
                """, [id, workspace.id, native, title, start, end, times[lastUser]])
            var turn = uuid()
            for (i, line) in lines.enumerated() {
                if line.role == "user" { turn = uuid() }
                guard let sdk = records[i]["uuid"] as? String, let message = records[i]["message"] as? Object
                else { throw db.failure }
                let body =
                    line.role == "user"
                    ? line.text
                    : try json([
                        "type": "assistant", "message": message,
                        "uuid": sdk, "session_id": native, "parent_tool_use_id": NSNull(),
                    ])
                try db.run(
                    """
                    INSERT INTO session_messages(id,session_id,role,content,created_at,sent_at,sdk_message_id,turn_id)
                    VALUES(?,?,?,?,?,?,?,?)
                    """, [uuid(), id, line.role, body, times[i], times[i], sdk, turn])
            }
            guard
                try db.run(
                    "SELECT count(*) FROM session_messages WHERE session_id=? AND sent_at IS NOT NULL AND queue_order IS NULL",
                    [id]) == String(lines.count)
            else { throw db.failure }
        } else {
            id = "import:claudeAgent:" + native
            try writeT3(
                db, id: id, native: native, lines: lines, times: times, title: title, cwd: cwd, model: model,
                file: file, start: start, end: end)
        }
        try db.run("COMMIT")
        committed = true
        var saved = Receipt(client:client,id:id,cwd:cwd)
        saved.workspaceID = workspace?.id
        saved.sessionTitle = title
        return saved
    }

    // T3 Code v0.1.16, schema 135. Run-less V2 imported history, a provider
    // binding and a stopped resume cursor. Triggers maintain search and counts.
    private static func writeT3(
        _ db: ImportStore, id: String, native: String, lines: [Line], times: [String],
        title: String, cwd: String, model: String, file: URL, start: String, end: String
    ) throws {
        let project: String
        if let existing = try db.run(
            "SELECT project_id FROM projection_projects WHERE workspace_root=? AND deleted_at IS NULL AND archived_at IS NULL",
            [cwd])
        {
            project = existing
        } else {
            guard
                try db.run(
                    "SELECT project_id FROM projection_projects WHERE workspace_root=? AND deleted_at IS NULL",
                    [cwd]) == nil
            else {
                throw Problem("Unarchive this project in T3 Code first.")
            }
            project = uuid()
            try db.run(
                "INSERT INTO projection_projects(project_id,title,workspace_root,scripts_json,created_at,updated_at) VALUES(?,?,?,'[]',?,?)",
                [project, (cwd as NSString).lastPathComponent, cwd, start, end])
        }
        let provider = "provider-thread:provider:claudeAgent:provider-instance:claudeAgent:native-thread:" + native
        let null = NSNull()
        let mode = "approval-required"
        let thread: Object = [
            "createdBy": "system", "creationSource": "server", "id": id, "projectId": project, "title": title,
            "providerInstanceId": "claudeAgent", "modelSelection": ["instanceId": "claudeAgent", "model": model],
            "runtimeMode": mode, "interactionMode": "default", "branch": null, "worktreePath": null,
            "linkedPullRequest": null,
            "branchPullRequest": null, "activeProviderThreadId": provider, "historyOrigin": "v1_import",
            "lineage": ["parentThreadId": null, "relationshipToParent": null, "rootThreadId": id] as Object,
            "forkedFrom": null, "createdAt": start, "updatedAt": end, "archivedAt": null,
            "settledOverride": "settled",
            "settledAt": end, "unsettledAt": null, "snoozedUntil": null, "snoozedAt": null, "pinnedAt": null,
            "pinOrderKey": null, "activeOrderKey": null, "lastVisitedAt": null, "deletedAt": null,
        ]
        try db.run(
            """
            INSERT INTO orchestration_v2_projection_threads(thread_id,project_id,title,default_provider,runtime_mode,
                interaction_mode,active_provider_thread_id,created_at,updated_at,payload_json,provider_instance_id)
            VALUES(?,?,?,'claudeAgent',?,'default',?,?,?,?,'claudeAgent')
            """, [id, project, title, mode, provider, start, end, try json(thread)])
        let binding: Object = [
            "id": provider, "driver": "claudeAgent", "providerInstanceId": "claudeAgent",
            "providerSessionId": null,
            "appThreadId": id, "ownerNodeId": null,
            "nativeThreadRef": ["driver": "claudeAgent", "nativeId": native, "strength": "strong"],
            "nativeConversationHeadRef": null, "status": "idle", "firstRunOrdinal": null, "lastRunOrdinal": null,
            "handoffIds": [],
            "forkedFrom": null, "pendingBackgroundTasks": [], "contextUsage": null, "nativeMetadata": null,
            "goal": null,
            "createdAt": start, "updatedAt": end,
        ]
        try db.run(
            """
            INSERT INTO orchestration_v2_projection_provider_threads(provider_thread_id,thread_id,provider,status,
                updated_at,payload_json,driver,provider_instance_id)
            VALUES(?,?,'claudeAgent','idle',?,?,'claudeAgent','claudeAgent')
            """, [provider, id, end, try json(binding)])
        for (i, line) in lines.enumerated() {
            let at = times[i]
            let mid = id + String(format: ":%06d", i)
            let item = "agent-session-import:v2:turn-item:" + mid
            let user = line.role == "user"
            let type = line.role + "_message"
            let msg: Object = [
                "id": mid, "threadId": id, "createdBy": user ? "user" : "agent", "creationSource": "server",
                "runId": null, "nodeId": null, "role": line.role, "text": line.text, "attachments": [],
                "streaming": false,
                "createdAt": at, "updatedAt": at,
            ]
            try db.run(
                """
                INSERT INTO orchestration_v2_projection_messages(message_id,thread_id,role,streaming,created_at,updated_at,payload_json)
                VALUES(?,?,?,0,?,?,?)
                """, [mid, id, line.role, at, at, try json(msg)])
            var turn: Object = [
                "id": item, "threadId": id, "runId": null, "nodeId": null, "providerThreadId": null,
                "providerTurnId": null,
                "nativeItemRef": null, "parentItemId": null, "ordinal": i + 1, "status": "completed",
                "title": null, "startedAt": at,
                "completedAt": at, "updatedAt": at, "type": type, "messageId": mid, "text": line.text,
            ]
            if user {
                turn["createdBy"] = "user"
                turn["creationSource"] = "server"
                turn["inputIntent"] = "turn_start"
                turn["attachments"] = []
            } else {
                turn["streaming"] = false
            }
            try db.run(
                "INSERT INTO orchestration_v2_turn_item_positions(thread_id,turn_item_id,ordinal) VALUES(?,?,?)",
                [id, item, String(i + 1)])
            try db.run(
                """
                INSERT INTO orchestration_v2_projection_turn_items(turn_item_id,thread_id,ordinal,type,status,updated_at,payload_json)
                VALUES(?,?,?,?,'completed',?,?)
                """, [item, id, String(i + 1), type, at, try json(turn)])
        }
        let attrs = try fm.attributesOfItem(atPath: file.path)
        var stamp: Object = [
            "provider": "claudeAgent", "providerInstanceId": "claudeAgent", "providerSessionId": native,
            "filePath": file.path,
        ]
        stamp["size"] = attrs[.size]
        stamp["device"] = attrs[.systemNumber]
        stamp["inode"] = (attrs[.systemFileNumber] as? NSNumber)?.stringValue
        stamp["mtimeMs"] = (attrs[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970 * 1000) }
        stamp["birthtimeMs"] = (attrs[.creationDate] as? Date).map { Int($0.timeIntervalSince1970 * 1000) }
        try db.run(
            """
            INSERT INTO provider_session_runtime(thread_id,provider_name,adapter_key,runtime_mode,status,last_seen_at,
                resume_cursor_json,runtime_payload_json,provider_instance_id)
            VALUES(?,'claudeAgent','claudeAgent',?,'stopped',?,?,?,'claudeAgent')
            """,
            [
                id, mode, end, try json(["threadId": id, "resume": native]),
                try json(["cwd": cwd, "importedTranscripts": [stamp]]),
            ])
        guard
            try db.run(
                "SELECT item_count FROM orchestration_v2_projection_thread_item_counts WHERE thread_id=?", [id])
                == String(lines.count)
        else { throw db.failure }
    }
}
