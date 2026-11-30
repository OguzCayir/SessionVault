import Foundation

/// Where an image lives in the transcript. Images are only decoded when shown.
struct ImageRef: Hashable {
    let offset: Int, length: Int
    let path: [Int]   // block index, then index inside a tool result
}

struct Item: Identifiable {
    enum Kind: String { case user, assistant, thinking, tool, note }
    let id: Int
    var kind: Kind
    var text: String
    var toolName = ""
    var result = ""
    var failed = false
    var date: Date?
    var images: [ImageRef] = []
}

struct Transcript {
    var items: [Item] = []
    var aiTitle: String?
    var customTitle: String?
    var cwd: String?
    var first: Date?
    var last: Date?
    var badLines = 0

    var promptCount: Int { items.filter { $0.kind == .user }.count }

    var title: String {
        if let t = customTitle ?? aiTitle, !t.isEmpty { return t }
        let typed = items.filter { $0.kind == .user && !$0.text.isEmpty }.map(\.text)
        // commands like /resume say nothing about the chat
        let p = typed.first { !$0.hasPrefix("/") && !$0.hasPrefix("[Pasted") } ?? typed.first ?? "Untitled session"
        return Transcript.shorten(p)
    }

    static func shorten(_ s: String) -> String {
        let line = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n").first.map(String.init) ?? ""
        return line.count > 90 ? String(line.prefix(90)) + "…" : line
    }

