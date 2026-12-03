import SwiftUI

// Remote Code mode: continue a Code session that runs on one of your computers. The computer (desktop app with
// "Remote Code mode" switched on) does all the work; this phone sends commands and shows what the computer
// publishes, both end-to-end encrypted with the sync passphrase and relayed by the sync server.

struct RemoteHost: Identifiable, Hashable { var id: String; var name: String; var online: Bool; var seen: Double }
struct RemoteSession: Identifiable, Hashable { var id: String; var title: String; var cwd: String; var updatedAt: Double; var running: Bool; var pending: Int; var perm: String }
struct RemoteIndex { var name = ""; var folders: [String] = []; var sessions: [RemoteSession] = [] }

@Observable @MainActor
final class RemoteClient {
    static let shared = RemoteClient()
    var hosts: [RemoteHost] = []
    var index: [String: RemoteIndex] = [:]
    var error: String?
    var loading = false
    @ObservationIgnored private weak var store: Store?
    @ObservationIgnored private var revs: [String: Int] = [:]
    /// messages sent from the phone that the computer has not published back yet
    @ObservationIgnored var modelPinned: [String: Date] = [:]
    @ObservationIgnored var pendingMsgs: [String: [Message]] = [:]

    func bind(_ s: Store) { store = s }
    var syncer: Syncer? { store?.syncer }
    var signedIn: Bool { syncer?.signedIn ?? false }

    func refreshHosts() async {
        guard let sy = syncer, sy.signedIn else { return }
        loading = true; defer { loading = false }
        do {
            let r = try await sy.api("/v1/remote/hosts")
            hosts = (r["hosts"] as? [Dict] ?? []).map { RemoteHost(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "Computer", online: $0["online"] as? Bool ?? false, seen: ($0["seen"] as? Double ?? 0) / 1000) }
            error = nil
        } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
    }

    func command(_ host: String, _ c: Dict) async throws {
        guard let sy = syncer else { return }
        let data = try sy.encode(c)
        _ = try await sy.api("/v1/remote/cmd", body: ["hostId": host, "data": data])
    }

    /// the newest copy of a state document, or nil when nothing changed since last time
    private func state(_ host: String, _ key: String) async throws -> Dict? {
        guard let sy = syncer else { return nil }
        let rk = host + "|" + key
        let r = try await sy.api("/v1/remote/state/get", body: ["hostId": host, "key": key, "rev": revs[rk] ?? 0])
        guard let rev = r["rev"] as? Int, rev > 0, r["same"] as? Bool != true, let data = r["data"] as? String else { return nil }
        let d = try sy.decode(data)
        revs[rk] = rev
        return d
    }

    func refreshIndex(_ host: String) async {
        do {
            guard let d = try await state(host, "index") else { return }
            var ix = RemoteIndex(name: d["name"] as? String ?? "", folders: d["folders"] as? [String] ?? [])
            ix.sessions = (d["chats"] as? [Dict] ?? []).map { RemoteSession(id: $0["id"] as? String ?? "", title: $0["title"] as? String ?? "Session", cwd: $0["cwd"] as? String ?? "", updatedAt: (($0["updatedAt"] as? Double) ?? 0) / 1000, running: $0["running"] as? Bool ?? false, pending: $0["pending"] as? Int ?? 0, perm: $0["perm"] as? String ?? "auto") }
            index[host] = ix
            error = nil
        } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
    }

