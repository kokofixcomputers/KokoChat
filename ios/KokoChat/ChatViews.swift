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
                // also tint the window itself: pushed pages and sheets sometimes fall back to the system blue otherwise
                .onChange(of: store.settings.accent, initial: true) { _, _ in applyWindowTint(accentColor(store.settings)) }
                .onChange(of: phase) { _, _ in applyWindowTint(accentColor(store.settings)) }
                .preferredColorScheme(store.settings.theme == "light" ? .light : store.settings.theme == "dark" ? .dark : nil)
                .onChange(of: phase) { _, p in store.appActive = p == .active; if p != .active { store.flush() } else { store.syncer.schedule(0.4) } }
                .task { Notifier.shared.install(); Notifier.shared.openChat = { id in store.activeChatId = id }
                }
        }
    }
}

@MainActor func applyWindowTint(_ c: Color) {
    for s in UIApplication.shared.connectedScenes { for w in (s as? UIWindowScene)?.windows ?? [] { w.tintColor = UIColor(c) } }
}
@MainActor func accentColor(_ s: Settings) -> Color { ThemeOverrides.shared.color("accent") ?? color(hex: ACCENTS.first { $0.0 == s.accent }?.1 ?? "10a37f") }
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
                if let id = store.activeChatId, let c = store.chat(id) { if c.remote != nil { RemoteChatScreen(chatId: id).id(id) } else { ChatView(chatId: id).id(id) } }
                else { WelcomeView(showSettings: $showSettings) }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: Binding(get: { store.host.modals.first }, set: { if $0 == nil, let m = store.host.modals.first { store.host.modalResult(m.id, -1) } })) { PluginModalSheet(m: $0) }
        .sheet(item: Binding(get: { store.host.panelSession }, set: { if $0 == nil { store.host.closePanel() } })) { PluginPanelSheet(session: $0) }
        .task { store.host.reconcile() }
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
                Image(systemName: "bubble.left.fill").font(.system(size: 26)).foregroundStyle(.white).frame(width: 60, height: 60).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                Text("How can I help?").font(.title.weight(.semibold))
                if store.providers.isEmpty {
                    Text("Add an AI provider to begin. Your keys stay on this device, in the Keychain.").multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 32)
                    Button { showSettings = true } label: { Label("Add a provider", systemImage: "key.fill").frame(maxWidth: 260) }.buttonStyle(.borderedProminent).controlSize(.large)
                } else {
                    Button { showModels = true } label: { HStack(spacing: 6) { if let m = store.effectiveModel(for: nil, provider: store.effectiveProvider(for: nil)) { ModelIconView(model: m, provider: store.effectiveProvider(for: nil), size: 20) }; Text(modelLabel).font(.footnote); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }.foregroundStyle(Theme.muted).padding(.vertical, 7).padding(.horizontal, 12).glass(100) }.buttonStyle(.plain)
                    FlowChips(items: store.prompts.prefix(8).map { $0 }) { p in NotificationCenter.default.post(name: .kokoInsert, object: "/\(p.slash) ") }
                }
            }
            Spacer()
            ComposerView(chatId: nil)
        }
        .background(Theme.bg.ignoresSafeArea())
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
    @State private var showCode = false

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
        let visible = store.chats.filter { $0.remote == nil }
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
            Button { store.goHome(); column = .detail } label: {
                HStack(spacing: 10) { Image(systemName: "square.and.pencil"); Text("New chat").font(.subheadline.weight(.medium)); Spacer() }
                    .foregroundStyle(Theme.bg).padding(.horizontal, 16).frame(height: 44).background(Theme.fg, in: Capsule())
            }.buttonStyle(.plain).listRowSeparator(.hidden).listRowBackground(Color.clear)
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
        .listStyle(.plain).scrollContentBackground(.hidden).background(Theme.bg.ignoresSafeArea())
        .searchable(text: $search, prompt: "Search chats")
        .safeAreaInset(edge: .bottom) { PluginSlot(slot: "sidebar.footer", key: "sidebar.footer", data: { [:] }, sig: "").padding(.horizontal, 16).padding(.bottom, 6) }
        .navigationTitle("Koko")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button { showSettings = true } label: { Image(systemName: "gearshape") } }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showCode = true } label: { Image(systemName: "terminal") }
                Button { showProjects = true } label: { Image(systemName: "folder.badge.plus") }
            }
        }
        .sheet(isPresented: $showProjects) { ProjectsView() }
        .sheet(isPresented: $showCode) { RemoteCodeView(column: $column) }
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
        .listRowSeparator(.hidden)
        .listRowBackground(Capsule().fill(store.activeChatId == c.id ? Color.primary.opacity(0.08) : Color.clear).padding(.horizontal, 6))
        .swipeActions(edge: .trailing) { Button(role: .destructive) { store.deleteChat(c.id) } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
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
    @State private var showShare = false
    @State private var atBottom = true
    @State private var artifact: Artifact?
    @State private var editing: Message?

    var chat: Chat? { store.chat(chatId) }

    struct Row: Identifiable { var id: String; var msgs: [Message] }
    /// consecutive compare-mode replies to one question share a row
    func rows(_ chat: Chat) -> [Row] {
        var out: [Row] = []
        for m in chat.messages {
            if let g = m.cmp?.group, let last = out.last, last.msgs.first?.cmp?.group == g { out[out.count - 1].msgs.append(m) }
            else { out.append(Row(id: m.id, msgs: [m])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            if let chat {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if chat.messages.isEmpty { EmptyChat(chatId: chatId) }
                            ForEach(rows(chat)) { row in
                                if row.msgs.count > 1 || row.msgs.first?.cmp != nil {
                                    CompareGroupView(chatId: chatId, messages: row.msgs, openArtifact: { artifact = $0 }).id(row.id)
                                } else if let m = row.msgs.first {
                                    MessageView(chatId: chatId, message: m, isLast: m.id == chat.messages.last?.id, openArtifact: { artifact = $0 }, edit: { editing = $0 })
                                        .id(m.id)
                                }
                            }
                            Color.clear.frame(height: 1).id("bottom")
                                .onAppear { atBottom = true }.onDisappear { atBottom = false }
                        }
                        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: chat.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .overlay(alignment: .bottom) {
                        if !atBottom {
                            Button { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } } label: {
                                Image(systemName: "arrow.down").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.fg)
                                    .frame(width: 38, height: 38).background(Theme.surface, in: Circle())
                                    .overlay(Circle().stroke(Theme.line)).shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                            }
                            .padding(.bottom, 10).transition(.scale.combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: atBottom)
                }
                TodoPanel(chatId: chatId)
                ComposerView(chatId: chatId)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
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
                HStack(spacing: 8) {
                PluginSlot(slot: "topbar", key: "topbar:\(chatId)", wrap: false, data: { ["chatId": chatId] }, sig: chatId)
                Menu {
                    Button { showModels = true } label: { Label("Change model", systemImage: "cpu") }
                    Button { showInstructions = true } label: { Label("Chat instructions", systemImage: "text.badge.star") }
                    Button { showShare = true } label: { Label("Share link…", systemImage: "link") }
                    if let chat { ShareLink(item: store.exportMarkdown(chat)) { Label("Export as Markdown", systemImage: "square.and.arrow.up") } }
                    if chat?.sandbox != nil { Button(role: .destructive) { store.deleteSandbox(chatId) } label: { Label("Delete sandbox", systemImage: "terminal") } }
                    Button { store.goHome() } label: { Label("New chat", systemImage: "square.and.pencil") }
                    Button(role: .destructive) { store.deleteChat(chatId) } label: { Label("Delete chat", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .sheet(isPresented: $showModels) { ModelPickerView(chatId: chatId) }
        .sheet(isPresented: $showInstructions) { ChatInstructionsView(chatId: chatId) }
        .sheet(isPresented: $showShare) { ShareChatView(chatId: chatId) }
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
                Button { tap(p) } label: { Text("/\(p.slash)").font(.subheadline).foregroundStyle(Theme.muted).padding(.horizontal, 13).padding(.vertical, 7).glass(100) }.buttonStyle(.plain)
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
            if let c = message.cmd, !message.edited { CmdBubble(cmd: c).font(bodyFont(store.settings, 16)) }
            else if let t = message.text, !t.isEmpty {
                Text(t).font(bodyFont(store.settings, 16)).textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.surface2, in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 8, topTrailingRadius: 22, style: .continuous))
                    .overlay(UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 8, topTrailingRadius: 22, style: .continuous).stroke(Theme.line))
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
            if message.mode == "research" { Label("Deep research", systemImage: "binoculars").font(.caption.weight(.medium)).foregroundStyle(.tint) }
            ForEach(message.blocks) { b in
                switch b.type {
                case "reasoning": ReasoningView(block: b, streaming: message.status == "streaming")
                case "tool" where b.name == "ask_user": AskCard(block: b)
                case "tool" where b.name == "todo_write": TodoCard(block: b)
                case "tool":
                    if let a = message.artifacts.first(where: { $0.id == b.artifactId }), ["create_artifact", "create_presentation", "generate_image", "generate_video", "sandbox_artifact", "sandbox_expose_port"].contains(b.name) { ArtifactCard(artifact: a, open: openArtifact) }
                    else { ToolPill(block: b, artifact: nil, open: openArtifact) }
                default: MarkdownView(text: b.text, size: 16 * store.settings.fontScale).font(bodyFont(store.settings, 16))
                }
            }
            if message.status == "streaming" && (message.blocks.isEmpty || message.blocks.last?.type == "tool" && message.blocks.last?.status == "done") {
                TimelineView(.periodic(from: .now, by: 1)) { c in Text(c.date.timeIntervalSince1970 - message.createdAt > 2 ? "Thinking · \(fmtDuration(c.date.timeIntervalSince1970 - message.createdAt))" : "Thinking…").font(.subheadline.weight(.medium)).shimmer() }
            }
            ForEach(message.artifacts.filter { a in !message.blocks.contains { $0.artifactId == a.id } }) { a in ArtifactCard(artifact: a, open: openArtifact) }
            if !message.sources.isEmpty { SourcesRow(sources: message.sources) }
            if let e = message.error {
                VStack(alignment: .leading, spacing: 6) {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                    if isLast { Button { store.regenerate(chatId: chatId) } label: { Label("Retry", systemImage: "arrow.clockwise") }.buttonStyle(.bordered).controlSize(.small) }
                }
                .padding(.horizontal, 14).padding(.vertical, 11).background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.red.opacity(0.3)))
            }
            if message.status == "stopped" { Text("Stopped").font(.caption).foregroundStyle(.secondary) }
            if isLast, message.status == "done", let f = message.followUps, !f.isEmpty, !store.running.contains(chatId) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(f, id: \.self) { q in
                        Button { store.send(chatId: chatId, text: q, attachments: []) } label: {
                            Text(q).font(.subheadline).foregroundStyle(.primary).multilineTextAlignment(.leading).padding(.horizontal, 14).padding(.vertical, 9)
                                .background(Theme.surface, in: Capsule()).overlay(Capsule().stroke(Theme.line))
                        }.buttonStyle(.plain)
                    }
                }
            }
            if message.status != "streaming" {
                PluginSlot(slot: "message.below", key: "mb:\(message.id)", data: { pluginMsg }, sig: pluginSig)
                footer
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.citeSources, message.sources)
        .contextMenu {
            Button { UIPasteboard.general.string = message.plainText } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button { store.fork(chatId: chatId, upTo: message.id) } label: { Label("Fork from here", systemImage: "arrow.triangle.branch") }
            if message.alts?.isEmpty == false { Button(role: .destructive) { store.removeVersion(chatId: chatId, messageId: message.id) } label: { Label("Delete this version", systemImage: "minus.circle") } }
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
                if let alts = message.alts, !alts.isEmpty { versionSwitcher }
            }
            .font(.system(size: 15)).foregroundStyle(Theme.faint).buttonStyle(.plain)
            if store.settings.replyStats, let stats = statsLine { Text(stats).font(.caption2).foregroundStyle(.tertiary) }
            PluginSlot(slot: "message.footer", key: "mf:\(message.id)", data: { pluginMsg }, sig: pluginSig)
        }
    }

    var versionSwitcher: some View {
        let order = store.versionOrder(message)
        let k = order.firstIndex { $0.alt == -1 } ?? 0
        return HStack(spacing: 6) {
            Button { store.stepVersion(chatId: chatId, messageId: message.id, delta: -1) } label: { Image(systemName: "chevron.left") }.disabled(k == 0)
            Text("\(k + 1)/\(order.count)").font(.footnote.monospacedDigit())
            Button { store.stepVersion(chatId: chatId, messageId: message.id, delta: 1) } label: { Image(systemName: "chevron.right") }.disabled(k == order.count - 1)
        }.disabled(store.running.contains(chatId))
    }

    var pluginSig: String { "\(message.id)\(message.status)\(message.plainText.count)" }
    var pluginMsg: [String: Any] {
        ["chatId": chatId, "message": ["id": message.id, "role": message.role, "text": message.plainText, "model": message.model ?? "", "durationMs": message.durationMs ?? 0]]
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
    var live: Bool { streaming && block.endedAt == nil }
    var hasText: Bool { !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { if hasText { withAnimation(.easeOut(duration: 0.25)) { open.toggle() } } } label: {
                TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                    let dur = (block.endedAt ?? ctx.date.timeIntervalSince1970) - block.startedAt
                    HStack(spacing: 8) {
                        Image(systemName: "brain").font(.system(size: 14)).foregroundStyle(live ? Color.accentColor : Theme.muted)
                        if live { Text(dur > 1.5 ? "Thinking · \(fmtDuration(dur))" : "Thinking…").font(.subheadline.weight(.medium)).shimmer() }
                        else { Text(block.endedAt != nil ? "Thought for \(fmtDuration(max(1, dur)))" : "Thought (interrupted)").font(.subheadline.weight(.medium)).foregroundStyle(Theme.muted) }
                        if hasText { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint).rotationEffect(.degrees(open ? 90 : 0)) }
                    }
                }
            }.buttonStyle(.plain)
            if open {
                HStack(alignment: .top, spacing: 14) {
                    Capsule().fill(Theme.line).frame(width: 2).padding(.leading, 6)
                    MarkdownView(text: block.text, size: 14).foregroundStyle(Theme.muted)
                }.padding(.top, 2)
            }
        }
    }
}

