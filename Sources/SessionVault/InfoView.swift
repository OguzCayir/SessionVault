import SwiftUI

func bytes(_ n: Int) -> String { n.formatted(.byteCount(style: .file)) }

/// Size and where everything is on disk.
struct InfoView: View {
    @EnvironmentObject var lib: Library
    let s: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lib.title(s)).font(.headline).lineLimit(2)
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                line("Size", s.promptsOnly ? "Only in the prompt log" : bytes(lib.sizes[s.id] ?? s.size))
                line("First", s.first.formatted(date: .abbreviated, time: .shortened))
                line("Last", s.last.formatted(date: .abbreviated, time: .shortened))
                if !s.cwd.isEmpty { place("Project folder", s.cwd) }
                if s.promptsOnly {
                    place("Prompt log", Paths.archive.appending(path: "history.jsonl").path)
                } else {
                    place("Archive copy", s.path)
                }
                if s.source == .code {
                    if let o = Deletion().originals(s).first(where: { $0.pathExtension == "jsonl" }) {
                        place("Claude Code's file", o.path)
                    } else { line("Claude Code's file", "No longer there") }
                }
                line("Session ID", s.id)
            }
        }
        .padding(16).frame(width: 520, alignment: .leading)
    }

    private func line(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }
    private func place(_ k: String, _ path: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(path.replacingOccurrences(of: Paths.home.path, with: "~"))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if FileManager.default.fileExists(atPath: path) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: { Image(systemName: "magnifyingglass.circle") }
                        .buttonStyle(.plain).help("Show in Finder")
                }
            }
        }
    }
}

struct DeleteSheet: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    let s: Session
    @State private var everywhere = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Delete “\(lib.title(s))”?").font(.title3.bold()).lineLimit(3)
            if s.source == .code {
                Picker("", selection: $everywhere) {
                    Text("From Session Vault only").tag(false)
                    Text("From Session Vault and Claude Code").tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 6) {
                if s.source != .code {
                    note("The export you imported it from stays in ~/ClaudeHistory/imports/_originals and still has this chat.")
                } else if everywhere {
                    note("You won't be able to resume it in Claude Code.")
                    note("The prompts you typed are removed from Claude Code's log for good. They don't go to the Trash.")
                } else {
                    note("Claude Code keeps its own copy, and this chat is no longer backed up.")
                }
                if !s.promptsOnly {
                    note("Files (\(bytes(lib.sizes[s.id] ?? s.size))) go to the Trash. Settings > Deleted can bring them back until you empty it.")
                }
                if lib.cloud.folder != nil { note("Off-site backups made earlier still contain it.") }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Delete", role: .destructive) { lib.delete(s, everywhere: everywhere); dismiss() }
            }
        }
        .padding(20).frame(width: 480)
    }
    private func note(_ t: String) -> some View {
        Label(t, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
