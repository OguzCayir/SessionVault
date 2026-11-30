import Foundation
import Testing
@testable import SessionVault

private func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private let sample = #"""
{"type":"ai-title","aiTitle":"Fix the parser"}
{"type":"user","uuid":"1","timestamp":"2026-11-01T10:00:00.000Z","cwd":"/tmp/x","message":{"role":"user","content":"hello <system-reminder>hidden</system-reminder> world"}}
{"type":"assistant","uuid":"2","timestamp":"2026-11-01T10:00:05.000Z","message":{"content":[{"type":"text","text":"Running zebra"},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}
{"type":"user","uuid":"3","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"a.txt"},{"type":"image","source":{"type":"base64","data":"aGk="}}]}]}}
{"type":"user","uuid":"3","message":{"content":"duplicate"}}
{"type":"user","uuid":"4","isMeta":true,"message":{"content":"meta"}}
{broken
"""#

private func archive() throws -> (URL, URL) {
    let a = try temp()
    let p = a.appending(path: "projects/-tmp-x")
    try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
    let f = p.appending(path: "11111111-1111-1111-1111-111111111111.jsonl")
    try sample.write(to: f, atomically: true, encoding: .utf8)
    try #"{"display":"lost prompt","timestamp":1763389681588,"project":"/tmp","sessionId":"gone"}"#
        .write(to: a.appending(path: "history.jsonl"), atomically: true, encoding: .utf8)
    return (a, f)
}

@Test func parsesTranscript() throws {
    let (_, f) = try archive()
    let t = try Transcript.load(f)
    #expect(t.title == "Fix the parser")
    #expect(t.cwd == "/tmp/x")
    #expect(t.badLines == 1)
    #expect(t.items.map(\.kind) == [.user, .assistant, .tool, .note])
    #expect(!t.items[0].text.contains("hidden"))
    #expect(t.items[2].result == "a.txt")
    let ref = try #require(t.items[2].images.first)
    #expect(Transcript.imageData(ref, in: f) == Data("hi".utf8))
}

@Test func indexesAndSearches() throws {
    let (a, f) = try archive()
    let i = try Index(a.appending(path: "i.db"))
    i.update(archive: a)
    #expect(i.sessions().count == 2)
    #expect(i.sessions().first { $0.id == "gone" }?.promptsOnly == true)
    #expect(i.search("zeb").first?.item == 1)
    #expect(i.search("lost").first?.session == "gone")
    #expect(i.search("\" OR (").isEmpty)
    let h = try FileHandle(forWritingTo: f)
    try h.seekToEnd()
    try h.write(contentsOf: Data("\n{\"type\":\"user\",\"uuid\":\"9\",\"message\":{\"content\":\"giraffe\"}}\n".utf8))
    i.update(archive: a)
    #expect(i.search("giraffe").count == 1)
    #expect(i.search("zebra").count == 1)
}

@Test func restoreNeverOverwrites() throws {
    let (a, f) = try archive()
    let c = try temp()
    let i = try Index(a.appending(path: "i.db"))
    i.update(archive: a)
    let s = try #require(i.sessions().first { !$0.promptsOnly })
    #expect(try Library.restore(s, archive: a, claude: c))
    let dst = c.appending(path: "projects/-tmp-x").appending(path: f.lastPathComponent)
    #expect(try Data(contentsOf: dst) == Data(contentsOf: f))
    try "live".write(to: dst, atomically: true, encoding: .utf8)
    #expect(try !Library.restore(s, archive: a, claude: c))
    #expect(try String(contentsOf: dst, encoding: .utf8) == "live")
}

@Test func markdownAndQuoting() {
    #expect(MarkdownView.blocks("# T\nhi\n```swift\n# no\n```\n| a |") ==
            [.heading("T", 1), .text("hi"), .code("# no"), .table("| a |")])
    #expect(MarkdownView.cells("| a | b\\|c |\n|---|:-:|\n| 1 | 2 |") == [["a", "b|c"], ["1", "2"]])
    #expect(Library.quote("a'b") == "'a'\\''b'")
    #expect(Transcript.fence("```x```").hasPrefix("````\n"))
}

private let claudeExport = #"""
[{"uuid":"aaa-1","name":"Web chat","created_at":"2026-01-01T00:00:00Z","chat_messages":[
 {"uuid":"m1","sender":"human","text":"hi","created_at":"2026-01-01T00:00:00.123456Z","content":[{"type":"text","text":"hi"}],
  "attachments":[{"file_name":"a.txt","extracted_content":"ATTACHED"}],"files":[]},
 {"uuid":"m2","sender":"assistant","text":"yo","created_at":"2026-01-01T00:00:01Z","content":[{"type":"tool_use","name":"web_search","input":{"q":"x"}},{"type":"tool_result","content":[{"type":"text","text":"found"}]},{"type":"text","text":"yo"},{"type":"mystery","v":1}]}]},
 {"uuid":"../../evil","name":"bad","chat_messages":[]}]
"""#

private let gptExport = #"""
[{"conversation_id":"bbb-2","title":"GPT chat","current_node":"n3","mapping":{
 "n0":{"parent":null,"children":["n1"],"message":null},
 "n1":{"parent":"n0","children":["n2","nx"],"message":{"author":{"role":"user"},"create_time":1700000000.5,"weight":1.0,"content":{"content_type":"multimodal_text","parts":[{"content_type":"image_asset_pointer","asset_pointer":"file-service://file-ABC"},"look"]}}},
 "nx":{"parent":"n1","children":[],"message":{"author":{"role":"assistant"},"content":{"content_type":"text","parts":["other branch"]}}},
 "n2":{"parent":"n1","children":["n3"],"message":{"author":{"role":"system"},"weight":0.0,"content":{"content_type":"text","parts":["hidden"]}}},
 "n3":{"parent":"n2","children":[],"message":{"author":{"role":"assistant"},"create_time":1700000001.0,"weight":1.0,"content":{"content_type":"text","parts":["a cat"]}}}}}]
"""#

@Test func importsClaude() throws {
    let a = try temp(), f = try temp().appending(path: "conversations.json")
    try claudeExport.write(to: f, atomically: true, encoding: .utf8)
    let r = try Importer.run(f, archive: a)
    #expect(r.added == 1 && r.skipped == 1)
    let t = try Transcript.load(a.appending(path: "imports/claude/aaa-1.jsonl"))
    #expect(t.title == "Web chat")
    #expect(t.items.contains { $0.text.contains("ATTACHED") })
    #expect(t.items.first { $0.kind == .tool }?.result == "found")
    #expect(t.items.contains { $0.text.contains("mystery") })
    #expect(t.first != nil)
    #expect(try Importer.run(f, archive: a).same == 1)
    try claudeExport.replacingOccurrences(of: "\"yo\"", with: "\"new\"").write(to: f, atomically: true, encoding: .utf8)
    #expect(try Importer.run(f, archive: a).updated == 1)
    let old = try FileManager.default.contentsOfDirectory(at: a.appending(path: "_versions/imports/claude"),
                                                          includingPropertiesForKeys: nil)
    #expect(old.count == 1)
}

@Test func importsChatGPTZip() throws {
    let a = try temp(), d = try temp(), z = try temp().appending(path: "export.zip")
    try gptExport.write(to: d.appending(path: "conversations-000.json"), atomically: true, encoding: .utf8)
    try Data("PIC".utf8).write(to: d.appending(path: "file-ABC-cat.png"))
    #expect(Cloud.shell("/usr/bin/ditto", ["-c", "-k", d.path, z.path]).0 == 0)
    #expect(try Importer.run(z, archive: a).added == 1)
    let f = a.appending(path: "imports/chatgpt/bbb-2.jsonl")
    let t = try Transcript.load(f)
    #expect(t.items.filter { $0.kind == .assistant }.map(\.text) == ["a cat"])
    #expect(!t.items.contains { $0.text.contains("hidden") || $0.text.contains("branch") })
    let ref = try #require(t.items.flatMap(\.images).first)
    #expect(Transcript.imageData(ref, in: f) == Data("PIC".utf8))
    let i = try Index(a.appending(path: "i.db"))
    i.update(archive: a)
    #expect(i.sessions().first?.source == .chatgpt)
    #expect(i.search("cat").count == 1)
}

@Test func promptLogShowsPastedText() throws {
    let a = try temp()
    let c = a.appending(path: "paste-cache/ab")
    try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
    try "FROM CACHE".write(to: c.appending(path: "abc123.txt"), atomically: true, encoding: .utf8)
    let f = a.appending(path: "history.jsonl")
    try #"{"display":"see","sessionId":"x","timestamp":1,"pastedContents":{"1":{"content":"INLINE"},"2":{"contentHash":"abc123"},"3":{"contentHash":"nope"}}}"#
        .write(to: f, atomically: true, encoding: .utf8)
    let t = try #require(Transcript.promptLog(f)["x"]?.items.first?.text)
    #expect(t.contains("INLINE") && t.contains("FROM CACHE") && t.contains("(lost)"))
}

@Test func agentPlist() {
    let p = Agent.contents(script: "/x/archive.py", interval: 3600)
    #expect(p["StartInterval"] as? Int == 3600)
    #expect((p["ProgramArguments"] as? [String])?.suffix(2) == ["-B", "/x/archive.py"])
}

@Test func importRejectsOtherFiles() throws {
    let f = try temp().appending(path: "x.json")
    try "[{\"a\":1}]".write(to: f, atomically: true, encoding: .utf8)
    #expect(throws: (any Error).self) { try Importer.run(f, archive: temp()) }
    #expect(Cloud.valid(Cloud.newKey()))
    #expect(!Cloud.valid("short"))
    #expect(!Cloud.valid("aaaaaaaaaaaaaaaaaaaaaa\nrm"))
}

private let sid = "11111111-1111-1111-1111-111111111111"

/// Archive and ~/.claude with the same session, and a second one that must survive.
private func deletionSetup() throws -> (Deletion, Session, URL) {
    let fm = FileManager.default
    let (a, f) = try archive()
    let c = try temp(), bin = try temp()
    let cp = c.appending(path: "projects/-tmp-x")
    try fm.createDirectory(at: cp, withIntermediateDirectories: true)
    try fm.createDirectory(at: a.appending(path: "file-history/\(sid)"), withIntermediateDirectories: true)
    try "snap".write(to: a.appending(path: "file-history/\(sid)/1"), atomically: true, encoding: .utf8)
    try fm.copyItem(at: f, to: cp.appending(path: "\(sid).jsonl"))
    try "{}".write(to: cp.appending(path: "other.jsonl"), atomically: true, encoding: .utf8)
    let log = "{\"display\":\"mine\",\"sessionId\":\"\(sid)\",\"timestamp\":1}\n{\"display\":\"lost\",\"sessionId\":\"gone\",\"timestamp\":2}\nnot json\n"
    for d in [a, c] { try log.write(to: d.appending(path: "history.jsonl"), atomically: true, encoding: .utf8) }
    let i = try Index(a.appending(path: "i.db"))
    i.update(archive: a)
    var d = Deletion()
    d.archive = a
    d.claude = c
    d.trash = { u in
        let t = bin.appending(path: UUID().uuidString)
        try fm.moveItem(at: u, to: t)
        return t
    }
    return (d, try #require(i.sessions().first { $0.id == sid }), f)
}

@Test func deleteFromVaultOnly() throws {
    let (d, s, f) = try deletionSetup()
    let fm = FileManager.default
    #expect(d.size(s) == (try Data(contentsOf: f).count) + 4)
    try d.delete(s, title: "t", everywhere: false)
    #expect(!fm.fileExists(atPath: f.path))
    #expect(fm.fileExists(atPath: d.claude.appending(path: "projects/-tmp-x/\(sid).jsonl").path))
    #expect(try String(contentsOf: d.claude.appending(path: "history.jsonl"), encoding: .utf8).contains("mine"))
    // neither the index, the prompt log nor the real backup script brings it back
    let i = try Index(d.archive.appending(path: "i.db"))
    i.update(archive: d.archive, skip: d.ids)
    #expect(i.sessions().map(\.id) == ["gone"])
    #expect(i.search("zebra").isEmpty)
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../archive.py").standardized
    let env = ["CLAUDE_SRC=\(d.claude.path)", "CLAUDE_ARCHIVE=\(d.archive.path)"]
    #expect(Cloud.shell("/usr/bin/env", env + [Agent.python, "-B", script.path]).0 == 0)
    #expect(!fm.fileExists(atPath: f.path))
    #expect(fm.fileExists(atPath: d.archive.appending(path: "projects/-tmp-x/other.jsonl").path))
    #expect(try d.restore(sid) == 0)
    #expect(fm.fileExists(atPath: f.path) && d.ids.isEmpty)
    #expect(fm.fileExists(atPath: d.archive.appending(path: "file-history/\(sid)/1").path))
}

@Test func deleteEverywhere() throws {
    let (d, s, f) = try deletionSetup()
    let fm = FileManager.default
    let mine = d.claude.appending(path: "projects/-tmp-x/\(sid).jsonl")
    try d.delete(s, title: "t", everywhere: true)
    #expect(!fm.fileExists(atPath: f.path) && !fm.fileExists(atPath: mine.path))
    #expect(fm.fileExists(atPath: d.claude.appending(path: "projects/-tmp-x/other.jsonl").path))
    for r in [d.archive, d.claude] {
        #expect(try String(contentsOf: r.appending(path: "history.jsonl"), encoding: .utf8)
                == "{\"display\":\"lost\",\"sessionId\":\"gone\",\"timestamp\":2}\nnot json\n")
    }
    #expect(try d.list().first?.promptsRemoved == true)
    #expect(try d.restore(sid) == 0)
    #expect(fm.fileExists(atPath: f.path) && fm.fileExists(atPath: mine.path))
}

@Test func deleteRefusesOpenSessionAndRunningBackup() throws {
    let (d, s, f) = try deletionSetup()
    let dir = d.claude.appending(path: "sessions")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let open1 = dir.appending(path: "1.json")
    try "{\"sessionId\":\"\(sid)\",\"pid\":\(getpid())}".write(to: open1, atomically: true, encoding: .utf8)
    #expect(throws: (any Error).self) { try d.delete(s, title: "t", everywhere: true) }
    try FileManager.default.removeItem(at: open1)
    let fd = open(d.archive.appending(path: ".lock").path, O_RDWR | O_CREAT, 0o600)
    flock(fd, LOCK_EX)
    #expect(throws: (any Error).self) { try d.delete(s, title: "t", everywhere: true) }
    close(fd)
    #expect(FileManager.default.fileExists(atPath: f.path) && d.ids.isEmpty)
    // a failing Trash leaves everything as it was
    var bad = d
    bad.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
    #expect(throws: (any Error).self) { try bad.delete(s, title: "t", everywhere: true) }
    #expect(FileManager.default.fileExists(atPath: f.path) && d.ids.isEmpty)
}

@Test func importSkipsDeleted() throws {
    let a = try temp(), f = try temp().appending(path: "conversations.json")
    try claudeExport.write(to: f, atomically: true, encoding: .utf8)
    _ = try Importer.run(f, archive: a)
    let i = try Index(a.appending(path: "i.db"))
    i.update(archive: a)
    var d = Deletion()
    d.archive = a
    d.claude = try temp()
    let bin = try temp()
    d.trash = { u in let t = bin.appending(path: UUID().uuidString); try FileManager.default.moveItem(at: u, to: t); return t }
    try d.delete(try #require(i.sessions().first), title: "t", everywhere: false)
    let r = try Importer.run(f, archive: a)
    #expect(r.deleted == 1 && r.added == 0)
}
