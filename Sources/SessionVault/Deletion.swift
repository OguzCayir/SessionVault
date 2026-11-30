import Foundation

/// A session the user deleted. The backup and the importer skip these,
/// otherwise the next run would copy the session straight back.
struct Deleted: Codable, Identifiable {
    struct Move: Codable { var from: String; var to: String }
    var id: String
    var title: String
    var date: Date
    var moves: [Move] = []
    var promptsRemoved = false
}

struct Deletion {
    struct Problem: LocalizedError { let errorDescription: String? }

    var archive = Paths.archive
    var claude = Paths.claude
    /// Moves a file to the Trash and returns where it went.
    var trash: (URL) throws -> URL = { u in
        var out: NSURL?
        try FileManager.default.trashItem(at: u, resultingItemURL: &out)
        guard let out else { throw Problem(errorDescription: "The Trash did not accept \(u.lastPathComponent).") }
        return out as URL
    }
    private var fm: FileManager { .default }
    private var listURL: URL { archive.appending(path: "_app/deleted.json") }

    init() {}

    func list() throws -> [Deleted] {
        guard fm.fileExists(atPath: listURL.path) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode([Deleted].self, from: Data(contentsOf: listURL))
    }
    var ids: Set<String> { Set(((try? list()) ?? []).map(\.id)) }

    private func write(_ l: [Deleted]) throws {
        try fm.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(l).write(to: listURL, options: .atomic)
    }

    /// Runs while the backup job is kept out.
    private func locked<T>(_ body: () throws -> T) throws -> T {
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        let fd = open(archive.appending(path: ".lock").path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw Problem(errorDescription: "The archive could not be locked.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw Problem(errorDescription: "A backup is running. Try again in a minute.")
        }
        return try body()
    }

    /// Plain session id, without the claude: or chatgpt: part.
    private static func name(_ id: String) -> String {
        id.split(separator: ":").last.map(String.init) ?? id
    }

    func originals(_ s: Session) -> [URL] {
        guard s.source == .code, Importer.safeID(s.id) != nil else { return [] }
        let root = claude.appending(path: "projects")
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return (dirs.flatMap { [$0.appending(path: "\(s.id).jsonl"), $0.appending(path: s.id)] }
                + [claude.appending(path: "file-history/\(s.id)")]).filter { fm.fileExists(atPath: $0.path) }
    }

    func archived(_ s: Session) -> [URL] {
        let n = Deletion.name(s.id)
        guard Importer.safeID(n) != nil else { return [] }
        var out: [URL] = []
        if !s.promptsOnly {
            let f = URL(fileURLWithPath: s.path)
            out = [f, f.deletingPathExtension()]
            // older versions of the same session
            let v = archive.appending(path: s.source == .code
                ? "_versions/projects/\(f.deletingLastPathComponent().lastPathComponent)"
                : "_versions/imports/\(f.deletingLastPathComponent().lastPathComponent)")
            out += ((try? fm.contentsOfDirectory(at: v, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent == n || $0.lastPathComponent.hasPrefix(n + ".jsonl.") }
        }
        if s.source == .code {
            out += [archive.appending(path: "file-history/\(n)"), archive.appending(path: "_versions/file-history/\(n)")]
        }
        return out.filter { fm.fileExists(atPath: $0.path) }
    }

    /// Claude Code writes a small file for every session that is running.
    func isOpen(_ s: Session) -> Bool {
        let dir = claude.appending(path: "sessions")
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).contains { f in
            guard f.pathExtension == "json",
                  let o = (try? Data(contentsOf: f)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  o["sessionId"] as? String == s.id, let pid = o["pid"] as? Int32 else { return false }
            return kill(pid, 0) == 0 || errno == EPERM
        }
    }

    /// everywhere: also Claude Code's own files and the typed prompts in its log.
    func delete(_ s: Session, title: String, everywhere: Bool) throws {
        if isOpen(s) { throw Problem(errorDescription: "This session is open in Claude Code. Close it there first.") }
        try locked {
            var all = try list()
            all.removeAll { $0.id == s.id }
            var entry = Deleted(id: s.id, title: title, date: Date())
            // written first, so nothing is copied back if we stop half way
            try write(all + [entry])
            do {
                for u in archived(s) + (everywhere ? originals(s) : []) {
                    entry.moves.append(.init(from: u.path, to: try trash(u).path))
                }
                if everywhere, s.source == .code {
                    entry.promptsRemoved = try removePrompts(s.id)
                }
            } catch {
                try? write(entry.moves.isEmpty ? all : all + [entry])
                throw error
            }
            try write(all + [entry])
        }
    }

    private func removePrompts(_ id: String) throws -> Bool {
        var logs = [claude.appending(path: "history.jsonl"), archive.appending(path: "history.jsonl")]
        let v = archive.appending(path: "_versions")
        logs += ((try? fm.contentsOfDirectory(at: v, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("history.jsonl.") }
        var removed = false
        for f in logs where fm.fileExists(atPath: f.path) {
            let old = try Data(contentsOf: f)
            var new = Data()
            for line in old.split(separator: 10, omittingEmptySubsequences: false) {
                let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                if o?["sessionId"] as? String == id { continue }
                new += line
                new.append(10)
            }
            new.removeLast()
            if new == old { continue }
            let tmp = f.appendingPathExtension("vault-tmp")
            try new.write(to: tmp)
            let perm = try fm.attributesOfItem(atPath: f.path)[.posixPermissions] ?? 0o600
            try fm.setAttributes([.posixPermissions: perm], ofItemAtPath: tmp.path)
            // Claude Code may have added a prompt meanwhile, don't lose it
            guard try Data(contentsOf: f) == old else {
                try? fm.removeItem(at: tmp)
                throw Problem(errorDescription: "Claude Code was writing to its prompt log. Try again.")
            }
            guard rename(tmp.path, f.path) == 0 else {
                throw Problem(errorDescription: "The prompt log could not be changed.")
            }
            removed = true
        }
        return removed
    }

    /// Takes the files out of the Trash again. Returns how many could not be found.
    func restore(_ id: String) throws -> Int {
        try locked {
            var all = try list()
            guard let i = all.firstIndex(where: { $0.id == id }) else { return 0 }
            var missing = 0
            for m in all[i].moves {
                if fm.fileExists(atPath: m.from) { continue }
                guard fm.fileExists(atPath: m.to) else { missing += 1; continue }
                let dst = URL(fileURLWithPath: m.from)
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(atPath: m.to, toPath: m.from)
                if m.from.hasPrefix(claude.path + "/") {
                    try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: m.from)
                }
            }
            all.remove(at: i)
            try write(all)
            return missing
        }
    }

    /// Transcript plus its folder and file snapshots.
    func size(_ s: Session) -> Int {
        archived(s).filter { !$0.path.contains("/_versions/") }.reduce(0) { $0 + Deletion.size($1) }
    }
    static func size(_ u: URL) -> Int {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        func one(_ u: URL) -> Int {
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { return 0 }
            return v.fileSize ?? 0
        }
        var n = one(u)
        let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: Array(keys))
        while let f = e?.nextObject() as? URL { n += one(f) }
        return n
    }
}
