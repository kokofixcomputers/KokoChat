import Foundation
import SwiftUI
import WebKit
import CryptoKit

// MARK: - Data

/// Any JSON value (plugin settings and storage can hold anything).
enum JSON: Codable, Hashable {
    case null, bool(Bool), num(Double), str(String), arr([JSON]), obj([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .num(n) }
        else if let s = try? c.decode(String.self) { self = .str(s) }
        else if let a = try? c.decode([JSON].self) { self = .arr(a) }
        else if let o = try? c.decode([String: JSON].self) { self = .obj(o) }
        else { self = .null }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .num(let n): try c.encode(n)
        case .str(let s): try c.encode(s)
        case .arr(let a): try c.encode(a)
        case .obj(let o): try c.encode(o)
        }
    }
    init(any: Any?) {
        guard let a = any, !(a is NSNull) else { self = .null; return }
        if let n = a as? NSNumber {
            self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .num(n.doubleValue)
        } else if let s = a as? String { self = .str(s) }
        else if let arr = a as? [Any] { self = .arr(arr.map { JSON(any: $0) }) }
        else if let d = a as? [String: Any] { self = .obj(d.mapValues { JSON(any: $0) }) }
        else { self = .null }
    }
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .num(let n): return n
        case .str(let s): return s
        case .arr(let a): return a.map { $0.any }
        case .obj(let o): return o.mapValues { $0.any }
        }
    }
    var isNull: Bool { if case .null = self { return true }; return false }
    var string: String {
        switch self {
        case .str(let s): return s
        case .num(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return ""
        }
    }
    var bool: Bool { if case .bool(let b) = self { return b }; return false }
    var double: Double? { if case .num(let n) = self { return n }; return nil }
}

struct PluginOption: Codable, Hashable { var value: String; var label: String }
struct PluginSetting: Codable, Hashable {
    var key: String
    var label: String
    var type: String          // boolean | string | number | select | textarea
    var def: JSON?
    var description: String?
    var options: [PluginOption]?
    var min: Double?
    var max: Double?
    var placeholder: String?
    enum CodingKeys: String, CodingKey { case key, label, type, def = "default", description, options, min, max, placeholder }
}
struct PluginToolInfo: Codable, Hashable { var name: String; var description: String }

/// An installed plugin. `source` is its JavaScript; the rest is what Settings shows without running it (same shape as the website's).
struct PluginRecord: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var version: String
    var description: String?
    var author: String?
    var source: String
    var enabled: Bool = true
    var toolsOff: [String] = []
    var values: [String: JSON] = [:]
    var settings: [PluginSetting] = []
    var tools: [PluginToolInfo] = []
    var installedAt: Double = nowTs()
    var permissions: [String]?
    var sourceUrl: String?
    var hash: String?

    func value(_ s: PluginSetting) -> JSON { values[s.key] ?? s.def ?? .null }
}

struct PluginMeta: Decodable {
    var id: String
    var name: String
    var version: String
    var description: String?
    var author: String?
    var permissions: [String]
    var settings: [PluginSetting]
    var tools: [PluginToolInfo]
}

struct PluginsFile: Codable {
    var plugins: [PluginRecord] = []
    var storage: [String: [String: JSON]] = [:]
}

let PLUGIN_PERMISSIONS: [(String, String)] = [
    ("ai", "Send prompts to your AI models (this uses your API credit)"),
    ("chat", "Send messages in your chats on your behalf"),
    ("network", "Make network requests to other websites"),
    ("storage", "Save data on this device"),
    ("notifications", "Show notifications"),
]
func permissionText(_ k: String) -> String { PLUGIN_PERMISSIONS.first { $0.0 == k }?.1 ?? k }

struct PluginFinding: Identifiable { var id: String; var text: String; var perm: String? }

