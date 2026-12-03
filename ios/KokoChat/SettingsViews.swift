import SwiftUI

// MARK: - Model icons

enum ModelIcons {
    static var cache: [String: UIImage?] = [:]
    static let family: [(String, String)] = [
        ("^claude", "claude-opus-4-6"), ("^(gemini|gemma)", "gemini-2.5-pro"), ("^grok", "grok-4-0709"), ("^deepseek", "deepseek-chat"),
        ("^(qwen|qwq)", "qwen3-max"), ("^(mistral|ministral|magistral|open-mistral|codestral|pixtral)", "mistral-large-latest"),
        ("^(command|c4ai)", "command-r-08-2024"), ("^gpt-oss", "gpt-oss-120b"), ("^o\\d", "o3"), ("^gpt-([5-9]|\\d{2,})", "gpt-5"), ("^gpt-4", "gpt-4o"), ("^gpt", "gpt-5"),
    ]
    static func load(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "webp", subdirectory: "ModelIcons") ?? Bundle.main.url(forResource: name, withExtension: "webp") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
    static func image(for model: String) -> UIImage? {
        if let c = cache[model] { return c }
        let m = model.split(separator: "/").last.map(String.init)?.split(separator: ":").first.map(String.init)?.lowercased() ?? model.lowercased()
        var names = [m]
        let nodate = m.replacingOccurrences(of: "-\\d{4}-\\d{2}-\\d{2}$|-\\d{8}$", with: "", options: .regularExpression)
        names.append(nodate)
        names.append(nodate.replacingOccurrences(of: "-latest$", with: "", options: .regularExpression))
        if let f = family.first(where: { m.range(of: $0.0, options: .regularExpression) != nil }) { names.append(f.1) }
        let img = names.lazy.compactMap { load($0) }.first
        cache[model] = img
        return img
    }
}

struct ModelIconView: View {
    let model: String
    let provider: Provider?
    var size: CGFloat = 26
    var body: some View {
        if let img = ModelIcons.image(for: model) {
            Image(uiImage: img).resizable().scaledToFill().frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.26))
        } else {
            let c = color(hex: presetOf(provider?.preset ?? "custom").color)
            Text(String((provider?.name ?? model).prefix(1)).uppercased()).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(c, in: RoundedRectangle(cornerRadius: size * 0.26))
        }
    }
}

// MARK: - Badges

func looksVision(_ id: String) -> Bool { id.range(of: "(gpt-4o|gpt-4\\.1|gpt-([5-9]|\\d{2,})|^o[134]|claude|gemini|vision|-vl|llava|pixtral|grok-4|gemma-3|mistral-(medium|small|large)|llama-?4)", options: [.regularExpression, .caseInsensitive]) != nil }

struct Badge: View {
    let text: String
    let color: Color
    var body: some View { Text(text).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.18), in: Capsule()).foregroundStyle(color) }
}

struct CapBadge: View {
    let symbol: String
    let color: Color
    let label: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 18)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous)).foregroundStyle(color)
            .accessibilityLabel(label)
    }
}

struct ModelBadges: View {
    @Environment(Store.self) private var store
    let model: ModelInfo
    let provider: Provider
    var body: some View {
        HStack(spacing: 4) {
            if provider.isLocal { Badge(text: "Local", color: .purple) }
            if model.free == true { Badge(text: "Free", color: .green) }
            let c = modelCaps(model.id, vision: model.vision, reasoning: (model.reasoning == true || supportsReasoning(provider, model.id)) ? true : nil, tools: model.tools)
            if c.reasoning { CapBadge(symbol: "brain", color: .orange, label: "Reasoning") }
            if c.vision { CapBadge(symbol: "eye", color: .blue, label: "Vision") }
            if c.tools { CapBadge(symbol: "wrench.and.screwdriver", color: .teal, label: "Tools") }
            if c.long { CapBadge(symbol: "text.book.closed", color: .indigo, label: "Long context") }
            if model.free != true, let p = Pricing.price(model.id, store.settings.priceOverrides), p.0 + p.1 > 0 {
                Text("$" + Pricing.short(p.0) + " in · $" + Pricing.short(p.1) + " out").font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Color.secondary.opacity(0.12), in: Capsule())
            }
        }
    }
}

// MARK: - Model picker