    // MARK: parsing

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso = ISO8601DateFormatter()
    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }

    static func load(_ url: URL) throws -> Transcript {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var t = Transcript()
        var toolAt: [String: Int] = [:]
        var seen = Set<String>()
        var start = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            while start < raw.count {
                let nl = memchr(base + start, 10, raw.count - start)
                let end = nl.map { base.distance(to: UnsafeRawPointer($0)) } ?? raw.count
                if end > start {
                    autoreleasepool {
                        let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base + start),
                                        count: end - start, deallocator: .none)
                        if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                            t.add(o, offset: start, length: end - start, toolAt: &toolAt, seen: &seen)
                        } else {
                            t.badLines += 1
                        }
                    }
                }
                start = end + 1
            }
        }
        return t
    }

    private mutating func push(_ kind: Item.Kind, _ text: String, _ date: Date?) {
        items.append(Item(id: items.count, kind: kind, text: text, date: date))
    }

    private mutating func add(_ o: [String: Any], offset: Int, length: Int,
                              toolAt: inout [String: Int], seen: inout Set<String>) {
        let type = o["type"] as? String ?? ""
        if type == "ai-title" { aiTitle = o["aiTitle"] as? String; return }
        if type == "custom-title" { customTitle = o["customTitle"] as? String; return }
        guard type == "user" || type == "assistant",
              let m = o["message"] as? [String: Any] else { return }
        if let u = o["uuid"] as? String, !seen.insert(u).inserted { return }

        let d = Transcript.date(o["timestamp"])
        if let d {
            first = min(first ?? d, d)
            last = max(last ?? d, d)
        }
        if cwd == nil { cwd = o["cwd"] as? String }
        let meta = o["isMeta"] as? Bool ?? false
        let compact = o["isCompactSummary"] as? Bool ?? false

        if let s = m["content"] as? String {
            addText(s, type: type, meta: meta, compact: compact, d)
            return
        }
        for (i, b) in (m["content"] as? [[String: Any]] ?? []).enumerated() {
            switch b["type"] as? String {
            case "text":
                addText(b["text"] as? String ?? "", type: type, meta: meta, compact: compact, d)
            case "thinking":
                let s = b["thinking"] as? String ?? ""
                if !s.isEmpty { push(.thinking, s, d) }
            case "image":
                let ref = ImageRef(offset: offset, length: length, path: [i])
                if let l = items.indices.last, items[l].kind.rawValue == type, items[l].date == d {
                    items[l].images.append(ref)
                } else if !meta {
                    push(type == "user" ? .user : .assistant, "", d)
                    items[items.count - 1].images = [ref]
                }
            case "tool_use":
                push(.tool, Transcript.describe(b["input"]), d)
                items[items.count - 1].toolName = b["name"] as? String ?? "tool"
                if let id = b["id"] as? String { toolAt[id] = items.count - 1 }
            case "tool_result":
                guard let id = b["tool_use_id"] as? String, let at = toolAt[id] else { break }
                items[at].failed = b["is_error"] as? Bool ?? false
                if let s = b["content"] as? String { items[at].result = s }
                for (j, r) in (b["content"] as? [[String: Any]] ?? []).enumerated() {
                    if let s = r["text"] as? String {
                        items[at].result += (items[at].result.isEmpty ? "" : "\n") + s
                    } else if r["type"] as? String == "image" {
                        items[at].images.append(ImageRef(offset: offset, length: length, path: [i, j]))
                    }
                }
            default: break
            }
        }
    }

    private mutating func addText(_ s: String, type: String, meta: Bool, compact: Bool, _ d: Date?) {
        if type == "assistant" {
            if !s.isEmpty { push(.assistant, s, d) }
            return
        }
        let t = Transcript.clean(s)
        if t.isEmpty { return }
        let injected = ["<command-", "<local-command", "<task-notification", "<bash-",
                        "[Request interrupted"].contains { t.hasPrefix($0) }
        push(meta || compact || injected ? .note : .user, t, d)
    }

    /// Takes out reminder blocks that Claude Code adds to prompts.
    static func clean(_ s: String) -> String {
        var t = s
        while let a = t.range(of: "<system-reminder>"),
              let b = t.range(of: "</system-reminder>", range: a.upperBound..<t.endIndex) {
            t.removeSubrange(a.lowerBound..<b.upperBound)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func describe(_ input: Any?) -> String {
        guard let d = input as? [String: Any] else { return "" }
        if let c = d["command"] as? String { return c }
        return d.sorted { $0.key < $1.key }.map { k, v in
            if let s = v as? String { return "\(k): \(s)" }
            if JSONSerialization.isValidJSONObject(v),
               let j = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .prettyPrinted]) {
                return "\(k): " + String(decoding: j, as: UTF8.self)
            }
            return "\(k): \(v)"
        }.joined(separator: "\n")
    }

    static func imageData(_ ref: ImageRef, in url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(ref.offset))
        guard let line = try? h.read(upToCount: ref.length),
              let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              var blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]]
        else { return nil }
        for (n, i) in ref.path.enumerated() {
            guard blocks.indices.contains(i) else { return nil }
            if n == ref.path.count - 1 {
                let src = blocks[i]["source"] as? [String: Any]
                return (src?["data"] as? String).flatMap { Data(base64Encoded: $0) }
            }
            blocks = blocks[i]["content"] as? [[String: Any]] ?? []
        }
        return nil
    }

    // MARK: prompt log

    /// history.jsonl keeps typed prompts even after the full session was deleted.
    static func promptLog(_ url: URL) -> [String: Transcript] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let cache = pasteCache(url.deletingLastPathComponent().appending(path: "paste-cache"))
        var out: [String: Transcript] = [:]
        for line in data.split(separator: 10) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = o["sessionId"] as? String, var text = o["display"] as? String else { continue }
            let d = (o["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            for (n, v) in (o["pastedContents"] as? [String: [String: Any]] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let body = v["content"] as? String
                    ?? (v["contentHash"] as? String).flatMap { cache[$0] }
                        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                text += "\n\n— Pasted text #\(n) —\n" + (body ?? "(lost)")
            }
            var t = out[id] ?? Transcript()
            t.push(.user, text, d)
            t.cwd = t.cwd ?? o["project"] as? String
            if let d { t.first = min(t.first ?? d, d); t.last = max(t.last ?? d, d) }
            out[id] = t
        }
        return out
    }

    private static func pasteCache(_ dir: URL) -> [String: URL] {
        var out: [String: URL] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL {
            if u.pathExtension == "txt" { out[u.deletingPathExtension().lastPathComponent] = u }
        }
        return out
    }

    // MARK: export

    func markdown(title: String) -> String {
        var s = "# \(title)\n\n"
        if let first { s += "\(first.formatted(date: .long, time: .shortened))\n\n" }
        for i in items {
            switch i.kind {
            case .user: s += "## You\n\n\(i.text)\n\n"
            case .assistant: s += "## Claude\n\n\(i.text)\n\n"
            case .thinking: s += "### Thinking\n\n\(i.text)\n\n"
            case .note: s += "### Note\n\n\(Transcript.fence(i.text))\n\n"
            case .tool:
                s += "### Tool: \(i.toolName)\n\n\(Transcript.fence(i.text))\n\n"
                if !i.result.isEmpty { s += "\(Transcript.fence(i.result))\n\n" }
            }
            if !i.images.isEmpty { s += "*[\(i.images.count) image(s) not exported]*\n\n" }
        }
        return s
    }

    static func fence(_ s: String) -> String {
        var f = "```"
        while s.contains(f) { f += "`" }
        return "\(f)\n\(s)\n\(f)"
    }
}
