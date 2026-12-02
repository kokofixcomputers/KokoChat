import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drawing what a plugin built

private let inlineTags: Set<String> = ["span", "a", "b", "i", "em", "strong", "code", "small", "label", "u", "s", "mark", "sub", "sup", "kbd", "button", "input", "select", "img"]

private func interactive(_ n: VNode) -> Bool {
    if n.kind == "t" { return false }
    if n.kind == "icon" { return true }
    return ["button", "input", "textarea", "select", "img"].contains(n.tag) || n.kids.contains(where: interactive)
}
private func isInline(_ n: VNode) -> Bool { n.kind != "e" || inlineTags.contains(n.tag) }

/// A tree of elements a plugin made, drawn with native controls. Clicks and typing are sent back to the plugin's own elements.
struct VNodeView: View {
    @Environment(Store.self) private var store
    let vid: String
    let node: VNode

    var body: some View {
        switch node.kind {
        case "t": Text(node.text)
        case "icon": Image(systemName: "puzzlepiece.extension").foregroundStyle(Theme.muted)
        default: element
        }
    }

    @ViewBuilder var element: some View {
        switch node.tag {
        case "button": PluginButton(vid: vid, node: node)
        case "input", "textarea": PluginInput(vid: vid, node: node)
        case "select": PluginSelect(vid: vid, node: node)
        case "br": Spacer().frame(height: 4)
        case "hr": Divider()
        case "img":
            if let u = URL(string: node.value.isEmpty ? "" : node.value) { AsyncImage(url: u) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(maxHeight: 200) } else { EmptyView() }
        default:
            if !interactive(node) { PluginText(node: node) }
            else if node.kids.allSatisfy(isInline) {
                FlowLayout(spacing: 6) { ForEach(node.kids) { VNodeView(vid: vid, node: $0) } }
            } else {
                VStack(alignment: .leading, spacing: node.cls.contains("kp-card") ? 8 : 6) { ForEach(node.kids) { VNodeView(vid: vid, node: $0) } }
                    .modifier(CardIf(on: node.cls.contains("kp-card")))
            }
        }
    }
}

private struct CardIf: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line)) } else { content }
    }
}

struct PluginText: View {
    let node: VNode
    var body: some View {
        let t = node.plain
        if node.cls.contains("kp-chip") {
            let accent = node.cls.contains("kp-accent")
            Text(t).font(.system(size: 12).monospacedDigit()).foregroundStyle(accent ? Color.accentColor : Theme.muted)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(accent ? Color.accentColor.opacity(0.14) : Theme.fg.opacity(0.06), in: Capsule())
        } else if node.cls.contains("kp-muted") { Text(t).font(.footnote).foregroundStyle(Theme.muted) }
        else if ["h1", "h2"].contains(node.tag) { Text(t).font(.title3.weight(.semibold)) }
        else if ["h3", "h4", "h5", "h6"].contains(node.tag) { Text(t).font(.headline) }
        else if node.tag == "pre" || node.tag == "code" { Text(t).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) }
        else if node.tag == "li" { Text("•  " + t) }
        else if node.tag == "b" || node.tag == "strong" { Text(t).bold() }
        else if node.tag == "i" || node.tag == "em" { Text(t).italic() }
        else if node.tag == "a" { Text(t).foregroundStyle(Color.accentColor) }
        else { Text(t) }
    }
}

struct PluginButton: View {
    @Environment(Store.self) private var store
    let vid: String
    let node: VNode

    /// text of an element that is marked as the icon, and the rest of the text
    private func split() -> (icon: String, label: String, svg: Bool) {
        var icon = "", label = "", svg = false
        for k in node.kids {
            if k.kind == "icon" { svg = true }
            else if k.cls.contains("kp-icon") { if k.kids.contains(where: { $0.kind == "icon" }) { svg = true }; icon += k.plain }
            else { label += k.plain }
        }
        return (icon, label, svg)
    }

