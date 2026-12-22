import Foundation
import SQLite3

@main
struct NativeTests {
    static func main() throws {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("RelayNative-" + UUID().uuidString)
        try fm.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        let claude = root.appendingPathComponent(".claude")
        let codex = root.appendingPathComponent(".codex")
        try fm.createDirectory(at: codex, withIntermediateDirectories: false)
        let t3 = root.appendingPathComponent("t3.sqlite")
        let conductor = root.appendingPathComponent("conductor.db")
        func sql(_ file: URL, _ command: String) {
            var db: OpaquePointer?
            precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            precondition(
                sqlite3_exec(db, command, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        }
        // Build empty test stores from the installed schemas. Never copy any chat data.
        func schema(_ source: URL, _ target: URL, _ tables: [String]) throws {
            var commands = ""
            try ReadStore(file: source).query(
                "SELECT tbl_name,sql FROM sqlite_master WHERE type='table' AND sql IS NOT NULL"
            ) { row in
                if tables.contains(row[0]) { commands += row[1] + ";\n" }
            }
            sql(target, commands)
        }
        try schema(
            Native.conductor, conductor,
            ["sessions", "session_messages", "workspaces", "repos", "_sqlx_migrations"])
        sql(
            conductor,
            """
            INSERT INTO _sqlx_migrations(version,description,success,checksum,execution_time) VALUES(121,'fixture',1,x'00',0);
            INSERT INTO repos(id,root_path) VALUES('repo','\(project.path)');
            INSERT INTO workspaces(id,repository_id,state,workspace_path) VALUES('active','repo','ready','\(project.path)'),
                ('missing','repo','ready','/missing-relay-test-folder'),('archived','repo','archived','\(project.path)');
            """)
        // Closing Conductor can leave a WAL-mode database without its shared files.
        sql(conductor, "PRAGMA journal_mode=WAL; PRAGMA wal_checkpoint(TRUNCATE)")
        // macOS SQLite sometimes preserves empty sidecars even after close.
        for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: conductor.path + suffix) {
            try fm.removeItem(atPath: conductor.path + suffix)
        }
        precondition(!fm.fileExists(atPath: conductor.path + "-wal"))
        precondition(!fm.fileExists(atPath: conductor.path + "-shm"))
        let available = try Workspace.available(in: conductor)
        precondition(available.map(\.id) == ["active"])
        do {
            try ReadStore(file: conductor).query("DELETE FROM workspaces") { _ in }
            fatalError("Workspace discovery must be read-only")
        } catch is Problem {}
        let missing = root.appendingPathComponent("missing").appendingPathComponent("conductor.db")
        try fm.createDirectory(at: missing.deletingLastPathComponent(), withIntermediateDirectories: false)
        do {
            _ = try Workspace.available(in: missing)
            fatalError("A database failure must not look like an empty workspace list")
        } catch is Problem {}
        precondition(!fm.fileExists(atPath: missing.path))
        try schema(
            Native.t3, t3,
            [
                "effect_sql_migrations", "projection_projects", "provider_session_runtime",
                "orchestration_v2_projection_threads", "orchestration_v2_projection_provider_threads",
                "orchestration_v2_projection_messages", "orchestration_v2_projection_turn_items",
                "orchestration_v2_turn_item_positions", "orchestration_v2_projection_thread_item_counts",
                "orchestration_v2_projection_turn_item_counts", "orchestration_v2_projection_runs",
            ])
        sql(t3, "INSERT INTO effect_sql_migrations(migration_id,name) VALUES(135,'test')")
        try ReadStore(file: Native.t3).query(
            "SELECT sql FROM sqlite_master WHERE type='trigger' AND name IN ('orchestration_v2_turn_item_counts_insert','orchestration_v2_thread_item_counts_count_insert','orchestration_v2_thread_item_counts_count_update')"
        ) { sql(t3, $0[0]) }
        let lines = [
            Line(role: "user", text: "Initial request 🎯"), Line(role: "assistant", text: "First answer\nline 2"),
            Line(role: "user", text: "Follow up"), Line(role: "assistant", text: "Reply"),
        ]
        func catalog(_ client: Client) -> [Chat] {
            switch client {
            case .t3, .conductor: return LocalSessions.list(client, file: client == .t3 ? t3 : conductor)
            case .claude: return Library.claude(root: claude, desktop: root.appendingPathComponent("absent"))
            default: return Library.codex(root: codex)
            }
        }
        func save(_ client: Client, _ messages: [Line]) throws -> Chat {
            let receipt: Receipt
            let title = "Relay fixture " + UUID().uuidString
            switch client {
            case .t3, .conductor:
                receipt = try Native.save(
                    client, messages, title: title, cwd: project.path, store: client == .t3 ? t3 : conductor,
                    root: claude, model: "claude-sonnet-4-6")
            case .claude:
                receipt = try Transfer.writeClaude(messages, title: title, cwd: project.path, root: claude).0
            default: receipt = try Transfer.importCodex(messages, title: title, cwd: project.path, root: codex)
            }
            guard let chat = catalog(client).first(where: { $0.id == receipt.id }) else {
                fatalError("Missing \(client) session")
            }
            let read = try Transcript.read(chat)
            precondition(read == messages)
            if client == .t3 {
                let link = receipt.t3Link(environment: UUID().uuidString)!
                let label = chat.title + ", Done, project"
                precondition(Library.resolve([label], in: catalog(.t3), source: .t3)?.id == chat.id)
                precondition(Library.resolve([link.absoluteString], in: [chat] + catalog(.claude))?.id == chat.id)
            }
            if client == .conductor {
                precondition(receipt.workspaceID == "active")
                precondition(receipt.sessionTitle == title)
                let label = "Close chat " + title
                precondition(Library.resolve([label], in: catalog(.conductor), source: .conductor)?.id == chat.id)
            }
            return chat
        }
        for source in Client.supported {
            let original = try save(source, lines)
            for target in Client.supported where source != target {
                let output = try save(target, Transcript.read(original))
                precondition(original.id != output.id)
                print(source.displayName, "→", target.displayName, "passed")
            }
        }
        let second = root.appendingPathComponent("second")
        try fm.createDirectory(at: second, withIntermediateDirectories: false)
        let workspace = UUID().uuidString
        sql(conductor, "INSERT INTO workspaces(id,repository_id,state,workspace_path) VALUES('\(workspace)','repo','ready','\(second.path)')")
        for client in [Client.claude, .t3, .conductor] {
            let title = "Repeated title " + client.rawValue
            func add(_ folder: URL) throws -> String {
                if client == .claude {
                    return try Transfer.writeClaude(lines, title: title, cwd: folder.path, root: claude).0.id
                }
                return try Native.save(client, lines, title: title, cwd: folder.path,
                                       store: client == .t3 ? t3 : conductor, root: claude, model: "claude-sonnet-4-6").id
            }
            let firstID = try add(project)
            let otherID = try add(second)
            if client == .t3 { sql(t3, "UPDATE projection_projects SET title='Renamed' WHERE title='second'") }
            let scope = client == .conductor ? workspace : client == .t3 ? "Renamed" : "second"
            let label = client == .claude ? "More options for " + title : client == .conductor ? "Close chat " + title : title
            func match(_ text: String, _ project: String? = nil) -> String? {
                Library.resolve([text], in: catalog(client), source: client, projectName: project)?.id
            }
            precondition(match(label) == nil && match(label, scope) == otherID)
            precondition(match(label, "unknown") == nil && match(firstID, scope) == firstID)
            if client == .t3 {
                precondition(match(title + ", Done, Renamed", "project") == otherID)
                precondition(match(title + ", Renamed") == otherID)
                let ungrouped = catalog(client).first { $0.title != title }!
                precondition(match(ungrouped.title, "Renamed") == ungrouped.id)
                precondition(match(title + ", Done, Missing", "project") == nil)
            }
            let thirdID = try add(second)
            precondition(match(label, scope) == nil && match(otherID, scope) == otherID)
            if client == .conductor {
                sql(conductor, "UPDATE workspaces SET active_session_id='\(thirdID)' WHERE id='\(workspace)'")
                let url = "tauri://localhost/repository/repo/workspace/" + workspace
                precondition(match(url) == thirdID)
                precondition(match(url + "?sessionId=" + otherID) == otherID)
                precondition(match(url + "?sessionId=" + UUID().uuidString) == nil)
            }
            print(client.displayName, "project and duplicate title checks passed")
        }
        for client in [Client.t3, .conductor] {
            let before = catalog(client).count
            let files = catalog(.claude).count
            let db = client == .t3 ? t3 : conductor
            let table = client == .t3 ? "orchestration_v2_projection_messages" : "session_messages"
            sql(
                db,
                "CREATE TRIGGER fail BEFORE INSERT ON \(table) WHEN NEW.role='assistant' BEGIN SELECT RAISE(ABORT,'test failure'); END;"
            )
            do {
                _ = try save(client, lines)
                fatalError("Write should fail")
            } catch is Problem {}
            precondition(catalog(client).count == before && catalog(.claude).count == files)
            try ReadStore(file: db).query("PRAGMA integrity_check") { precondition($0[0] == "ok") }
            try ReadStore(file: db).query("PRAGMA foreign_key_check") { _ in fatalError("Foreign key issue") }
            sql(db, "DROP TRIGGER fail")
            sql(db, client == .t3 ? "UPDATE effect_sql_migrations SET migration_id=136" :
                "UPDATE _sqlx_migrations SET version=122")
            do {
                _ = try save(client, lines)
                fatalError("Unknown version should fail")
            } catch let error as Problem {
                precondition(error.localizedDescription.contains("version"))
            }
            precondition(catalog(client).count == before && catalog(.claude).count == files)
            print(client.displayName, "rollback, integrity and unsupported version checks passed")
        }
    }
}
