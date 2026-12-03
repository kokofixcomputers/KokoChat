import Foundation
import SwiftUI
import UIKit

enum Persistence {
    static let root: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("KokoChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let chatsDir: URL = {
        let u = root.appendingPathComponent("chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let attachmentsDir: URL = {
        let u = root.appendingPathComponent("attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var stateFile: URL { root.appendingPathComponent("state.json") }
}

struct AppState: Codable {
    var providers: [Provider] = []
    var projects: [Project] = []
    var memories: [Memory] = []
    var prompts: [Prompt] = DEFAULT_PROMPTS
    var usage: [UsageRecord] = []
}

@Observable @MainActor
final class Store {
    var providers: [Provider] = []
    var projects: [Project] = []
    var memories: [Memory] = []
    var prompts: [Prompt] = DEFAULT_PROMPTS
    var usage: [UsageRecord] = []
    var chats: [Chat] = []
    var settings = Settings()
    var activeChatId: String? { didSet { if activeChatId != oldValue { host.chatOpened(activeChatId) } } }
    var plugins: [PluginRecord] = []
    var pluginStorage: [String: [String: JSON]] = [:]
    @ObservationIgnored let host = PluginHost()
    @ObservationIgnored let syncer = Syncer()
    private var pluginsDirty = false
    var running: Set<String> = []
    var appActive = true
    /// tool-call blocks created while the model is still streaming: message id -> provider call index -> block id
    var liveCalls: [String: [Int: String]] = [:]
    var askWaiters: [String: CheckedContinuation<[String: String]?, Never>] = [:]
    var tasks: [String: Task<Void, Never>] = [:]
    var toast: String?

    private var dirty: Set<String> = []
    private var saveTask: Task<Void, Never>?
    private var stateDirty = false

    init() { load(); host.store = self; host.reconcile(); syncer.store = self; syncer.load() }

    // MARK: Persistence

    func load() {
        if let d = try? Data(contentsOf: Persistence.stateFile), let s = try? JSONDecoder().decode(AppState.self, from: d) {
            providers = s.providers; projects = s.projects; memories = s.memories; prompts = s.prompts; usage = s.usage
        }
        if let d = try? Data(contentsOf: Persistence.root.appendingPathComponent("plugins.json")), let f = try? JSONDecoder().decode(PluginsFile.self, from: d) { plugins = f.plugins; pluginStorage = f.storage }
        for i in prompts.indices where prompts[i].fields == nil {
            if let d = DEFAULT_PROMPTS.first(where: { $0.id == prompts[i].id }), d.fields != nil { prompts[i].fields = d.fields; prompts[i].text = d.text }
        }
        if let d = try? Data(contentsOf: Persistence.root.appendingPathComponent("settings.json")) { settings = Settings.load(d) }
        let files = (try? FileManager.default.contentsOfDirectory(at: Persistence.chatsDir, includingPropertiesForKeys: nil)) ?? []
        var loaded: [Chat] = []
        for f in files where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), var c = try? JSONDecoder().decode(Chat.self, from: d) {
                // a reply cut off by the app closing
                for i in c.messages.indices where c.messages[i].status == "streaming" { c.messages[i].status = "stopped" }
                loaded.append(c)
            }
        }
        chats = loaded.sorted { $0.updatedAt > $1.updatedAt }
    }

    func touch(_ chatId: String) { dirty.insert(chatId); scheduleSave() }
    func touchState() { stateDirty = true; scheduleSave() }
    func touchPlugins() { pluginsDirty = true; scheduleSave() }

    private func scheduleSave() {
        syncer.changed()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            self?.flush()
        }
    }

    func flush() {
        let enc = JSONEncoder()
        if stateDirty {
            let s = AppState(providers: providers, projects: projects, memories: memories, prompts: prompts, usage: Array(usage.suffix(3000)))
            if let d = try? enc.encode(s) { try? d.write(to: Persistence.stateFile, options: .atomic) }
            if let d = try? enc.encode(settings) { try? d.write(to: Persistence.root.appendingPathComponent("settings.json"), options: .atomic) }
            stateDirty = false
        }
        if pluginsDirty {
            if let d = try? enc.encode(PluginsFile(plugins: plugins, storage: pluginStorage)) { try? d.write(to: Persistence.root.appendingPathComponent("plugins.json"), options: .atomic) }
            pluginsDirty = false
        }
        for id in dirty {
            let f = Persistence.chatsDir.appendingPathComponent("\(id).json")
            if let c = chats.first(where: { $0.id == id }), let d = try? enc.encode(c) { try? d.write(to: f, options: .atomic) }
            else { try? FileManager.default.removeItem(at: f) }
        }
        dirty.removeAll()
    }

    // MARK: Lookups

    func chatIndex(_ id: String) -> Int? { chats.firstIndex { $0.id == id } }
    func chat(_ id: String?) -> Chat? { id.flatMap { i in chats.first { $0.id == i } } }
    func provider(_ id: String?) -> Provider? { providers.first { $0.id == id } }

    func effectiveProvider(for chat: Chat?) -> Provider? {
        provider(chat?.providerId) ?? provider(settings.providerId) ?? providers.first { !$0.models.isEmpty } ?? providers.first
    }
    func effectiveModel(for chat: Chat?, provider p: Provider?) -> String? {
        if let m = chat?.model, chat?.providerId == p?.id || chat?.providerId == nil { return m }
        if let m = settings.model, settings.providerId == p?.id { return m }
        return p?.models.first?.id
    }

    func mutate(_ chatId: String, _ msgId: String, _ f: (inout Message) -> Void) {
        guard let ci = chatIndex(chatId), let mi = chats[ci].messages.firstIndex(where: { $0.id == msgId }) else { return }
        f(&chats[ci].messages[mi])
    }

