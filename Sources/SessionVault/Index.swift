import Foundation
import SQLite3

struct Session: Identifiable, Hashable {
    var id: String
    var path: String       // empty when only the prompts survive
    var parent: String     // set for subagent transcripts
    var title: String
    var cwd: String
    var first: Date
    var last: Date
    var prompts: Int
    var size: Int
    var promptsOnly: Bool { path.isEmpty }
    var source: Source {
        id.hasPrefix("claude:") ? .claude : id.hasPrefix("chatgpt:") ? .chatgpt : .code
    }
}

enum Source: String, CaseIterable {
    case code = "Claude Code", claude = "Claude web", chatgpt = "ChatGPT"
    var icon: String {
        switch self { case .code: "terminal"; case .claude: "globe"; case .chatgpt: "bubble.left" }
    }
}

struct Hit { var session: String; var item: Int; var snippet: String }

/// SQLite list of sessions plus a full text index of the messages.
final class Index {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        // raised when the parser changes, everything is read again
        let version = 3
        if run("PRAGMA user_version", row: { Int(sqlite3_column_int64($0, 0)) }).first != version {
            sqlite3_exec(db, "DROP TABLE IF EXISTS s; DROP TABLE IF EXISTS m; PRAGMA user_version=\(version);", nil, nil, nil)
        }
        sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS s(id TEXT PRIMARY KEY, path TEXT, parent TEXT, title TEXT,
              cwd TEXT, first REAL, last REAL, prompts INT, size INT, mtime REAL);
            CREATE VIRTUAL TABLE IF NOT EXISTS m USING fts5(session UNINDEXED, item UNINDEXED,
              text, tokenize='unicode61 remove_diacritics 2');
            """, nil, nil, nil)
    }
    deinit { sqlite3_close(db) }

    private func run<T>(_ sql: String, _ args: [Any] = [], row: (OpaquePointer) -> T?) -> [T] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [] }
        defer { sqlite3_finalize(st) }
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let v as Int: sqlite3_bind_int64(st, n, Int64(v))
            case let v as Double: sqlite3_bind_double(st, n, v)
            default: sqlite3_bind_text(st, n, "\(a)", -1, transient)
            }
        }
        var out: [T] = []
        while sqlite3_step(st) == SQLITE_ROW { if let r = row(st) { out.append(r) } }
        return out
    }
    private func exec(_ sql: String, _ args: [Any] = []) {
        _ = run(sql, args) { _ -> Int? in nil }
    }
    private func str(_ st: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }

    func sessions() -> [Session] {
        run("SELECT id,path,parent,title,cwd,first,last,prompts,size FROM s ORDER BY last DESC") { st in
            Session(id: str(st, 0), path: str(st, 1), parent: str(st, 2), title: str(st, 3), cwd: str(st, 4),
                    first: Date(timeIntervalSince1970: sqlite3_column_double(st, 5)),
                    last: Date(timeIntervalSince1970: sqlite3_column_double(st, 6)),
                    prompts: Int(sqlite3_column_int64(st, 7)), size: Int(sqlite3_column_int64(st, 8)))
        }
    }

    /// Every word must match, last word may be unfinished.
    static func ftsQuery(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace)
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
            .joined(separator: " ")
    }

    func search(_ text: String) -> [Hit] {
        let q = Index.ftsQuery(text)
        if q.isEmpty { return [] }
        return run("SELECT session,item,snippet(m,2,'','','…',14) FROM m WHERE m MATCH ? ORDER BY rank LIMIT 2000",
                   [q]) { st in
            Hit(session: str(st, 0), item: Int(sqlite3_column_int64(st, 1)), snippet: str(st, 2))
        }
    }

    private func put(_ id: String, path: String, parent: String, _ t: Transcript, size: Int, mtime: Double) {
        exec("BEGIN")
        exec("DELETE FROM m WHERE session=?", [id])
        exec("INSERT OR REPLACE INTO s VALUES(?,?,?,?,?,?,?,?,?,?)",
             [id, path, parent, t.title, t.cwd ?? "",
              (t.first ?? Date(timeIntervalSince1970: mtime)).timeIntervalSince1970,
              (t.last ?? Date(timeIntervalSince1970: mtime)).timeIntervalSince1970,
              t.promptCount, size, mtime])
        for i in t.items {
            // long tool output is cut here, the full text is still in the transcript
            let text = i.kind == .tool ? "\(i.toolName) \(i.text.prefix(4000)) \(i.result.prefix(4000))" : i.text
            if !text.isEmpty { exec("INSERT INTO m VALUES(?,?,?)", [id, i.id, text]) }
        }
        exec("COMMIT")
    }

    /// Brings the index in line with the archive. Only changed files are read again.
    func update(archive: URL, skip: Set<String> = []) {
        let fm = FileManager.default
        var known: [String: (Int, Double)] = [:]
        _ = run("SELECT id,size,mtime FROM s") { st -> Int? in
            known[str(st, 0)] = (Int(sqlite3_column_int64(st, 1)), sqlite3_column_double(st, 2))
            return nil
        }
        var live = Set<String>()
        let root = archive.appending(path: "projects").resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let e = fm.enumerator(at: root, includingPropertiesForKeys: keys)
        while let f = e?.nextObject() as? URL {
            guard f.pathExtension == "jsonl" else { continue }
            // project/<id>.jsonl  or  project/<id>/subagents/.../agent-x.jsonl
            let parts = f.resolvingSymlinksInPath().pathComponents.dropFirst(root.pathComponents.count)
            let sub = parts.contains("subagents")
            guard parts.count == 2 || sub, let v = try? f.resourceValues(forKeys: Set(keys)) else { continue }
            let name = f.deletingPathExtension().lastPathComponent
            let parent = sub ? Array(parts)[1] : ""
            let id = sub ? "\(parent)/\(name)" : name
            if skip.contains(id) || skip.contains(parent) { continue }
            live.insert(id)
            let size = v.fileSize ?? 0, mtime = v.contentModificationDate?.timeIntervalSince1970 ?? 0
            if let k = known[id], k.0 == size, k.1 == mtime { continue }
            guard let t = try? Transcript.load(f) else { continue }
            put(id, path: f.path, parent: parent, t, size: size, mtime: mtime)
        }
        for src in ["claude", "chatgpt"] {
            let dir = archive.appending(path: "imports/\(src)")
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
            where f.pathExtension == "jsonl" {
                guard let v = try? f.resourceValues(forKeys: Set(keys)) else { continue }
                let id = "\(src):" + f.deletingPathExtension().lastPathComponent
                if skip.contains(id) { continue }
                live.insert(id)
                let size = v.fileSize ?? 0, mtime = v.contentModificationDate?.timeIntervalSince1970 ?? 0
                if let k = known[id], k.0 == size, k.1 == mtime { continue }
                guard let t = try? Transcript.load(f) else { continue }
                put(id, path: f.path, parent: "", t, size: size, mtime: mtime)
            }
        }
        let log = archive.appending(path: "history.jsonl")
        for (id, t) in Transcript.promptLog(log) where !live.contains(id) && !skip.contains(id) {
            live.insert(id)
            let mtime = t.last?.timeIntervalSince1970 ?? 0
            if let k = known[id], k.0 == t.items.count, k.1 == mtime { continue }
            put(id, path: "", parent: "", t, size: t.items.count, mtime: mtime)
        }
        // only the index entry goes, files are never touched
        for id in known.keys where !live.contains(id) {
            exec("DELETE FROM m WHERE session=?", [id])
            exec("DELETE FROM s WHERE id=?", [id])
        }
    }
}