struct ModelPickerView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatId: String?
    @State private var search = ""
    @State private var onlyFree = false
    @State private var refreshing = false

    var body: some View {
        NavigationStack {
            List {
                if store.providers.isEmpty { Text("Add a provider in Settings first.").foregroundStyle(.secondary) }
                Section {
                    Toggle(isOn: Binding(get: { store.settings.compareEnabled }, set: { store.setCompare($0) })) { Label("Compare models", systemImage: "square.split.2x1") }
                } footer: { if store.settings.compareEnabled { Text("Tap models below to add or remove them (2 to 4). Every message goes to all of them.") } }
                ForEach(store.providers) { p in
                    let models = p.models.filter { (search.isEmpty || $0.id.localizedCaseInsensitiveContains(search)) && (!onlyFree || $0.free == true) }
                    Section {
                        if p.models.isEmpty { Text("No models loaded. Open this provider in Settings and tap Fetch models.").font(.footnote).foregroundStyle(.secondary) }
                        ForEach(models) { m in
                            let cm = CompareModel(providerId: p.id, model: m.id)
                            let comparing = store.settings.compareEnabled
                            Button {
                                if comparing {
                                    if let i = store.settings.compareModels.firstIndex(of: cm) { store.settings.compareModels.remove(at: i) }
                                    else if store.settings.compareModels.count < 4 { store.settings.compareModels.append(cm) }
                                    store.saveSettings()
                                } else {
                                    store.setModel(chatId: chatId, provider: p, model: m.id)
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    ModelIconView(model: m.id, provider: p)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(m.id).font(.system(size: 15)).foregroundStyle(.primary).lineLimit(1)
                                        ModelBadges(model: m, provider: p)
                                    }
                                    Spacer()
                                    if comparing {
                                        Image(systemName: store.settings.compareModels.contains(cm) ? "checkmark.circle.fill" : "circle").foregroundStyle(store.settings.compareModels.contains(cm) ? Color.accentColor : Theme.faint)
                                    } else if (store.chat(chatId)?.model ?? store.settings.model) == m.id && (store.chat(chatId)?.providerId ?? store.settings.providerId) == p.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: { HStack { Circle().fill(color(hex: presetOf(p.preset).color)).frame(width: 8, height: 8); Text(p.name) } }
                }
            }
            .searchable(text: $search, prompt: "Search models")
            .navigationTitle("Model").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Toggle("Free only", isOn: $onlyFree).toggleStyle(.button).font(.footnote) }
            }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section("AI") {
                    NavigationLink { ProvidersView() } label: { Label("Providers", systemImage: "key.fill").badge(store.providers.count) }
                    NavigationLink { DefaultModelView() } label: { Label("Default model", systemImage: "cpu") }
                    Picker(selection: $store.settings.effort) { ForEach(Effort.allCases) { Text($0.label).tag($0) } } label: { Label("Reasoning effort", systemImage: "brain") }
                    NavigationLink { AdvancedView() } label: { Label("Advanced model settings", systemImage: "slider.horizontal.3") }
                    NavigationLink { SystemPromptView() } label: { Label("System prompt", systemImage: "text.alignleft") }
                    NavigationLink { KnowledgeView() } label: { Label("Knowledge base", systemImage: "doc.text.magnifyingglass") }
                }
                Section("Tools") {
                    NavigationLink { ToolsView() } label: { Label("Web search, artifacts, images", systemImage: "wrench.and.screwdriver") }
                    NavigationLink { SyncView() } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath.icloud").badge(store.syncer.signedIn ? "On" : "") }
                    NavigationLink { CompareSetupView() } label: { Label("Compare models", systemImage: "square.split.2x1").badge(store.settings.compareEnabled ? "On" : "") }
                    NavigationLink { PublishedView() } label: { Label("Published & shared", systemImage: "link") }
                    NavigationLink { McpView() } label: { Label("MCP servers", systemImage: "server.rack").badge(store.settings.mcpServers.count) }
                    NavigationLink { PluginsView() } label: { Label("Plugins", systemImage: "puzzlepiece.extension").badge(store.plugins.count) }
                    NavigationLink { IntegrationsView() } label: { Label("Integrations", systemImage: "puzzlepiece") }
                    NavigationLink { MemoryView() } label: { Label("Memory", systemImage: "brain.head.profile").badge(store.memories.count) }
                    NavigationLink { PromptsView() } label: { Label("Prompts & slash commands", systemImage: "slash.circle").badge(store.prompts.count) }
                    NavigationLink { ProjectsView() } label: { Label("Projects", systemImage: "folder").badge(store.projects.count) }
                }
                Section("App") {
                    NavigationLink { AppearanceView() } label: { Label("Appearance", systemImage: "paintbrush") }
                    NavigationLink { UsageView() } label: { Label("Usage", systemImage: "chart.bar") }
                    Toggle(isOn: $store.settings.replyStats) { Label("Show reply stats", systemImage: "speedometer") }
                    Toggle(isOn: $store.settings.haptics) { Label("Haptics", systemImage: "hand.tap") }
                    HStack { Label("Speech rate", systemImage: "speaker.wave.2"); Slider(value: $store.settings.ttsRate, in: 0.3...0.65) }
                }
                Section("Data") {
                    Button(role: .destructive) { confirmClear = true } label: { Label("Delete all chats", systemImage: "trash") }
                }
                Section { Text("Koko Chat for iOS · native SwiftUI. Chats are stored on this device and API keys in the Keychain.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Delete every chat on this device?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete all chats", role: .destructive) { store.clearAll() }
            }
            .onChange(of: store.settings.effort) { _, _ in store.saveSettings() }
            .onChange(of: store.settings.replyStats) { _, _ in store.saveSettings() }
            .onChange(of: store.settings.haptics) { _, _ in store.saveSettings() }
            .onChange(of: store.settings.ttsRate) { _, _ in store.saveSettings() }
        }
    }
}