    /// fetch one session's latest state into the local chat list
    func pull(host: String, chatId: String) async {
        guard let store, let sy = store.syncer as Syncer? else { return }
        do {
            guard let d = try await state(host, "chat:" + chatId), let w = d["chat"] as? Dict, var c = sy.chatFromWeb(w) else { return }
            let running = d["running"] as? Bool ?? false
            let apps = (d["approvals"] as? [Dict] ?? []).map { RemoteApproval(id: $0["id"] as? String ?? "", kind: $0["kind"] as? String ?? "command", title: $0["title"] as? String ?? "", detail: $0["detail"] as? String, risky: $0["risky"] as? String, purpose: $0["purpose"] as? String, rule: $0["rule"] as? String) }
            let old = store.chat(chatId)?.remote
            if let pin = modelPinned[chatId], Date().timeIntervalSince(pin) < 8, let cur = store.chat(chatId) { c.providerId = cur.providerId; c.model = cur.model }
            c.remote = RemoteInfo(hostId: host, hostName: old?.hostName ?? "", cwd: w["cwd"] as? String ?? old?.cwd ?? "", running: running, perm: d["perm"] as? String ?? "auto", approvals: apps)
            // keep what was typed on the phone until the computer has it
            let theirs = c.messages.filter { $0.role == "user" }.suffix(6).compactMap { $0.text }
            pendingMsgs[chatId] = (pendingMsgs[chatId] ?? []).filter { m in !theirs.contains(m.text ?? "") && Date().timeIntervalSince1970 - m.createdAt < 120 }
            c.messages += pendingMsgs[chatId] ?? []
            if let i = store.chatIndex(chatId) { store.chats[i] = c } else { store.chats.insert(c, at: 0) }
            if running { store.running.insert(chatId) } else { store.running.remove(chatId) }
            store.touch(chatId)
        } catch { self.error = (error as? SyncError)?.message ?? error.localizedDescription }
    }

    /// create (or reuse) the local view of a session and show it
    func open(host: RemoteHost, session s: RemoteSession, store: Store) {
        if store.chat(s.id) == nil {
            var c = Chat(id: s.id, title: s.title)
            c.updatedAt = s.updatedAt
            c.remote = RemoteInfo(hostId: host.id, hostName: host.name, cwd: s.cwd, running: s.running, perm: s.perm)
            store.chats.insert(c, at: 0)
        }
        store.activeChatId = s.id
    }
}

extension Store {
    func remoteSend(_ chatId: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = chatIndex(chatId), let r = chats[i].remote else { return }
        RemoteClient.shared.bind(self)
        let m = Message(role: "user", text: t)
        chats[i].messages.append(m)
        RemoteClient.shared.pendingMsgs[chatId, default: []].append(m)
        running.insert(chatId)
        Task { do { try await RemoteClient.shared.command(r.hostId, ["t": "send", "chatId": chatId, "text": t]) } catch { RemoteClient.shared.error = (error as? SyncError)?.message ?? error.localizedDescription } }
    }
    /// retry the last reply on the computer (with whatever model is selected there now)
    func remoteRetry(_ chatId: String) {
        guard let r = chat(chatId)?.remote else { return }
        RemoteClient.shared.bind(self)
        running.insert(chatId)
        Task { do { try await RemoteClient.shared.command(r.hostId, ["t": "retry", "chatId": chatId]) } catch { RemoteClient.shared.error = (error as? SyncError)?.message ?? error.localizedDescription; running.remove(chatId) } }
    }
    func remoteStop(_ chatId: String) {
        guard let r = chat(chatId)?.remote else { return }
        RemoteClient.shared.bind(self)
        Task { try? await RemoteClient.shared.command(r.hostId, ["t": "stop", "chatId": chatId]) }
    }
    func remoteStart(host: RemoteHost, cwd: String, text: String) {
        RemoteClient.shared.bind(self)
        let id = uid() + uid()
        var c = Chat(id: id, title: String(text.prefix(40)))
        c.remote = RemoteInfo(hostId: host.id, hostName: host.name, cwd: cwd, running: true)
        let m = Message(role: "user", text: text)
        c.messages = [m]
        RemoteClient.shared.pendingMsgs[id] = [m]
        chats.insert(c, at: 0); running.insert(id); activeChatId = id
        Task { do { try await RemoteClient.shared.command(host.id, ["t": "new", "id": id, "cwd": cwd, "text": text]) } catch { RemoteClient.shared.error = (error as? SyncError)?.message ?? error.localizedDescription } }
    }
    func remoteDecide(_ chatId: String, _ a: RemoteApproval, _ decision: String) {
        guard let i = chatIndex(chatId), let r = chats[i].remote else { return }
        RemoteClient.shared.bind(self)
        chats[i].remote?.approvals.removeAll { $0.id == a.id }
        Task { try? await RemoteClient.shared.command(r.hostId, ["t": "approve", "chatId": chatId, "approvalId": a.id, "decision": decision]) }
    }
    func remoteSetPerm(_ chatId: String, _ mode: String) {
        guard let i = chatIndex(chatId), let r = chats[i].remote else { return }
        RemoteClient.shared.bind(self)
        chats[i].remote?.perm = mode
        Task { try? await RemoteClient.shared.command(r.hostId, ["t": "perm", "chatId": chatId, "mode": mode]) }
    }
}

