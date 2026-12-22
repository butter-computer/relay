import Foundation

let temp = fm.temporaryDirectory.appendingPathComponent("RelayTest-" + UUID().uuidString).resolvingSymlinksInPath()
try fm.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temp) }
let cwd = fm.currentDirectoryPath
let title = "Geometry • 空"
let sample = [Line(role:"user",text:"How many sides does a triangle have?"), Line(role:"assistant",text:"Three."),
              Line(role:"user",text:"And a square?"), Line(role:"assistant",text:"Four.\n⬜")]
let desktop = temp.appendingPathComponent("desktop")
let account = desktop.appendingPathComponent("account/workspace")
try fm.createDirectory(at: account, withIntermediateDirectories: true)
let modelFile = account.appendingPathComponent("local_session.json")
try Data(#"{"model":"imported"}"#.utf8).write(to: modelFile)
precondition(Library.claudeModel(in: desktop) == nil)
try Data(#"{"model":"claude-opus-5-5"}"#.utf8).write(to: modelFile)
let model = Library.claudeModel(in: desktop)
precondition(model == "claude-opus-5-5")
let (receipt, file) = try Transfer.writeClaude(sample, title: title, cwd: cwd, root: temp, model: model)
let saved = try String(contentsOf: file, encoding: .utf8)
precondition(saved.contains("claude-opus-5-5") && !saved.contains("imported"))
precondition(receipt.link!.absoluteString == "claude://resume?session=" + receipt.id)
let chats = Library.claude(root: temp, desktop: temp.appendingPathComponent("missing"))
precondition(chats.count == 1 && chats.first?.title == title)
precondition(Library.resolve([receipt.link!.absoluteString], in: chats)?.id == receipt.id)
precondition(Library.resolve(["https://example.org/unknown"], in: chats) == nil)
precondition(Library.resolve([title], in: chats + chats) == nil)
let codex = Chat(source: .codex, id: UUID().uuidString, alias: nil, title: title, cwd: cwd, file: file, date: Date())
let both = chats + [codex]
precondition(Library.resolve([title], in: both) == nil)
precondition(Library.resolve([title], in: both, source: .codex)?.id == codex.id)
precondition(Library.resolve(["More options for " + title], in: both, source: .claude)?.id == receipt.id)
precondition(Library.resolve(["Unread, " + title + " · 2m"], in: both, source: .codex)?.id == codex.id)
precondition(Library.resolve(["Geometry   •  空"], in: both, source: .codex)?.id == codex.id)
precondition(Library.resolve(["claude.ai/epitaxy/local_" + receipt.id], in: both)?.id == receipt.id)
precondition(Library.resolve([receipt.id, codex.id], in: both) == nil)
let longChat = Chat(source: .codex, id: UUID().uuidString, alias: nil, title: "Build macOS calendar widget", cwd: cwd, file: file, date: Date())
precondition(Library.resolve(["Build macOS calendar…"], in: [longChat])?.id == longChat.id)
precondition(Library.resolve(["Build macOS calendar…"], in: [longChat, longChat]) == nil)
var firstProject = longChat
firstProject.projectName = "First project"
var secondProject = Chat(source: .codex, id: UUID().uuidString, alias: nil, title: longChat.title,
                         cwd: "/another", file: file, date: Date(), projectName: "Second project")
let sameTitles = [firstProject, secondProject]
func matchProject(_ label: String, _ project: String?) -> String? {
    Library.resolve([label], in: sameTitles, source: .codex, projectName: project)?.id
}
precondition(matchProject(longChat.title, nil) == nil)
precondition(matchProject(longChat.title, "missing project") == nil)
precondition(matchProject(longChat.title, "first PROJECT") == firstProject.id)
precondition(matchProject("Build macOS calendar…", "Second project") == secondProject.id)
precondition(matchProject(longChat.title + "15m", "First project") == firstProject.id)
precondition(matchProject(firstProject.id, "Second project") == firstProject.id)
secondProject.projectName = firstProject.projectName
precondition(Library.resolve([longChat.title], in: [firstProject, secondProject], source: .codex,
                             projectName: "First project") == nil)
print("Codex title and project matching passed")
precondition(Library.claudeProject(["originCwd": "/src/team", "cwd": "/worktrees/topic"]) == "team")
precondition(Library.claudeProject(["cwd": "/src/team"]) == "team")
let adjacent = Chat(source: .codex, id: UUID().uuidString, alias: nil, title: "Build macOS calendar widget15m", cwd: cwd, file: file, date: Date())
precondition(Library.resolve([adjacent.title], in: [longChat])?.id == longChat.id)
precondition(Library.resolve([adjacent.title], in: [longChat, adjacent])?.id == adjacent.id)
precondition(Library.resolve([adjacent.title], in: [longChat, longChat]) == nil)
precondition(Library.resolve([longChat.title + "2m unrelated"], in: [longChat]) == nil)
// Claude Code's desktop link and local transcript can have different IDs.
// A selected session in another pane must never override the pressed link.
let desktopID = UUID().uuidString.lowercased()
let sidebarLink = "https://claude.ai/epitaxy/local_" + desktopID
let linked = Chat(source:.claude, id:UUID().uuidString, alias:"local_" + desktopID, title:"calendar filters", cwd:cwd,file:file,date:Date())
let duplicate = Chat(source:.claude, id:UUID().uuidString, alias:nil, title:linked.title, cwd:cwd,file:file,date:Date())
let child = Chat(source:.claude, id:UUID().uuidString, alias:nil, title:"weekly summary", cwd:cwd,file:file,date:Date())
let parent = Chat(source:.claude, id:UUID().uuidString, alias:nil, title:"events + reminders", cwd:cwd,file:file,date:Date())
let sessions = [linked,duplicate,child,parent]
precondition(Library.resolve([sidebarLink,linked.title],in:sessions,source:.claude)?.id == linked.id)
precondition(Library.resolve([desktopID],in:sessions,source:.claude)?.id == linked.id)
precondition(Library.resolve(["Missing child Started by Claude from events + reminders"],in:sessions,source:.claude) == nil)
precondition(Library.resolve([linked.title],in:sessions,source:.claude) == nil)
precondition(Library.resolve(["weekly summary Started by Claude from events + reminders"],in:sessions,source:.claude)?.id == child.id)
precondition(Library.resolve(["https://claude.ai/epitaxy/local_" + UUID().uuidString,child.title],in:sessions,source:.claude) == nil)
precondition(Library.resolve(["https://claude.ai/code/session_abcdef1234",child.title],in:sessions,source:.claude) == nil)
precondition(Library.resolve([codex.id],in:both,source:.claude) == nil)
precondition(Library.resolve([sidebarLink,child.id],in:sessions,source:.claude) == nil)
print("Claude Code desktop aliases, duplicate titles and nested sessions passed")
print("Desktop URL, model and sidebar matching passed")
let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
precondition(mode?.intValue == 0o600)
let read = try Transcript.read(chats[0])
precondition(read == sample)
precondition(Transcript.claudeLine(["type":"assistant", "message":["role":"assistant", "content":[["type":"thinking","thinking":"private"],["type":"text","text":"visible"]]]]) == Line(role:"assistant",text:"visible"))
precondition(Transcript.claudeLine(["type":"user","message":["role":"user","content":[["type":"tool_result","content":"private"]]]]) == nil)
precondition(Transcript.codexLine(["type":"response_item","payload":["type":"message","role":"developer","content":[["type":"input_text","text":"private"]]]]) == nil)
precondition(Transcript.codexLine(["type":"response_item","payload":["type":"message","role":"user","content":[["type":"input_text","text":"private"]],"internal_chat_message_metadata_passthrough":["content_item_kinds":["agents_md.instructions"]]]]) == nil)
print("Claude session, resolver and filtering passed")
if CommandLine.arguments.contains("--integration") {
    let root = temp.appendingPathComponent(".codex")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let result = try Transfer.importCodex(read, title: title, cwd: cwd, root: root)
    let imported = Library.codex(root: root)
    precondition(imported.count == 1 && imported.first?.id == result.id)
    let messages = try Transcript.read(imported[0])
    precondition(messages == sample)
    print("Codex import round trip passed")
}
if CommandLine.arguments.contains("--catalog") {
    let local = Library.load()
    for source in Client.allCases {
        let rows = local.filter { $0.source == source }
        print(source, rows.count)
        if let chat = rows.first { print("Recent messages:",try Transcript.read(chat).count) }
        if let chat = rows.first(where: { $0.file.pathExtension == "zst" }) { print("Compressed messages:",try Transcript.read(chat).count) }
    }
}