/// A quick look at the code for things worth knowing before it runs (this does not make it safe: plugins are trusted code).
func scanPlugin(_ src: String) -> [PluginFinding] {
    func has(_ p: String) -> Bool { src.range(of: p, options: .regularExpression) != nil }
    var f: [PluginFinding] = []
    if has(#"\bfetch\s*\(|XMLHttpRequest|WebSocket|sendBeacon|EventSource"#) { f.append(.init(id: "net", text: "Makes network requests", perm: "network")) }
    if has(#"localStorage|sessionStorage|indexedDB|document\.cookie"#) { f.append(.init(id: "store", text: "Reads or writes browser storage directly", perm: "storage")) }
    if has(#"\.ai\.ask|\bai\s*\.\s*ask"#) { f.append(.init(id: "ai", text: "Sends prompts to your models", perm: "ai")) }
    if has(#"\.chat\.send"#) { f.append(.init(id: "chat", text: "Sends chat messages", perm: "chat")) }
    if has(#"Notification|\.ui\.notify"#) { f.append(.init(id: "notify", text: "Shows notifications", perm: "notifications")) }
    if has(#"\beval\s*\(|new\s+Function|import\s*\("#) { f.append(.init(id: "eval", text: "Runs code that it builds or downloads while running", perm: nil)) }
    if has(#"window\.koko|\bkoko\.(fs|shell|term|git)"#) { f.append(.init(id: "desktop", text: "Uses the desktop app bridge (files, terminal, commands), which is not available on iPhone", perm: nil)) }
    if has(#"__store|useStore|indexedDB"#) { f.append(.init(id: "appdata", text: "Reads the app's data directly", perm: nil)) }
    if has(#"navigator\.clipboard"#) { f.append(.init(id: "clip", text: "Reads or writes the clipboard", perm: nil)) }
    if has(#"document\.(body|querySelector|getElementById|createElement)\s*[.(]|innerHTML|insertAdjacentHTML"#) { f.append(.init(id: "dom", text: "Changes the page directly (beyond the places Koko gives it)", perm: nil)) }
    return f
}

func sha256Hex(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

// MARK: - What plugins draw

struct VOpt: Hashable { var v: String; var l: String }
/// One element (or piece of text) a plugin put on screen, read back from its DOM.
struct VNode: Identifiable, Hashable {
    var id: String
    var kind: String            // t (text) | e (element) | icon
    var text = ""
    var tag = ""
    var cls = ""
    var eid = 0
    var value = ""
    var ph = ""
    var type = ""
    var checked = false
    var dis = false
    var title = ""
    var opts: [VOpt] = []
    var kids: [VNode] = []

    init(_ any: Any, _ idx: Int) {
        let d = any as? [String: Any] ?? [:]
        kind = d["k"] as? String ?? "t"
        if kind == "t" { text = d["v"] as? String ?? ""; id = "t\(idx)"; return }
        eid = (d["id"] as? NSNumber)?.intValue ?? idx
        id = "e\(eid)"
        tag = d["tag"] as? String ?? ""; cls = d["cls"] as? String ?? ""
        value = d["v"] as? String ?? ""; ph = d["ph"] as? String ?? ""; type = d["type"] as? String ?? ""
        checked = d["checked"] as? Bool ?? false; dis = d["dis"] as? Bool ?? false; title = d["title"] as? String ?? ""
        opts = (d["opts"] as? [[String: Any]] ?? []).map { VOpt(v: $0["v"] as? String ?? "", l: $0["l"] as? String ?? "") }
        kids = (d["kids"] as? [Any] ?? []).enumerated().map { VNode($1, $0) }
    }
    var plain: String {
        kind == "t" ? text : kids.map(\.plain).joined()
    }
}

struct VView: Identifiable {
    var id: String { vid }
    var vid: String
    var key: String
    var slot: String
    var mid: String
    var pid: String
    var tree: [VNode]
}
struct PModal: Identifiable { var id: String; var vid: String; var pid: String; var title: String; var actions: [PAction] }
struct PAction: Hashable { var label: String; var primary: Bool; var danger: Bool }
struct PPanel: Identifiable, Hashable { var pid: String; var id: String; var title: String; var icon: String; var key: String { pid + "/" + id } }
struct PanelSession: Identifiable { var id: String { vid }; var vid: String; var pid: String; var title: String }
struct PluginToolSpec { var pid: String; var name: String; var description: String; var params: [String: Any] }

// MARK: - Host

@MainActor
final class ScriptProxy: NSObject, WKScriptMessageHandler {
    weak var host: PluginHost?
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let b = message.body
        host?.handle(b)
    }
}

/// Runs plugins. They live in a hidden web view that exposes the same `api` the website gives them.
@Observable @MainActor
final class PluginHost: NSObject {
    @ObservationIgnored weak var store: Store?
    @ObservationIgnored private var web: WKWebView?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let proxy = ScriptProxy()
    @ObservationIgnored private var activeSources: [String: String] = [:]

    var errors: [String: String] = [:]
    var running: Set<String> = []
    var liveTools: [String: [PluginToolSpec]] = [:]
    var views: [String: VView] = [:]
    var modals: [PModal] = []
    var panels: [PPanel] = []
    var panelSession: PanelSession?
    var mountSlots: Set<String> = []
    var hooks: [String: Int] = [:]

    var hasBeforeSend: Bool { hooks.values.contains { $0 > 0 } }

    // MARK: lifecycle

    func start() {
        guard web == nil else { return }
        proxy.host = self
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(proxy, name: "k")
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: cfg)
        w.alpha = 0.01
        w.isUserInteractionEnabled = false
        if let win = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.windows.first { win.addSubview(w) }
        web = w
        w.loadHTMLString(PluginJS.page, baseURL: URL(string: "https://koko.plugins.local"))
    }

    func whenReady() async {
        start()
        if ready { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func becameReady() {
        ready = true
        for js in queue { web?.evaluateJavaScript(js) { _, e in if let e { print("plugin js:", e) } } }
        queue = []
        for w in waiters { w.resume() }
        waiters = []
        pushCtx()
    }

    private func eval(_ js: String) {
        if ready { web?.evaluateJavaScript(js) { _, e in if let e { print("plugin js:", e) } } } else { queue.append(js); start() }
    }

    private func lit(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]), let s = String(data: d, encoding: .utf8) else { return "null" }
        return s
    }

    /// Start or stop plugins so they match what is installed and enabled.
    func reconcile() {
        guard let store else { return }
        let recs = store.plugins
        if recs.isEmpty && web == nil { return }
        start()
        for (id, src) in activeSources {
            if let r = recs.first(where: { $0.id == id }), r.enabled, r.source == src { continue }
            deactivate(id)
        }
        for r in recs where r.enabled && activeSources[r.id] == nil { activate(r) }
    }

    private func activate(_ r: PluginRecord) {
        guard let store else { return }
        activeSources[r.id] = r.source
        let rec: [String: Any] = [
            "id": r.id, "source": r.source,
            "values": r.values.mapValues { $0.any },
            "permissions": r.permissions ?? [],
            "storage": (store.pluginStorage[r.id] ?? [:]).mapValues { $0.any },
        ]
        eval("__k.setCtx(\(lit(ctxDict()))); __k.activate(\(lit(rec))); null")
    }

    private func deactivate(_ id: String) {
        activeSources[id] = nil
        ThemeOverrides.shared.clear(id)
        eval("__k.deactivate(\(lit(id)))")
    }

    func pushValues(_ id: String) {
        guard let r = store?.plugins.first(where: { $0.id == id }), activeSources[id] != nil else { return }
        eval("__k.setValues(\(lit(id)), \(lit(r.values.mapValues { $0.any })))")
    }

    private func ctxDict() -> [String: Any] {
        guard let store else { return [:] }
        let models = store.providers.flatMap { p in p.models.map { ["providerId": p.id, "provider": p.name, "model": $0.id] } }
        var chat: Any = NSNull()
        if let c = store.chat(store.activeChatId) { chat = ["id": c.id, "title": c.title, "mode": "chat", "messageCount": c.messages.count] }
        let dark = store.settings.theme == "dark" || (store.settings.theme != "light" && UITraitCollection.current.userInterfaceStyle == .dark)
        return ["models": models, "chat": chat, "theme": dark ? "dark" : "light"]
    }
    func pushCtx() { if ready { eval("__k.setCtx(\(lit(ctxDict())))") } }

    func chatOpened(_ id: String?) {
        pushCtx()
        if let id { emit("chat:opened", ["chatId": id]) }
    }

    // MARK: talking to plugins

    func emit(_ event: String, _ payload: [String: Any]) {
        guard !activeSources.isEmpty else { return }
        eval("__k.emit(\(lit(event)), \(lit(payload)))")
    }

    func parse(_ source: String) async throws -> PluginMeta {
        await whenReady()
        let r = try await web?.evaluateJavaScript("__k.parse(\(lit(source)))") as? String
        guard let d = r?.data(using: .utf8), let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw PluginError("The plugin could not be read.") }
        if o["ok"] as? Bool != true { throw PluginError(o["error"] as? String ?? "The plugin could not be read.") }
        let md = try JSONSerialization.data(withJSONObject: o["m"] ?? [:])
        return try JSONDecoder().decode(PluginMeta.self, from: md)
    }

    /// Let plugins change or cancel an outgoing message. Returns nil to cancel.
    func beforeSend(_ text: String) async -> String? {
        guard hasBeforeSend, let web else { return text }
        do {
            let r = try await web.callAsyncJavaScript("return await __k.beforeSend(t)", arguments: ["t": text], in: nil, contentWorld: .page)
            if let d = r as? [String: Any] {
                if d["cancel"] as? Bool == true { return nil }
                if let t = d["text"] as? String { return t }
            }
        } catch { print("beforeSend:", error) }
        return text
    }

    // MARK: tools

    static func toolName(_ pid: String, _ tool: String) -> String { pid.replacingOccurrences(of: "-", with: "_") + "_" + tool }

    func toolSpecs() -> [ToolSpec] {
        guard let store else { return [] }
        var out: [ToolSpec] = []
        for (pid, list) in liveTools.sorted(by: { $0.key < $1.key }) {
            guard let r = store.plugins.first(where: { $0.id == pid }), r.enabled else { continue }
            for t in list where !r.toolsOff.contains(t.name) {
                out.append(ToolSpec(name: Self.toolName(pid, t.name), description: "\(t.description) (provided by the \"\(r.name)\" plugin)", parameters: t.params))
            }
        }
        return out
    }
    func isTool(_ name: String) -> Bool { liveTools.contains { pid, l in l.contains { Self.toolName(pid, $0.name) == name } } }

    func runTool(_ name: String, args: [String: Any], chatId: String) async throws -> String {
        guard let web else { throw PluginError("Plugins are not running.") }
        for (pid, list) in liveTools {
            for t in list where Self.toolName(pid, t.name) == name {
                if store?.plugins.first(where: { $0.id == pid })?.toolsOff.contains(t.name) == true { throw PluginError("This tool is turned off in Settings → Plugins.") }
                do {
                    let r = try await web.callAsyncJavaScript("return await __k.runTool(id, name, args, chatId)", arguments: ["id": pid, "name": t.name, "args": args, "chatId": chatId], in: nil, contentWorld: .page)
                    return (r as? String) ?? "null"
                } catch {
                    let ns = error as NSError
                    throw PluginError((ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? error.localizedDescription)
                }
            }
        }
        throw PluginError("Unknown plugin tool: \(name)")
    }

    // MARK: slots, modals, panels

    @ObservationIgnored private var wanted: [String: (slot: String, data: [String: Any])] = [:]
    @ObservationIgnored private var opened: Set<String> = []
    func slotOpen(_ key: String, slot: String, data: [String: Any]) {
        wanted[key] = (slot, data)
        if mountSlots.contains(slot) { opened.insert(key); eval("__k.slotOpen(\(lit(key)), \(lit(slot)), \(lit(data))); null") }
    }
    func slotData(_ key: String, data: [String: Any]) {
        wanted[key]?.data = data
        if opened.contains(key) { eval("__k.slotData(\(lit(key)), \(lit(data))); null") }
    }
    func slotClose(_ key: String) {
        wanted[key] = nil
        if opened.remove(key) != nil { eval("__k.slotClose(\(lit(key))); null") }
    }
    private func reopenWanted() {
        for (k, w) in wanted where mountSlots.contains(w.slot) && !opened.contains(k) {
            opened.insert(k); eval("__k.slotOpen(\(lit(k)), \(lit(w.slot)), \(lit(w.data))); null")
        }
    }
    func slotViews(_ key: String) -> [VView] { views.values.filter { $0.key == key }.sorted { $0.vid < $1.vid } }
    func setDraft(_ t: String) { eval("__k.setDraft(\(lit(t)))") }

    func click(_ vid: String, _ id: Int) { eval("__k.click(\(lit(vid)), \(id))") }
    func input(_ vid: String, _ id: Int, value: String, checked: Bool) { eval("__k.input(\(lit(vid)), \(id), \(lit(value)), \(checked ? "true" : "false"))") }
    func modalResult(_ mid: String, _ idx: Int) { eval("__k.modalResult(\(lit(mid)), \(idx))") }
    func closeView(_ vid: String) { eval("__k.closeView(\(lit(vid)))") }

    func openPanel(_ pid: String, _ id: String) {
        let title = panels.first { $0.pid == pid && $0.id == id }?.title ?? id
        let vid = "panel|\(pid)|\(id)|\(uid())"
        panelSession = PanelSession(vid: vid, pid: pid, title: title)
        eval("__k.panelOpen(\(lit(pid)), \(lit(id)), \(lit(vid)))")
    }
    func closePanel() {
        if let s = panelSession { closeView(s.vid) }
        panelSession = nil
    }

    // MARK: messages from the web view

    func handle(_ body: Any) {
        guard let d = body as? [String: Any], let t = d["t"] as? String else { return }
        switch t {
        case "ready": becameReady()
        case "call":
            guard let i = (d["i"] as? NSNumber)?.intValue else { return }
            let op = d["op"] as? String ?? ""
            let args = d["args"] as? [String: Any] ?? [:]
            Task {
                do { let v = try await perform(op, args); eval("__k.resolve(\(i), true, \(lit(v)))") }
                catch { eval("__k.resolve(\(i), false, \(lit(error.localizedDescription)))") }
            }
        case "view":
            guard let vid = d["vid"] as? String else { return }
            let tree = (d["tree"] as? [Any] ?? []).enumerated().map { VNode($1, $0) }
            views[vid] = VView(vid: vid, key: d["key"] as? String ?? vid, slot: d["slot"] as? String ?? "", mid: d["mid"] as? String ?? "", pid: d["pid"] as? String ?? "", tree: tree)
        case "css": ThemeOverrides.shared.set(plugin: d["id"] as? String ?? "", name: d["name"] as? String ?? "", value: d["value"] as? String)
        case "gone": views[d["vid"] as? String ?? ""] = nil
        case "error":
            let id = d["id"] as? String ?? ""
            if let m = d["msg"] as? String { errors[id] = m } else { errors[id] = nil }
        case "running":
            let id = d["id"] as? String ?? ""
            if d["on"] as? Bool == true { running.insert(id) } else { running.remove(id) }
        case "tools":
            let id = d["id"] as? String ?? ""
            let list = (d["list"] as? [[String: Any]] ?? []).map { PluginToolSpec(pid: id, name: $0["name"] as? String ?? "", description: $0["description"] as? String ?? "", params: $0["parameters"] as? [String: Any] ?? [:]) }
            liveTools[id] = list.isEmpty ? nil : list
        case "hooks": hooks[d["id"] as? String ?? ""] = (d["n"] as? NSNumber)?.intValue ?? 0
        case "mounts": mountSlots = Set(d["slots"] as? [String] ?? []); reopenWanted()
        case "toast": store?.note(d["text"] as? String ?? "")
        case "modal":
            let acts = (d["actions"] as? [[String: Any]] ?? []).map { PAction(label: $0["label"] as? String ?? "", primary: $0["primary"] as? Bool ?? false, danger: $0["danger"] as? Bool ?? false) }
            modals.append(PModal(id: d["mid"] as? String ?? uid(), vid: d["vid"] as? String ?? "", pid: d["pid"] as? String ?? "", title: d["title"] as? String ?? "", actions: acts))
        case "modalClose": modals.removeAll { $0.id == d["mid"] as? String }
        case "panels":
            panels = (d["list"] as? [[String: Any]] ?? []).map { PPanel(pid: $0["pid"] as? String ?? "", id: $0["id"] as? String ?? "", title: $0["title"] as? String ?? "", icon: $0["icon"] as? String ?? "") }
        case "openPanel": openPanel(d["pid"] as? String ?? "", d["id"] as? String ?? "")
        case "panelClose": if panelSession?.vid == d["vid"] as? String { panelSession = nil; closeView(d["vid"] as? String ?? "") }
        case "setting":
            let id = d["id"] as? String ?? "", key = d["key"] as? String ?? ""
            store?.patchPlugin(id) { $0.values[key] = JSON(any: d["value"]) }
        case "store":
            let id = d["id"] as? String ?? "", key = d["key"] as? String ?? ""
            if d["remove"] as? Bool == true { store?.pluginStorage[id]?[key] = nil } else { store?.pluginStorage[id, default: [:]][key] = JSON(any: d["value"]) }
            store?.touchPlugins()
        case "setInput": NotificationCenter.default.post(name: .kokoInsert, object: d["text"] as? String ?? "")
        case "log": print("[plugin js]", d["m"] as? String ?? "")
        default: break
        }
    }

    private func perform(_ op: String, _ a: [String: Any]) async throws -> Any {
        guard let store else { throw PluginError("Koko is not ready.") }
        switch op {
        case "ai.ask":
            let chat = store.chat(store.activeChatId)
            var p = store.provider(a["providerId"] as? String)
            var model = a["model"] as? String
            if p == nil || model == nil {
                p = store.provider(store.settings.providerId) ?? store.effectiveProvider(for: chat)
                model = store.settings.providerId == p?.id ? store.settings.model : nil
                if model == nil { model = store.effectiveModel(for: chat, provider: p) }
            }
            guard let p, let model else { throw PluginError("No model is selected in Koko.") }
            return try await store.completeText(p, model: model, system: (a["system"] as? String) ?? "You are a helpful assistant running inside a Koko plugin. Answer concisely.", prompt: a["prompt"] as? String ?? "")
        case "chat.send":
            let id = store.activeChatId ?? store.newChat().id
            store.send(chatId: id, text: a["text"] as? String ?? "", attachments: [])
            return NSNull()
        default: throw PluginError("Unknown operation \(op)")
        }
    }
}

struct PluginError: LocalizedError {
    var message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Starter plugin, the same one the website offers.
let EXAMPLE_PLUGIN = #"""
// Word Counter: an example Koko plugin.
// A plugin is JavaScript that ends by returning an object. Everything it does goes through the "api" given to activate().

// Counts the pieces of text that contain a letter or digit, so markdown marks like "##" or "-" are not counted.
const words = (text) => (text || '').split(/\s+/).filter((w) => /[\p{L}\p{N}]/u.test(w)).length
const sentences = (text) => ((text || '').match(/[^.!?]+[.!?]+/g) || []).length || ((text || '').trim() ? 1 : 0)

return {
  id: 'word-counter',
  name: 'Word Counter',
  version: '1.0.0',
  author: 'Koko',
  description: 'Shows a live word count while you type, and the length of every assistant reply.',
  // What this plugin needs. "ai" and "chat" are enforced; the others are shown to you before installing.
  permissions: ['ai'],

  // Settings appear under Settings → Plugins → Word Counter.
  settings: [
    { key: 'showInput', label: 'Count while typing', type: 'boolean', default: true, description: 'Show the count in the message box.' },
    { key: 'showReplies', label: 'Count assistant replies', type: 'boolean', default: true, description: 'Show the count next to the model name under each reply.' },
    { key: 'unit', label: 'Count', type: 'select', default: 'words', options: [{ value: 'words', label: 'Words' }, { value: 'chars', label: 'Characters' }, { value: 'both', label: 'Words and characters' }] },
    { key: 'warnAt', label: 'Highlight above this many words', type: 'number', default: 0, min: 0, description: '0 turns the highlight off.' },
  ],

  // Tools the AI can call. Each one can be switched on or off in Settings.
  tools: [
    {
      name: 'count_words',
      description: 'Count the words, characters and sentences of a piece of text. Use it when the user asks how long a text is.',
      parameters: { type: 'object', properties: { text: { type: 'string', description: 'The text to measure.' } }, required: ['text'], additionalProperties: false },
      run: ({ text }) => JSON.stringify({ words: words(text), characters: (text || '').length, sentences: sentences(text) }),
    },
  ],

  activate(api) {
    const label = (text) => {
      const unit = api.settings.get('unit')
      const w = words(text) + (words(text) === 1 ? ' word' : ' words')
      const c = (text || '').length + ' chars'
      return unit === 'chars' ? c : unit === 'both' ? w + ' · ' + c : w
    }

    // 1. A live counter beside the send button. The slot hands us the draft and tells us when it changes.
    api.ui.mount('composer.status', (el, ctx) => {
      const chip = api.ui.h('span', { class: 'kp-chip' })
      el.append(chip)
      const render = (data) => {
        const text = (data && data.text) || ''
        const warn = Number(api.settings.get('warnAt')) || 0
        chip.style.display = api.settings.get('showInput') && text.trim() ? '' : 'none'
        chip.textContent = label(text)
        chip.classList.toggle('kp-accent', warn > 0 && words(text) > warn)
      }
      render(ctx.data)
      const offUpdate = ctx.onUpdate(render)
      const offSettings = api.settings.onChange(() => render(ctx.data))
      return () => { offUpdate(); offSettings() }
    })

    // 2. The length of each assistant reply, next to "model · 4.4s".
    api.ui.mount('message.footer', (el, ctx) => {
      const chip = api.ui.h('span', { class: 'kp-chip' })
      el.append(chip)
      const render = (data) => {
        const m = data && data.message
        const show = m && m.role === 'assistant' && m.text && m.text.trim() && api.settings.get('showReplies')
        chip.style.display = show ? '' : 'none'
        if (show) chip.textContent = label(m.text)
      }
      render(ctx.data)
      const offUpdate = ctx.onUpdate(render)
      const offSettings = api.settings.onChange(() => render(ctx.data))
      return () => { offUpdate(); offSettings() }
    })

    // 3. A tab in the side panel that asks your model to improve the draft. api.ai.ask needs the "ai" permission above.
    api.ui.registerPanel({
      id: 'stats',
      title: 'Word stats',
      render: (el) => {
        const out = api.ui.h('div', { class: 'kp-muted' }, 'Type a message, then press the button.')
        const btn = api.ui.h('button', { class: 'kp-btn', style: 'margin-bottom:10px', onClick: async () => {
          const draft = (document.querySelector('textarea') || {}).value || ''
          if (!draft.trim()) { out.textContent = 'The message box is empty.'; return }
          out.textContent = 'Asking…'
          try { out.textContent = await api.ai.ask('Give 3 short suggestions to make this message clearer:\n\n' + draft) } catch (e) { out.textContent = String(e.message || e) }
        } }, 'Suggest improvements for my draft')
        el.append(btn, out)
      },
    })

    // 4. A button in the message box that opens a window with statistics about the draft.
    api.ui.addButton({
      title: 'Statistics for your draft',
      icon: 'Aa',
      onClick: (draft) => {
        const text = (draft && draft.text) || ''
        if (!text.trim()) return api.ui.toast('Type something first.', 'info')
        api.ui.modal({
          title: 'Draft statistics',
          body: words(text) + ' words\n' + text.length + ' characters\n' + sentences(text) + ' sentences\nAbout ' + Math.max(1, Math.round(words(text) / 200)) + ' min to read',
          actions: [{ label: 'Close', primary: true }],
        })
      },
    })
  },
}
"""#
