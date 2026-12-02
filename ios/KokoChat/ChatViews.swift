import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - App

@main
struct KokoChatApp: App {
    @State private var store = Store()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(accentColor(store.settings))
                .preferredColorScheme(store.settings.theme == "light" ? .light : store.settings.theme == "dark" ? .dark : nil)
                .onChange(of: phase) { _, p in if p != .active { store.flush() } }
        }
    }
}

func accentColor(_ s: Settings) -> Color { color(hex: ACCENTS.first { $0.0 == s.accent }?.1 ?? "10a37f") }
func bodyFont(_ s: Settings, _ size: CGFloat) -> Font {
    let d: Font.Design = s.fontDesign == "serif" ? .serif : s.fontDesign == "mono" ? .monospaced : s.fontDesign == "rounded" ? .rounded : .default
    return .system(size: size * s.fontScale, design: d)
}

// MARK: - Root

struct RootView: View {
    @Environment(Store.self) private var store
    @State private var showSettings = false
    @State private var search = ""
    @State private var visibility = NavigationSplitViewVisibility.automatic
    @State private var column = NavigationSplitViewColumn.detail

    var body: some View {
        @Bindable var store = store
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            SidebarView(search: $search, showSettings: $showSettings, column: $column)
        } detail: {
            NavigationStack {
                if let id = store.activeChatId, store.chat(id) != nil { ChatView(chatId: id).id(id) }
                else { WelcomeView(showSettings: $showSettings) }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .overlay(alignment: .top) {
            if let t = store.toast {
                Text(t).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 9).background(.regularMaterial, in: Capsule()).shadow(radius: 4).padding(.top, 8).transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: store.toast)
    }
}

struct WelcomeView: View {
    @Environment(Store.self) private var store
    @Binding var showSettings: Bool
    @State private var showModels = false
    var modelLabel: String {
        let p = store.effectiveProvider(for: nil)
        return store.effectiveModel(for: nil, provider: p) ?? "Choose a model"
    }
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "sparkles").font(.system(size: 44)).foregroundStyle(.tint)
                Text("How can I help?").font(.title.weight(.semibold))
                if store.providers.isEmpty {
                    Text("Add an AI provider to begin. Your keys stay on this device, in the Keychain.").multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 32)
                    Button { showSettings = true } label: { Label("Add a provider", systemImage: "key.fill").frame(maxWidth: 260) }.buttonStyle(.borderedProminent).controlSize(.large)
                } else {
                    Button { showModels = true } label: { HStack(spacing: 6) { if let m = store.effectiveModel(for: nil, provider: store.effectiveProvider(for: nil)) { ModelIconView(model: m, provider: store.effectiveProvider(for: nil), size: 20) }; Text(modelLabel).font(.footnote); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }.foregroundStyle(.secondary) }.buttonStyle(.plain)
                    FlowChips(items: store.prompts.prefix(8).map { $0 }) { p in NotificationCenter.default.post(name: .kokoInsert, object: "/\(p.slash) ") }
                }
            }
            Spacer()
            ComposerView(chatId: nil)
        }
        .navigationTitle("Koko Chat").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showModels) { ModelPickerView(chatId: nil) }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(Store.self) private var store
    @Binding var search: String
    @Binding var showSettings: Bool
    @Binding var column: NavigationSplitViewColumn
    @State private var renaming: Chat?
    @State private var renameText = ""
    @State private var showProjects = false

    private func snippet(_ c: Chat) -> String? {
        guard !search.isEmpty else { return nil }
        let q = search.lowercased()
        for m in c.messages {
            let t = m.role == "user" ? (m.text ?? "") : m.plainText
            if let r = t.lowercased().range(of: q) {
                let start = t.index(r.lowerBound, offsetBy: -40, limitedBy: t.startIndex) ?? t.startIndex
                return String(t[start...].prefix(100)).replacingOccurrences(of: "\n", with: " ")
            }
        }
        return nil
    }

    private var filtered: [Chat] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = store.chats
        if q.isEmpty { return visible }
        return visible.filter { c in c.title.lowercased().contains(q) || c.messages.contains { ($0.text ?? "").lowercased().contains(q) || $0.plainText.lowercased().contains(q) } }
    }

    private func groups(_ chats: [Chat]) -> [(String, [Chat])] {
        let cal = Calendar.current
        var buckets: [String: [Chat]] = [:]
        for c in chats {
            let d = Date(timeIntervalSince1970: c.updatedAt)
            let key = cal.isDateInToday(d) ? "Today" : cal.isDateInYesterday(d) ? "Yesterday" : (cal.dateComponents([.day], from: d, to: Date()).day ?? 99) < 7 ? "Previous 7 days" : (cal.dateComponents([.day], from: d, to: Date()).day ?? 99) < 30 ? "Previous 30 days" : "Older"
            buckets[key, default: []].append(c)
        }
        return ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"].compactMap { k in buckets[k].map { (k, $0) } }
    }

    var body: some View {
        @Bindable var store = store
        List(selection: $store.activeChatId) {
            let chats = filtered
            let pinned = chats.filter(\.pinned)
            if search.isEmpty && !store.projects.isEmpty {
                Section("Projects") {
                    ForEach(store.projects) { p in
                        DisclosureGroup {
                            ForEach(chats.filter { $0.projectId == p.id }) { c in row(c) }
                            Button { store.newChat(projectId: p.id); column = .detail } label: { Label("New chat in \(p.name)", systemImage: "plus") }.font(.subheadline)
                        } label: { Label(p.name, systemImage: "folder") }
                    }
                }
            }
            if !pinned.isEmpty { Section("Pinned") { ForEach(pinned) { row($0) } } }
            ForEach(groups(chats.filter { !$0.pinned && (search.isEmpty ? $0.projectId == nil : true) }), id: \.0) { g in
                Section(g.0) { ForEach(g.1) { row($0) } }
            }
            if chats.isEmpty { Text(search.isEmpty ? "No chats yet" : "No matches").foregroundStyle(.secondary) }
        }
        .searchable(text: $search, prompt: "Search chats")
        .navigationTitle("Koko Chat")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button { showSettings = true } label: { Image(systemName: "gearshape") } }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showProjects = true } label: { Image(systemName: "folder.badge.plus") }
                Button { store.goHome(); column = .detail } label: { Image(systemName: "square.and.pencil") }
            }
        }
        .sheet(isPresented: $showProjects) { ProjectsView() }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Save") { if let r = renaming { store.renameChat(r.id, renameText) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder func row(_ c: Chat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if c.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tint) }
                Text(c.title).lineLimit(1)
                if store.running.contains(c.id) { ProgressView().controlSize(.mini) }
            }
            if let s = snippet(c) { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
        .tag(c.id)
        .swipeActions(edge: .trailing) { Button(role: .destructive) { store.deleteChat(c.id) } label: { Label("Delete", systemImage: "trash") } }
        .swipeActions(edge: .leading) { Button { store.togglePin(c.id) } label: { Label(c.pinned ? "Unpin" : "Pin", systemImage: "pin") }.tint(.orange) }
        .contextMenu {
            Button { store.togglePin(c.id) } label: { Label(c.pinned ? "Unpin" : "Pin", systemImage: "pin") }
            Button { renameText = c.title; renaming = c } label: { Label("Rename", systemImage: "pencil") }
            ShareLink(item: store.exportMarkdown(c)) { Label("Export", systemImage: "square.and.arrow.up") }
            if !store.projects.isEmpty {
                Menu("Move to project") {
                    Button("None") { if let i = store.chatIndex(c.id) { store.chats[i].projectId = nil; store.touch(c.id) } }
                    ForEach(store.projects) { p in Button(p.name) { if let i = store.chatIndex(c.id) { store.chats[i].projectId = p.id; store.touch(c.id) } } }
                }
            }
            Button(role: .destructive) { store.deleteChat(c.id) } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

// MARK: - Chat

struct ChatView: View {
    @Environment(Store.self) private var store
    let chatId: String
    @State private var showModels = false
    @State private var showInstructions = false
    @State private var artifact: Artifact?
    @State private var editing: Message?

    var chat: Chat? { store.chat(chatId) }

    var body: some View {
        VStack(spacing: 0) {
            if let chat {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if chat.messages.isEmpty { EmptyChat(chatId: chatId) }
                            ForEach(chat.messages) { m in
                                MessageView(chatId: chatId, message: m, isLast: m.id == chat.messages.last?.id, openArtifact: { artifact = $0 }, edit: { editing = $0 })
                                    .id(m.id)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: chat.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                ComposerView(chatId: chatId)
            }
        }
        .navigationTitle(chat?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showModels = true } label: {
                    VStack(spacing: 0) {
                        Text(chat?.title ?? "").font(.headline).lineLimit(1)
                        HStack(spacing: 3) { Text(modelLabel).font(.caption2); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }.foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showModels = true } label: { Label("Change model", systemImage: "cpu") }
                    Button { showInstructions = true } label: { Label("Chat instructions", systemImage: "text.badge.star") }
                    if let chat { ShareLink(item: store.exportMarkdown(chat)) { Label("Export as Markdown", systemImage: "square.and.arrow.up") } }
                    Button { store.goHome() } label: { Label("New chat", systemImage: "square.and.pencil") }
                    Button(role: .destructive) { store.deleteChat(chatId) } label: { Label("Delete chat", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showModels) { ModelPickerView(chatId: chatId) }
        .sheet(isPresented: $showInstructions) { ChatInstructionsView(chatId: chatId) }
        .sheet(item: $artifact) { ArtifactSheet(artifact: $0) }
        .sheet(item: $editing) { m in EditMessageView(chatId: chatId, message: m) }
    }

    var modelLabel: String {
        let p = store.effectiveProvider(for: chat)
        return store.effectiveModel(for: chat, provider: p) ?? "Choose a model"
    }
}

struct EmptyChat: View {
    @Environment(Store.self) private var store
    let chatId: String
    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 60)
            Image(systemName: "sparkles").font(.system(size: 40)).foregroundStyle(.tint)
            Text("How can I help?").font(.title2.weight(.semibold))
            if store.providers.isEmpty { Text("Add a provider in Settings to start chatting.").foregroundStyle(.secondary) }
            FlowChips(items: store.prompts.prefix(8).map { $0 }) { p in
                NotificationCenter.default.post(name: .kokoInsert, object: "/\(p.slash) ")
            }
        }.frame(maxWidth: .infinity)
    }
}

extension Notification.Name { static let kokoInsert = Notification.Name("koko.insert") }

struct FlowChips: View {
    let items: [Prompt]
    let tap: (Prompt) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack { ForEach(items) { p in
                Button { tap(p) } label: { Text("/\(p.slash)").font(.subheadline).padding(.horizontal, 12).padding(.vertical, 7).background(Color.secondary.opacity(0.14), in: Capsule()) }.buttonStyle(.plain)
            } }.padding(.horizontal, 4)
        }
    }
}