// MARK: - Views

struct RemoteCodeView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var column: NavigationSplitViewColumn
    private var client: RemoteClient { RemoteClient.shared }

    var body: some View {
        NavigationStack {
            List {
                if !store.syncer.signedIn {
                    Text("Sign in under Settings → Sync first. Your phone reaches your computer through your sync account.").foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(client.hosts) { h in
                            NavigationLink { RemoteHostView(host: h, column: $column, close: { dismiss() }) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "desktopcomputer").font(.title3).frame(width: 30)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(h.name).font(.body.weight(.medium))
                                        Text(h.online ? "Online" : "Offline · last seen \(Date(timeIntervalSince1970: h.seen).formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(h.online ? .green : .secondary)
                                    }
                                }
                            }
                        }
                        if client.hosts.isEmpty && !client.loading {
                            Text("No computers yet. Open KokoChat on your computer, go to Settings → Remote Code mode and switch it on. The computer must stay on, awake and online with the app open.").font(.callout).foregroundStyle(.secondary)
                        }
                    } header: { Text("Your computers") } footer: { if let e = client.error { Text(e).foregroundStyle(.red) } }
                }
            }
            .navigationTitle("Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } } }
            .refreshable { await client.refreshHosts() }
            .task {
                client.bind(store)
                while !Task.isCancelled { await client.refreshHosts(); try? await Task.sleep(for: .seconds(6)) }
            }
        }
    }
}

struct RemoteHostView: View {
    @Environment(Store.self) private var store
    let host: RemoteHost
    @Binding var column: NavigationSplitViewColumn
    let close: () -> Void
    @State private var showNew = false
    private var client: RemoteClient { RemoteClient.shared }
    var ix: RemoteIndex { client.index[host.id] ?? RemoteIndex() }

    var body: some View {
        List {
            Section {
                Button { showNew = true } label: { Label("New session", systemImage: "plus.circle.fill") }.disabled(ix.folders.isEmpty)
                if ix.folders.isEmpty { Text("Waiting for \(host.name)… it shares the folders you have used in Code mode.").font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Sessions") {
                ForEach(ix.sessions) { s in
                    Button { client.open(host: host, session: s, store: store); column = .detail; close() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(s.title).font(.body.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
                                if s.running { ProgressView().controlSize(.mini) }
                                if s.pending > 0 { Text("needs approval").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(.orange.opacity(0.2), in: Capsule()).foregroundStyle(.orange) }
                            }
                            Text((s.cwd as NSString).lastPathComponent + " · " + Date(timeIntervalSince1970: s.updatedAt).formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if ix.sessions.isEmpty { Text("No sessions yet").foregroundStyle(.secondary) }
            }
            if let e = client.error { Section { Text(e).foregroundStyle(.red) } }
        }
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { while !Task.isCancelled { await client.refreshIndex(host.id); try? await Task.sleep(for: .seconds(3)) } }
        .sheet(isPresented: $showNew) { NewRemoteSession(host: host, folders: ix.folders) { cwd, text in store.remoteStart(host: host, cwd: cwd, text: text); showNew = false; column = .detail; close() } }
    }
}

struct NewRemoteSession: View {
    let host: RemoteHost
    let folders: [String]
    let start: (String, String) -> Void
    @State private var cwd = ""
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Folder on \(host.name)") {
                    Picker("Folder", selection: $cwd) { ForEach(folders, id: \.self) { Text(($0 as NSString).lastPathComponent + "  " + $0).tag($0) } }.pickerStyle(.inline).labelsHidden()
                }
                Section("What should the agent do?") { TextEditor(text: $text).frame(minHeight: 120) }
            }
            .navigationTitle("New session").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Start") { start(cwd, text.trimmingCharacters(in: .whitespacesAndNewlines)) }.disabled(cwd.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .onAppear { if cwd.isEmpty { cwd = folders.first ?? "" } }
        }
    }
}

