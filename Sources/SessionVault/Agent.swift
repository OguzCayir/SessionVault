import Foundation
import SwiftUI

/// The launchd job that copies new history into the archive.
enum Agent {
    static let plist = Paths.home.appending(path: "Library/LaunchAgents/\(Paths.agentLabel).plist")
    static let choices: [(String, Int)] = [("15 minutes", 900), ("30 minutes", 1800), ("1 hour", 3600),
        ("3 hours", 10800), ("6 hours", 21600), ("12 hours", 43200), ("Day", 86400)]

    static var python: String {
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
    }
    static func script(_ name: String) -> String {
        Bundle.main.resourceURL?.appending(path: name).path ?? name
    }

    private static func saved(_ url: URL = plist) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
    }
    static var installed: Bool { saved() != nil }
    static var interval: Int { saved()?["StartInterval"] as? Int ?? 3600 }

    static func contents(script: String, interval: Int) -> [String: Any] {
        let log = Paths.archive.appending(path: "archive.log").path
        // -B: no __pycache__ in the app bundle, that would break its signature
        return ["Label": Paths.agentLabel, "ProgramArguments": [python, "-B", script],
                "StartInterval": interval, "RunAtLoad": true, "ProcessType": "Background",
                "StandardOutPath": log, "StandardErrorPath": log]
    }

    static func install(every seconds: Int) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Paths.archive, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: contents(script: script("archive.py"), interval: seconds),
                                           format: .xml, options: 0).write(to: plist, options: .atomic)
        let domain = "gui/\(getuid())"
        Cloud.shell("/bin/launchctl", ["bootout", "\(domain)/\(Paths.agentLabel)"])
        // bootout can return before the old job is gone
        for _ in 0..<10 {
            if Cloud.shell("/bin/launchctl", ["bootstrap", domain, plist.path]).0 == 0 { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "launchd did not accept the job."])
    }

    static func remove() throws {
        Cloud.shell("/bin/launchctl", ["bootout", "gui/\(getuid())/\(Paths.agentLabel)"])
        if installed { try FileManager.default.removeItem(at: plist) }
    }

    /// Points an existing job at this copy of the app, keeping its interval.
    static func repair() {
        guard Bundle.main.bundlePath.hasPrefix("/Applications/"), let p = saved() else { return }
        let args = p["ProgramArguments"] as? [String] ?? []
        if args != [python, "-B", script("archive.py")] { try? install(every: interval) }
    }
}

struct SettingsView: View {
    @EnvironmentObject var lib: Library
    @State private var on = Agent.installed
    @State private var every = Agent.interval
    @State private var key: String?
    @State private var sheet = false

    var body: some View {
        Form {
            Section("Backup on this Mac") {
                Toggle("Back up in the background", isOn: Binding(get: { on }, set: { on = $0; apply() }))
                Picker("Every", selection: Binding(get: { every }, set: { every = $0; apply() })) {
                    ForEach(Agent.choices, id: \.1) { Text($0.0).tag($0.1) }
                    if !Agent.choices.contains(where: { $0.1 == every }) { Text("\(every / 60) minutes").tag(every) }
                }
                .disabled(!on)
                LabeledContent("Archive, \(bytes(lib.sizes.values.reduce(0, +))) of sessions") {
                    Button("Show in Finder") { NSWorkspace.shared.open(Paths.archive) }
                }
            }
            Section("Off-site backup (about every 6 hours)") {
                LabeledContent("Folder", value: lib.cloud.folder ?? "Not set up")
                Button(lib.cloud.folder == nil ? "Set up…" : "Change…") { sheet = true }
                if lib.cloud.folder != nil {
                    if let key {
                        LabeledContent("Recovery key") {
                            Text(key).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        }
                        Button("Hide recovery key") { self.key = nil }
                    } else {
                        Button("Show recovery key") { key = Cloud.savedKey() ?? "Not in the keychain" }
                    }
                }
            }
            if !lib.deleted.isEmpty {
                Section("Deleted") {
                    ForEach(lib.deleted) { d in
                        LabeledContent(d.title) {
                            Button("Restore") { lib.undelete(d) }
                                .help(d.promptsRemoved ? "Prompts removed from the log don't come back" : "")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped).frame(width: 520, height: 460)
        .onAppear { on = Agent.installed; every = Agent.interval }
        .onDisappear { key = nil }
        .sheet(isPresented: $sheet) { CloudSheet().environmentObject(lib) }
    }

    private func apply() {
        let wantOn = on, n = every
        DispatchQueue.global().async {
            var msg: String?
            do { if wantOn { try Agent.install(every: n) } else { try Agent.remove() } }
            catch { msg = error.localizedDescription }
            DispatchQueue.main.async {
                on = Agent.installed
                every = Agent.interval
                if let msg { lib.alert = msg }
                lib.refresh()
            }
        }
    }
}