// MARK: - Message

struct MessageView: View {
    @Environment(Store.self) private var store
    let chatId: String
    let message: Message
    let isLast: Bool
    let openArtifact: (Artifact) -> Void
    let edit: (Message) -> Void
    @State private var speaking = false

    var body: some View {
        if message.role == "user" { userBubble } else { assistant }
    }

    var userBubble: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(message.attachments) { a in
                if a.isImage, let d = a.imageData, let img = UIImage(data: d) {
                    Image(uiImage: img).resizable().scaledToFill().frame(width: 160, height: 160).clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Label(a.name, systemImage: "doc.text").font(.footnote).padding(8).background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if let t = message.text, !t.isEmpty {
                Text(t).font(bodyFont(store.settings, 16)).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 40)
        .contextMenu {
            Button { UIPasteboard.general.string = message.text } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button { edit(message) } label: { Label("Edit and resend", systemImage: "pencil") }.disabled(store.running.contains(chatId))
            Button { store.fork(chatId: chatId, upTo: message.id) } label: { Label("Fork from here", systemImage: "arrow.triangle.branch") }
            Button(role: .destructive) { store.deleteMessage(chatId: chatId, messageId: message.id) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    var assistant: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(message.blocks) { b in
                switch b.type {
                case "reasoning": ReasoningView(block: b, streaming: message.status == "streaming")
                case "tool": ToolRow(block: b, artifact: message.artifacts.first { $0.id == b.artifactId }, open: openArtifact)
                default: MarkdownView(text: b.text, size: 16 * store.settings.fontScale).font(bodyFont(store.settings, 16))
                }
            }
            if message.status == "streaming" && (message.blocks.isEmpty || message.blocks.last?.type == "tool" && message.blocks.last?.status == "done") {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Thinking…").font(.footnote).foregroundStyle(.secondary) }
            }
            ForEach(message.artifacts.filter { a in !message.blocks.contains { $0.artifactId == a.id } }) { a in ArtifactCard(artifact: a, open: openArtifact) }
            if !message.sources.isEmpty { SourcesRow(sources: message.sources) }
            if let e = message.error {
                VStack(alignment: .leading, spacing: 6) {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                    if isLast { Button { store.regenerate(chatId: chatId) } label: { Label("Retry", systemImage: "arrow.clockwise") }.buttonStyle(.bordered).controlSize(.small) }
                }
                .padding(10).background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
            if message.status == "stopped" { Text("Stopped").font(.caption).foregroundStyle(.secondary) }
            if message.status != "streaming" { footer }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button { UIPasteboard.general.string = message.plainText } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button { store.fork(chatId: chatId, upTo: message.id) } label: { Label("Fork from here", systemImage: "arrow.triangle.branch") }
            Button(role: .destructive) { store.deleteMessage(chatId: chatId, messageId: message.id) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 16) {
                Button { UIPasteboard.general.string = message.plainText; store.note("Copied") } label: { Image(systemName: "doc.on.doc") }
                Button {
                    Speaker.shared.onChange = { _ in }
                    Speaker.shared.toggle(id: message.id, text: message.plainText, rate: store.settings.ttsRate)
                    speaking.toggle()
                } label: { Image(systemName: speaking ? "speaker.wave.2.fill" : "speaker.wave.2") }
                if isLast { Button { store.regenerate(chatId: chatId) } label: { Image(systemName: "arrow.clockwise") }.disabled(store.running.contains(chatId)) }
                ShareLink(item: message.plainText) { Image(systemName: "square.and.arrow.up") }
            }
            .font(.subheadline).foregroundStyle(.secondary).buttonStyle(.plain)
            if store.settings.replyStats, let stats = statsLine { Text(stats).font(.caption2).foregroundStyle(.tertiary) }
        }
    }

    var statsLine: String? {
        var parts: [String] = []
        if let m = message.model { parts.append(m) }
        if let t = message.durationMs { parts.append(String(format: "%.1fs", t / 1000)) }
        if let tt = message.ttft { parts.append(String(format: "%.0f ms to first token", tt)) }
        if let i = message.tokensIn, let o = message.tokensOut {
            parts.append("\(i) in · \(o) out")
            if let d = message.durationMs, d > 0, o > 0 { parts.append(String(format: "%.0f tok/s", Double(o) / ((d - (message.ttft ?? 0)) / 1000).clamped(0.2))) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension Double { func clamped(_ lo: Double) -> Double { Swift.max(lo, self) } }

struct ReasoningView: View {
    let block: Block
    let streaming: Bool
    @State private var open = false
    var title: String {
        if block.endedAt == nil && streaming { return "Thinking…" }
        let s = (block.endedAt ?? nowTs()) - block.startedAt
        return String(format: "Thought for %.0fs", max(1, s))
    }
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(block.text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(.top, 4)
        } label: {
            HStack(spacing: 6) { if block.endedAt == nil && streaming { ProgressView().controlSize(.mini) } else { Image(systemName: "brain") }; Text(title) }.font(.footnote).foregroundStyle(.secondary)
        }
        .padding(10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ToolRow: View {
    let block: Block
    let artifact: Artifact?
    let open: (Artifact) -> Void
    var args: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(block.args.utf8))) as? [String: Any] ?? [:] }
    var label: String {
        let a = args
        switch block.name {
        case "web_search": return "Searching: \(a["query"] as? String ?? "")"
        case "read_url": return "Reading \(URL(string: a["url"] as? String ?? "")?.host ?? "page")"
        case "create_artifact": return "Created: \(a["title"] as? String ?? "artifact")"
        case "generate_image": return "Generated an image"
        case "memory_save": return "Saved to memory: \(a["text"] as? String ?? "")"
        case "memory_forget": return "Removed a memory"
        case "memory_search": return "Searched memory"
        default: return block.name
        }
    }
    var icon: String {
        switch block.name {
        case "web_search": return "magnifyingglass"
        case "read_url": return "doc.text.magnifyingglass"
        case "create_artifact": return "rectangle.on.rectangle"
        case "generate_image": return "photo"
        default: return "brain.head.profile"
        }
    }
    var body: some View {
        Button {
            if let artifact { open(artifact) }
        } label: {
            HStack(spacing: 8) {
                if block.status == "running" { ProgressView().controlSize(.small) }
                else { Image(systemName: block.status == "error" ? "exclamationmark.circle" : icon).foregroundStyle(block.status == "error" ? .red : .secondary) }
                Text(label).font(.footnote).lineLimit(2).multilineTextAlignment(.leading)
                if artifact != nil { Spacer(); Image(systemName: "chevron.right").font(.caption2) }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).disabled(artifact == nil)
    }
}

struct ArtifactCard: View {
    let artifact: Artifact
    let open: (Artifact) -> Void
    var body: some View {
        Button { open(artifact) } label: {
            VStack(alignment: .leading, spacing: 6) {
                if artifact.kind == "image", let d = Data(base64Encoded: artifact.content), let img = UIImage(data: d) {
                    Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Label(artifact.title, systemImage: "rectangle.on.rectangle").font(.subheadline.weight(.medium))
                    Text(artifact.kind.capitalized).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(artifact.kind == "image" ? 0 : 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }
}

struct SourcesRow: View {
    let sources: [Source]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sources) { s in
                    if let u = URL(string: s.url) {
                        Link(destination: u) {
                            HStack(spacing: 5) {
                                Text("\(s.n)").font(.caption2.weight(.bold)).frame(width: 18, height: 18).background(Color.accentColor.opacity(0.2), in: Circle())
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(s.title).font(.caption).lineLimit(1)
                                    Text(s.domain).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth: 150, alignment: .leading)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - Composer

struct ComposerView: View {
    @Environment(Store.self) private var store
    let chatId: String?
    @State private var text = ""
    @State private var attachments: [Attachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var dictation = Dictation()
    @FocusState private var focused: Bool

    var running: Bool { chatId.map { store.running.contains($0) } ?? false }
    var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }

    var suggestions: [Prompt] {
        guard text.hasPrefix("/"), !text.contains(" ") else { return [] }
        let q = text.dropFirst().lowercased()
        return store.prompts.filter { q.isEmpty || $0.slash.hasPrefix(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(suggestions) { p in
                        Button { text = "/\(p.slash) " } label: { VStack(alignment: .leading, spacing: 0) { Text(p.name).font(.footnote.weight(.medium)); Text("/\(p.slash)").font(.caption2).foregroundStyle(.secondary) }.padding(.horizontal, 12).padding(.vertical, 6).background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(.plain)
                    } }.padding(.horizontal, 12).padding(.top, 8)
                }
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(attachments) { a in
                        ZStack(alignment: .topTrailing) {
                            if a.isImage, let d = a.imageData, let img = UIImage(data: d) { Image(uiImage: img).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 10)) }
                            else { VStack { Image(systemName: "doc.text"); Text(a.name).font(.caption2).lineLimit(1) }.frame(width: 80, height: 64).background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10)) }
                            Button { attachments.removeAll { $0.id == a.id } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.7)) }.offset(x: 5, y: -5)
                        }
                    } }.padding(.horizontal, 12).padding(.top, 8)
                }
            }
            VStack(spacing: 6) {
                TextField("Message", text: $text, axis: .vertical).lineLimit(1...8).focused($focused)
                    .padding(.horizontal, 14).padding(.top, 12)
                HStack(spacing: 6) {
                    Menu {
                        Button { showPhotos = true } label: { Label("Photo library", systemImage: "photo.on.rectangle") }
                        if UIImagePickerController.isSourceTypeAvailable(.camera) { Button { showCamera = true } label: { Label("Take photo", systemImage: "camera") } }
                        Button { showFiles = true } label: { Label("Files (text, code, PDF)", systemImage: "doc") }
                    } label: { chip("plus", nil, false) }
                    Button { store.settings.searchEnabled.toggle(); store.saveSettings() } label: { chip("globe", "Search", store.settings.searchEnabled) }.buttonStyle(.plain)
                    Menu {
                        Picker("Reasoning effort", selection: Binding(get: { store.settings.effort }, set: { store.settings.effort = $0; store.saveSettings() })) {
                            ForEach(Effort.allCases) { Text($0.label).tag($0) }
                        }
                    } label: { chip("brain", store.settings.effort == .auto ? nil : store.settings.effort.label, store.settings.effort != .auto) }
                    Spacer()
                    Button { dictation.toggle { text = $0 } } label: { Image(systemName: dictation.listening ? "waveform.circle.fill" : "mic").font(.system(size: dictation.listening ? 26 : 19)).foregroundStyle(dictation.listening ? .red : .secondary).frame(width: 34, height: 34) }
                    if running {
                        Button { if let chatId { store.stop(chatId) } } label: { Image(systemName: "stop.circle.fill").font(.system(size: 32)) }
                    } else {
                        Button { submit() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)) }.disabled(!canSend)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .background(Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .background(.bar)
        .onReceive(NotificationCenter.default.publisher(for: .kokoInsert)) { n in if let s = n.object as? String { text = s; focused = true } }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 6, matching: .images)
        .onChange(of: photoItems) { _, items in
            Task {
                for it in items {
                    if let d = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: d), let a = store.makeAttachment(image: img) { attachments.append(a) }
                }
                photoItems = []
            }
        }
        .fullScreenCover(isPresented: $showCamera) { CameraPicker { img in if let a = store.makeAttachment(image: img) { attachments.append(a) } }.ignoresSafeArea() }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            for u in urls {
                if let ut = UTType(filenameExtension: u.pathExtension), ut.conforms(to: .image), let d = try? Data(contentsOf: u), let img = UIImage(data: d), let a = store.makeAttachment(image: img) { attachments.append(a); continue }
                if let (t, mime) = FileText.extract(u) { attachments.append(Attachment(name: u.lastPathComponent, mime: mime, kind: "text", text: t)) }
                else { store.note("Can't read \(u.lastPathComponent)") }
            }
        }
        .alert("Microphone or speech access is off", isPresented: $dictation.denied) {
            Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    func chip(_ icon: String, _ label: String?, _ on: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
            if let label { Text(label).font(.footnote.weight(.medium)) }
        }
        .foregroundStyle(on ? Color.accentColor : .secondary)
        .padding(.horizontal, label == nil ? 8 : 10).frame(height: 32)
        .background(on ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
    }

    func submit() {
        if dictation.listening { dictation.stop() }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.providers.isEmpty { store.note("Add a provider in Settings first"); return }
        let id = chatId ?? store.newChat().id
        store.send(chatId: id, text: t, attachments: attachments)
        text = ""; attachments = []
        if store.settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }
}

// MARK: - Small sheets

struct EditMessageView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatId: String
    let message: Message
    @State private var text = ""
    var body: some View {
        NavigationStack {
            TextEditor(text: $text).padding().navigationTitle("Edit message").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Resend") { store.edit(chatId: chatId, messageId: message.id, text: text); dismiss() } }
                }
        }.onAppear { text = message.text ?? "" }
    }
}

struct ChatInstructionsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatId: String
    @State private var text = ""
    var body: some View {
        NavigationStack {
            Form {
                Section(footer: Text("Extra instructions the AI follows in this chat only.")) {
                    TextEditor(text: $text).frame(minHeight: 180)
                }
                if !store.projects.isEmpty {
                    Section("Project") {
                        Picker("Project", selection: Binding(get: { store.chat(chatId)?.projectId ?? "" }, set: { v in if let i = store.chatIndex(chatId) { store.chats[i].projectId = v.isEmpty ? nil : v; store.touch(chatId) } })) {
                            Text("None").tag("")
                            ForEach(store.projects) { Text($0.name).tag($0.id) }
                        }
                    }
                }
            }
            .navigationTitle("Chat instructions").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") {
                if let i = store.chatIndex(chatId) { store.chats[i].system = text.isEmpty ? nil : text; store.touch(chatId) }
                dismiss()
            } } }
        }.onAppear { text = store.chat(chatId)?.system ?? "" }
    }
}
