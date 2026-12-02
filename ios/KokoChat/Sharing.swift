import SwiftUI

// Public chat links and published pages: same server endpoints and same JSON as the web app.

struct ShareOptions {
    var artifacts = true
    var generatedImages = true
    var attachedImages = true
    var attachedFiles = true
    var sources = true
    var reasoning = false
    var toolCalls = true
    var modelNames = true
    var instructions = false
    var expiresInDays = 0
}

let WEB_APP = "https://kokochat.pages.dev"

extension Store {
    func buildShare(_ chat: Chat, _ o: ShareOptions) -> Dict {
        func clip(_ s: String) -> String { s.count > 6000 ? String(s.prefix(6000)) + "…" : s }
        var out: [Dict] = []
        for m in chat.messages where m.status != "streaming" {
            if m.role == "user" {
                var d: Dict = ["role": "user", "createdAt": Int(m.createdAt * 1000)]
                if let t = m.text { d["text"] = t }
                let atts: [Dict] = m.attachments.compactMap { a in
                    if a.isImage { return o.attachedImages ? ["name": a.name, "kind": "image", "dataUrl": a.dataUrl ?? ""] : nil }
                    return o.attachedFiles ? ["name": a.name, "kind": "text", "text": a.text ?? ""] : nil
                }
                if !atts.isEmpty { d["attachments"] = atts }
                if let c = m.cmd, !m.edited { d["cmd"] = ["slash": c.slash, "name": c.name, "input": c.input, "fields": c.fields] as Dict }
                out.append(d)
                continue
            }
            var arts: [Dict] = []
            var have = Set<String>()
            for a in m.artifacts {
                if a.kind == "video" || a.kind == "app" { continue }
                if a.kind == "image" ? !o.generatedImages : !o.artifacts { continue }
                var d: Dict = ["id": a.id, "title": a.title, "kind": a.kind, "content": a.kind == "image" && !a.content.hasPrefix("data:") ? "data:image/png;base64," + a.content : a.content]
                if let l = a.language { d["language"] = l }
                arts.append(d); have.insert(a.id)
            }
            var blocks: [Dict] = []
            for b in m.blocks {
                if b.type == "text", !b.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(["type": "text", "text": b.text]) }
                else if b.type == "reasoning", o.reasoning, !b.text.isEmpty {
                    blocks.append(["type": "reasoning", "text": b.text, "startedAt": Int(b.startedAt * 1000), "endedAt": Int((b.endedAt ?? b.startedAt) * 1000)])
                } else if b.type == "tool" {
                    let makes = ["create_artifact", "generate_image"].contains(b.name)
                    let aid = b.artifactId.flatMap { have.contains($0) ? $0 : nil }
                    if makes && aid == nil { continue }
                    if !(makes || b.name == "web_search" || b.name == "read_url") || !o.toolCalls {
                        if let aid { blocks.append(["type": "artifact", "id": aid]) }
                        continue
                    }
                    var t: Dict = ["type": "tool", "name": b.name, "args": makes ? "{}" : b.args, "status": b.status == "done" ? "done" : "error", "startedAt": Int(b.startedAt * 1000)]
                    if let e = b.endedAt { t["endedAt"] = Int(e * 1000) }
                    if !makes, let r = b.result, !(b.name == "web_search" || b.name == "read_url") || o.sources { t["result"] = clip(r) }
                    if o.sources, let s = b.sources, !s.isEmpty { t["sources"] = s.map { toJSONDict($0) } }
                    if let aid { t["artifactId"] = aid }
                    blocks.append(t)
                }
            }
            for a in arts {
                let id = a["id"] as? String ?? ""
                if !blocks.contains(where: { ($0["type"] as? String == "artifact" && $0["id"] as? String == id) || $0["artifactId"] as? String == id }) { blocks.append(["type": "artifact", "id": id]) }
            }
            var d: Dict = ["role": "assistant", "createdAt": Int(m.createdAt * 1000), "blocks": blocks]
            if !arts.isEmpty { d["artifacts"] = arts }
            if o.sources && !m.sources.isEmpty { d["sources"] = m.sources.map { toJSONDict($0) } }
            if o.modelNames, let mo = m.model { d["model"] = mo; if let pr = providers.first(where: { $0.id == m.cmp?.providerId || $0.models.contains { $0.id == mo } }) { d["preset"] = pr.preset } }
            if let t = m.durationMs { d["durationMs"] = Int(t) }
            if m.status == "stopped" { d["stopped"] = true }
            if let md = m.mode { d["mode"] = md }
            if let c = m.cmp { var x: Dict = ["group": c.group, "lane": c.lane]; if c.picked == true { x["picked"] = true }; d["cmp"] = x }
            out.append(d)
        }
        var chatJSON: Dict = ["v": 1, "title": chat.title, "createdAt": Int(chat.createdAt * 1000), "messages": out]
        if o.modelNames, let m = chat.model { chatJSON["model"] = m }
        if o.instructions, let s = chat.system, !s.trimmingCharacters(in: .whitespaces).isEmpty { chatJSON["instructions"] = s }
        return chatJSON
    }

    func shareLink(_ id: String) -> URL {
        let u = syncer.cfg.url
        let w = u != DEFAULT_SYNC_URL ? "?w=" + (u.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? u) : ""
        return URL(string: "\(WEB_APP)/s/\(id)\(w)")!
    }

    func createShare(chatId: String, _ o: ShareOptions) async throws {
        guard syncer.signedIn else { throw SyncError(message: "Sign in under Settings → Sync to share links.") }
        guard let chat = chat(chatId) else { return }
        let data = try JSONSerialization.data(withJSONObject: buildShare(chat, o))
        let body: Dict = ["title": chat.title, "data": String(data: data, encoding: .utf8) ?? "", "expiresInDays": o.expiresInDays]
        let r = try await syncer.api("/v1/shares", body: body)
        guard let id = r["id"] as? String, let ci = chatIndex(chatId) else { throw SyncError(message: "The server did not return a link.") }
        let sh = ChatShare(id: id, created: ((r["created"] as? NSNumber)?.doubleValue ?? nowTs() * 1000) / 1000,
                           expires: (r["expires"] as? NSNumber).map { $0.doubleValue / 1000 }, size: r["size"] as? Int)
        chats[ci].shares = (chats[ci].shares ?? []) + [sh]
        touch(chatId)
    }

    func revokeShare(chatId: String, id: String) async throws {
        do { _ = try await syncer.api("/v1/shares/\(id)", method: "DELETE") }
        catch let e as SyncError where e.message.lowercased().contains("not found") {}
        if let ci = chatIndex(chatId) { chats[ci].shares?.removeAll { $0.id == id }; touch(chatId) }
    }

    func chatId(forArtifact id: String) -> String? { chats.first { $0.messages.contains { $0.artifacts.contains { $0.id == id } } }?.id }

    /// publish (or update) an html page or diagram; returns its public address
    func publishArtifact(_ a: Artifact) async throws -> URL {
        guard syncer.signedIn else { throw SyncError(message: "Sign in under Settings → Sync to publish pages.") }
        let ref = "\(chatId(forArtifact: a.id) ?? "x")/\(a.id)"
        var body: Dict = ["ref": ref, "title": a.title]
        if a.kind == "html" { body["html"] = a.content } else { body["kind"] = a.kind == "diagram" && !DiagramHTML.isJSON(a.content) ? "mermaid" : a.kind; body["content"] = a.content }
        let r = try await syncer.api("/v1/artifacts", body: body)
        guard let id = r["id"] as? String, let u = URL(string: syncer.cfg.url + "/artifact/" + id) else { throw SyncError(message: "The server did not return an address.") }
        return u
    }
}