    func saveSettings() { touchState() }

    // MARK: Plugins

    func installPlugin(_ r: PluginRecord) {
        if let i = plugins.firstIndex(where: { $0.id == r.id }) { plugins[i] = r } else { plugins.append(r) }
        touchPlugins(); host.reconcile()
    }
    func removePlugin(_ id: String) {
        plugins.removeAll { $0.id == id }; pluginStorage[id] = nil
        touchPlugins(); host.reconcile()
    }
    func patchPlugin(_ id: String, _ f: (inout PluginRecord) -> Void) {
        guard let i = plugins.firstIndex(where: { $0.id == id }) else { return }
        let before = plugins[i]
        f(&plugins[i])
        touchPlugins()
        if before.enabled != plugins[i].enabled || before.source != plugins[i].source { host.reconcile() }
        else if before.values != plugins[i].values { host.pushValues(id) }
    }

    // MARK: Chats

    @discardableResult
    func newChat(projectId: String? = nil) -> Chat {
        var c = Chat()
        c.projectId = projectId
        c.providerId = settings.providerId
        c.model = settings.model
        chats.insert(c, at: 0)
        activeChatId = c.id
        touch(c.id)
        return c
    }

    func goHome() { activeChatId = nil }

    func deleteChat(_ id: String) {
        if chat(id)?.remote == nil { stop(id) }
        KbStore.shared.removeForChat(id)
        chats.removeAll { $0.id == id }
        if activeChatId == id { activeChatId = nil }
        touch(id)
    }

    func renameChat(_ id: String, _ title: String) {
        guard let i = chatIndex(id) else { return }
        chats[i].title = title.isEmpty ? "New chat" : title
        chats[i].titled = true
        touch(id)
    }

    func togglePin(_ id: String) {
        guard let i = chatIndex(id) else { return }
        chats[i].pinned.toggle()
        touch(id)
    }

    func setModel(chatId: String?, provider: Provider, model: String) {
        if let id = chatId, let r = chat(id)?.remote {
            if let ci = chatIndex(id) { chats[ci].providerId = provider.id; chats[ci].model = model }
            RemoteClient.shared.bind(self)
            RemoteClient.shared.modelPinned[id] = Date()
            Task { try? await RemoteClient.shared.command(r.hostId, ["t": "model", "chatId": id, "providerId": provider.id, "model": model]) }
            return
        }
        if let id = chatId, let i = chatIndex(id) { chats[i].providerId = provider.id; chats[i].model = model; touch(id) }
        settings.providerId = provider.id
        settings.model = model
        touchState()
    }

    func fork(chatId: String, upTo messageId: String) {
        guard let c = chat(chatId), let idx = c.messages.firstIndex(where: { $0.id == messageId }) else { return }
        var n = c
        n.id = uid()
        n.title = "Fork of \(c.title)"
        n.messages = Array(c.messages[...idx]).map { var m = $0; m.id = uid(); return m }
        n.createdAt = nowTs(); n.updatedAt = nowTs(); n.pinned = false; n.forkedFrom = c.id
        chats.insert(n, at: 0)
        activeChatId = n.id
        touch(n.id)
    }

    func deleteMessage(chatId: String, messageId: String) {
        guard let i = chatIndex(chatId) else { return }
        chats[i].messages.removeAll { $0.id == messageId }
        chats[i].deleted = (chats[i].deleted ?? []) + [messageId]
        touch(chatId)
    }

    func clearAll() {
        for c in chats { stop(c.id) }
        let ids = chats.map(\.id)
        chats = []
        activeChatId = nil
        for id in ids { dirty.insert(id) }
        try? FileManager.default.removeItem(at: Persistence.attachmentsDir)
        _ = Persistence.attachmentsDir
        flush()
    }

    // MARK: Attachments

    func makeAttachment(image: UIImage) -> Attachment? {
        let maxSide: CGFloat = 1568
        var img = image
        let s = max(image.size.width, image.size.height)
        if s > maxSide {
            let k = maxSide / s
            let size = CGSize(width: image.size.width * k, height: image.size.height * k)
            img = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        guard let d = img.jpegData(compressionQuality: 0.85) else { return nil }
        let a = Attachment(name: "image.jpg", mime: "image/jpeg", kind: "image")
        try? d.write(to: a.url)
        return a
    }

    // MARK: Memory

    func memoryBlock(query: String) -> String {
        guard settings.memoryEnabled else { return "" }
        let list = memories.isEmpty ? "(nothing saved yet)" : memories.suffix(60).map { "- [\($0.id.prefix(8))] \($0.text)" }.joined(separator: "\n")
        var s = "# Long-term memory\nYou have a persistent memory that carries over between conversations, so the user never has to repeat themselves. What you know so far:\n\(list)"
        if settings.memoryAuto {
            s += "\n\nWhen the user reveals something durable and worth remembering (preferences, projects, people, facts about them), call memory_save alongside your normal answer, without asking first. One short third-person sentence. Use memory_forget when a memory is wrong or the user asks you to forget it."
        }
        return s
    }

    func note(_ text: String) {
        toast = text
        Task { try? await Task.sleep(nanoseconds: 2_200_000_000); if toast == text { toast = nil } }
    }

    func exportMarkdown(_ chat: Chat) -> String {
        var s = "# \(chat.title)\n\n"
        for m in chat.messages {
            s += m.role == "user" ? "## You\n\n\(m.text ?? "")\n\n" : "## Assistant\(m.model.map { " (\($0))" } ?? "")\n\n\(m.plainText)\n\n"
        }
        return s
    }
}
