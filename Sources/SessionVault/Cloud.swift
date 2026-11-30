import AppKit
import SwiftUI

struct CloudState {
    var folder: String?
    var lastOK: Date?
    var error = ""

    static func read() -> CloudState {
        func obj(_ n: String) -> [String: Any] {
            (try? Data(contentsOf: Paths.appData.appending(path: n)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let st = obj("cloud-status.json")
        return CloudState(folder: obj("cloud.json")["folder"] as? String,
                          lastOK: (st["last_ok"] as? Double).map { Date(timeIntervalSince1970: $0) },
                          error: st["error"] as? String ?? "")
    }
}

enum Cloud {
    @discardableResult
    static func shell(_ exe: String, _ args: [String], input: String? = nil) -> (Int32, String) {
        let p = Process(), out = Pipe(), inp = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = out
        p.standardError = out
        p.standardInput = inp
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        if let input { inp.fileHandleForWriting.write(Data(input.utf8)) }
        try? inp.fileHandleForWriting.close()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    static func savedKey() -> String? {
        let r = shell("/usr/bin/security", ["find-generic-password", "-s", "SessionVault-backup", "-w"])
        let k = r.1.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.0 == 0 && !k.isEmpty ? k : nil
    }

    /// Letters and digits only, 8 groups of 5, about 200 bits.
    static func newKey() -> String {
        let set = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var g = SystemRandomNumberGenerator()
        return (0..<8).map { _ in String((0..<5).map { _ in set.randomElement(using: &g)! }) }
            .joined(separator: "-")
    }

    static func valid(_ key: String) -> Bool {
        key.count >= 20 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Through stdin, so the key never shows up in the process list.
    static func store(_ key: String) -> Bool {
        shell("/usr/bin/security", ["-i"],
              input: "add-generic-password -U -a SessionVault -s SessionVault-backup -w \(key)\n")
        return savedKey() == key
    }

    static func script(_ args: [String]) -> (Int32, String) {
        shell(Agent.python, ["-B", Agent.script("cloud.py")] + args)
    }
}

struct CloudSheet: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @State private var folder = ""
    @State private var key = ""
    @State private var saved = false
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Off-site backup").font(.title2.bold())
            Text("Everything is encrypted on this Mac first. iCloud or Google only ever see scrambled files, and old backups are never removed.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Choose folder…") { choose() }
                Text(folder.isEmpty ? "A folder in iCloud Drive or Google Drive, or an external drive" : folder)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text("Recovery key").font(.headline)
            HStack {
                TextField("", text: $key).font(.system(.body, design: .monospaced))
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(key, forType: .string)
                }
            }
            Text("If this Mac is lost, this key is the only way to open the backup. Keep it in a password manager or on paper, not only on this Mac. To use a backup you made before, paste its key here.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("I have saved the recovery key somewhere else", isOn: $saved)
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Backing up…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.disabled(busy)
                Button("Turn on") { start() }.keyboardShortcut(.defaultAction)
                    .disabled(busy || folder.isEmpty || !saved || !Cloud.valid(key))
            }
        }
        .padding(22).frame(width: 560)
        .onAppear {
            folder = lib.cloud.folder ?? ""
            let k = Cloud.savedKey()
            key = k ?? Cloud.newKey()
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        let icloud = Paths.home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud.path) { p.directoryURL = icloud }
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }

    private func start() {
        busy = true
        error = ""
        let k = key, f = folder
        Task.detached {
            var msg = ""
            let before = Cloud.savedKey()
            if !Cloud.store(k) { msg = "The key could not be saved in the keychain." }
            else {
                let r = Cloud.script(["setup", f])
                if r.0 != 0 {
                    msg = r.1.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let before, before != k { _ = Cloud.store(before) }
                }
            }
            let m = msg
            await MainActor.run {
                busy = false
                error = m
                lib.refresh()
                if m.isEmpty { dismiss() }
            }
        }
    }
}
