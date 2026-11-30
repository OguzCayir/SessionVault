import SwiftUI

struct MainView: View {
    @EnvironmentObject var lib: Library
    @State private var filter: Filter? = .all
    // not @AppStorage: a launch argument with the same name would block every click
    @State private var selected = UserDefaults.standard.string(forKey: "selected")
    @State private var newProject = false
    @State private var name = ""
    @State private var cloudSheet = false

    var body: some View {
        NavigationSplitView {
            List(selection: $filter) {
                Section("Library") {
                    row("All sessions", "tray.full", .all)
                    row("Starred", "star", .starred)
                    row("Unsorted", "questionmark.folder", .unsorted)
                    row("Prompts only", "clock.arrow.circlepath", .recovered)
                }
                Section("Sources") {
                    ForEach(Source.allCases, id: \.self) { row($0.rawValue, $0.icon, .source($0)) }
                    Button { lib.importFiles() } label: { Label("Import export…", systemImage: "square.and.arrow.down") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).disabled(lib.importing)
                }
                Section("Projects") {
                    ForEach(lib.marks.projects, id: \.self) { p in
                        row(p, "folder", .project(p))
                            .contextMenu { Button("Remove group (keeps sessions)") { lib.removeProject(p) } }
                    }
                    Button { name = ""; newProject = true } label: { Label("New project", systemImage: "plus") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) { status }
        } content: {
            List(lib.shown(filter ?? .all), selection: $selected) { s in
                SessionRow(s: s).tag(s.id)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
            .navigationTitle("Session Vault")
            .toolbar {
                Menu {
                    Picker("Sort", selection: $lib.sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: { Image(systemName: "arrow.up.arrow.down") }
                .help("Sort")
            }
            .overlay {
                if lib.shown(filter ?? .all).isEmpty {
                    ContentUnavailableView(lib.indexing ? "Reading history…" : "No sessions", systemImage: "tray")
                }
            }
        } detail: {
            if let s = lib.sessions.first(where: { $0.id == selected }) {
                DetailView(session: s, jump: lib.query.isEmpty ? nil : lib.hits[s.id]?.item).id(s.id)
            } else {
                ContentUnavailableView("Pick a session", systemImage: "bubble.left.and.bubble.right")
            }
        }
        .searchable(text: $lib.query, placement: .toolbar, prompt: "Search every message")
        .onChange(of: lib.query) { lib.search() }
        .onChange(of: selected) { _, id in UserDefaults.standard.set(id, forKey: "selected") }
        .onChange(of: filter) { _, f in
            // don't leave a chat open that isn't in the list any more
            let list = lib.shown(f ?? .all)
            if !list.contains(where: { $0.id == selected }) { selected = list.first?.id }
        }
        .sheet(isPresented: $cloudSheet) { CloudSheet().environmentObject(lib) }
        .alert("New project", isPresented: $newProject) {
            TextField("Name", text: $name)
            Button("Create") { lib.addProject(name) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Session Vault", isPresented: Binding(get: { lib.alert != nil }, set: { if !$0 { lib.alert = nil } })) {
            Button("OK") {}
        } message: { Text(lib.alert ?? "") }
    }

    private func row(_ t: String, _ icon: String, _ f: Filter) -> some View {
        Label(t, systemImage: icon).badge(lib.sessions.filter { lib.matches($0, f) }.count).tag(f)
    }

    @ViewBuilder private var cloudStatus: some View {
        let c = lib.cloud
        if c.folder == nil {
            Button { cloudSheet = true } label: {
                Label("Set up off-site backup", systemImage: "icloud.slash").foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
        } else if !c.error.isEmpty || c.lastOK == nil || Date().timeIntervalSince(c.lastOK!) > 2 * 86400 {
            Label(c.error.isEmpty ? "Off-site backup is late" : "Off-site: \(c.error)",
                  systemImage: "exclamationmark.icloud").foregroundStyle(.orange).lineLimit(3)
        } else {
            Label("Off-site \(c.lastOK!.formatted(.relative(presentation: .named)))", systemImage: "lock.icloud")
                .foregroundStyle(.secondary)
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let d = lib.lastBackup {
                let late = Date().timeIntervalSince(d) > Double(max(7200, Agent.interval * 3))
                Label("Backed up \(d.formatted(.relative(presentation: .named)))",
                      systemImage: late ? "exclamationmark.triangle.fill" : "checkmark.shield")
                    .foregroundStyle(late ? .orange : .secondary)
            } else {
                Label("No backup found", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            cloudStatus
            HStack {
                Menu("Back up") {
                    Button("This Mac now") { lib.backUpNow() }
                    if lib.cloud.folder != nil { Button("Off-site now") { lib.cloudNow() } }
                    Button("Off-site backup…") { cloudSheet = true }
                    Divider()
                    SettingsLink { Text("Settings…") }
                }
                .fixedSize()
                if lib.indexing || lib.importing { ProgressView().controlSize(.small) }
            }
        }
        .font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }
}

struct SessionRow: View {
    @EnvironmentObject var lib: Library
    let s: Session
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(lib.title(s)).fontWeight(.medium).lineLimit(2)
                Spacer(minLength: 0)
                if lib.starred(s) { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
            }
            if let h = lib.hits[s.id] {
                Text(h.snippet.replacingOccurrences(of: "\n", with: " "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 6) {
                if s.source != .code { Image(systemName: s.source.icon) }
                Text(s.last.formatted(date: .abbreviated, time: .omitted))
                if let n = lib.sizes[s.id] { Text("· \(bytes(n))") }
                Text("· \(s.prompts) prompt\(s.prompts == 1 ? "" : "s")")
                if s.promptsOnly { Text("· replies lost").foregroundStyle(.orange) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button(lib.starred(s) ? "Unstar" : "Star") { lib.change(s.id) { $0.starred.toggle() } }
            Menu("Move to project") {
                ForEach(lib.marks.projects, id: \.self) { p in Button(p) { lib.change(s.id) { $0.project = p } } }
                Button("None") { lib.change(s.id) { $0.project = nil } }
            }
            if !s.promptsOnly && s.source == .code { Button("Resume in Terminal") { lib.resume(s) } }
            Divider()
            Button("Delete…", role: .destructive) { deleting = true }
        }
        .sheet(isPresented: $deleting) { DeleteSheet(s: s).environmentObject(lib) }
    }
}

struct DetailView: View {
    @EnvironmentObject var lib: Library
    let session: Session
    let jump: Int?
    @State private var current: Session?
    @State private var t: Transcript?
    @AppStorage("showTools") private var showTools = true
    @AppStorage("showThinking") private var showThinking = false
    @State private var renaming = false
    @State private var info = false
    @State private var deleting = false
    @State private var name = ""

    private var shown: Session { current ?? session }
    private var items: [Item] {
        (t?.items ?? []).filter {
            $0.id == jump ||
            (showTools || ($0.kind != .tool && $0.kind != .note)) && (showThinking || $0.kind != .thinking)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if session.promptsOnly {
                        Label("This session was deleted before it was archived. Only the prompts you typed survive.",
                              systemImage: "info.circle").foregroundStyle(.orange).font(.callout)
                    }
                    if let n = t?.badLines, n > 0 {
                        Label("\(n) line(s) could not be read.", systemImage: "info.circle")
                            .foregroundStyle(.orange).font(.callout)
                    }
                    ForEach(items) { i in
                        ItemView(item: i, url: URL(fileURLWithPath: shown.path),
                                 who: session.source == .chatgpt ? "ChatGPT" : "Claude", open: i.id == jump && current == nil)
                            .id(i.id)
                    }
                }
                .frame(maxWidth: 820).padding(24).frame(maxWidth: .infinity)
            }
            .overlay { if t == nil { ProgressView("Loading…") } }
            .task(id: "\(shown.id) \(shown.size)") {
                let s = shown, l = lib
                let r = await Task.detached { l.load(s) }.value
                if Task.isCancelled { return }
                t = r
                if let jump, jump >= 0, current == nil {
                    try? await Task.sleep(for: .milliseconds(150))
                    proxy.scrollTo(jump, anchor: .top)
                }
            }
            .onChange(of: jump) { _, j in
                if let j, j >= 0, current == nil { proxy.scrollTo(j, anchor: .top) }
            }
            .toolbar {
                Button { proxy.scrollTo(items.first?.id, anchor: .top) } label: { Image(systemName: "arrow.up.to.line") }
                    .help("First message")
                Button { proxy.scrollTo(items.last?.id, anchor: .bottom) } label: { Image(systemName: "arrow.down.to.line") }
                    .help("Last message")
                Menu {
                    Toggle("Tool calls and notes", isOn: $showTools)
                    Toggle("Thinking", isOn: $showThinking)
                    if let subs = lib.subagents[session.id] {
                        Divider()
                        Button("Main session") { t = nil; current = nil }
                        ForEach(subs) { a in Button("Subagent: \(a.title)") { t = nil; current = a } }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                Menu {
                    Button(lib.starred(session) ? "Unstar" : "Star") { lib.change(session.id) { $0.starred.toggle() } }
                    Button("Rename…") { name = lib.title(session); renaming = true }
                    Menu("Move to project") {
                        ForEach(lib.marks.projects, id: \.self) { p in
                            Button(p) { lib.change(session.id) { $0.project = p } }
                        }
                        Button("None") { lib.change(session.id) { $0.project = nil } }
                    }
                    Button("Export as Markdown…") { if let t { lib.export(t, title: lib.title(shown)) } }
                    if !session.promptsOnly {
                        Button("Show file in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: shown.path)])
                        }
                    }
                    Divider()
                    Button("Delete…", role: .destructive) { deleting = true }
                } label: { Image(systemName: "ellipsis.circle") }
                Button { info = true } label: { Image(systemName: "info.circle") }
                    .help("Size and location")
                    .popover(isPresented: $info, arrowEdge: .bottom) {
                        InfoView(s: shown).environmentObject(lib)
                    }
                Button { lib.resume(session) } label: { Label("Resume", systemImage: "play.fill") }
                    .disabled(session.promptsOnly || session.source != .code).help("Continue this session in Terminal")
            }
        }
        .navigationTitle(lib.title(session))
        .sheet(isPresented: $deleting) { DeleteSheet(s: session).environmentObject(lib) }
        .alert("Rename", isPresented: $renaming) {
            TextField("Title", text: $name)
            Button("Save") { lib.change(session.id) { $0.title = name.isEmpty ? nil : name } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct ItemView: View {
    let item: Item
    let url: URL
    var who = "Claude"
    @State var open: Bool
    @State private var full = false

    var body: some View {
        switch item.kind {
        case .user:
            VStack(alignment: .leading, spacing: 8) {
                header("You")
                if !item.text.isEmpty { long(item.text) }
                pictures
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        case .assistant:
            VStack(alignment: .leading, spacing: 8) { header(who); MarkdownView(text: item.text); pictures }
                .frame(maxWidth: .infinity, alignment: .leading)
        case .thinking: fold("Thinking", "brain") { long(item.text) }
        case .note: fold("Note", "text.badge.plus") { long(item.text) }
        case .tool:
            fold(item.toolName, item.failed ? "xmark.octagon" : "wrench.and.screwdriver") {
                code(item.text)
                if !item.result.isEmpty { code(item.result) }
                pictures
            }
        }
    }

    private func header(_ who: String) -> some View {
        HStack {
            Text(who).font(.caption.bold()).foregroundStyle(.secondary)
            if let d = item.date {
                Text(d.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Button { copy() } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.tertiary).help("Copy")
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
    }

    @ViewBuilder private var pictures: some View {
        ForEach(item.images, id: \.self) { PictureView(ref: $0, url: url) }
    }

    /// Very long text is cut until asked for, so scrolling stays fast.
    @ViewBuilder private func long(_ s: String, mono: Bool = false) -> some View {
        let cut = !full && s.count > 4000
        Text(cut ? String(s.prefix(4000)) + "…" : s)
            .font(mono ? .system(.callout, design: .monospaced) : .body)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        if cut { Button("Show all") { full = true }.controlSize(.small) }
    }

    private func code(_ s: String) -> some View {
        VStack(alignment: .leading) { long(s, mono: true) }
            .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private func fold<C: View>(_ t: String, _ icon: String, @ViewBuilder _ c: @escaping () -> C) -> some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) { c() }.padding(.top, 6)
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(item.failed ? .red : .secondary)
                Text(t).fontWeight(.medium)
                Text(Transcript.shorten(item.text)).foregroundStyle(.tertiary).lineLimit(1)
            }
            .font(.callout).foregroundStyle(.secondary)
            .contentShape(Rectangle()).onTapGesture { open.toggle() }
        }
    }
}

struct PictureView: View {
    let ref: ImageRef
    let url: URL
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 380, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if failed {
                Label("Image could not be read", systemImage: "photo").foregroundStyle(.secondary)
            } else { ProgressView().frame(height: 120) }
        }
        .task {
            let r = ref, u = url
            let d = await Task.detached { Transcript.imageData(r, in: u) }.value
            image = d.flatMap { NSImage(data: $0) }
            failed = image == nil
        }
    }
}

struct MarkdownView: View {
    enum Block: Equatable { case text(String), heading(String, Int), code(String), table(String) }
    let text: String

    static func blocks(_ s: String) -> [Block] {
        var out: [Block] = [], para: [String] = [], code: [String] = [], table: [String] = []
        var fence: String?
        func flush() {
            if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] }
            if !table.isEmpty { out.append(.table(table.joined(separator: "\n"))); table = [] }
        }
        for line in s.components(separatedBy: "\n") {
            let trim = line.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if trim.hasPrefix(f), trim.allSatisfy({ $0 == f.first }) {
                    out.append(.code(code.joined(separator: "\n"))); code = []; fence = nil
                } else { code.append(line) }
            } else if trim.hasPrefix("```") || trim.hasPrefix("~~~") {
                flush()
                fence = String(trim.prefix { $0 == trim.first })
            } else if trim.hasPrefix("#"), let sp = trim.firstIndex(of: " "),
                      trim[..<sp].allSatisfy({ $0 == "#" }), trim[..<sp].count <= 6 {
                flush()
                out.append(.heading(String(trim[trim.index(after: sp)...]), trim[..<sp].count))
            } else if trim.hasPrefix("|") {
                if !para.isEmpty { flush() }
                table.append(trim)
            } else if trim.isEmpty { flush() } else {
                if !table.isEmpty { flush() }
                para.append(line)
            }
        }
        if fence != nil { out.append(.code(code.joined(separator: "\n"))) }
        flush()
        return out
    }

    static func cells(_ s: String) -> [[String]] {
        s.components(separatedBy: "\n").filter { !$0.allSatisfy { "|-: ".contains($0) } }.map { row in
            var r = row.replacingOccurrences(of: "\\|", with: "\u{1}")
            if r.hasPrefix("|") { r.removeFirst() }
            if r.hasSuffix("|") { r.removeLast() }
            return r.components(separatedBy: "|").map {
                $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces)
            }
        }
    }

    private func grid(_ rows: [[String]]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { n, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, c in
                        Text(inline(c)).fontWeight(n == 0 ? .semibold : .regular)
                    }
                }
                if n == 0 { Divider() }
            }
        }
        .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownView.blocks(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .text(let s): Text(inline(s)).lineSpacing(3)
                case .heading(let s, let n): Text(inline(s)).font(n == 1 ? .title2.bold() : n == 2 ? .title3.bold() : .headline)
                case .table(let s): grid(MarkdownView.cells(s))
                case .code(let s):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(s).font(.system(.callout, design: .monospaced)).padding(10)
                    }
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .textSelection(.enabled)
    }
}