    var body: some View {
        let s = split()
        let pill = node.cls.contains("kp-btn")
        Button { store.host.click(vid, node.eid) } label: {
            HStack(spacing: 5) {
                if !s.icon.isEmpty { Text(s.icon).font(.system(size: 14)) }
                else if s.svg || (s.label.isEmpty) { Image(systemName: "puzzlepiece.extension").font(.system(size: 14, weight: .medium)) }
                if !s.label.isEmpty { Text(s.label).font(.footnote.weight(.medium)) }
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, s.label.isEmpty ? 9 : 12).frame(height: 32)
            .overlay(Capsule().stroke(Theme.line))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(node.dis)
        .opacity(pill || true ? 1 : 1)
    }
}

struct PluginInput: View {
    @Environment(Store.self) private var store
    let vid: String
    let node: VNode
    @State private var text: String

    init(vid: String, node: VNode) { self.vid = vid; self.node = node; _text = State(initialValue: node.value) }

    var body: some View {
        if node.type == "checkbox" || node.type == "radio" {
            Toggle("", isOn: Binding(get: { node.checked }, set: { store.host.input(vid, node.eid, value: "", checked: $0) })).labelsHidden()
        } else {
            TextField(node.ph, text: $text, axis: node.tag == "textarea" ? .vertical : .horizontal)
                .lineLimit(node.tag == "textarea" ? 1...6 : 1...1)
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                .disabled(node.dis)
                .onChange(of: text) { _, t in if t != node.value { store.host.input(vid, node.eid, value: t, checked: false) } }
                .onChange(of: node.value) { _, v in if v != text { text = v } }
        }
    }
}

struct PluginSelect: View {
    @Environment(Store.self) private var store
    let vid: String
    let node: VNode
    var body: some View {
        Picker("", selection: Binding(get: { node.value }, set: { store.host.input(vid, node.eid, value: $0, checked: false) })) {
            ForEach(node.opts, id: \.self) { Text($0.l).tag($0.v) }
        }.labelsHidden().pickerStyle(.menu)
    }
}

// MARK: - Slots

/// A place in the app where plugins can add their own elements. It shows nothing when no plugin uses it.
struct PluginSlot: View {
    @Environment(Store.self) private var store
    let slot: String
    let key: String
    var wrap = true
    let data: () -> [String: Any]
    let sig: String

    var body: some View {
        let host = store.host
        let on = host.mountSlots.contains(slot)
        let trees = on ? host.slotViews(key) : []
        ZStack {
            // an always-present anchor so appear/disappear fire even when no plugin draws anything here
            Color.clear.frame(width: 0, height: 0)
                .onAppear { host.slotOpen(key, slot: slot, data: data()) }
                .onDisappear { host.slotClose(key) }
            if !trees.isEmpty {
                if wrap { FlowLayout(spacing: 6) { content(trees) } }
                else { HStack(spacing: 6) { content(trees) } }
            }
        }
        .onChange(of: sig) { _, _ in host.slotData(key, data: data()) }
    }

    @ViewBuilder private func content(_ trees: [VView]) -> some View {
        ForEach(trees) { v in ForEach(v.tree) { VNodeView(vid: v.vid, node: $0) } }
    }
}

// MARK: - Windows plugins open

struct PluginModalSheet: View {
    @Environment(Store.self) private var store
    let m: PModal
    var body: some View {
        let tree = store.host.views[m.vid]?.tree ?? []
        VStack(alignment: .leading, spacing: 14) {
            if !m.title.isEmpty { Text(m.title).font(.title3.weight(.semibold)) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) { ForEach(tree) { VNodeView(vid: m.vid, node: $0) } }
                    .font(.body).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                ForEach(Array(m.actions.enumerated()), id: \.offset) { i, a in
                    Button(role: a.danger ? .destructive : nil) { store.host.modalResult(m.id, i) } label: {
                        Text(a.label).font(.body.weight(.medium)).padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent).tint(a.primary ? (a.danger ? .red : Color.accentColor) : Theme.fg.opacity(0.12))
                    .foregroundStyle(a.primary ? Color.white : (a.danger ? Color.red : Theme.fg))
                }
            }
        }
        .padding(20)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct PluginPanelSheet: View {
    @Environment(Store.self) private var store
    let session: PanelSession
    var body: some View {
        let tree = store.host.views[session.vid]?.tree ?? []
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) { ForEach(tree) { VNodeView(vid: session.vid, node: $0) } }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.bg)
            .navigationTitle(session.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { store.host.closePanel() } } }
        }
    }
}