// MARK: - Providers

struct ProvidersView: View {
    @Environment(Store.self) private var store
    @State private var adding = false
    var body: some View {
        List {
            ForEach(store.providers) { p in
                NavigationLink { ProviderEditor(providerId: p.id) } label: {
                    HStack {
                        Circle().fill(color(hex: presetOf(p.preset).color)).frame(width: 10, height: 10)
                        VStack(alignment: .leading) { Text(p.name); Text("\(p.models.count) models · \(p.apiMode.label)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .onDelete { idx in
                for i in idx { Keychain.set("", "key.\(store.providers[i].id)") }
                store.providers.remove(atOffsets: idx); store.touchState()
            }
            if store.providers.isEmpty { Text("No providers yet. Tap + to add one.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Providers")
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .sheet(isPresented: $adding) { AddProviderView() }
    }
}

struct AddProviderView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(PRESETS) { p in
                Button {
                    let np = makeProvider(p.id)
                    store.providers.append(np)
                    if store.settings.providerId == nil { store.settings.providerId = np.id }
                    store.touchState()
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Circle().fill(color(hex: p.color)).frame(width: 12, height: 12)
                        VStack(alignment: .leading) { Text(p.name).foregroundStyle(.primary); if !p.hint.isEmpty { Text(p.hint).font(.caption).foregroundStyle(.secondary) } }
                    }
                }
            }
            .navigationTitle("Add provider").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct ProviderEditor: View {
    @Environment(Store.self) private var store
    let providerId: String
    @State private var key = ""
    @State private var status: String?
    @State private var loading = false
    @State private var signing = false
    @State private var search = ""

    var idx: Int? { store.providers.firstIndex { $0.id == providerId } }

    var body: some View {
        if let i = idx {
            let preset = presetOf(store.providers[i].preset)
            Form {
                Section("Connection") {
                    if preset.id == "1minrelay" {
                        Button {
                            Task {
                                signing = true; status = nil
                                do {
                                    let k = try await OneMinAuth.shared.signIn()
                                    key = k; store.providers[i].apiKey = k
                                    let list = try await fetchModels(store.providers[i])
                                    store.providers[i].models = list; store.touchState()
                                    if store.settings.providerId == nil || store.settings.model == nil { store.settings.providerId = store.providers[i].id; store.settings.model = list.first?.id; store.saveSettings() }
                                    status = "Signed in. Found \(list.count) models"
                                } catch { status = error.localizedDescription }
                                signing = false
                            }
                        } label: { HStack { Label("Sign in with 1minRelay", systemImage: "person.crop.circle.badge.checkmark").fontWeight(.semibold); Spacer(); if signing { ProgressView() } } }.disabled(signing)
                    }
                    TextField("Name", text: Binding(get: { store.providers[i].name }, set: { store.providers[i].name = $0; store.touchState() }))
                    if preset.account {
                        TextField("Cloudflare account ID", text: Binding(get: { store.providers[i].accountId ?? "" }, set: { store.providers[i].accountId = $0; store.touchState() })).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } else {
                        TextField("Base URL", text: Binding(get: { store.providers[i].baseUrl }, set: { store.providers[i].baseUrl = $0; store.touchState() })).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    }
                    if preset.id == "custom" {
                        Picker("API shape", selection: Binding(get: { store.providers[i].apiMode }, set: { store.providers[i].apiMode = $0; store.touchState() })) { ForEach(ApiMode.allCases) { Text($0.label).tag($0) } }
                    } else if preset.id != "anthropic" {
                        Picker("API shape", selection: Binding(get: { store.providers[i].apiMode }, set: { store.providers[i].apiMode = $0; store.touchState() })) { ForEach([ApiMode.responses, .chat]) { Text($0.label).tag($0) } }
                    }
                    SecureField(preset.keyOptional ? "API key (optional)" : "API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: key) { _, v in store.providers[i].apiKey = v }
                    if !preset.keyUrl.isEmpty, let u = URL(string: preset.keyUrl) {
                        Link(destination: u) { Label(preset.keyOptional ? "Get \(preset.name)" : "Create an API key", systemImage: "arrow.up.right.square") }
                    }
                    if !preset.hint.isEmpty { Text(preset.hint).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Models") {
                    Button {
                        Task {
                            loading = true; status = nil
                            do {
                                let list = try await fetchModels(store.providers[i])
                                store.providers[i].models = list; store.touchState()
                                status = "Found \(list.count) models"
                                if store.settings.providerId == store.providers[i].id && store.settings.model == nil { store.settings.model = list.first?.id; store.saveSettings() }
                                if store.settings.providerId == nil { store.settings.providerId = store.providers[i].id; store.settings.model = list.first?.id; store.saveSettings() }
                            } catch { status = error.localizedDescription }
                            loading = false
                        }
                    } label: { HStack { Label("Fetch models", systemImage: "arrow.triangle.2.circlepath"); Spacer(); if loading { ProgressView() } } }
                    if let status { Text(status).font(.footnote).foregroundStyle(status.hasPrefix("Found") || status.hasPrefix("Signed") ? .green : .red) }
                    Toggle("Always send reasoning options", isOn: Binding(get: { store.providers[i].forceReasoning ?? false }, set: { store.providers[i].forceReasoning = $0; store.touchState() }))
                }
                Section("\(store.providers[i].models.count) models") {
                    ForEach(store.providers[i].models.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }.prefix(300)) { m in
                        HStack(spacing: 10) { ModelIconView(model: m.id, provider: store.providers[i], size: 24); VStack(alignment: .leading, spacing: 3) { Text(m.id).font(.system(size: 14)); ModelBadges(model: m, provider: store.providers[i]) } }
                    }
                }
            }
            .searchable(text: $search, prompt: "Filter models")
            .navigationTitle(store.providers[i].name).navigationBarTitleDisplayMode(.inline)
            .onAppear { key = store.providers[i].apiKey }
        }
    }
}

struct DefaultModelView: View {
    @Environment(Store.self) private var store
    var body: some View {
        @Bindable var store = store
        Form {
            Picker("Provider", selection: Binding(get: { store.settings.providerId ?? "" }, set: { store.settings.providerId = $0.isEmpty ? nil : $0; store.settings.model = store.provider($0)?.models.first?.id; store.saveSettings() })) {
                Text("None").tag("")
                ForEach(store.providers) { Text($0.name).tag($0.id) }
            }
            if let p = store.provider(store.settings.providerId) {
                Picker("Model", selection: Binding(get: { store.settings.model ?? "" }, set: { store.settings.model = $0; store.saveSettings() })) {
                    ForEach(p.models) { Text($0.id).tag($0.id) }
                }
            }
        }.navigationTitle("Default model")
    }
}

struct SystemPromptView: View {
    @Environment(Store.self) private var store
    var body: some View {
        @Bindable var store = store
        Form {
            Section(footer: Text("Added to the start of every conversation.")) { TextEditor(text: $store.settings.systemPrompt).frame(minHeight: 220) }
        }.navigationTitle("System prompt").onDisappear { store.saveSettings() }
    }
}

// MARK: - Tools

struct ToolsView: View {
    @Environment(Store.self) private var store
    @State private var tavily = ""
    @State private var freestyle = ""
    var body: some View {
        @Bindable var store = store
        Form {
            Section(header: Text("Web search"), footer: Text("Search uses Tavily. Create a key at tavily.com. The AI can also open pages to read them.")) {
                Toggle("Enable web search", isOn: $store.settings.searchEnabled)
                SecureField("Tavily API key", text: $tavily).textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: tavily) { _, v in store.settings.tavilyKey = v }
                Link("Get a Tavily key", destination: URL(string: "https://app.tavily.com/home")!)
                Picker("Depth", selection: $store.settings.searchDepth) { Text("Basic").tag("basic"); Text("Advanced").tag("advanced") }
                Stepper("Results: \(store.settings.maxResults)", value: $store.settings.maxResults, in: 1...10)
            }
            Section(footer: Text("After each reply the model suggests a few questions you can tap. Uses one extra short request per reply.")) {
                Toggle("Follow-up suggestions", isOn: $store.settings.followUps)
            }
            Section(header: Text("Notifications"), footer: Text("When the app is not in front: a notification when the AI finishes a reply, and when it asks you a question. The app gets a short extra time to finish after you leave it.")) {
                Toggle("Notifications", isOn: Binding(get: { store.settings.notifyEnabled }, set: { v in store.settings.notifyEnabled = v; if v { Task { _ = await Notifier.shared.ensurePermission() } } }))
                Toggle("When a reply finishes", isOn: $store.settings.notifyOnFinish).disabled(!store.settings.notifyEnabled)
                Toggle("When the AI asks me something", isOn: $store.settings.notifyOnApproval).disabled(!store.settings.notifyEnabled)
                Toggle("Sound", isOn: $store.settings.notifySound).disabled(!store.settings.notifyEnabled)
            }
            Section(header: Text("Artifacts"), footer: Text("Web pages, SVGs, diagrams, documents and code files the AI makes open in their own view.")) {
                Toggle("Enable artifacts", isOn: $store.settings.artifactsEnabled)
            }
            Section(header: Text("Image generation"), footer: Text("Uses the provider's /images/generations endpoint, for example OpenAI's gpt-image-1.")) {
                Toggle("Enable image generation", isOn: $store.settings.imageEnabled)
                Picker("Provider", selection: Binding(get: { store.settings.imageProviderId ?? "" }, set: { store.settings.imageProviderId = $0.isEmpty ? nil : $0 })) {
                    Text("Automatic (OpenAI)").tag("")
                    ForEach(store.providers) { Text($0.name).tag($0.id) }
                }
                TextField("Model", text: $store.settings.imageModel).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Section(header: Text("Video generation"), footer: Text("The AI can make short clips. Gemini models (gemini-omni-…) reply directly; Sora-style /videos APIs are polled until done. Clips take minutes.")) {
                Toggle("Enable video generation", isOn: $store.settings.videoEnabled)
                Picker("Provider", selection: Binding(get: { store.settings.videoProviderId ?? "" }, set: { store.settings.videoProviderId = $0.isEmpty ? nil : $0 })) {
                    Text("Automatic").tag("")
                    ForEach(store.providers) { Text($0.name).tag($0.id) }
                }
                TextField("Model", text: $store.settings.videoModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("Shape", selection: $store.settings.videoAspect) { Text("Let the AI choose").tag("auto"); Text("Landscape").tag("landscape"); Text("Portrait").tag("portrait") }
                Stepper("Length: \(store.settings.videoSeconds)s", value: $store.settings.videoSeconds, in: 3...15)
                Picker("Resolution (Gemini)", selection: $store.settings.videoResolution) { Text("720p").tag("720p"); Text("1080p").tag("1080p") }
            }
            Section(header: Text("Sandbox"), footer: Text("Gives the AI its own Linux computer per chat (Freestyle, freestyle.sh): run code, install packages, build and publish small apps. Create an API key at freestyle.sh.")) {
                Toggle("Enable sandbox", isOn: $store.settings.sandboxEnabled)
                SecureField("Freestyle API key", text: $freestyle).textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: freestyle) { _, v in store.settings.sandboxKey = v }
                Link("Get a Freestyle key", destination: URL(string: "https://www.freestyle.sh")!)
                Toggle("Pause after each reply", isOn: $store.settings.sandboxSleep)
                Stepper("Idle shutdown: \(store.settings.sandboxIdleMinutes) min", value: $store.settings.sandboxIdleMinutes, in: 0...240, step: 5)
                Stepper("Delete after: \(store.settings.sandboxTtlHours == 0 ? "never" : "\(store.settings.sandboxTtlHours) h")", value: $store.settings.sandboxTtlHours, in: 0...720, step: 6)
                TextField("Snapshot ID (optional)", text: $store.settings.sandboxSnapshot).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        }
        .navigationTitle("Tools")
        .onAppear { tavily = store.settings.tavilyKey; freestyle = store.settings.sandboxKey }
        .onDisappear { store.saveSettings() }
    }
}

// MARK: - Memory

struct MemoryView: View {
    @Environment(Store.self) private var store
    @State private var newText = ""
    var body: some View {
        @Bindable var store = store
        List {
            Section(footer: Text("Memory carries facts about you across every chat. With auto-save on, the AI adds to it as you chat.")) {
                Toggle("Use memory", isOn: $store.settings.memoryEnabled)
                Toggle("Let the AI save memories", isOn: $store.settings.memoryAuto)
            }
            Section("Add") {
                HStack { TextField("Something to remember", text: $newText); Button("Add") {
                    let t = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { store.memories.append(Memory(text: t)); newText = ""; store.touchState() }
                }.disabled(newText.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            Section("\(store.memories.count) memories") {
                ForEach($store.memories) { $m in
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("Memory", text: $m.text, axis: .vertical).onSubmit { m.updatedAt = nowTs(); store.touchState() }
                        Text(m.source == "ai" ? "Saved by the AI" : "Added by you").font(.caption2).foregroundStyle(.secondary)
                    }
                }.onDelete { store.memories.remove(atOffsets: $0); store.touchState() }
            }
        }
        .navigationTitle("Memory")
        .toolbar { EditButton() }
        .onDisappear { store.touchState() }
    }
}

// MARK: - Prompts

struct PromptsView: View {
    @Environment(Store.self) private var store
    @State private var editing: Prompt?
    var body: some View {
        List {
            Section(footer: Text("Type /command in the message box. Use {text} for what you type after the command, and {name: default} for other fields.")) {
                ForEach(store.prompts) { p in
                    Button { editing = p } label: { VStack(alignment: .leading, spacing: 3) { HStack(spacing: 8) { SlashChip(slash: p.slash); Text(p.name).foregroundStyle(.primary) }; Text(PromptEngine.preview(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2) } }
                }.onDelete { store.prompts.remove(atOffsets: $0); store.touchState() }
            }
            Button("Restore default prompts") {
                for d in DEFAULT_PROMPTS where !store.prompts.contains(where: { $0.id == d.id }) { store.prompts.append(d) }
                store.touchState()
            }
        }
        .navigationTitle("Prompts")
        .toolbar { Button { editing = Prompt(name: "", slash: "", text: "{text}") } label: { Image(systemName: "plus") } }
        .sheet(item: $editing) { p in PromptEditor(prompt: p) }
    }
}

// MARK: - Projects

struct ProjectsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Project?
    var body: some View {
        NavigationStack {
            List {
                Section(footer: Text("A project groups chats and gives them shared instructions.")) {
                    ForEach(store.projects) { p in
                        Button { editing = p } label: { VStack(alignment: .leading) { Text(p.name).foregroundStyle(.primary); if !p.instructions.isEmpty { Text(p.instructions).font(.caption).foregroundStyle(.secondary).lineLimit(2) } } }
                    }.onDelete { idx in
                        for i in idx { let id = store.projects[i].id; for c in store.chats where c.projectId == id { if let ci = store.chatIndex(c.id) { store.chats[ci].projectId = nil; store.touch(c.id) } } }
                        store.projects.remove(atOffsets: idx); store.touchState()
                    }
                }
            }
            .navigationTitle("Projects").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button { editing = Project(name: "") } label: { Image(systemName: "plus") } }
            }
            .sheet(item: $editing) { p in ProjectEditor(project: p) }
        }
    }
}

struct ProjectEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var project: Project
    @State private var showFiles = false
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $project.name)
                Section("Instructions") { TextEditor(text: $project.instructions).frame(minHeight: 180) }
                Section(header: Text("Files"), footer: Text("PDFs and documents every chat in this project can search.")) {
                    ForEach(KbStore.shared.files.filter { $0.projectId == project.id }) { f in Text(f.name).font(.subheadline) }
                        .onDelete { idx in let mine = KbStore.shared.files.filter { $0.projectId == project.id }; KbStore.shared.remove(idx.map { mine[$0].id }) }
                    Button { showFiles = true } label: { Label(KbStore.shared.busy ?? "Add file", systemImage: "plus") }.disabled(KbStore.shared.busy != nil)
                }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
                guard case .success(let urls) = r else { return }
                Task { for u in urls { do { try await KbStore.shared.index(url: u, settings: store.settings, providers: store.providers, projectId: project.id) } catch { store.note((error as? ApiError)?.message ?? error.localizedDescription) } } }
            }
            .navigationTitle("Project").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") {
                    if let i = store.projects.firstIndex(where: { $0.id == project.id }) { store.projects[i] = project } else { store.projects.append(project) }
                    store.touchState(); dismiss()
                }.disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
    }
}

// MARK: - Advanced

struct AdvancedView: View {
    @Environment(Store.self) private var store

    struct P: Identifiable { var id: String; var label: String; var api: String; var lo: Double; var hi: Double; var step: Double; var start: Double; var info: String; var works: String; var kp: WritableKeyPath<AdvancedSettings, Double?> }
    let params: [P] = [
        P(id: "t", label: "Temperature", api: "temperature", lo: 0, hi: 2, step: 0.05, start: 1, info: "How adventurous the wording is. Lower values give focused, predictable replies, good for facts and code. Higher values give more varied, creative ones; very high values can turn into nonsense.", works: "Not sent to Anthropic. Many reasoning models reject it.", kp: \.temperature),
        P(id: "p", label: "Top P", api: "top_p", lo: 0, hi: 1, step: 0.01, start: 1, info: "Limits each next word to the most likely choices that together add up to this probability. 0.1 only considers a few very likely words; 1 considers them all. It does a similar job to temperature, so usually change one or the other.", works: "Not sent to Anthropic. Many reasoning models reject it.", kp: \.topP),
        P(id: "k", label: "Top K", api: "top_k", lo: 1, hi: 200, step: 1, start: 40, info: "Limits each next word to this many of the most likely choices. Lower is more predictable; higher allows more variety.", works: "Only over Chat Completions, and not to OpenAI, Google or Groq. Mostly for OpenRouter and local models.", kp: \.topK),
        P(id: "m", label: "Maximum reply length", api: "max tokens", lo: 256, hi: 64000, step: 256, start: 4096, info: "The most tokens (pieces of words, about 4 characters each in English) the model may write in one response. A reply that reaches it is cut off. On many reasoning models, hidden thinking counts too. It does not make replies longer.", works: "Works with every API format, up to the model's own limit.", kp: \.maxTokens),
        P(id: "f", label: "Frequency penalty", api: "frequency_penalty", lo: -2, hi: 2, step: 0.1, start: 0, info: "Discourages repeating words in proportion to how often they have already appeared. Positive values reduce repetition; negative values encourage it.", works: "Chat Completions only, and not sent to Google or Groq.", kp: \.frequencyPenalty),
        P(id: "pr", label: "Presence penalty", api: "presence_penalty", lo: -2, hi: 2, step: 0.1, start: 0, info: "Discourages any word that has already appeared, however often. Positive values nudge the model towards new words and topics.", works: "Chat Completions only, and not sent to Google or Groq.", kp: \.presencePenalty),
    ]

    var body: some View {
        @Bindable var store = store
        Form {
            Section(footer: Text("Off by default: each model uses its own defaults. Only values you set are sent, and never to a provider that is known to reject them.")) {
                Toggle("Use custom model settings", isOn: $store.settings.advanced.enabled)
            }
            if store.settings.advanced.enabled {
                ForEach(params) { p in
                    Section {
                        let v = store.settings.advanced[keyPath: p.kp]
                        Toggle(isOn: Binding(get: { v != nil }, set: { store.settings.advanced[keyPath: p.kp] = $0 ? p.start : nil })) {
                            VStack(alignment: .leading) { Text(p.label); Text(p.api).font(.caption).foregroundStyle(.secondary) }
                        }
                        if let v {
                            HStack {
                                Slider(value: Binding(get: { v }, set: { store.settings.advanced[keyPath: p.kp] = $0 }), in: p.lo...p.hi, step: p.step)
                                Text(p.step >= 1 ? String(Int(v)) : String(format: "%.2f", v)).monospacedDigit().frame(width: 56, alignment: .trailing)
                            }
                        }
                        Text(p.info).font(.footnote).foregroundStyle(.secondary)
                        Text(p.works).font(.footnote).foregroundStyle(.tertiary)
                    }
                }
                Button("Reset all") { store.settings.advanced = AdvancedSettings(enabled: true) }
            }
        }
        .navigationTitle("Advanced")
        .onDisappear { store.saveSettings() }
    }
}

// MARK: - Appearance

struct AppearanceView: View {
    @Environment(Store.self) private var store
    var body: some View {
        @Bindable var store = store
        Form {
            Picker("Theme", selection: $store.settings.theme) { Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }.pickerStyle(.segmented)
            Section("Accent") {
                HStack(spacing: 14) {
                    ForEach(ACCENTS, id: \.0) { a in
                        Circle().fill(color(hex: a.1)).frame(width: 34, height: 34)
                            .overlay { if store.settings.accent == a.0 { Image(systemName: "checkmark").foregroundStyle(.white).font(.footnote.bold()) } }
                            .onTapGesture { store.settings.accent = a.0 }
                    }
                }
            }
            Section("Text") {
                Picker("Font", selection: $store.settings.fontDesign) { Text("System").tag("default"); Text("Rounded").tag("rounded"); Text("Serif").tag("serif"); Text("Mono").tag("mono") }
                HStack { Text("A").font(.footnote); Slider(value: $store.settings.fontScale, in: 0.8...1.4, step: 0.05); Text("A").font(.title3) }
                Text("The quick brown fox jumps over the lazy dog.").font(bodyFont(store.settings, 16))
            }
        }
        .navigationTitle("Appearance")
        .onDisappear { store.saveSettings() }
        .onChange(of: store.settings.theme) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.accent) { _, _ in store.saveSettings() }
    }
}

// MARK: - Usage


// MARK: - Sync

struct SyncView: View {
    @Environment(Store.self) private var store
    @State private var url = ""
    @State private var email = ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var error: String?
    @State private var pass = ""
    @State private var confirmDelete = false