/// A rounded pill like the website's "Searched the web" chips; tap to open the sources it found.
struct ToolPill: View {
    let block: Block
    let artifact: Artifact?
    let open: (Artifact) -> Void
    @State private var expanded = false
    /// complete JSON when the call has finished, otherwise the string fields read so far from the half-streamed arguments
    var args: [String: Any] {
        if let o = (try? JSONSerialization.jsonObject(with: Data(block.args.utf8))) as? [String: Any] { return o }
        return partialArgs(block.args)
    }
    var running: Bool { block.status == "running" }
    var failed: Bool { block.status == "error" }
    var host: String { URL(string: args["url"] as? String ?? "")?.host?.replacingOccurrences(of: "www.", with: "") ?? "page" }

    var title: String {
        switch block.name {
        case "web_search": return running ? "Searching the web" : failed ? "Search failed" : "Searched the web"
        case "read_url": return running ? "Reading \(host)" : failed ? "Couldn't read \(host)" : "Read \(host)"
        case "create_presentation": return running ? "Building \((args["title"] as? String) ?? "presentation")" : "Built \((args["title"] as? String) ?? "presentation")"
        case "create_artifact": return running ? "Creating \((args["title"] as? String) ?? "artifact")" : "Created \((args["title"] as? String) ?? "artifact")"
        case "generate_image": return running ? "Generating an image" : failed ? "Image failed" : "Generated an image"
        case "generate_video": return running ? "Generating a video" : failed ? "Video failed" : "Generated a video"
        case "sandbox_exec": return running ? "Running in the sandbox" : failed ? "Sandbox command failed" : "Ran in the sandbox"
        case "sandbox_write_file": return running ? "Writing a file" : "Wrote a file"
        case "sandbox_read_file": return running ? "Reading a file" : "Read a file"
        case "sandbox_expose_port": return running ? "Publishing the app" : failed ? "Publish failed" : "Published the app"
        case "sandbox_artifact": return running ? "Opening a file" : "Opened a file"
        case "memory_save": return running ? "Saving to memory" : "Saved to memory"
        case "memory_forget": return "Removed a memory"
        case "memory_search": return "Searched memory"
        case "read_file", "edit_file", "append_file", "write_file", "list_files", "find_files", "search_code", "run_command":
            let path = (args["path"] as? String).map { ($0 as NSString).lastPathComponent } ?? ""
            let cmd = ((args["command"] as? String) ?? "").split(separator: "\n").first.map { String($0.prefix(60)) } ?? ""
            switch block.name {
            case "read_file": return (running ? "Reading " : "Read ") + path
            case "edit_file": return (running ? "Editing " : "Edited ") + path
            case "append_file": return (running ? "Adding to " : "Added to ") + path
            case "write_file": return (running ? "Writing " : "Wrote ") + path
            case "list_files": return running ? "Listing files" : "Listed files"
            case "find_files": return running ? "Finding files" : "Found files"
            case "search_code": return (running ? "Searching code for " : "Searched code for ") + "“\((args["pattern"] as? String) ?? "")”"
            default: return (running ? "Running " : failed ? "Failed: " : "Ran ") + cmd
            }
        default:
            if let d = Integrations.describe(block.name, args) { return (running ? d.present : failed ? "Couldn't use" : d.past) + (d.subject.isEmpty ? "" : " \(d.subject)") }
            return block.name
        }
    }
    var detail: String? {
        switch block.name {
        case "web_search": return (args["query"] as? String).map { "“\($0)”" }
        case "memory_save": return args["text"] as? String
        default: return nil
        }
    }
    var icon: String {
        switch block.name {
        case "web_search": return "globe"
        case "read_url": return "doc.text"
        case "create_presentation": return "rectangle.on.rectangle.angled"
        case "run_command": return "terminal"
        case "read_file", "list_files", "find_files", "search_code": return "doc.text.magnifyingglass"
        case "edit_file", "append_file", "write_file": return "pencil"
        case "create_artifact": return "rectangle.on.rectangle"
        case "generate_image": return "photo"
        default: return Integrations.describe(block.name, args)?.icon ?? "brain.head.profile"
        }
    }
    var results: [Source] { block.sources ?? [] }
    static let codeNames: Set<String> = ["read_file", "edit_file", "append_file", "write_file", "list_files", "find_files", "search_code", "run_command"]
    var isCode: Bool { Self.codeNames.contains(block.name) }
    /// text shown when a code tool call is opened: the command and its output, the listing, the lines read
    var outputText: String { (block.result ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    var hasDetail: Bool { !results.isEmpty || (isCode && (block.diff != nil || !outputText.isEmpty || block.name == "run_command")) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if let a = artifact { open(a) } else if !running && hasDetail { withAnimation(.easeOut(duration: 0.25)) { expanded.toggle() } }
            } label: {
                HStack(spacing: 8) {
                    if running { ProgressView().controlSize(.mini) }
                    else { Image(systemName: failed ? "exclamationmark.circle" : icon).font(.system(size: 13)).foregroundStyle(failed ? Color.red : Color.accentColor) }
                    Text(title).font(.footnote.weight(.medium)).shimmer(running).foregroundStyle(failed ? Color.red : Color.primary)
                    if let d = detail { Text(d).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1) }
                    if block.name == "web_search" && !running && !failed { Text("· \(block.newCount ?? results.count) new result\((block.newCount ?? results.count) == 1 ? "" : "s")").font(.footnote).foregroundStyle(Theme.faint).lineLimit(1).fixedSize() }
                    if let sm = block.summary, isCode, !running { Text(sm).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
                    if !running && (hasDetail || artifact != nil) { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).rotationEffect(.degrees(expanded ? 90 : 0)) }
                }
                .padding(.vertical, 7).padding(.leading, 12).padding(.trailing, 14)
                .glass(100)
            }.buttonStyle(.plain)
            if failed, let r = block.result { Text(r).font(.caption).foregroundStyle(Color.red.opacity(0.8)).padding(.leading, 12) }
            if expanded && isCode { CodeDetail(block: block, args: args, output: outputText).padding(.leading, 4) }
            if expanded {
                VStack(spacing: 0) {
                    ForEach(results) { s in
                        if let u = URL(string: s.url) {
                            Link(destination: u) {
                                HStack(spacing: 10) {
                                    Image(systemName: "link").font(.system(size: 11)).foregroundStyle(Theme.faint)
                                    Text(s.title).font(.footnote).lineLimit(1).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    Text(s.domain).font(.caption).foregroundStyle(Theme.faint).lineLimit(1)
                                }.padding(.horizontal, 10).padding(.vertical, 7)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ArtifactCard: View {
    let artifact: Artifact
    let open: (Artifact) -> Void
    var icon: String {
        switch artifact.kind {
        case "image": return "photo"
        case "video": return "film"
        case "app": return "play.rectangle"
        case "diagram": return "point.3.connected.trianglepath.dotted"
        case "chart": return "chart.bar.xaxis"
        case "slides": return "play.rectangle.on.rectangle"
        case "html": return "globe"
        case "svg": return "scribble"
        case "code": return "chevron.left.forwardslash.chevron.right"
        default: return "doc.text"
        }
    }
    var body: some View {
        Button { open(artifact) } label: {
            VStack(alignment: .leading, spacing: 0) {
                if artifact.kind == "image", let d = Data(base64Encoded: artifact.content), let img = UIImage(data: d) {
                    Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: .infinity)
                    Divider()
                }
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Color.accentColor).frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(artifact.title).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
                        Text("\(artifact.kind.capitalized) · Tap to open").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 13)).foregroundStyle(Theme.faint)
                }.padding(10).padding(.trailing, 6)
            }
            .glass(18).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(.plain).frame(maxWidth: 420)
    }
}

/// Site icons are fetched once and kept, so they show up everywhere (pill and list) without re-downloading.
@MainActor
enum FaviconCache {
    static var images: [String: UIImage] = [:]
    static var loading: [String: Task<UIImage?, Never>] = [:]
    static func image(_ domain: String) async -> UIImage? {
        if let i = images[domain] { return i }
        if let t = loading[domain] { return await t.value }
        let t = Task<UIImage?, Never> {
            guard let u = URL(string: "https://www.google.com/s2/favicons?domain=\(domain)&sz=64"), let (d, _) = try? await URLSession.shared.data(from: u), let i = UIImage(data: d) else { return nil }
            return i
        }
        loading[domain] = t
        let i = await t.value
        loading[domain] = nil
        if let i { images[domain] = i }
        return i
    }
}

struct Favicon: View {
    let domain: String
    var size: CGFloat = 18
    @State private var img: UIImage?
    var body: some View {
        Group {
            if let img { Image(uiImage: img).resizable().scaledToFit() }
            else { Image(systemName: "globe").resizable().scaledToFit().padding(size * 0.15).foregroundStyle(Theme.muted) }
        }
        .frame(width: size, height: size).background(Theme.surface, in: Circle()).clipShape(Circle())
        .overlay(Circle().stroke(Theme.line))
        .task(id: domain) { img = FaviconCache.images[domain]; if img == nil { img = await FaviconCache.image(domain) } }
    }
}

/// "Sources" pill with the sites' icons; tap to see every page the answer used.
struct SourcesRow: View {
    let sources: [Source]
    @State private var open = false
    var body: some View {
        let doms = Array(Dictionary(grouping: sources, by: \.domain).keys.sorted { a, b in (sources.firstIndex { $0.domain == a } ?? 0) < (sources.firstIndex { $0.domain == b } ?? 0) }.prefix(4))
        Button { open = true } label: {
            HStack(spacing: 8) {
                HStack(spacing: -6) { ForEach(Array(doms.enumerated()), id: \.element) { i, d in Favicon(domain: d, size: 20).zIndex(Double(10 - i)) } }
                Text("Sources").font(.footnote.weight(.medium)).foregroundStyle(Theme.fg)
                Text("\(sources.count)").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 6).padding(.leading, 8).padding(.trailing, 12)
            .glass(100)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) { SourcesSheet(sources: sources) }
    }
}

struct SourcesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [Source]
    var body: some View {
        NavigationStack {
            List(sources) { s in
                Link(destination: URL(string: s.url) ?? URL(string: "https://example.com")!) {
                    HStack(alignment: .top, spacing: 12) {
                        Favicon(domain: s.domain, size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(s.domain).font(.caption).foregroundStyle(Theme.muted)
                                Text("\(s.n)").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor).frame(width: 16, height: 16).background(Color.accentColor.opacity(0.14), in: Circle())
                            }
                            Text(s.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.fg).multilineTextAlignment(.leading)
                            if !s.snippet.isEmpty { Text(s.snippet).font(.caption).foregroundStyle(Theme.muted).lineLimit(3) }
                        }
                    }
                }
            }
            .navigationTitle("Sources").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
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
    @State private var showMore = false
    @State private var dictation = Dictation()
    @State private var cmd: CmdState?
    @FocusState private var focused: Bool

    var running: Bool { chatId.map { store.running.contains($0) } ?? false }
    var canSend: Bool { cmd != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }

    var suggestions: [Prompt] {
        guard text.hasPrefix("/"), !text.contains(" ") else { return [] }
        let q = text.dropFirst().lowercased()
        return store.prompts.filter { q.isEmpty || $0.slash.hasPrefix(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(suggestions) { p in
                        Button { cmd = CmdState(prompt: p); text = "" } label: { VStack(alignment: .leading, spacing: 0) { Text(p.name).font(.footnote.weight(.medium)); Text("/\(p.slash)").font(.caption2).foregroundStyle(.secondary) }.padding(.horizontal, 12).padding(.vertical, 6).background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(.plain)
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
                if cmd != nil { CommandPanel(state: Binding(get: { cmd ?? CmdState(prompt: Prompt(name: "", slash: "", text: "")) }, set: { cmd = $0 }), onClose: { cmd = nil }).padding(.horizontal, 8).padding(.top, 8) }
                TextField(cmd == nil ? "Message" : "Add your text…", text: $text, axis: .vertical).lineLimit(1...8).focused($focused)
                    .padding(.horizontal, 14).padding(.top, 12)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                    Menu {
                        Button { showPhotos = true } label: { Label("Photo library", systemImage: "photo.on.rectangle") }
                        if UIImagePickerController.isSourceTypeAvailable(.camera) { Button { showCamera = true } label: { Label("Take photo", systemImage: "camera") } }
                        Button { showFiles = true } label: { Label("Files (text, code, PDF)", systemImage: "doc") }
                        Divider()
                        Toggle(isOn: Binding(get: { store.settings.deepResearch }, set: { store.settings.deepResearch = $0; store.saveSettings() })) { Label("Deep research", systemImage: "binoculars") }
                        Toggle(isOn: Binding(get: { store.settings.compareEnabled }, set: { store.setCompare($0) })) { Label("Compare models", systemImage: "square.split.2x1") }
                        ForEach(store.host.panels) { p in Button { store.host.openPanel(p.pid, p.id) } label: { Label(p.title, systemImage: "puzzlepiece.extension") } }
                    } label: { chip("plus", nil, store.settings.deepResearch || store.settings.compareEnabled) }
                    Button { store.settings.searchEnabled.toggle(); store.saveSettings() } label: { chip("globe", "Search", store.settings.searchEnabled) }.buttonStyle(.plain)
                    Menu {
                        Picker("Reasoning effort", selection: Binding(get: { store.settings.effort }, set: { store.settings.effort = $0; store.saveSettings() })) {
                            ForEach(Effort.allCases) { Text($0.label).tag($0) }
                        }
                    } label: { chip("brain", store.settings.effort == .auto ? nil : store.settings.effort.label, store.settings.effort != .auto) }
                    PluginSlot(slot: "composer.toolbar", key: "composer.toolbar:\(chatId ?? "home")", wrap: false, data: { ["text": text] }, sig: text)
                    Spacer()
                    PluginSlot(slot: "composer.status", key: "composer.status:\(chatId ?? "home")", wrap: false, data: { ["text": text] }, sig: text)
                    Button { dictation.toggle { text = $0 } } label: { Image(systemName: dictation.listening ? "waveform.circle.fill" : "mic").font(.system(size: dictation.listening ? 26 : 19)).foregroundStyle(dictation.listening ? .red : .secondary).frame(width: 34, height: 34) }
                    if running {
                        Button { if let chatId { store.stop(chatId) } } label: { Image(systemName: "stop.fill").font(.system(size: 13)).foregroundStyle(Theme.bg).frame(width: 34, height: 34).background(Theme.fg, in: Circle()) }
                    } else {
                        Button { submit() } label: { Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(canSend ? Color.white : Theme.faint).frame(width: 34, height: 34).background(canSend ? Color.accentColor : Theme.surface2, in: Circle()) }.disabled(!canSend)
                    }
                    }
                    HStack(spacing: 6) {
                    Menu {
                        Button { showPhotos = true } label: { Label("Photo library", systemImage: "photo.on.rectangle") }
                        if UIImagePickerController.isSourceTypeAvailable(.camera) { Button { showCamera = true } label: { Label("Take photo", systemImage: "camera") } }
                        Button { showFiles = true } label: { Label("Files (text, code, PDF)", systemImage: "doc") }
                        ForEach(store.host.panels) { p in Button { store.host.openPanel(p.pid, p.id) } label: { Label(p.title, systemImage: "puzzlepiece.extension") } }
                    } label: { chip("plus", nil, false) }
                        Button { showMore = true } label: { chip("ellipsis", nil, store.settings.searchEnabled || store.settings.effort != .auto) }.buttonStyle(.plain)
                    Spacer()
                    PluginSlot(slot: "composer.status", key: "composer.status:\(chatId ?? "home")", wrap: false, data: { ["text": text] }, sig: text)
                    Button { dictation.toggle { text = $0 } } label: { Image(systemName: dictation.listening ? "waveform.circle.fill" : "mic").font(.system(size: dictation.listening ? 26 : 19)).foregroundStyle(dictation.listening ? .red : .secondary).frame(width: 34, height: 34) }
                    if running {
                        Button { if let chatId { store.stop(chatId) } } label: { Image(systemName: "stop.fill").font(.system(size: 13)).foregroundStyle(Theme.bg).frame(width: 34, height: 34).background(Theme.fg, in: Circle()) }
                    } else {
                        Button { submit() } label: { Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(canSend ? Color.white : Theme.faint).frame(width: 34, height: 34).background(canSend ? Color.accentColor : Theme.surface2, in: Circle()) }.disabled(!canSend)
                    }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .glass(28)
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .background(Theme.bg)
        .sheet(isPresented: $showMore) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Chat options").font(.headline)
                Toggle(isOn: Binding(get: { store.settings.searchEnabled }, set: { store.settings.searchEnabled = $0; store.saveSettings() })) { Label("Web search", systemImage: "globe") }
                Toggle(isOn: Binding(get: { store.settings.deepResearch }, set: { store.settings.deepResearch = $0; store.saveSettings() })) { Label("Deep research", systemImage: "binoculars") }
                Toggle(isOn: Binding(get: { store.settings.compareEnabled }, set: { store.setCompare($0) })) { Label("Compare models", systemImage: "square.split.2x1") }
                HStack {
                    Label("Reasoning", systemImage: "brain")
                    Spacer()
                    Picker("Reasoning effort", selection: Binding(get: { store.settings.effort }, set: { store.settings.effort = $0; store.saveSettings() })) {
                        ForEach(Effort.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.menu)
                }
                PluginSlot(slot: "composer.toolbar", key: "composer.toolbar.menu:\(chatId ?? "home")", data: { ["text": text] }, sig: text)
                Spacer(minLength: 0)
            }
            .padding(20)
            .presentationDetents([.medium, .large])
        }
        .onReceive(NotificationCenter.default.publisher(for: .kokoInsert)) { n in if let s = n.object as? String { text = s; focused = true } }
        .onChange(of: text) { _, t in store.host.setDraft(t) }
        .onChange(of: text) { _, t in
            if cmd == nil, t.hasPrefix("/"), t.hasSuffix(" "), t.dropFirst().dropLast().allSatisfy({ !$0.isWhitespace }), let p = store.prompts.first(where: { $0.slash == t.dropFirst().dropLast().lowercased() }) { cmd = CmdState(prompt: p); text = "" }
        }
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
                let isPdf = u.pathExtension.lowercased() == "pdf"
                if let (t, mime) = FileText.extract(u), !isPdf, t.count <= 24_000 { attachments.append(Attachment(name: u.lastPathComponent, mime: mime, kind: "text", text: t)); continue }
                // PDFs and long files are indexed and searched instead of pasted in whole
                Task {
                    store.note("Indexing \(u.lastPathComponent)…")
                    do {
                        let f = try await KbStore.shared.index(url: u, settings: store.settings, providers: store.providers)
                        attachments.append(Attachment(name: f.name, mime: f.mime, kind: "kb", text: f.id))
                    } catch { store.note((error as? ApiError)?.message ?? error.localizedDescription) }
                }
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
        .foregroundStyle(on ? Color.accentColor : Theme.muted)
        .padding(.horizontal, label == nil ? 9 : 12).frame(height: 32)
        .background(on ? Color.accentColor.opacity(0.14) : Color.clear, in: Capsule())
        .overlay(Capsule().stroke(on ? Color.accentColor.opacity(0.3) : Theme.line))
        .fixedSize()
    }

    func submit() {
        if dictation.listening { dictation.stop() }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.providers.isEmpty { store.note("Add a provider in Settings first"); return }
        let id = chatId ?? store.newChat().id
        if let c = cmd {
            var vals: [String: String] = [:]
            for f in PromptEngine.fields(c.prompt.text, c.prompt.fields) { vals[f.key] = (c.values[f.key] ?? "").trimmingCharacters(in: .whitespaces).isEmpty ? f.def : c.values[f.key]! }
            store.send(chatId: id, text: "", attachments: attachments, cmd: CmdInfo(slash: c.prompt.slash, name: c.prompt.name, input: t, fields: vals.filter { !$0.value.isEmpty }), prompt: c.prompt)
        } else { store.send(chatId: id, text: t, attachments: attachments) }
        text = ""; attachments = []; cmd = nil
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


// MARK: - Compare mode

struct CompareGroupView: View {
    @Environment(Store.self) private var store
    let chatId: String
    let messages: [Message]
    let openArtifact: (Artifact) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Comparing \(messages.count) models", systemImage: "square.split.2x1").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(messages) { m in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                Text(m.model ?? "Model").font(.subheadline.weight(.semibold)).lineLimit(1)
                                Spacer()
                                if m.cmp?.picked == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                            }
                            MessageView(chatId: chatId, message: m, isLast: false, openArtifact: openArtifact, edit: { _ in })
                            if m.status != "streaming" {
                                HStack(spacing: 8) {
                                    Button { store.pickLane(chatId: chatId, messageId: m.id) } label: { Label(m.cmp?.picked == true ? "Chosen" : "Choose", systemImage: "checkmark") }
                                    Button { store.keepLane(chatId: chatId, messageId: m.id) } label: { Label("Keep only this", systemImage: "arrow.right.circle") }
                                }.font(.footnote).buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                        .padding(14)
                        .frame(width: 310, alignment: .topLeading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(m.cmp?.picked == true ? Color.accentColor : Theme.line))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .padding(.horizontal, -14).contentMargins(.horizontal, 14, for: .scrollContent)
        }
    }
}


/// Lenient reader for JSON that is still arriving: pulls out `"key": "value"` string pairs, including a last unfinished value.
func partialArgs(_ s: String) -> [String: Any] {
    let head = String(s.prefix(1500))
    guard let rx = try? NSRegularExpression(pattern: "\"([A-Za-z_]+)\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)(\"|$)") else { return [:] }
    var out: [String: Any] = [:]
    let ns = head as NSString
    for m in rx.matches(in: head, range: NSRange(location: 0, length: ns.length)) {
        let k = ns.substring(with: m.range(at: 1))
        var v = ns.substring(with: m.range(at: 2))
        v = v.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        out[k] = v
    }
    return out
}


/// What a code tool call did: the diff of an edit, the command and its output, or the text it returned.
struct CodeDetail: View {
    let block: Block
    let args: [String: Any]
    let output: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let d = block.diff, ["edit_file", "append_file", "write_file"].contains(block.name) {
                header((args["path"] as? String) ?? "", "+\(d.added)  −\(d.removed)")
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(d.lines.prefix(120).enumerated()), id: \.offset) { _, l in
                            HStack(alignment: .top, spacing: 6) {
                                Text(l.t == "+" ? "+" : l.t == "-" ? "−" : " ").foregroundStyle(l.t == "+" ? .green : l.t == "-" ? .red : Theme.faint)
                                Text("\(l.n)").foregroundStyle(Theme.faint).frame(width: 30, alignment: .trailing)
                                Text(l.s.isEmpty ? " " : l.s).fixedSize(horizontal: true, vertical: false)
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(l.t == "+" ? Color.green.opacity(0.14) : l.t == "-" ? Color.red.opacity(0.14) : Color.clear)
                        }
                    }
                }.frame(maxHeight: 280)
            } else if block.name == "run_command" {
                let cmd = (args["command"] as? String) ?? ""
                VStack(alignment: .leading, spacing: 6) {
                    Text("$ " + cmd).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    if !output.isEmpty { mono(output) }
                }.padding(10)
            } else {
                if let p = (args["path"] as? String) ?? (args["pattern"] as? String), !p.isEmpty { header(p, nil) }
                mono(output).padding(10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func header(_ path: String, _ stat: String?) -> some View {
        HStack {
            Text(path).font(.system(size: 11.5, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let stat { Text(stat).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted) }
        }.padding(.horizontal, 10).padding(.vertical, 6).background(Color.primary.opacity(0.04))
    }

    func mono(_ s: String) -> some View {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.prefix(60).joined(separator: "\n") + (lines.count > 60 ? "\n… \(lines.count - 60) more lines" : "")
        return ScrollView(.horizontal) { Text(shown).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: true, vertical: true) }
    }
}