// MARK: - Settings

struct PluginsView: View {
    @Environment(Store.self) private var store
    @State private var adding = false
    @State private var note: String?

    var body: some View {
        List {
            Section(footer: Text("Plugins are small JavaScript programs, the same ones the Koko website runs. They can add buttons and counters, show windows, give the AI new tools and more. A plugin runs inside Koko with full access to your chats, so only install code you trust.")) {
                ForEach(store.plugins) { p in
                    NavigationLink { PluginDetailView(id: p.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(Color.accentColor).frame(width: 30, height: 30).background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(p.name).font(.body.weight(.medium))
                                    Text("v\(p.version)").font(.caption).foregroundStyle(Theme.faint)
                                    if store.host.running.contains(p.id) { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                                    if store.host.errors[p.id] != nil { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                                }
                                if let d = p.description { Text(d).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                            }
                        }
                    }
                }
                if store.plugins.isEmpty { Text("No plugins yet. Try the word counter example.").foregroundStyle(.secondary) }
            }
            Section {
                Button { adding = true } label: { Label("Add plugin", systemImage: "plus") }
                if !store.plugins.contains(where: { $0.id == "word-counter" }) {
                    Button { Task { await installExample() } } label: { Label("Install the word counter example", systemImage: "sparkles") }
                }
            }
            Section("Writing a plugin") {
                NavigationLink { PluginDocsView() } label: { Label("API reference", systemImage: "book") }
            }
        }
        .navigationTitle("Plugins")
        .sheet(isPresented: $adding) { NavigationStack { PluginInstallView(initialSource: nil, initialUrl: nil) } }
    }

    func installExample() async {
        do {
            let meta = try await store.host.parse(EXAMPLE_PLUGIN)
            store.installPlugin(makeRecord(meta, source: EXAMPLE_PLUGIN, prev: nil, url: nil, hash: sha256Hex(EXAMPLE_PLUGIN)))
            store.note("Word Counter installed")
        } catch { store.note(error.localizedDescription) }
    }
}

func makeRecord(_ m: PluginMeta, source: String, prev: PluginRecord?, url: String?, hash: String) -> PluginRecord {
    PluginRecord(id: m.id, name: m.name, version: m.version, description: m.description, author: m.author, source: source,
                 enabled: prev?.enabled ?? true, toolsOff: prev?.toolsOff ?? [], values: prev?.values ?? [:], settings: m.settings, tools: m.tools,
                 installedAt: prev?.installedAt ?? nowTs(), permissions: m.permissions, sourceUrl: url ?? prev?.sourceUrl, hash: hash)
}

func fetchPluginSource(_ s: String) async throws -> String {
    guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), let host = u.host else { throw PluginError("That is not a valid web address.") }
    if u.scheme != "https" && !(u.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) { throw PluginError("Only https addresses can be used (or http for localhost).") }
    var req = URLRequest(url: u); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = 20
    let (d, r) = try await URLSession.shared.data(for: req)
    if let h = r as? HTTPURLResponse, h.statusCode >= 400 { throw PluginError("The server answered \(h.statusCode).") }
    guard d.count < 400_000, let t = String(data: d, encoding: .utf8) else { throw PluginError("That file is too large or is not text.") }
    return t
}

