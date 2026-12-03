import Foundation
import CryptoKit
import CommonCrypto

// Sync with the web app's server (worker/src/sync.ts), same item keys, same JSON, same encryption.
// Items: settings · selected · provider:<id> · mcp:<id> · memory:<id> · chat:<id>
// iOS models are mapped to the web's JSON. Anything iOS does not understand (alternatives, stats, shares,
// summaries...) is kept in a "shadow" copy of the last web JSON and written back untouched.

typealias Dict = [String: Any]

let DEFAULT_SYNC_URL = "https://kokochat-sync.kokodev.workers.dev"

struct SyncError: LocalizedError {
    var message: String
    var code: String?
    var errorDescription: String? { message }
}

struct SyncBase: Codable { var rev: Int; var hash: String? }

struct SyncConfig: Codable {
    var url = DEFAULT_SYNC_URL
    var email = ""
    var token = ""
    var salt = ""
    var admin = false
    var auto = true
    var lastSyncAt: Double?
    var used: Double?
    var quota: Double?
    var base: [String: SyncBase] = [:]
    var passphrase: String {
        get { Keychain.get("sync.pass") }
        set { Keychain.set(newValue, "sync.pass") }
    }
    enum CodingKeys: String, CodingKey { case url, email, token, salt, admin, auto, lastSyncAt, used, quota, base }
}

// MARK: - JSON helpers

private func canon(_ o: Any) -> String {
    guard JSONSerialization.isValidJSONObject(o) || o is String || o is NSNumber,
          let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed]) else { return "" }
    return String(data: d, encoding: .utf8) ?? ""
}
private func same(_ a: Any?, _ b: Any?) -> Bool {
    if a == nil && b == nil { return true }
    guard let a, let b else { return false }
    return canon(a) == canon(b)
}
private func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
private func ms(_ s: Double) -> Int { Int((s * 1000).rounded()) }
private func sec(_ v: Any?) -> Double? { (v as? NSNumber).map { $0.doubleValue / 1000 } }
private func put(_ d: inout Dict, _ k: String, _ v: Any?) { if let v { d[k] = v } else { d.removeValue(forKey: k) } }
private func toDict<T: Encodable>(_ v: T) -> Dict {
    guard let d = try? JSONEncoder().encode(v), let o = try? JSONSerialization.jsonObject(with: d) as? Dict else { return [:] }
    return o
}
private func fromDict<T: Decodable>(_ d: Dict, _ t: T.Type) -> T? {
    guard JSONSerialization.isValidJSONObject(d), let data = try? JSONSerialization.data(withJSONObject: d) else { return nil }
    return try? JSONDecoder().decode(t, from: data)
}
private func asDicts(_ v: Any?) -> [Dict] { (v as? [Any])?.compactMap { $0 as? Dict } ?? [] }

private func mergeObj(_ base: Any?, _ local: Any?, _ remote: Any?) -> Any? {
    guard let b = base as? Dict, let l = local as? Dict, let r = remote as? Dict else {
        return same(local, base) ? remote : local
    }
    var out = Dict()
    for k in Set(l.keys).union(r.keys) {
        let lv = l[k], rv = r[k], bv = b[k]
        var v: Any?
        if same(lv, rv) { v = lv }
        else if same(lv, bv) { v = rv }
        else if same(rv, bv) { v = lv }
        else if lv is Dict && rv is Dict { v = mergeObj(bv, lv, rv) }
        else { v = lv }
        if let v { out[k] = v }
    }
    return out
}

