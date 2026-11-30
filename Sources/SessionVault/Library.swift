import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Mark: Codable, Equatable {
    var title: String?
    var project: String?
    var starred = false
}

struct Marks: Codable, Equatable {
    var projects: [String] = []
    var sessions: [String: Mark] = [:]
}

enum Filter: Hashable {
    case all, starred, recovered, unsorted, project(String), source(Source)
}

enum Sort: String, CaseIterable { case newest = "Newest", largest = "Largest", title = "Title" }

final class Library: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var subagents: [String: [Session]] = [:]
    @Published var marks = Marks()
    @Published var hits: [String: Hit] = [:]
    @Published var query = ""
    @Published var indexing = false
    @Published var lastBackup: Date?
    @Published var alert: String?
    @Published var cloud = CloudState.read()
    @Published var importing = false
    @Published var sizes: [String: Int] = [:]
    @Published var deleted: [Deleted] = []
    @Published var sort = Sort.newest

    private let work = DispatchQueue(label: "index")
    private let index: Index?
    private var marksLoaded = false
    private var searchNo = 0
    private var marksURL: URL { Paths.appData.appending(path: "library.json") }

    init() {
        index = try? Index(Paths.index)
        if index == nil { alert = "Could not open the search index." }
        loadMarks()
        DispatchQueue.global().async { Agent.repair() }
        refresh()
    }

    func refresh() {
        guard let index, !indexing else { return }
        indexing = true
        cloud = CloudState.read()
        work.async {
            let del = Deletion()
            let gone = (try? del.list()) ?? []
            index.update(archive: Paths.archive, skip: Set(gone.map(\.id)))
            let all = index.sessions()
            let sizes = Dictionary(uniqueKeysWithValues: all.filter { $0.parent.isEmpty && !$0.promptsOnly }
                .map { ($0.id, del.size($0)) })
            let log = try? FileManager.default.attributesOfItem(
                atPath: Paths.archive.appending(path: ".last-ok").path)
            DispatchQueue.main.async {
                self.sessions = all.filter { $0.parent.isEmpty }
                self.subagents = Dictionary(grouping: all.filter { !$0.parent.isEmpty }, by: \.parent)
                self.sizes = sizes
                self.deleted = gone.sorted { $0.date > $1.date }
                self.lastBackup = log?[.modificationDate] as? Date
                self.indexing = false
            }
        }
    }

    func search() {
        searchNo += 1
        let n = searchNo, q = query
        guard let index, !q.isEmpty else { hits = [:]; return }
        work.asyncAfter(deadline: .now() + 0.2) {
            guard n == self.searchNo else { return }
            var found: [String: Hit] = [:]
            for h in index.search(q) {
                let top = h.session.split(separator: "/").first.map(String.init) ?? h.session
                if found[top] == nil {
                    found[top] = Hit(session: top, item: h.session == top ? h.item : -1, snippet: h.snippet)
                }
            }
            DispatchQueue.main.async { if n == self.searchNo { self.hits = found } }
        }
    }

    func title(_ s: Session) -> String { marks.sessions[s.id]?.title ?? s.title }
    func starred(_ s: Session) -> Bool { marks.sessions[s.id]?.starred ?? false }
    func project(_ s: Session) -> String? { marks.sessions[s.id]?.project }

    func matches(_ s: Session, _ f: Filter) -> Bool {
        switch f {
        case .all: return true
        case .starred: return starred(s)
        case .recovered: return s.promptsOnly
        case .unsorted: return project(s) == nil
        case .source(let x): return s.source == x
        case .project(let p): return project(s) == p
        }
    }

    func shown(_ f: Filter) -> [Session] {
        let l = sessions.filter { s in
            matches(s, f) && (query.isEmpty || hits[s.id] != nil
                              || title(s).localizedCaseInsensitiveContains(query))
        }
        switch sort {
        case .newest: return l
        case .largest: return l.sorted { sizes[$0.id] ?? 0 > sizes[$1.id] ?? 0 }
        case .title: return l.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
        }
    }

    // MARK: titles, stars and projects

    private func loadMarks() {
        guard FileManager.default.fileExists(atPath: marksURL.path) else { marksLoaded = true; return }
        do {
            marks = try JSONDecoder().decode(Marks.self, from: Data(contentsOf: marksURL))
            marksLoaded = true
        } catch {
            alert = "library.json could not be read, so changes won't be saved: \(error.localizedDescription)"
        }
    }

    func change(_ id: String, _ edit: (inout Mark) -> Void) {
        var m = marks.sessions[id] ?? Mark()
        edit(&m)
        marks.sessions[id] = m
        saveMarks()
    }

    func addProject(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty || marks.projects.contains(n) { return }
        marks.projects.append(n)
        saveMarks()
    }

    /// Removes the group only. Its sessions become unsorted.
    func removeProject(_ name: String) {
        marks.projects.removeAll { $0 == name }
        for k in marks.sessions.keys where marks.sessions[k]?.project == name {
            marks.sessions[k]?.project = nil
        }
        saveMarks()
    }

    private func saveMarks() {
        guard marksLoaded else { return }
        do {
            try FileManager.default.createDirectory(at: Paths.appData, withIntermediateDirectories: true)
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(marks).write(to: marksURL, options: .atomic)
        } catch { alert = "Could not save: \(error.localizedDescription)" }
    }

    // MARK: actions

    func importFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.zip, .json]
        p.message = "Choose the export you downloaded from Claude or ChatGPT"
        guard p.runModal() == .OK else { return }
        importing = true
        let urls = p.urls
        work.async {
            var lines: [String] = []
            for u in urls {
                do {
                    let r = try Importer.run(u, archive: Paths.archive)
                    lines.append("\(u.lastPathComponent): \(r.added) new, \(r.updated) updated, \(r.same) unchanged"
                                 + (r.skipped > 0 ? ", \(r.skipped) not recognised" : "")
                                 + (r.deleted > 0 ? ", \(r.deleted) skipped because you deleted them" : ""))
                } catch { lines.append("\(u.lastPathComponent): \(error.localizedDescription)") }
            }
            DispatchQueue.main.async {
                self.importing = false
                self.alert = lines.joined(separator: "\n")
                self.refresh()
            }
        }
    }

    func delete(_ s: Session, everywhere: Bool) {
        let t = title(s)
        work.async {
            var msg: String?
            do { try Deletion().delete(s, title: t, everywhere: everywhere) }
            catch { msg = error.localizedDescription }
            DispatchQueue.main.async {
                if let msg { self.alert = msg }
                self.refresh()
            }
        }
    }

    func undelete(_ d: Deleted) {
        work.async {
            var msg: String?
            do {
                let n = try Deletion().restore(d.id)
                if n > 0 { msg = "\(n) file(s) were no longer in the Trash. If Claude Code still has the session, the next backup brings it back." }
            } catch { msg = error.localizedDescription }
            DispatchQueue.main.async {
                if let msg { self.alert = msg }
                self.refresh()
            }
        }
    }

    func cloudNow() {
        DispatchQueue.global().async {
            let r = Cloud.script(["run"])
            DispatchQueue.main.async {
                if r.0 != 0 { self.alert = r.1 }
                self.refresh()
            }
        }
    }

    func backUpNow() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", "gui/\(getuid())/\(Paths.agentLabel)"]
        p.terminationHandler = { p in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if p.terminationStatus != 0 { self.alert = "The background backup is off. Turn it on in Settings." }
                self.refresh()
            }
        }
        do { try p.run() } catch { alert = error.localizedDescription }
    }

    /// Puts an archived session back into ~/.claude. Never replaces a file that is already there.
    static func restore(_ s: Session, archive: URL = Paths.archive, claude: URL = Paths.claude) throws -> Bool {
        let fm = FileManager.default
        let src = URL(fileURLWithPath: s.path)
        let dir = claude.appending(path: "projects")
            .appending(path: src.deletingLastPathComponent().lastPathComponent)
        let dst = dir.appending(path: src.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { return false }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: src, to: dst)
        // fresh date, otherwise the cleanup would see it as old
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dst.path)
        let extra = src.deletingPathExtension(), extraDst = dst.deletingPathExtension()
        if fm.fileExists(atPath: extra.path), !fm.fileExists(atPath: extraDst.path) {
            try fm.copyItem(at: extra, to: extraDst)
        }
        return true
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func resume(_ s: Session) {
        guard UUID(uuidString: s.id) != nil, !s.promptsOnly else { return }
        do {
            _ = try Library.restore(s)
            let f = FileManager.default.temporaryDirectory.appending(path: "resume-\(s.id).command")
            let cwd = s.cwd.isEmpty ? Paths.home.path : s.cwd
            try "#!/bin/zsh -l\ncd \(Library.quote(cwd)) && exec claude --resume \(s.id)\n"
                .write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
            NSWorkspace.shared.open(f)
        } catch { alert = "Could not resume: \(error.localizedDescription)" }
    }

    func load(_ s: Session) -> Transcript {
        if s.promptsOnly {
            return Transcript.promptLog(Paths.archive.appending(path: "history.jsonl"))[s.id] ?? Transcript()
        }
        return (try? Transcript.load(URL(fileURLWithPath: s.path))) ?? Transcript()
    }

    func export(_ t: Transcript, title: String) {
        let p = NSSavePanel()
        p.nameFieldStringValue = title.components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-") + ".md"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try t.markdown(title: title).write(to: u, atomically: true, encoding: .utf8) }
        catch { alert = "Export failed: \(error.localizedDescription)" }
    }
}