/// Add a plugin from a web address, a file or pasted code, and review what it asks for before it is installed.
struct PluginInstallView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var initialSource: String?
    var initialUrl: String?
    @State private var url = ""
    @State private var code = ""
    @State private var busy = false
    @State private var err = ""
    @State private var showFiles = false
    struct Review { var source: String; var url: String?; var hash: String; var meta: PluginMeta; var scan: [PluginFinding]; var prev: PluginRecord? }
    @State private var review: Review?
    @State private var trust = false

    var body: some View {
        Form {
            if let r = review { reviewSection(r) } else { inputSection }
        }
        .navigationTitle(review == nil ? "Add plugin" : "Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.javaScript, .plainText, .item]) { r in
            if case .success(let u) = r {
                let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
                if let t = try? String(contentsOf: u, encoding: .utf8) { code = t; err = "" } else { err = "That file could not be read." }
            }
        }
        .task { if let s = initialSource { await startReview(s, initialUrl) } }
    }

    @ViewBuilder var inputSection: some View {
        Section("From a web address") {
            TextField("https://raw.githubusercontent.com/you/plugin/main/plugin.js", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button { Task { busy = true; err = ""; do { await startReview(try await fetchPluginSource(url), url.trimmingCharacters(in: .whitespaces)) } catch { err = error.localizedDescription }; busy = false } } label: {
                HStack { Text("Download and review"); if busy { Spacer(); ProgressView() } }
            }.disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || busy)
        }
        Section(header: Text("Or paste the code"), footer: Text("The code is the body of a function that ends with return { id, name, activate(api) { … } }.")) {
            Button { showFiles = true } label: { Label("Open a .js file", systemImage: "doc") }
            TextEditor(text: $code).font(.system(size: 13, design: .monospaced)).frame(minHeight: 180).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Review") { Task { await startReview(code, nil) } }.disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if !err.isEmpty { Section { Text(err).font(.footnote).foregroundStyle(.red) } }
    }

    @ViewBuilder func reviewSection(_ r: Review) -> some View {
        let declared = Set(r.meta.permissions)
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(r.prev == nil ? "Install" : "Update") “\(r.meta.name)”").font(.headline)
                Text("v\(r.meta.version)\(r.meta.author.map { " · \($0)" } ?? "")").font(.caption).foregroundStyle(.secondary)
                if let d = r.meta.description { Text(d).font(.subheadline).foregroundStyle(Theme.muted) }
                Text("\(r.url.map { "From \($0)" } ?? "Pasted code") · SHA-256 \(r.hash.prefix(16))…").font(.caption2).foregroundStyle(Theme.faint)
                if let p = r.prev { Text("Replaces v\(p.version)\(p.hash == r.hash ? " (the code is identical)" : "")").font(.caption2).foregroundStyle(Theme.faint) }
            }
        }
        Section("What it says it needs") {
            if declared.isEmpty { Text("Nothing special.").foregroundStyle(.secondary) }
            ForEach(Array(declared).sorted(), id: \.self) { Label(permissionText($0), systemImage: "checkmark.circle").font(.subheadline) }
        }
        if !r.scan.isEmpty {
            Section("What the code does") {
                ForEach(r.scan) { f in
                    let bad = f.perm != nil && !declared.contains(f.perm!)
                    Label(f.text + (bad ? " (not listed above)" : ""), systemImage: bad ? "exclamationmark.triangle.fill" : "info.circle").font(.subheadline).foregroundStyle(bad ? Color.orange : Theme.muted)
                }
            }
        }
        if !r.meta.tools.isEmpty { Section("Gives the AI these tools") { Text(r.meta.tools.map(\.name).joined(separator: ", ")).font(.system(size: 13, design: .monospaced)) } }
        Section(footer: Text("Plugins run inside Koko with full access, so this list is only a guide from the plugin's own description and a quick scan of its code.")) {
            Toggle("I have looked at this and I trust it", isOn: $trust)
            Button(r.prev == nil ? "Install" : "Update") {
                store.installPlugin(makeRecord(r.meta, source: r.source, prev: r.prev, url: r.url, hash: r.hash))
                store.note("\(r.meta.name) \(r.prev == nil ? "installed" : "updated")")
                dismiss()
            }.disabled(!trust)
            Button("Back") { review = nil; trust = false }
        }
    }

    func startReview(_ source: String, _ u: String?) async {
        do {
            let meta = try await store.host.parse(source)
            review = Review(source: source, url: u, hash: sha256Hex(source), meta: meta, scan: scanPlugin(source), prev: store.plugins.first { $0.id == meta.id })
            err = ""; trust = false
        } catch { err = error.localizedDescription }
    }
}

