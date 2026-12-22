import Foundation
import SQLite3

@main
struct ExchangeTest {
    static func main() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("RelayTests-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let sample = [
            Line(role: "user", text: "Where?"), Line(role: "assistant", text: "Here.\n\n## User\n> quoted 🎯"),
        ]
        let url = try Transfer.document(sample, in: root)
        let mode = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        precondition(mode?.intValue == 0o600)
        let recovered = try DropContent(file: url).transcript()!
        let read = try Transcript.read(recovered)
        precondition(read == sample)
        let link = root.appendingPathComponent("redirect.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: url)
        precondition((try? DropContent(file: link).transcript()) == nil)
        precondition((try? DropContent(text: url.absoluteString).transcript()) == nil)
        func test(_ text: String, _ format: String = "json") throws {
            let chat = try Transcript.exchange(Data(text.utf8), format: format, title: "Fixture")
            let saved = try Transcript.read(chat)
            precondition(saved == [Line(role: "user", text: "Ask"), Line(role: "assistant", text: "Reply")])
        }
        try test(
            #"{"requests":[{"message":{"text":"Ask"},"response":[{"kind":"tool","value":"hidden"},{"value":"Reply"}]}]}"#
        )
        try test(
            #"{"messages":[{"type":"user","content":[{"text":"Ask"}]},{"type":"gemini","content":"Reply","thoughts":["hidden"]}]}"#
        )
        try test(
            #"[{"role":"system","content":"hidden"},{"role":"user","content":"Ask"},{"role":"assistant","content":[{"type":"thinking","text":"hidden"},{"type":"text","text":"Reply"}]}]"#
        )
        try test(
            """
            {"type":"user","message":{"role":"user","content":"Ask"}}
            {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Reply"}]}}
            """, "jsonl")
        try test("**User**\n\nAsk\n\n**Cursor**\n\nReply", "md")
        print("Text, Markdown, JSON/JSONL, VS Code and Gemini fixtures passed")

        let dbFile = root.appendingPathComponent("fixtures.sqlite")
        var db: OpaquePointer?
        precondition(sqlite3_open(dbFile.path, &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE cursorDiskKV(key TEXT PRIMARY KEY,value TEXT);
            INSERT INTO cursorDiskKV VALUES ('composerData:composer1','{"composerId":"composer1","name":"Fixture","createdAt":1000,"fullConversationHeadersOnly":[{"bubbleId":"a"},{"bubbleId":"b"}]}'),
            ('bubbleId:composer1:b','{"type":2,"text":"Reply"}'),('bubbleId:composer1:a','{"type":1,"text":"Ask"}'),
            ('bubbleId:composer1:c','{"type":2,"text":"ignored"}');
            CREATE TABLE projection_projects(project_id,workspace_root,deleted_at);
            INSERT INTO projection_projects VALUES(1,'/tmp',NULL);
            CREATE TABLE orchestration_v2_projection_threads(thread_id,project_id,title,payload_json,updated_at,deleted_at,archived_at);
            INSERT INTO orchestration_v2_projection_threads VALUES('thread-01',1,'Fixture','{}',CURRENT_TIMESTAMP,NULL,NULL);
            CREATE TABLE orchestration_v2_projection_messages(thread_id,role,payload_json,streaming,created_at);
            INSERT INTO orchestration_v2_projection_messages VALUES('thread-01','user','{"text":"Ask"}',0,1),
            ('thread-01','assistant','{"text":"Reply"}',0,2),('thread-01','assistant','{"text":"hidden"}',1,3);
            CREATE TABLE workspaces(id,repository_id,state,active_session_id,workspace_name,branch,workspace_path);
            CREATE TABLE repos(id,root_path);
            INSERT INTO workspaces VALUES('workspace1',1,'ready','session1',NULL,'calendar-widget',NULL);
            INSERT INTO repos VALUES(1,'/tmp');
            CREATE TABLE sessions(id,workspace_id,title,updated_at,is_hidden);
            INSERT INTO sessions VALUES('session1','workspace1','Fixture',CURRENT_TIMESTAMP,0);
            CREATE TABLE session_messages(session_id,role,content,created_at,cancelled_at,sent_at DEFAULT 1);
            INSERT INTO session_messages(session_id,role,content,created_at,cancelled_at) VALUES('session1','user','Ask',1,NULL),
            ('session1','assistant','{"type":"assistant","message":{"role":"assistant","content":"Reply"}}',2,NULL),
            ('session1','assistant','{"type":"result","result":"hidden"}',3,NULL);
            CREATE TABLE session_v2(id,title,directory,time_updated,time_archived,parent_id);
            INSERT INTO session_v2 VALUES('session2','Fixture','/tmp',1000,NULL,NULL);
            CREATE TABLE session_message(session_id,type,data,seq);
            INSERT INTO session_message VALUES('session2','user','{"text":"Ask"}',1),
            ('session2','assistant','{"content":[{"type":"reasoning","text":"hidden"},{"type":"text","text":"Reply"}]}',2);
            """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: dbFile)
        for client in [Client.cursor, .conductor, .t3, .opencode] {
            let chats = LocalSessions.list(client, file: dbFile)
            precondition(chats.count == 1)
            if client == .conductor {
                for field in ["tauri://localhost/repository/repo1/workspace/workspace1","Calendar widget"] {
                    precondition(Library.resolve([field],in:chats,source:client)?.id == "session1")
                }
            }
            let transcript = try Transcript.read(chats[0])
            precondition(transcript == [Line(role: "user", text: "Ask"), Line(role: "assistant", text: "Reply")])
        }
        let after = try Data(contentsOf: dbFile)
        precondition(before == after)
        print("Cursor, T3 Code, Conductor and OpenCode read-only fixtures passed")

        if CommandLine.arguments.contains("--integration"), let cli = Transfer.openCodeCLI {
            let data = root.appendingPathComponent("data")
            let env = [
                "HOME": root.path, "XDG_DATA_HOME": data.path,
                "XDG_CONFIG_HOME": root.appendingPathComponent("config").path,
                "XDG_STATE_HOME": root.appendingPathComponent("state").path,
                "XDG_CACHE_HOME": root.appendingPathComponent("cache").path,
            ]
            let receipt = try Transfer.importOpenCode(
                sample, title: "Independent import", cwd: root.path, cli: cli, environment: env)
            let sessions = LocalSessions.list(.opencode, file: data.appendingPathComponent("opencode/opencode.db"))
            precondition(sessions.count == 1 && sessions[0].id == receipt.id)
            let result = try Transcript.read(sessions[0])
            precondition(result == sample)
            print("OpenCode CLI import round trip passed")
        }
    }
}
