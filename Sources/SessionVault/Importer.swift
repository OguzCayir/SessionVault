import CryptoKit
import Foundation

/// Reads the official data exports from Claude and ChatGPT and saves each chat
/// in the same line format as a Claude Code transcript.
enum Importer {
    struct Result { var added = 0, updated = 0, same = 0, skipped = 0, deleted = 0 }
    struct Problem: LocalizedError { let errorDescription: String? }

    static func run(_ file: URL, archive: URL) throws -> Result {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appending(path: "vault-import-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }

        var files: [URL] = []
        if file.pathExtension.lowercased() == "zip" {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", file.path, tmp.path]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw Problem(errorDescription: "The zip could not be opened.") }
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            let e = fm.enumerator(at: tmp, includingPropertiesForKeys: keys)
            while let u = e?.nextObject() as? URL {
                let v = try u.resourceValues(forKeys: Set(keys))
                if v.isRegularFile == true, v.isSymbolicLink != true { files.append(u) }
            }
        } else { files = [file] }

        let jsons = files.filter {
            $0.pathExtension == "json" &&
            ($0.lastPathComponent.hasPrefix("conversations") || files.count == 1)
        }
        var result = Result(), known = false
        var del = Deletion()
        del.archive = archive
        let gone = del.ids
        for j in jsons {
            guard let list = try JSONSerialization.jsonObject(with: Data(contentsOf: j)) as? [[String: Any]] else { continue }
            for c in list {
                let made: (String, String, [[String: Any]])?
                if c["chat_messages"] != nil { made = claude(c).map { ("claude", $0.0, $0.1) } }
                else if c["mapping"] != nil { made = chatGPT(c, files: files).map { ("chatgpt", $0.0, $0.1) } }
                else { result.skipped += 1; continue }
                known = true
                guard let (source, id, lines) = made else { result.skipped += 1; continue }
                if gone.contains("\(source):\(id)") { result.deleted += 1; continue }
                try save(source, id, lines, archive, &result)
            }
        }
        if !known { throw Problem(errorDescription: "No Claude or ChatGPT conversations found in this file.") }
        try keepOriginal(file, archive)
        return result
    }

    // MARK: Claude

    static func claude(_ c: [String: Any]) -> (String, [[String: Any]])? {
        guard let id = safeID(c["uuid"]) else { return nil }
        var out = [title(c["name"])]
        var tools = 0
        var lastTool = ""
        for (n, m) in (c["chat_messages"] as? [[String: Any]] ?? []).enumerated() {
            let human = m["sender"] as? String == "human"
            var blocks: [[String: Any]] = [], results: [[String: Any]] = []
            for b in m["content"] as? [[String: Any]] ?? [] {
                switch b["type"] as? String {
                case "text": blocks.append(text(b["text"] as? String ?? ""))
                case "thinking": blocks.append(["type": "thinking", "thinking": b["thinking"] as? String ?? ""])
                case "tool_use":
                    tools += 1
                    lastTool = b["id"] as? String ?? "\(id)-\(tools)"
                    blocks.append(["type": "tool_use", "id": lastTool, "name": b["name"] as? String ?? "tool",
                                   "input": b["input"] ?? [:]])
                case "tool_result":
                    results.append(["type": "tool_result", "tool_use_id": b["tool_use_id"] as? String ?? lastTool,
                                    "is_error": b["is_error"] as? Bool ?? false, "content": plain(b["content"])])
                default: blocks.append(text(raw(b)))   // unknown block, better raw than lost
                }
            }
            if blocks.isEmpty, let s = m["text"] as? String, !s.isEmpty { blocks = [text(s)] }
            for a in m["attachments"] as? [[String: Any]] ?? [] {
                let name = a["file_name"] as? String ?? "file"
                blocks.append(text("📎 \(name)\n\n\(a["extracted_content"] as? String ?? "")"))
            }
            for f in m["files"] as? [[String: Any]] ?? [] {
                blocks.append(text("📎 \(f["file_name"] as? String ?? "file") (not part of the export)"))
            }
            let key = m["uuid"] as? String ?? "\(id)-\(n)"
            if !blocks.isEmpty { out.append(line(human, key, m["created_at"] as? String, blocks)) }
            if !results.isEmpty { out.append(line(true, key + "-r", m["created_at"] as? String, results)) }
        }
        return (id, out)
    }

    // MARK: ChatGPT

    /// Follows the chat that is currently shown. Other branches stay in the original zip.
    static func chatGPT(_ c: [String: Any], files: [URL]) -> (String, [[String: Any]])? {
        guard let id = safeID(c["conversation_id"] ?? c["id"]),
              let map = c["mapping"] as? [String: [String: Any]] else { return nil }
        var path: [String] = [], seen = Set<String>()
        var at = c["current_node"] as? String ?? map.first { ($0.value["children"] as? [Any])?.isEmpty ?? true }?.key
        while let k = at, let node = map[k], seen.insert(k).inserted {
            path.append(k)
            at = node["parent"] as? String
        }
        var out = [title(c["title"])]
        for k in path.reversed() {
            guard let m = map[k]?["message"] as? [String: Any] else { continue }
            let meta = m["metadata"] as? [String: Any] ?? [:]
            if meta["is_visually_hidden_from_conversation"] as? Bool == true { continue }
            if let w = m["weight"] as? Double, w == 0 { continue }
            let role = (m["author"] as? [String: Any])?["role"] as? String ?? ""
            guard let content = m["content"] as? [String: Any], role != "system" else { continue }
            let kind = content["content_type"] as? String ?? ""
            var blocks: [[String: Any]] = []
            for p in content["parts"] as? [Any] ?? [] {
                if let s = p as? String { if !s.isEmpty { blocks.append(text(s)) } }
                else if let o = p as? [String: Any], let a = o["asset_pointer"] as? String {
                    blocks.append(asset(a, files))
                } else if let o = p as? [String: Any] { blocks.append(text(o["text"] as? String ?? raw(o))) }
            }
            if kind == "thoughts" {
                for t in content["thoughts"] as? [[String: Any]] ?? [] {
                    blocks.append(["type": "thinking", "thinking": "\(t["summary"] ?? "")\n\(t["content"] ?? "")"])
                }
            } else if blocks.isEmpty {
                if let s = (content["text"] ?? content["result"] ?? content["content"]) as? String {
                    if !s.isEmpty { blocks = [text(kind == "code" ? Transcript.fence(s) : s)] }
                } else if content["parts"] == nil { blocks = [text(raw(content))] }
            }
            if blocks.isEmpty { continue }
            let date = (m["create_time"] as? Double).map { Date(timeIntervalSince1970: $0).ISO8601Format() }
            if role == "tool" {
                let name = (m["author"] as? [String: Any])?["name"] as? String ?? "tool"
                out.append(line(false, k, date, [["type": "tool_use", "id": k, "name": name, "input": [String: Any]()]]))
                out.append(line(true, k + "-r", date, [["type": "tool_result", "tool_use_id": k, "content": blocks]]))
            } else {
                out.append(line(role == "user", k, date, blocks))
            }
        }
        return (id, out)
    }

    private static func asset(_ pointer: String, _ files: [URL]) -> [String: Any] {
        let id = pointer.components(separatedBy: "://").last ?? pointer
        if !id.isEmpty, let f = files.first(where: { $0.lastPathComponent.hasPrefix(id) }),
           let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20_000_000,
           let d = try? Data(contentsOf: f) {
            return ["type": "image", "source": ["type": "base64", "data": d.base64EncodedString()]]
        }
        return text("🖼 image not in the export (\(id))")
    }

    // MARK: helpers

    private static func text(_ s: String) -> [String: Any] { ["type": "text", "text": s] }
    private static func title(_ t: Any?) -> [String: Any] {
        ["type": "ai-title", "aiTitle": t as? String ?? ""]
    }
    private static func line(_ user: Bool, _ id: String, _ date: String?, _ blocks: [[String: Any]]) -> [String: Any] {
        var o: [String: Any] = ["type": user ? "user" : "assistant", "uuid": id,
                                "message": ["role": user ? "user" : "assistant", "content": blocks]]
        if let date { o["timestamp"] = date }
        return o
    }
    private static func raw(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted]))
            .map { Transcript.fence(String(decoding: $0, as: UTF8.self)) } ?? ""
    }
    private static func plain(_ c: Any?) -> String {
        if let s = c as? String { return s }
        return (c as? [[String: Any]] ?? []).map { $0["text"] as? String ?? raw($0) }.joined(separator: "\n")
    }
    /// Ids become file names, so only plain characters are allowed.
    static func safeID(_ a: Any?) -> String? {
        guard let s = a as? String, !s.isEmpty, s.count < 100,
              s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return s
    }

    private static func save(_ source: String, _ id: String, _ lines: [[String: Any]],
                             _ archive: URL, _ r: inout Result) throws {
        let fm = FileManager.default
        let dir = archive.appending(path: "imports/\(source)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var data = Data()
        for l in lines {
            data += try JSONSerialization.data(withJSONObject: l, options: [.sortedKeys])
            data.append(10)
        }
        let f = dir.appending(path: "\(id).jsonl")
        if let old = try? Data(contentsOf: f) {
            if old == data { r.same += 1; return }
            // an older or edited export never replaces the only copy
            let v = archive.appending(path: "_versions/imports/\(source)")
            try fm.createDirectory(at: v, withIntermediateDirectories: true)
            try fm.copyItem(at: f, to: v.appending(path: "\(id).jsonl.\(UUID().uuidString)"))
            r.updated += 1
        } else { r.added += 1 }
        try data.write(to: f, options: .atomic)
    }

    private static func keepOriginal(_ file: URL, _ archive: URL) throws {
        let dir = archive.appending(path: "imports/_originals")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let dst = dir.appending(path: "\(hash)-\(file.lastPathComponent)")
        if !FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.copyItem(at: file, to: dst)
        }
    }
}