struct PluginDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var confirmRemove = false
    @State private var showUpdate = false
    @State private var updateSource: String?

    var rec: PluginRecord? { store.plugins.first { $0.id == id } }

    var body: some View {
        if let rec {
            let host = store.host
            Form {
                Section {
                    Toggle(isOn: Binding(get: { rec.enabled }, set: { v in store.patchPlugin(id) { $0.enabled = v } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.name).font(.headline)
                            Text("v\(rec.version)\(rec.author.map { " · \($0)" } ?? "")").font(.caption).foregroundStyle(.secondary)
                            if let d = rec.description { Text(d).font(.caption).foregroundStyle(Theme.muted) }
                        }
                    }
                    if let e = host.errors[id] { Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red) }
                    if let p = rec.permissions, !p.isEmpty { LabeledContent("Access", value: p.joined(separator: ", ")) }
                }
                if !rec.settings.isEmpty {
                    Section("Settings") { ForEach(rec.settings, id: \.key) { SettingRow(pid: id, def: $0) } }
                }
                Section(header: Text("Tools for the AI"), footer: rec.tools.isEmpty ? nil : Text(rec.enabled ? "" : "Turn the plugin on for the AI to be able to use its tools.")) {
                    let live = host.liveTools[id]?.map { PluginToolInfo(name: $0.name, description: $0.description) } ?? rec.tools
                    if live.isEmpty { Text("This plugin does not add any tools.").foregroundStyle(.secondary) }
                    ForEach(live, id: \.name) { t in
                        Toggle(isOn: Binding(get: { !rec.toolsOff.contains(t.name) }, set: { on in store.patchPlugin(id) { $0.toolsOff = on ? $0.toolsOff.filter { $0 != t.name } : $0.toolsOff + [t.name] } })) {
                            VStack(alignment: .leading, spacing: 1) { Text(t.name).font(.system(size: 14, design: .monospaced)); Text(t.description).font(.caption).foregroundStyle(Theme.muted) }
                        }
                    }
                }
                let mine = host.panels.filter { $0.pid == id }
                if !mine.isEmpty {
                    Section("Panels") { ForEach(mine) { p in Button { host.openPanel(p.pid, p.id) } label: { Label(p.title, systemImage: "rectangle.bottomthird.inset.filled") } } }
                }
                Section {
                    if let u = rec.sourceUrl { Button { Task { await checkUpdate(rec, u) } } label: { Label("Check for update", systemImage: "arrow.triangle.2.circlepath") } }
                    NavigationLink { PluginCodeView(id: id) } label: { Label("Edit code", systemImage: "chevron.left.forwardslash.chevron.right") }
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove", systemImage: "trash") }
                }
            }
            .navigationTitle(rec.name).navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Remove “\(rec.name)” and its settings?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { store.removePlugin(id); dismiss() }
            }
            .sheet(isPresented: $showUpdate) { NavigationStack { PluginInstallView(initialSource: updateSource, initialUrl: rec.sourceUrl) } }
        }
    }

    func checkUpdate(_ r: PluginRecord, _ u: String) async {
        do {
            let src = try await fetchPluginSource(u)
            if sha256Hex(src) == r.hash { store.note("\(r.name) is up to date"); return }
            updateSource = src; showUpdate = true
        } catch { store.note("Could not check for an update: \(error.localizedDescription)") }
    }
}

struct SettingRow: View {
    @Environment(Store.self) private var store
    let pid: String
    let def: PluginSetting

    var current: JSON { store.plugins.first { $0.id == pid }?.value(def) ?? .null }
    func set(_ v: JSON) { store.patchPlugin(pid) { $0.values[def.key] = v } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch def.type {
            case "boolean":
                Toggle(def.label, isOn: Binding(get: { current.bool }, set: { set(.bool($0)) }))
            case "number":
                HStack { Text(def.label); Spacer(); TextField(def.placeholder ?? "", text: Binding(get: { current.isNull ? "" : current.string }, set: { set(Double($0).map { .num($0) } ?? .null) })).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 120) }
            case "select":
                Picker(def.label, selection: Binding(get: { current.string }, set: { set(.str($0)) })) { ForEach(def.options ?? [], id: \.value) { Text($0.label).tag($0.value) } }
            case "textarea":
                Text(def.label)
                TextEditor(text: Binding(get: { current.string }, set: { set(.str($0)) })).frame(minHeight: 80).padding(4).background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10))
            default:
                HStack { Text(def.label); Spacer(); TextField(def.placeholder ?? "", text: Binding(get: { current.string }, set: { set(.str($0)) })).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().frame(maxWidth: 200) }
            }
            if let d = def.description { Text(d).font(.caption).foregroundStyle(Theme.muted) }
        }
    }
}