private func mergeChats(_ l: Dict, _ r: Dict) -> Dict {
    let del = Array(Set((l["deleted"] as? [String] ?? []) + (r["deleted"] as? [String] ?? [])).prefix(500))
    let gone = Set(del)
    let lNewer = ((l["updatedAt"] as? NSNumber)?.doubleValue ?? 0) >= ((r["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
    var byId: [String: Dict] = [:]
    var order: [String] = []
    let lm = asDicts(l["messages"]), rm = asDicts(r["messages"])
    let lIds = Set(lm.compactMap { $0["id"] as? String })
    for m in rm + lm {
        guard let id = m["id"] as? String, !gone.contains(id) else { continue }
        guard let prev = byId[id] else { byId[id] = m; order.append(id); continue }
        if same(prev, m) { continue }
        let aLive = prev["status"] as? String == "streaming", bLive = m["status"] as? String == "streaming"
        if aLive != bLive { byId[id] = aLive ? m : prev }
        else {
            // prefer the copy from the newer chat
            let mIsLocal = lIds.contains(id) && same(lm.first { $0["id"] as? String == id }, m)
            byId[id] = lNewer ? (mIsLocal ? m : prev) : (mIsLocal ? prev : m)
        }
    }
    let msgs = order.compactMap { byId[$0] }.sorted { (($0["createdAt"] as? NSNumber)?.doubleValue ?? 0) < (($1["createdAt"] as? NSNumber)?.doubleValue ?? 0) }
    var out = (lNewer ? r : l).merging(lNewer ? l : r) { _, new in new }
    out["messages"] = msgs
    out["deleted"] = del.filter { byId[$0] == nil }
    out["updatedAt"] = max((l["updatedAt"] as? NSNumber)?.intValue ?? 0, (r["updatedAt"] as? NSNumber)?.intValue ?? 0)
    out["titled"] = (l["titled"] as? Bool ?? false) || (r["titled"] as? Bool ?? false)
    if (out["title"] as? String) == "New chat", let t = (lNewer ? r : l)["title"] as? String, t != "New chat" { out["title"] = t }
    return out
}

// MARK: - Encryption (PBKDF2-SHA256 200k -> AES-GCM-256, same envelope as the web)

private func deriveKey(_ pass: String, _ salt: String) -> SymmetricKey {
    var key = [UInt8](repeating: 0, count: 32)
    let p = Array(pass.utf8), s = Array(salt.utf8)
    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.map { Int8(bitPattern: $0) }, p.count, s, s.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000, &key, 32)
    return SymmetricKey(data: key)
}

// MARK: - Mapping: iOS <-> web JSON

@MainActor
final class Syncer {
    var cfg = SyncConfig()
    var phase = "idle"          // idle | syncing | error
    var message: String?
    var store: Store!
    private var running = false
    private var again = false
    private var timer: Task<Void, Never>?
    private var keyCache: (String, SymmetricKey)?

    var signedIn: Bool { !cfg.token.isEmpty }

    // MARK: persistence
    private var cfgFile: URL { Persistence.root.appendingPathComponent("sync.json") }
    private var shadowDir: URL {
        let u = Persistence.root.appendingPathComponent("sync-shadow", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private func shadowFile(_ key: String) -> URL { shadowDir.appendingPathComponent(key.replacingOccurrences(of: ":", with: "__") + ".json") }
    private func shadow(_ key: String) -> Dict? {
        guard let d = try? Data(contentsOf: shadowFile(key)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? Dict
    }
    private func setShadow(_ key: String, _ v: Dict?) {
        if var v { strip(&v, key); if let d = try? JSONSerialization.data(withJSONObject: v) { try? d.write(to: shadowFile(key), options: .atomic) } }
        else { try? FileManager.default.removeItem(at: shadowFile(key)) }
    }
    /// shadows never hold image bytes (they live in attachments/)
    private func strip(_ d: inout Dict, _ key: String) {
        guard key.hasPrefix("chat:") else { return }
        var msgs = asDicts(d["messages"])
        for i in msgs.indices {
            var atts = asDicts(msgs[i]["attachments"])
            for j in atts.indices { atts[j].removeValue(forKey: "dataUrl") }
            if msgs[i]["attachments"] != nil { msgs[i]["attachments"] = atts }
        }
        d["messages"] = msgs
    }

    func load() {
        if let d = try? Data(contentsOf: cfgFile), let c = try? JSONDecoder().decode(SyncConfig.self, from: d) { cfg = c }
        schedule(1.0)
    }
    func saveCfg() { if let d = try? JSONEncoder().encode(cfg) { try? d.write(to: cfgFile, options: .atomic) } }

    // MARK: http
    func api(_ path: String, method: String? = nil, body: Any? = nil, token: Bool = true) async throws -> Dict {
        guard let url = URL(string: cfg.url + path) else { throw SyncError(message: "Bad sync URL.") }
        var r = URLRequest(url: url)
        r.httpMethod = method ?? (body != nil ? "POST" : "GET")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if token && !cfg.token.isEmpty { r.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization") }
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        r.timeoutInterval = 60
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) }
        catch { throw SyncError(message: "Could not reach the sync server. Check the URL and your connection.", code: "network") }
        let j = (try? JSONSerialization.jsonObject(with: data) as? Dict) ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && !cfg.token.isEmpty { throw SyncError(message: j["error"] as? String ?? "Session expired. Sign in again.", code: "auth") }
        if !(200..<300).contains(status) { throw SyncError(message: j["error"] as? String ?? "Server error (\(status))") }
        return j
    }

    func normalizeUrl(_ u: String) -> String {
        var x = u.trimmingCharacters(in: .whitespacesAndNewlines)
        while x.hasSuffix("/") { x.removeLast() }
        if x.isEmpty { return DEFAULT_SYNC_URL }
        if !x.lowercased().hasPrefix("http") { x = (x.hasPrefix("localhost") || x.hasPrefix("127.") ? "http://" : "https://") + x }
        return x
    }

    // MARK: sign in
    func requestCode(url: String, email: String) async throws {
        cfg.url = normalizeUrl(url)
        _ = try await api("/v1/auth/request", body: ["email": email], token: false)
    }
    func verify(url: String, email: String, code: String) async throws {
        cfg.url = normalizeUrl(url)
        let r = try await api("/v1/auth/verify", body: ["email": email, "code": code], token: false)
        guard let t = r["token"] as? String else { throw SyncError(message: "Sign-in failed.") }
        cfg.token = t; cfg.email = r["email"] as? String ?? email; cfg.salt = r["salt"] as? String ?? ""
        cfg.admin = r["admin"] as? Bool ?? false; cfg.base = [:]; cfg.lastSyncAt = nil; cfg.auto = true
        saveCfg()
        Task { await syncNow() }
    }
    func signOut() async {
        if signedIn { _ = try? await api("/v1/auth/logout", body: [String: String]()) }
        cfg.token = ""; cfg.base = [:]; cfg.lastSyncAt = nil
        saveCfg(); phase = "idle"; message = nil
    }
    func deleteCloudData() async throws {
        _ = try await api("/v1/account", method: "DELETE")
        cfg.token = ""; cfg.base = [:]; cfg.lastSyncAt = nil; saveCfg()
    }
    /// after changing the passphrase every item is uploaded again, re-encrypted
    func passphraseChanged() {
        for k in cfg.base.keys { if cfg.base[k]?.hash != nil { cfg.base[k]?.hash = "dirty" } }
        keyCache = nil; saveCfg(); Task { await syncNow() }
    }

    // MARK: crypto
    private func key() -> SymmetricKey {
        let id = cfg.passphrase + "|" + cfg.salt
        if let c = keyCache, c.0 == id { return c.1 }
        let k = deriveKey(cfg.passphrase, cfg.salt); keyCache = (id, k); return k
    }
    func encode(_ v: Any) throws -> String {
        let plain = try JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed])
        if cfg.passphrase.isEmpty { return String(data: plain, encoding: .utf8) ?? "" }
        let sealed = try AES.GCM.seal(plain, using: key())
        let e: Dict = ["e": 1, "iv": Data(sealed.nonce).base64EncodedString(), "ct": (sealed.ciphertext + sealed.tag).base64EncodedString()]
        return String(data: try JSONSerialization.data(withJSONObject: e), encoding: .utf8) ?? ""
    }
    func decode(_ raw: String) throws -> Dict {
        guard let o = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed]) else { throw SyncError(message: "Bad data from the server.") }
        if let j = o as? Dict, j["e"] as? Int == 1, let ct = j["ct"] as? String, let iv = j["iv"] as? String {
            if cfg.passphrase.isEmpty { throw SyncError(message: "This account uses end-to-end encryption. Enter your passphrase in Settings → Sync.", code: "passphrase") }
            guard let ivd = Data(base64Encoded: iv), let ctd = Data(base64Encoded: ct), ctd.count > 16,
                  let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: ivd), ciphertext: ctd.dropLast(16), tag: ctd.suffix(16)),
                  let pt = try? AES.GCM.open(box, using: key()),
                  let out = (try? JSONSerialization.jsonObject(with: pt)) as? Dict
            else { throw SyncError(message: "Could not decrypt your data. Is the passphrase correct?", code: "passphrase") }
            return out
        }
        return (o as? Dict) ?? [:]
    }

    // MARK: - local items (web JSON)

    private func localItems() -> (items: [String: Dict], skip: Set<String>) {
        var items: [String: Dict] = [:]
        var skip = Set<String>()
        if let w = settingsToWeb(includeNew: false) { items["settings"] = w }
        if let p = store.settings.providerId, let m = store.settings.model { items["selected"] = ["providerId": p, "model": m] }
        for p in store.providers { items["provider:" + p.id] = providerToWeb(p) }
        for m in store.settings.mcpServers { items["mcp:" + m.id] = mcpToWeb(m) }
        for m in store.memories { items["memory:" + m.id] = memoryToWeb(m) }
        for c in store.chats where c.remote == nil {
            let key = "chat:" + c.id
            if store.running.contains(c.id) || c.messages.contains(where: { $0.status == "streaming" }) { skip.insert(key); continue }
            let pristine = c.messages.isEmpty && c.title == "New chat" && c.system == nil
            if !pristine || cfg.base[key] != nil { items[key] = chatToWeb(c, includeData: false) }
        }
        return (items, skip)
    }

    /// the current local state of one key, as web JSON
    private func localItem(_ key: String) -> Dict? {
        if key == "settings" { return settingsToWeb(includeNew: false) }
        if key == "selected" { if let p = store.settings.providerId, let m = store.settings.model { return ["providerId": p, "model": m] }; return nil }
        let id = String(key.drop { $0 != ":" }.dropFirst())
        if key.hasPrefix("provider:") { return store.provider(id).map(providerToWeb) }
        if key.hasPrefix("mcp:") { return store.settings.mcpServers.first { $0.id == id }.map(mcpToWeb) }
        if key.hasPrefix("memory:") { return store.memories.first { $0.id == id }.map(memoryToWeb) }
        if key.hasPrefix("chat:") { return store.chat(id).map { chatToWeb($0, includeData: false) } }
        return nil
    }

    // MARK: settings
    private func settingsToWeb(includeNew: Bool) -> Dict? {
        guard var w = shadow("settings") else { return nil }   // never create settings the web would choke on
        let s = store.settings
        func nest(_ k: String, _ f: (inout Dict) -> Void) { var d = w[k] as? Dict ?? [:]; f(&d); w[k] = d }
        w["systemPrompt"] = s.systemPrompt; w["theme"] = s.theme; w["searchEnabled"] = s.searchEnabled
        w["searchDepth"] = s.searchDepth; w["maxResults"] = s.maxResults; w["artifactsEnabled"] = s.artifactsEnabled
        w["effort"] = s.effort.rawValue; w["replyStats"] = s.replyStats; w["tavilyKey"] = s.tavilyKey
        nest("memory") { $0["enabled"] = s.memoryEnabled; $0["auto"] = s.memoryAuto }
        nest("appearance") { $0["accent"] = s.accent; $0["fontScale"] = Int((s.fontScale * 100).rounded()) }
        nest("image") { $0["enabled"] = s.imageEnabled; $0["providerId"] = s.imageProviderId ?? ""; $0["model"] = s.imageModel }
        nest("video") {
            $0["enabled"] = s.videoEnabled; $0["providerId"] = s.videoProviderId ?? ""; $0["model"] = s.videoModel
            $0["aspect"] = s.videoAspect; $0["seconds"] = s.videoSeconds; $0["resolution"] = s.videoResolution
        }
        nest("sandbox") {
            $0["enabled"] = s.sandboxEnabled; $0["apiKey"] = s.sandboxKey; $0["idleMinutes"] = s.sandboxIdleMinutes
            $0["ttlHours"] = s.sandboxTtlHours; $0["snapshotId"] = s.sandboxSnapshot; $0["sleepAfterTurn"] = s.sandboxSleep
        }
        w["prompts"] = store.prompts.map { toDict($0) }
        w["deepResearch"] = s.deepResearch
        w["followUps"] = s.followUps
        nest("rag") { $0["embed"] = s.ragEmbed; $0["providerId"] = s.ragProviderId; $0["model"] = s.ragModel }
        nest("notifications") { $0["enabled"] = s.notifyEnabled; $0["onFinish"] = s.notifyOnFinish; $0["onApproval"] = s.notifyOnApproval; $0["sound"] = s.notifySound }
        nest("integrations") { i in
            func sub(_ k: String, _ f: (inout Dict) -> Void) { var d = i[k] as? Dict ?? [:]; f(&d); i[k] = d }
            sub("github") { $0["enabled"] = s.githubEnabled; $0["token"] = s.githubToken }
            sub("wikipedia") { $0["enabled"] = s.wikipediaEnabled }
            sub("huggingface") { $0["enabled"] = s.hfEnabled; $0["token"] = s.hfToken }
            sub("pypi") { $0["enabled"] = s.pypiEnabled }
            sub("npm") { $0["enabled"] = s.npmEnabled }
            sub("google") { $0["enabled"] = s.googleEnabled; $0["calendar"] = s.googleCalendar; $0["gmail"] = s.googleGmail; $0["drive"] = s.googleDrive }
        }
        nest("compare") { $0["enabled"] = s.compareEnabled; $0["models"] = s.compareModels.map { ["providerId": $0.providerId, "model": $0.model] as Dict } }
        return w
    }

    private func applySettings(_ w: Dict) {
        var s = store.settings
        if let v = w["systemPrompt"] as? String { s.systemPrompt = v }
        if let v = w["theme"] as? String { s.theme = v }
        if let v = w["searchEnabled"] as? Bool { s.searchEnabled = v }
        if let v = w["searchDepth"] as? String { s.searchDepth = v }
        if let v = w["maxResults"] as? Int { s.maxResults = v }
        if let v = w["artifactsEnabled"] as? Bool { s.artifactsEnabled = v }
        if let v = (w["effort"] as? String).flatMap(Effort.init(rawValue:)) { s.effort = v }
        if let v = w["replyStats"] as? Bool { s.replyStats = v }
        if let v = w["tavilyKey"] as? String { s.tavilyKey = v }
        if let m = w["memory"] as? Dict { s.memoryEnabled = m["enabled"] as? Bool ?? s.memoryEnabled; s.memoryAuto = m["auto"] as? Bool ?? s.memoryAuto }
        if let a = w["appearance"] as? Dict {
            if let v = a["accent"] as? String, ACCENTS.contains(where: { $0.0 == v }) { s.accent = v }
            if let v = a["fontScale"] as? NSNumber { s.fontScale = v.doubleValue / 100 }
        }
        if let m = w["image"] as? Dict {
            s.imageEnabled = m["enabled"] as? Bool ?? s.imageEnabled
            if let v = m["providerId"] as? String { s.imageProviderId = v.isEmpty ? nil : v }
            if let v = m["model"] as? String, !v.isEmpty { s.imageModel = v }
        }
        if let m = w["video"] as? Dict {
            s.videoEnabled = m["enabled"] as? Bool ?? s.videoEnabled
            if let v = m["providerId"] as? String { s.videoProviderId = v.isEmpty ? nil : v }
            if let v = m["model"] as? String, !v.isEmpty { s.videoModel = v }
            if let v = m["aspect"] as? String { s.videoAspect = v }
            if let v = m["seconds"] as? Int { s.videoSeconds = v }
            if let v = m["resolution"] as? String { s.videoResolution = v }
        }
        if let m = w["sandbox"] as? Dict {
            s.sandboxEnabled = m["enabled"] as? Bool ?? s.sandboxEnabled
            if let v = m["apiKey"] as? String { s.sandboxKey = v }
            if let v = m["idleMinutes"] as? Int { s.sandboxIdleMinutes = v }
            if let v = m["ttlHours"] as? Int { s.sandboxTtlHours = v }
            if let v = m["snapshotId"] as? String { s.sandboxSnapshot = v }
            if let v = m["sleepAfterTurn"] as? Bool { s.sandboxSleep = v }
        }
        if let v = w["deepResearch"] as? Bool { s.deepResearch = v }
        if let v = w["followUps"] as? Bool { s.followUps = v }
        if let r = w["rag"] as? Dict { s.ragEmbed = r["embed"] as? Bool ?? s.ragEmbed; s.ragProviderId = r["providerId"] as? String ?? s.ragProviderId; s.ragModel = r["model"] as? String ?? s.ragModel }
        if let n = w["notifications"] as? Dict { s.notifyEnabled = n["enabled"] as? Bool ?? s.notifyEnabled; s.notifyOnFinish = n["onFinish"] as? Bool ?? s.notifyOnFinish; s.notifyOnApproval = n["onApproval"] as? Bool ?? s.notifyOnApproval; s.notifySound = n["sound"] as? Bool ?? s.notifySound }
        if let i = w["integrations"] as? Dict {
            if let g = i["github"] as? Dict { s.githubEnabled = g["enabled"] as? Bool ?? s.githubEnabled; if let t = g["token"] as? String { s.githubToken = t } }
            if let g = i["wikipedia"] as? Dict { s.wikipediaEnabled = g["enabled"] as? Bool ?? s.wikipediaEnabled }
            if let g = i["huggingface"] as? Dict { s.hfEnabled = g["enabled"] as? Bool ?? s.hfEnabled; if let t = g["token"] as? String { s.hfToken = t } }
            if let g = i["pypi"] as? Dict { s.pypiEnabled = g["enabled"] as? Bool ?? s.pypiEnabled }
            if let g = i["npm"] as? Dict { s.npmEnabled = g["enabled"] as? Bool ?? s.npmEnabled }
            if let g = i["google"] as? Dict { s.googleEnabled = g["enabled"] as? Bool ?? s.googleEnabled; s.googleCalendar = g["calendar"] as? Bool ?? s.googleCalendar; s.googleGmail = g["gmail"] as? Bool ?? s.googleGmail; s.googleDrive = g["drive"] as? Bool ?? s.googleDrive }
        }
        if let c = w["compare"] as? Dict {
            s.compareEnabled = c["enabled"] as? Bool ?? false
            s.compareModels = asDicts(c["models"]).compactMap { m in
                guard let p = m["providerId"] as? String, let mo = m["model"] as? String else { return nil }
                return CompareModel(providerId: p, model: mo)
            }
        }
        store.settings = s
        let ps = asDicts(w["prompts"]).compactMap { fromDict($0, Prompt.self) }
        if !ps.isEmpty { store.prompts = ps }
        store.touchState()
    }

    // MARK: providers / mcp / memory
    private func providerToWeb(_ p: Provider) -> Dict {
        var w = shadow("provider:" + p.id) ?? [:]
        w["id"] = p.id; w["preset"] = p.preset; w["name"] = p.name; w["baseUrl"] = p.baseUrl
        w["apiKey"] = p.apiKey; w["apiMode"] = p.apiMode.rawValue
        w["models"] = p.models.map { m -> Dict in var d: Dict = ["id": m.id]; put(&d, "created", m.created); put(&d, "vision", m.vision); put(&d, "reasoning", m.reasoning); put(&d, "tools", m.tools); return d }
        put(&w, "accountId", p.accountId); put(&w, "forceReasoning", p.forceReasoning)
        return w
    }
    private func providerFromWeb(_ w: Dict) -> Provider? {
        guard let id = w["id"] as? String, let name = w["name"] as? String else { return nil }
        let models = asDicts(w["models"]).compactMap { m -> ModelInfo? in
            guard let mid = m["id"] as? String else { return nil }
            return ModelInfo(id: mid, created: (m["created"] as? NSNumber)?.doubleValue, vision: m["vision"] as? Bool, reasoning: m["reasoning"] as? Bool, tools: m["tools"] as? Bool)
        }
        var p = Provider(id: id, preset: w["preset"] as? String ?? "custom", name: name, baseUrl: w["baseUrl"] as? String ?? "",
                         apiMode: ApiMode(rawValue: w["apiMode"] as? String ?? "") ?? .chat, models: models,
                         accountId: w["accountId"] as? String, forceReasoning: w["forceReasoning"] as? Bool)
        if let k = w["apiKey"] as? String { p.apiKey = k }
        return p
    }
    private func mcpToWeb(_ m: McpServer) -> Dict {
        var w = shadow("mcp:" + m.id) ?? [:]
        w["id"] = m.id; w["name"] = m.name; w["url"] = m.url; w["enabled"] = m.enabled
        put(&w, "token", m.token.isEmpty ? nil : m.token)
        w["tools"] = m.tools.map { t -> Dict in
            var d: Dict = ["name": t.name]; put(&d, "description", t.description)
            if let s = t.schema, let o = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? Dict { d["inputSchema"] = o }
            return d
        }
        put(&w, "disabledTools", m.disabledTools.isEmpty ? nil : m.disabledTools)
        if let o = m.oauth {
            var d = w["oauth"] as? Dict ?? [:]
            d["clientId"] = o.clientId; d["accessToken"] = o.accessToken
            put(&d, "refreshToken", o.refreshToken); put(&d, "resource", o.resource)
            put(&d, "expiresAt", o.expiresAt.map { ms($0) })
            var meta = d["meta"] as? Dict ?? ["authorization_endpoint": ""]
            meta["token_endpoint"] = o.tokenEndpoint; d["meta"] = meta
            w["oauth"] = d
        } else { w.removeValue(forKey: "oauth") }
        return w
    }
    private func mcpFromWeb(_ w: Dict) -> McpServer? {
        guard let id = w["id"] as? String, let name = w["name"] as? String, let url = w["url"] as? String else { return nil }
        var m = McpServer(id: id, name: name, url: url)
        m.token = w["token"] as? String ?? ""
        m.enabled = w["enabled"] as? Bool ?? true
        m.disabledTools = w["disabledTools"] as? [String] ?? []
        m.tools = asDicts(w["tools"]).compactMap { t in
            guard let n = t["name"] as? String else { return nil }
            var schema: JSON?
            if let s = t["inputSchema"], let d = try? JSONSerialization.data(withJSONObject: s) { schema = try? JSONDecoder().decode(JSON.self, from: d) }
            return McpTool(name: n, description: t["description"] as? String, schema: schema)
        }
        if let o = w["oauth"] as? Dict, let cid = o["clientId"] as? String, let at = o["accessToken"] as? String,
           let te = (o["meta"] as? Dict)?["token_endpoint"] as? String {
            m.oauth = McpOAuth(clientId: cid, accessToken: at, refreshToken: o["refreshToken"] as? String,
                               expiresAt: sec(o["expiresAt"]), tokenEndpoint: te, resource: o["resource"] as? String)
        }
        return m
    }
    private func memoryToWeb(_ m: Memory) -> Dict {
        var w = shadow("memory:" + m.id) ?? [:]
        w["id"] = m.id; w["text"] = m.text; w["createdAt"] = ms(m.createdAt); w["updatedAt"] = ms(m.updatedAt); w["source"] = m.source
        return w
    }
    private func memoryFromWeb(_ w: Dict) -> Memory? {
        guard let id = w["id"] as? String, let t = w["text"] as? String, w["cwd"] == nil else { return nil }
        return Memory(id: id, text: t, createdAt: sec(w["createdAt"]) ?? nowTs(), updatedAt: sec(w["updatedAt"]) ?? nowTs(), source: w["source"] as? String ?? "user")
    }

    // MARK: chats
    private func chatToWeb(_ c: Chat, includeData: Bool) -> Dict {
        let key = "chat:" + c.id
        let sh = shadow(key) ?? [:]
        var w = sh
        w["id"] = c.id; w["title"] = c.title; w["createdAt"] = ms(c.createdAt); w["updatedAt"] = ms(c.updatedAt)
        put(&w, "providerId", c.providerId); put(&w, "model", c.model)
        put(&w, "pinned", c.pinned ? true : nil); put(&w, "titled", c.titled ? true : nil)
        put(&w, "system", c.system); put(&w, "projectId", c.projectId)
        put(&w, "todos", (c.todos ?? []).isEmpty ? nil : c.todos!.map { ["id": $0.id, "content": $0.content, "status": $0.status] as Dict })
        put(&w, "shares", (c.shares ?? []).isEmpty ? nil : c.shares!.map { sh -> Dict in var d: Dict = ["id": sh.id, "created": ms(sh.created)]; put(&d, "expires", sh.expires.map { ms($0) }); put(&d, "size", sh.size); return d })
        if let fid = c.forkedFrom {
            let oldTitle = (sh["forkedFrom"] as? Dict)?["title"] as? String
            w["forkedFrom"] = ["chatId": fid, "title": store.chat(fid)?.title ?? oldTitle ?? ""] as Dict
        } else { w.removeValue(forKey: "forkedFrom") }
        if let s = c.sandbox {
            var d = w["sandbox"] as? Dict ?? [:]
            d["vmId"] = s.vmId; d["slug"] = s.slug; d["createdAt"] = ms(s.createdAt)
            put(&d, "info", s.info); put(&d, "home", s.home)
            d["urls"] = s.urls.map { ["port": $0.port, "url": $0.url] as Dict }
            w["sandbox"] = d
        } else { w.removeValue(forKey: "sandbox") }
        let shMsgs = Dictionary(asDicts(sh["messages"]).compactMap { m in (m["id"] as? String).map { ($0, m) } }, uniquingKeysWith: { a, _ in a })
        w["messages"] = c.messages.map { messageToWeb($0, shMsgs[$0.id] ?? [:], includeData: includeData) }
        let ids = Set(c.messages.map(\.id))
        var deleted = (sh["deleted"] as? [String] ?? []) + (c.deleted ?? [])
        deleted += shMsgs.keys.filter { !ids.contains($0) }
        let del = Array(Set(deleted).subtracting(ids).prefix(500))
        put(&w, "deleted", del.isEmpty ? nil : del)
        return w
    }

    private func messageToWeb(_ m: Message, _ sh: Dict, includeData: Bool) -> Dict {
        var w = sh
        w["id"] = m.id; w["role"] = m.role; w["createdAt"] = ms(m.createdAt)
        put(&w, "text", m.text)
        let shAtt = Dictionary(asDicts(sh["attachments"]).compactMap { a in (a["id"] as? String).map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        if m.attachments.isEmpty { w.removeValue(forKey: "attachments") } else {
            w["attachments"] = m.attachments.map { a -> Dict in
                var d = shAtt[a.id] ?? [:]
                d["id"] = a.id; d["name"] = a.name; d["mime"] = a.mime; d["kind"] = a.kind
                put(&d, "text", a.text)
                if a.isImage { if includeData, let u = a.dataUrl { d["dataUrl"] = u } } else { d["dataUrl"] = "" }
                return d
            }
        }
        if m.blocks.isEmpty { w.removeValue(forKey: "blocks") } else {
            let shB = Dictionary(asDicts(sh["blocks"]).compactMap { b in (b["id"] as? String).map { ($0, b) } }, uniquingKeysWith: { a, _ in a })
            w["blocks"] = m.blocks.map { b -> Dict in
                var d = shB[b.id] ?? [:]
                d["id"] = b.id; d["type"] = b.type; d["startedAt"] = ms(b.startedAt)
                put(&d, "endedAt", b.endedAt.map { ms($0) })
                if b.type == "tool" {
                    d["callId"] = b.callId; d["name"] = b.name; d["args"] = b.args; d["status"] = b.status
                    put(&d, "result", b.result); put(&d, "artifactId", b.artifactId)
                    put(&d, "phase", b.phase); put(&d, "answers", b.answers); put(&d, "skipped", b.skipped)
                    if let t = b.todos { let done = t.filter { $0.status == "completed" }.count; d["meta"] = ["todos": t.map { ["id": $0.id, "content": $0.content, "status": $0.status] as Dict }, "done": done, "total": t.count] as Dict }
                    put(&d, "sources", b.sources.map { $0.map { toDict($0) } })
                } else { d["text"] = b.text }
                return d
            }
        }
        if m.artifacts.isEmpty { w.removeValue(forKey: "artifacts") } else {
            let shA = Dictionary(asDicts(sh["artifacts"]).compactMap { a in (a["id"] as? String).map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
            w["artifacts"] = m.artifacts.map { a -> Dict in
                var d = shA[a.id] ?? [:]
                d["id"] = a.id; d["title"] = a.title; d["kind"] = a.kind; d["version"] = a.version
                // the web keeps generated images as data URLs
                d["content"] = a.kind == "image" && !a.content.hasPrefix("data:") ? "data:image/png;base64," + a.content : a.content
                put(&d, "language", a.language)
                return d
            }
        }
        put(&w, "sources", m.sources.isEmpty ? nil : m.sources.map { toDict($0) })
        put(&w, "error", m.error); put(&w, "model", m.model); w["status"] = m.status
        put(&w, "durationMs", m.durationMs.map { Int($0) })
        put(&w, "edited", m.edited ? true : nil)
        put(&w, "cmd", m.cmd.map { toDict($0) })
        put(&w, "mode", m.mode)
        put(&w, "followUps", m.followUps)
        put(&w, "cmp", m.cmp.map { c -> Dict in var d: Dict = ["group": c.group, "lane": c.lane]; put(&d, "providerId", c.providerId); put(&d, "picked", c.picked == true ? true : nil); return d })
        if let alts = m.alts, !alts.isEmpty {
            let keys: Set<String> = ["blocks", "artifacts", "sources", "model", "status", "error", "durationMs", "stats", "edited", "createdAt", "mode"]
            let shAlts = asDicts(sh["alts"])
            w["alts"] = alts.enumerated().map { (i, a) -> Dict in
                let base = (i < shAlts.count ? shAlts[i] : [:]).filter { keys.contains($0.key) }
                return messageToWeb(a, base, includeData: includeData).filter { keys.contains($0.key) }
            }
        } else { w.removeValue(forKey: "alts") }
        if m.tokensIn != nil || m.tokensOut != nil || m.ttft != nil {
            var st = sh["stats"] as? Dict ?? ["via": "iOS", "in": 0, "out": 0, "modelMs": Int(m.durationMs ?? 0)]
            if let v = m.tokensIn { st["in"] = v }
            if let v = m.tokensOut { st["out"] = v }
            if let v = m.ttft { st["ttft"] = ms(v) }
            w["stats"] = st
        }
        return w
    }

    /// web chat JSON -> iOS chat; image bytes go to attachments/
    func chatFromWeb(_ w: Dict) -> Chat? {
        guard let id = w["id"] as? String else { return nil }
        var d: Dict = ["id": id, "title": w["title"] as? String ?? "New chat",
                       "createdAt": sec(w["createdAt"]) ?? nowTs(), "updatedAt": sec(w["updatedAt"]) ?? nowTs(),
                       "pinned": w["pinned"] as? Bool ?? false, "titled": w["titled"] as? Bool ?? false]
        for k in ["providerId", "model", "system", "projectId"] { if let v = w[k] as? String { d[k] = v } }
        if let f = w["forkedFrom"] as? Dict, let cid = f["chatId"] as? String { d["forkedFrom"] = cid }
        if let s = w["sandbox"] as? Dict, let vm = s["vmId"] as? String, let slug = s["slug"] as? String {
            var sd: Dict = ["vmId": vm, "slug": slug, "createdAt": sec(s["createdAt"]) ?? nowTs(), "urls": asDicts(s["urls"])]
            if let i = s["info"] as? String { sd["info"] = i }
            if let h = s["home"] as? String { sd["home"] = h }
            d["sandbox"] = sd
        }
        if let del = w["deleted"] as? [String] { d["deleted"] = del }
        let shs = asDicts(w["shares"]).compactMap { x -> Dict? in
            guard let id = x["id"] as? String else { return nil }
            var o: Dict = ["id": id, "created": sec(x["created"]) ?? nowTs()]
            if let e = sec(x["expires"]) { o["expires"] = e }
            if let z = x["size"] as? Int { o["size"] = z }
            return o
        }
        if !shs.isEmpty { d["shares"] = shs }
        if let t = w["todos"] as? [Any] { d["todos"] = t }
        d["messages"] = asDicts(w["messages"]).map(messageFromWeb)
        return fromDict(d, Chat.self)
    }

    private func messageFromWeb(_ w: Dict) -> Dict {
        var d: Dict = ["id": w["id"] as? String ?? uid(), "role": w["role"] as? String ?? "assistant",
                       "createdAt": sec(w["createdAt"]) ?? nowTs(), "status": w["status"] as? String ?? "done",
                       "edited": w["edited"] as? Bool ?? false]
        for k in ["text", "error", "model"] { if let v = w[k] as? String { d[k] = v } }
        if let v = w["durationMs"] as? NSNumber { d["durationMs"] = v.doubleValue }
        if let c = w["cmd"] as? Dict, c["slash"] != nil { d["cmd"] = ["slash": c["slash"] ?? "", "name": c["name"] ?? "", "input": c["input"] ?? "", "fields": c["fields"] as? [String: String] ?? [:]] as Dict }
        if let st = w["stats"] as? Dict {
            if let v = st["in"] as? Int { d["tokensIn"] = v }
            if let v = st["out"] as? Int { d["tokensOut"] = v }
            if let v = sec(st["ttft"]) { d["ttft"] = v }
        }
        d["attachments"] = asDicts(w["attachments"]).compactMap { a -> Dict? in
            guard let id = a["id"] as? String else { return nil }
            let mime = a["mime"] as? String ?? "application/octet-stream"
            let kind = a["kind"] as? String ?? (mime.hasPrefix("image/") ? "image" : "text")
            if kind == "image", let u = a["dataUrl"] as? String, let comma = u.firstIndex(of: ","), let data = Data(base64Encoded: String(u[u.index(after: comma)...])) {
                let f = Persistence.attachmentsDir.appendingPathComponent(id)
                if !FileManager.default.fileExists(atPath: f.path) { try? data.write(to: f) }
            }
            var o: Dict = ["id": id, "name": a["name"] as? String ?? "file", "mime": mime, "kind": kind]
            if let t = a["text"] as? String { o["text"] = t }
            return o
        }
        d["blocks"] = asDicts(w["blocks"]).map { b -> Dict in
            var o: Dict = ["id": b["id"] as? String ?? uid(), "type": b["type"] as? String ?? "text", "text": b["text"] as? String ?? "",
                           "callId": b["callId"] as? String ?? "", "name": b["name"] as? String ?? "", "args": b["args"] as? String ?? "",
                           "status": b["status"] as? String ?? "done", "startedAt": sec(b["startedAt"]) ?? nowTs()]
            for k in ["result", "artifactId"] { if let v = b[k] as? String { o[k] = v } }
            if let e = sec(b["endedAt"]) { o["endedAt"] = e }
            if let p = b["phase"] as? String { o["phase"] = p }
            if let t = (b["meta"] as? Dict)?["todos"] as? [Any] { o["todos"] = t }
            if let m = b["meta"] as? Dict {
                if let s = m["summary"] as? String { o["summary"] = s }
                if let df = m["diff"] as? Dict, let ls = df["lines"] as? [Dict] {
                    o["diff"] = ["added": df["added"] as? Int ?? 0, "removed": df["removed"] as? Int ?? 0,
                                 "lines": ls.prefix(200).map { ["t": $0["t"] as? String ?? " ", "n": $0["n"] as? Int ?? 0, "s": $0["s"] as? String ?? ""] as Dict }] as Dict
                }
            }
            if let k = b["skipped"] as? Bool { o["skipped"] = k }
            if let a = b["answers"] as? Dict { o["answers"] = a.mapValues { ($0 as? [String])?.joined(separator: ", ") ?? ($0 as? String ?? "") } }
            if let s = b["sources"] as? [Any] { o["sources"] = s.compactMap { $0 as? Dict }.map(sourceFromWeb) }
            return o
        }
        d["artifacts"] = asDicts(w["artifacts"]).map { a -> Dict in
            var o: Dict = ["id": a["id"] as? String ?? uid(), "title": a["title"] as? String ?? "", "kind": a["kind"] as? String ?? "code",
                           "content": a["content"] as? String ?? "", "version": a["version"] as? Int ?? 1]
            if a["kind"] as? String == "image", let c = a["content"] as? String, c.hasPrefix("data:"), let comma = c.firstIndex(of: ",") { o["content"] = String(c[c.index(after: comma)...]) }
            if let l = a["language"] as? String { o["language"] = l }
            return o
        }
        d["sources"] = asDicts(w["sources"]).map(sourceFromWeb)
        if let m = w["mode"] as? String { d["mode"] = m }
        if let f = w["followUps"] as? [String] { d["followUps"] = f }
        if let c = w["cmp"] as? Dict, let g = c["group"] as? String {
            var o: Dict = ["group": g, "lane": c["lane"] as? Int ?? 0]
            if let p = c["providerId"] as? String { o["providerId"] = p }
            if let p = c["picked"] as? Bool { o["picked"] = p }
            d["cmp"] = o
        }
        let altList = asDicts(w["alts"])
        if !altList.isEmpty {
            d["alts"] = altList.enumerated().map { (i, a) -> Dict in
                var x = a; x["id"] = "\(d["id"] as? String ?? "")-v\(i)"; x["role"] = "assistant"
                return messageFromWeb(x)
            }
        }
        return d
    }
    private func sourceFromWeb(_ s: Dict) -> Dict {
        ["n": s["n"] as? Int ?? 0, "title": s["title"] as? String ?? "", "url": s["url"] as? String ?? "", "snippet": s["snippet"] as? String ?? "", "domain": s["domain"] as? String ?? ""]
    }

    /// put image bytes back before uploading
    private func fillData(_ chat: inout Dict) {
        var msgs = asDicts(chat["messages"])
        for i in msgs.indices {
            var atts = asDicts(msgs[i]["attachments"])
            for j in atts.indices where atts[j]["kind"] as? String == "image" && (atts[j]["dataUrl"] as? String ?? "").isEmpty {
                if let id = atts[j]["id"] as? String, let d = try? Data(contentsOf: Persistence.attachmentsDir.appendingPathComponent(id)) {
                    atts[j]["dataUrl"] = "data:\(atts[j]["mime"] as? String ?? "image/jpeg");base64,\(d.base64EncodedString())"
                }
            }
            if msgs[i]["attachments"] != nil { msgs[i]["attachments"] = atts }
        }
        chat["messages"] = msgs
    }

    // MARK: - apply remote values to the store (nil = delete)

    private func applyLocal(_ key: String, _ v: Dict?) {
        let id = String(key.drop { $0 != ":" }.dropFirst())
        if key == "settings" { if let v { applySettings(v) }; return }
        if key == "selected" {
            if let v, let p = v["providerId"] as? String, let m = v["model"] as? String, true {
                store.settings.providerId = p; store.settings.model = m; store.touchState()
            }
            return
        }
        if key.hasPrefix("provider:") {
            if let v, let p = providerFromWeb(v) {
                if let i = store.providers.firstIndex(where: { $0.id == id }) { store.providers[i] = p } else { store.providers.append(p) }
            } else if v == nil {
                store.providers.removeAll { $0.id == id }; Keychain.set("", "key.\(id)")
            }
            store.touchState()
        } else if key.hasPrefix("mcp:") {
            if let v, let m = mcpFromWeb(v) {
                if let i = store.settings.mcpServers.firstIndex(where: { $0.id == id }) { store.settings.mcpServers[i] = m } else { store.settings.mcpServers.append(m) }
            } else if v == nil { store.settings.mcpServers.removeAll { $0.id == id } }
            store.touchState()
        } else if key.hasPrefix("memory:") {
            if let v, let m = memoryFromWeb(v) {
                if let i = store.memories.firstIndex(where: { $0.id == id }) { store.memories[i] = m } else { store.memories.insert(m, at: 0) }
            } else if v == nil { store.memories.removeAll { $0.id == id } }
            store.touchState()
        } else if key.hasPrefix("chat:") {
            if let v {
                guard var c = chatFromWeb(v) else { return }
                for i in c.messages.indices where c.messages[i].status == "streaming" { c.messages[i].status = "stopped" }
                if let i = store.chats.firstIndex(where: { $0.id == id }) { store.chats[i] = c } else { store.chats.insert(c, at: 0) }
                store.chats.sort { $0.updatedAt > $1.updatedAt }
            } else {
                store.chats.removeAll { $0.id == id }
                if store.activeChatId == id { store.activeChatId = nil }
            }
            store.touch(id)
        }
    }

    // MARK: - the sync

    func schedule(_ seconds: Double) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.cfg.auto, self.signedIn else { return }
            if !self.store.running.isEmpty { self.schedule(4); return }
            await self.syncNow()
        }
    }
    /// call after local edits
    func changed() { if cfg.auto && signedIn { schedule(5) } }

    func syncNow() async {
        guard signedIn else { return }
        if running { again = true; return }
        running = true; phase = "syncing"; message = nil
        defer {
            running = false
            if again { again = false; schedule(0.5) } else { schedule(60) }
        }
        do {
            for attempt in 0..<4 {
                let retry = try await pass()
                if !retry { break }
                if attempt == 3 { throw SyncError(message: "Sync kept conflicting; will retry shortly.") }
            }
            cfg.lastSyncAt = nowTs(); saveCfg()
            phase = "idle"
        } catch {
            let e = error as? SyncError ?? SyncError(message: error.localizedDescription)
            if e.code == "auth" { cfg.token = ""; saveCfg() }
            phase = "error"; message = e.message
        }
    }

    private struct Task1 {
        var key: String
        var L: Dict?; var Lh: String?
        var B: SyncBase?; var R: (rev: Int, deleted: Bool)?
        var localChanged: Bool, localDeleted: Bool, remoteChanged: Bool
    }

    private func pass() async throws -> Bool {
        let (local, skip) = localItems()
        let index = try await api("/v1/sync/index")
        var idx: [String: (rev: Int, deleted: Bool, size: Int)] = [:]
        for (k, v) in (index["items"] as? Dict) ?? [:] {
            if let d = v as? Dict { idx[k] = (d["rev"] as? Int ?? 0, d["deleted"] as? Bool ?? false, d["size"] as? Int ?? 0) }
        }
        var usage = (index["usage"] as? Dict).map { (used: ($0["used"] as? NSNumber)?.doubleValue ?? 0, quota: ($0["quota"] as? NSNumber)?.doubleValue ?? 0) }
        if let u = usage { cfg.used = u.used; cfg.quota = u.quota }
        if let a = index["admin"] as? Bool { cfg.admin = a }
        var base = cfg.base

        var tasks: [Task1] = []
        for key in Set(local.keys).union(idx.keys).union(base.keys) where !skip.contains(key) {
            let L = local[key]
            let Lh = L.map { sha(canon($0)) }
            let B = base[key], R = idx[key].map { (rev: $0.rev, deleted: $0.deleted) }
            let localChanged = L != nil && (B == nil || B!.hash != Lh)
            let localDeleted = L == nil && B != nil && B!.hash != nil
            let remoteChanged = R != nil && (B == nil || R!.rev != B!.rev)
            if !localChanged && !localDeleted && !remoteChanged { continue }
            tasks.append(Task1(key: key, L: L, Lh: Lh, B: B, R: R, localChanged: localChanged, localDeleted: localDeleted, remoteChanged: remoteChanged))
        }
        if tasks.isEmpty { return false }

        // pull
        let need = tasks.filter { $0.remoteChanged && !($0.R!.deleted) }.map(\.key)
        var remote: [String: Dict] = [:]
        var i = 0
        while i < need.count {
            let r = try await api("/v1/sync/get", body: ["keys": Array(need[i..<min(i + 8, need.count)])])
            for (k, v) in (r["items"] as? Dict) ?? [:] {
                if let d = (v as? Dict)?["data"] as? String { remote[k] = try decode(d) }
            }
            i += 8
        }

        struct Push { var key: String; var baseRev: Int; var value: Dict?; var hash: String? }
        var pushes: [Push] = []
        var merged = 0
        for t in tasks {
            let key = t.key
            let isChat = key.hasPrefix("chat:")
            if !t.remoteChanged {
                if t.localChanged { pushes.append(Push(key: key, baseRev: t.B?.rev ?? t.R?.rev ?? 0, value: t.L, hash: t.Lh)) }
                else if t.localDeleted { pushes.append(Push(key: key, baseRev: t.B!.rev, value: nil, hash: nil)) }
                continue
            }
            if t.R!.deleted {
                if t.localChanged { pushes.append(Push(key: key, baseRev: t.R!.rev, value: t.L, hash: t.Lh)) }
                else { applyLocal(key, nil); setShadow(key, nil); base[key] = SyncBase(rev: t.R!.rev, hash: nil) }
                continue
            }
            guard var D = remote[key] else { continue }
            if isChat {
                D["messages"] = asDicts(D["messages"]).map { var m = $0; if m["status"] as? String == "streaming" { m["status"] = "stopped" }; return m }
            }
            var final = D
            if let L = t.L, t.localChanged || t.B == nil {
                if isChat { var Lfull = L; fillData(&Lfull); final = mergeChats(Lfull, D) }
                else if t.B != nil, let b = shadow(key) { final = (mergeObj(b, L, D) as? Dict) ?? D }
                merged += 1
            }
            setShadow(key, final)
            applyLocal(key, final)
            // the hash of what the local state looks like now (taken in one go with the apply)
            let nowLocal = localItem(key)
            let nowH = nowLocal.map { sha(canon($0)) }
            base[key] = SyncBase(rev: t.R!.rev, hash: nowH)
            // local state differs from the server after the merge -> upload
            if !same(final, D) {
                var v = final
                if isChat { fillData(&v) }
                pushes.append(Push(key: key, baseRev: t.R!.rev, value: v, hash: nowH))
            }
        }
        cfg.base = base; saveCfg()

        // push
        var conflicted = false
        struct Ready { var p: Push; var data: String?; var size: Int }
        var ready: [Ready] = []
        var tooBig: [String] = []
        for var p in pushes {
            if var v = p.value, p.key.hasPrefix("chat:") { fillData(&v); p.value = v }
            let data = try p.value.map { try encode($0) }
            let size = data.map { $0.utf8.count } ?? 0
            let old = (idx[p.key].flatMap { $0.deleted ? nil : $0.size }) ?? 0
            if var u = usage, data != nil {
                if u.used - Double(old) + Double(size) > u.quota { tooBig.append(p.key); continue }
                u.used += Double(size - old); usage = u
            }
            ready.append(Ready(p: p, data: data, size: size))
        }
        var j = 0
        while j < ready.count {
            let batch = Array(ready[j..<min(j + 6, ready.count)])
            let changes: [Dict] = batch.map { r in
                var c: Dict = ["key": r.p.key, "baseRev": r.p.baseRev, "deleted": r.p.value == nil]
                c["data"] = r.data ?? NSNull()
                return c
            }
            let r = try await api("/v1/sync/put", body: ["changes": changes])
            if let u = r["usage"] as? Dict { cfg.used = (u["used"] as? NSNumber)?.doubleValue; cfg.quota = (u["quota"] as? NSNumber)?.doubleValue }
            for res in asDicts(r["results"]) {
                guard let k = res["key"] as? String, let b = batch.first(where: { $0.p.key == k }) else { continue }
                switch res["status"] as? String {
                case "ok":
                    let rev = res["rev"] as? Int ?? 0
                    if let v = b.p.value { setShadow(k, v); cfg.base[k] = SyncBase(rev: rev, hash: b.p.hash) }
                    else { setShadow(k, nil); cfg.base[k] = SyncBase(rev: rev, hash: nil) }
                case "conflict": conflicted = true
                case "quota": tooBig.append(k)
                default: break
                }
            }
            j += 6
        }
        saveCfg()
        if !tooBig.isEmpty { throw SyncError(message: "\(tooBig.count) item(s) are too big for your free cloud space and were not uploaded.", code: "quota") }
        return conflicted
    }
}