/// The chat for a session running on a computer: the normal chat view plus a status bar and approval cards.
struct RemoteChatScreen: View {
    @Environment(Store.self) private var store
    let chatId: String
    var chat: Chat? { store.chat(chatId) }

    var body: some View {
        ChatView(chatId: chatId)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let r = chat?.remote {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "desktopcomputer").font(.footnote)
                            Text("\(r.hostName.isEmpty ? "Computer" : r.hostName) · \((r.cwd as NSString).lastPathComponent)").font(.footnote.weight(.medium)).lineLimit(1)
                            Spacer()
                            Menu {
                                Picker("Permissions", selection: Binding(get: { r.perm }, set: { store.remoteSetPerm(chatId, $0) })) {
                                    Text("Ask before changes").tag("ask"); Text("Accept edits").tag("acceptEdits"); Text("Auto").tag("auto")
                                }
                            } label: { Label(permName(r.perm), systemImage: "lock.shield").font(.caption) }
                        }.padding(.horizontal, 14).padding(.vertical, 6).foregroundStyle(Theme.muted)
                        ForEach(r.approvals) { a in ApprovalCard(chatId: chatId, a: a) }
                    }.background(.bar)
                }
            }
            .task(id: chat?.remote?.hostId) {
                guard let host = chat?.remote?.hostId else { return }
                RemoteClient.shared.bind(store)
                var n = 0
                while !Task.isCancelled {
                    if n % 15 == 0 { try? await RemoteClient.shared.command(host, ["t": "watch", "chatId": chatId]) }
                    await RemoteClient.shared.pull(host: host, chatId: chatId)
                    n += 1
                    try? await Task.sleep(for: .seconds(store.running.contains(chatId) ? 1.2 : 2.5))
                }
            }
    }
    func permName(_ p: String) -> String { p == "ask" ? "Ask" : p == "acceptEdits" ? "Accept edits" : "Auto" }
}

struct ApprovalCard: View {
    @Environment(Store.self) private var store
    let chatId: String
    let a: RemoteApproval
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(a.title, systemImage: a.kind == "command" ? "terminal" : "pencil").font(.subheadline.weight(.semibold))
            if let p = a.purpose, !p.isEmpty { Text(p).font(.footnote).foregroundStyle(.secondary) }
            if let d = a.detail, !d.isEmpty { Text(d).font(.system(size: 12, design: .monospaced)).lineLimit(6).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8)) }
            if let r = a.risky { Text(r).font(.footnote).foregroundStyle(.red) }
            HStack {
                Button { store.remoteDecide(chatId, a, "once") } label: { Text("Allow").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                if a.kind == "command", a.rule != nil { Button { store.remoteDecide(chatId, a, "always") } label: { Text("Always").frame(maxWidth: .infinity) }.buttonStyle(.bordered) }
                else if a.kind == "edit" { Button { store.remoteDecide(chatId, a, "session") } label: { Text("This session").frame(maxWidth: .infinity) }.buttonStyle(.bordered) }
                Button(role: .destructive) { store.remoteDecide(chatId, a, "deny") } label: { Text("Deny").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
            }.controlSize(.small)
        }
        .padding(12).background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 12)
    }
}