struct PluginCodeView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var code = ""
    @State private var err = ""

    var body: some View {
        VStack(spacing: 8) {
            TextEditor(text: $code).font(.system(size: 12.5, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(8)
            if !err.isEmpty { Text(err).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
        }
        .navigationTitle("Code").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Save and reload") { Task { await save() } } } }
        .onAppear { code = store.plugins.first { $0.id == id }?.source ?? "" }
    }

    func save() async {
        guard let prev = store.plugins.first(where: { $0.id == id }) else { return }
        do {
            let meta = try await store.host.parse(code)
            if meta.id != id { throw PluginError("The id changed from “\(id)” to “\(meta.id)”. Install it as a new plugin instead.") }
            store.installPlugin(makeRecord(meta, source: code, prev: prev, url: nil, hash: sha256Hex(code)))
            store.note("Plugin updated"); dismiss()
        } catch { err = error.localizedDescription }
    }
}

struct PluginDocsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("A plugin is JavaScript: the body of a function that ends with return { … }. It is the same format and the same api the Koko website uses, so plugins written for the website work here. Everything a plugin does should happen inside activate(api). Parts of the api that only make sense in a browser tab (restyling the page with css) are accepted and do nothing here; side-panel tabs open as sheets.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                Text(PLUGIN_DOCS).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12))
            }.padding()
        }
        .navigationTitle("API reference").navigationBarTitleDisplayMode(.inline)
    }
}

let PLUGIN_DOCS = #"""
return {
  id: 'my-plugin', name: 'My plugin', version: '1.0.0',
  permissions: ['ai'],                // ai · chat · network · storage · notifications
  settings: [{ key: 'greeting', label: 'Greeting', type: 'string', default: 'Hi' }],   // boolean | string | number | select | textarea
  tools: [{ name: 'roll_dice', description: 'Roll a die', parameters: { type: 'object', properties: {} },
            run: (args, ctx) => String(1 + Math.floor(Math.random() * 6)) }],
  async activate(api) {
    api.ui.toast('Hello ' + api.settings.get('greeting'), 'success') // 'info' | 'success' | 'error'
    api.ui.modal({ title: 'Hi', body: 'Text, an element, or (el) => {…}', actions: [{ label: 'OK', primary: true }] })
    await api.ui.confirm('Sure?')   // true / false      await api.ui.prompt('Name?')   // string / null
    api.ui.addButton({ title: 'Say hi', icon: '👋', onClick: () => api.chat.setInput('Hello!') })
    api.ui.mount('message.footer', (el, ctx) => {     // composer.toolbar · composer.status · message.footer
      el.append(api.ui.h('span', { class: 'kp-chip' }, 'hi'))   // message.below · topbar · sidebar.footer
      return ctx.onUpdate((data) => {})               // data: the draft {text}, or {message, chatId}, as it changes
    })
    api.on('message:done', ({ chatId, message }) => {})   // message:sent · message:done · chat:opened
    api.hooks.beforeSend((text) => text.trim())      // return new text, or null to cancel
    await api.ai.ask('Summarise this…')              // needs permissions: ['ai']; uses your default model
    api.ui.registerPanel({ id: 'p', title: 'My panel', render: (el) => { el.textContent = 'hi' } })
    api.tools.register({ name: '…', description: '…', run: () => '…' })
    api.storage.get('key') / .set('key', value)      // saved on this device
    api.chat.current()  api.chat.send('text')  api.ai.models()  api.app.theme()  api.log(...)
  },
}

Styling classes understood when drawing your elements:
  kp-btn (button)  kp-chip / kp-chip kp-accent (pill)  kp-muted (grey text)  kp-card (card)  kp-input (text field)
"""#