func toJSONDict<T: Encodable>(_ v: T) -> Dict {
    guard let d = try? JSONEncoder().encode(v), let o = try? JSONSerialization.jsonObject(with: d) as? Dict else { return [:] }
    return o
}

// MARK: - Share a chat

struct ShareChatView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatId: String
    @State private var o = ShareOptions()
    @State private var busy = false
    @State private var error: String?

    var shares: [ChatShare] { store.chat(chatId)?.shares ?? [] }

    var body: some View {
        NavigationStack {
            Form {
                if !store.syncer.signedIn {
                    Section { Text("Sign in under Settings → Sync first. Links are stored on the sync server and open in the web viewer.").font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Include") {
                    Toggle("Artifacts", isOn: $o.artifacts)
                    Toggle("Generated images", isOn: $o.generatedImages)
                    Toggle("Attached images", isOn: $o.attachedImages)
                    Toggle("Attached files", isOn: $o.attachedFiles)
                    Toggle("Sources", isOn: $o.sources)
                    Toggle("Tool calls", isOn: $o.toolCalls)
                    Toggle("Reasoning", isOn: $o.reasoning)
                    Toggle("Model names", isOn: $o.modelNames)
                    Toggle("Custom instructions", isOn: $o.instructions)
                }
                Section("Link expires") {
                    Picker("Expires", selection: $o.expiresInDays) {
                        Text("Never").tag(0); Text("1 day").tag(1); Text("7 days").tag(7); Text("30 days").tag(30)
                    }.pickerStyle(.segmented)
                }
                Section {
                    Button { create() } label: { Text(busy ? "Creating…" : "Create link") }.disabled(busy || !store.syncer.signedIn)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                if !shares.isEmpty {
                    Section("Links for this chat") {
                        ForEach(shares) { sh in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(store.shareLink(sh.id).absoluteString).font(.footnote).textSelection(.enabled).lineLimit(2)
                                HStack(spacing: 16) {
                                    Text(Date(timeIntervalSince1970: sh.created).formatted(date: .abbreviated, time: .omitted)
                                         + (sh.expires.map { " · expires " + Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? "")).font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Button { UIPasteboard.general.string = store.shareLink(sh.id).absoluteString; store.note("Link copied") } label: { Image(systemName: "doc.on.doc") }
                                    ShareLink(item: store.shareLink(sh.id)) { Image(systemName: "square.and.arrow.up") }
                                    Button(role: .destructive) { revoke(sh.id) } label: { Image(systemName: "trash") }
                                }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Share chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func create() {
        busy = true; error = nil
        Task {
            do { try await store.createShare(chatId: chatId, o); store.note("Link created") }
            catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
            busy = false
        }
    }
    private func revoke(_ id: String) {
        Task { do { try await store.revokeShare(chatId: chatId, id: id) } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription } }
    }
}

// MARK: - Everything shared or published

struct PublishedView: View {
    @Environment(Store.self) private var store
    @State private var pages: [Dict] = []
    @State private var shares: [Dict] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Section("Published pages") {
                if pages.isEmpty { Text(loading ? "Loading…" : "Nothing published yet. Open an HTML page or diagram and tap Publish.").font(.footnote).foregroundStyle(.secondary) }
                ForEach(pages.indices, id: \.self) { i in
                    let p = pages[i]
                    let id = p["id"] as? String ?? ""
                    let url = URL(string: store.syncer.cfg.url + "/artifact/" + id)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p["title"] as? String ?? "Untitled").font(.subheadline.weight(.medium))
                        Text("\(p["views"] as? Int ?? 0) views · \(ByteCountFormatter.string(fromByteCount: Int64(p["size"] as? Int ?? 0), countStyle: .file))").font(.caption).foregroundStyle(.secondary)
                        if let url { LinkRow(url: url) }
                    }
                    .swipeActions { Button(role: .destructive) { remove("/v1/artifacts/\(id)") } label: { Label("Unpublish", systemImage: "trash") } }
                    .contextMenu {
                        if let url { Button { UIPasteboard.general.string = url.absoluteString } label: { Label("Copy link", systemImage: "doc.on.doc") } }
                    }
                }
            }
            Section("Shared chats") {
                if shares.isEmpty { Text(loading ? "Loading…" : "No shared chats.").font(.footnote).foregroundStyle(.secondary) }
                ForEach(shares.indices, id: \.self) { i in
                    let p = shares[i]
                    let id = p["id"] as? String ?? ""
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p["title"] as? String ?? "Shared chat").font(.subheadline.weight(.medium))
                        Text("\(p["views"] as? Int ?? 0) views").font(.caption).foregroundStyle(.secondary)
                        LinkRow(url: store.shareLink(id))
                    }
                    .swipeActions { Button(role: .destructive) { remove("/v1/shares/\(id)") } label: { Label("Delete", systemImage: "trash") } }
                    .contextMenu { Button { UIPasteboard.general.string = store.shareLink(id).absoluteString } label: { Label("Copy link", systemImage: "doc.on.doc") } }
                }
            }
        }
        .navigationTitle("Published & shared")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard store.syncer.signedIn else { error = "Sign in under Settings → Sync first."; loading = false; return }
        do {
            pages = asDictList(try await store.syncer.api("/v1/artifacts")["artifacts"])
            shares = asDictList(try await store.syncer.api("/v1/shares")["shares"])
            error = nil
        } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
        loading = false
    }
    private func remove(_ path: String) {
        Task {
            do { _ = try await store.syncer.api(path, method: "DELETE") } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
            if path.hasPrefix("/v1/shares/") { let id = String(path.dropFirst("/v1/shares/".count)); for i in store.chats.indices { store.chats[i].shares?.removeAll { $0.id == id } } }
            await load()
        }
    }
    private func asDictList(_ v: Any?) -> [Dict] { (v as? [Any])?.compactMap { $0 as? Dict } ?? [] }
}


struct LinkRow: View {
    let url: URL
    @State private var copied = false
    var body: some View {
        HStack(spacing: 10) {
            Text(url.absoluteString).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button { UIPasteboard.general.string = url.absoluteString; copied = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false } } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(.borderless)
            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
        }
    }
}