    var body: some View {
        let s = store.syncer
        Form {
            if !s.signedIn {
                Section("Sign in") {
                    TextField("Sync server", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Email", text: $email).textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                    if sent {
                        TextField("Code from your email", text: $code).keyboardType(.numberPad)
                        Button { run { try await s.verify(url: url, email: email, code: code) } } label: { Text(busy ? "Checking…" : "Sign in") }.disabled(code.isEmpty || busy)
                    }
                    Button { run { try await s.requestCode(url: url, email: email); sent = true } } label: { Text(sent ? "Send a new code" : "Email me a code") }.disabled(email.isEmpty || busy)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                Section { Text("Uses the same account and server as the website, so your chats, providers, MCP servers, memories and settings show up on both.").font(.footnote).foregroundStyle(.secondary) }
            } else {
                Section("Account") {
                    LabeledContent("Signed in", value: s.cfg.email)
                    LabeledContent("Status", value: s.phase == "syncing" ? "Syncing…" : s.phase == "error" ? "Error" : "Up to date")
                    if let m = s.message { Text(m).font(.footnote).foregroundStyle(.red) }
                    if let t = s.cfg.lastSyncAt { LabeledContent("Last sync", value: Date(timeIntervalSince1970: t).formatted(.relative(presentation: .named))) }
                    if let u = s.cfg.used, let q = s.cfg.quota, q > 0 {
                        LabeledContent("Cloud space", value: "\(ByteCountFormatter.string(fromByteCount: Int64(u), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(q), countStyle: .file))")
                    }
                    Button("Sync now") { Task { await s.syncNow(); error = nil } }.disabled(s.phase == "syncing")
                    Toggle("Sync automatically", isOn: Binding(get: { s.cfg.auto }, set: { s.cfg.auto = $0; s.saveCfg() }))
                }
                Section {
                    SecureField("Passphrase (optional)", text: $pass)
                    Button("Save passphrase") { s.cfg.passphrase = pass; s.passphraseChanged() }
                } header: { Text("End-to-end encryption") } footer: {
                    Text("Same passphrase as on the web. With one set, everything is encrypted on this device before upload.")
                }
                Section {
                    Button("Sign out", role: .destructive) { Task { await s.signOut() } }
                    Button("Delete my cloud data", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle("Sync")
        .onAppear { url = s.cfg.url; email = s.cfg.email; pass = s.cfg.passphrase }
        .confirmationDialog("Delete everything stored in the cloud and sign out? Data on your devices stays.", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete cloud data", role: .destructive) { run { try await s.deleteCloudData() } }
        }
    }

    private func run(_ f: @escaping () async throws -> Void) {
        busy = true; error = nil
        Task {
            do { try await f() } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
            busy = false
        }
    }
}


struct CompareSetupView: View {
    @Environment(Store.self) private var store
    var body: some View {
        Form {
            Section {
                Toggle("Compare mode", isOn: Binding(get: { store.settings.compareEnabled }, set: { store.setCompare($0) }))
                Toggle("Deep research", isOn: Binding(get: { store.settings.deepResearch }, set: { store.settings.deepResearch = $0; store.saveSettings() }))
            } footer: { Text("Compare sends each message to the models ticked below (2 to 4) and shows the replies side by side. Deep research runs many searches and writes a cited report; it needs web search with a Tavily key.") }
            ForEach(store.providers) { p in
                Section(p.name) {
                    ForEach(p.models) { m in
                        let c = CompareModel(providerId: p.id, model: m.id)
                        Button {
                            if let i = store.settings.compareModels.firstIndex(of: c) { store.settings.compareModels.remove(at: i) }
                            else if store.settings.compareModels.count < 4 { store.settings.compareModels.append(c) }
                            store.saveSettings()
                        } label: {
                            HStack { Text(m.id).foregroundStyle(.primary); Spacer(); if store.settings.compareModels.contains(c) { Image(systemName: "checkmark").foregroundStyle(.tint) } }
                        }
                    }
                }
            }
        }
        .navigationTitle("Compare models")
    }
}
