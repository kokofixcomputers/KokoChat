import Foundation
import SwiftUI
import CryptoKit
import AuthenticationServices

// MARK: - Data

struct McpTool: Codable, Hashable { var name: String; var description: String?; var schema: JSON? }
struct McpOAuth: Codable, Hashable {
    var clientId: String
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Double?
    var tokenEndpoint: String
    var resource: String?
}
struct McpServer: Codable, Identifiable, Hashable {
    var id: String = uid()
    var name: String
    var url: String
    var token = ""
    var enabled = true
    var tools: [McpTool] = []
    var disabledTools: [String] = []
    var oauth: McpOAuth?
}

// MARK: - Client (MCP over streamable HTTP, JSON-RPC)

private var mcpSessions: [String: String] = [:]
private var mcpRid = 1

extension Store {
    func updateMcp(_ id: String, _ f: (inout McpServer) -> Void) {
        guard let i = settings.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        f(&settings.mcpServers[i]); touchState()
    }

    private func mcpAuthHeader(_ s: McpServer) async -> String? {
        if var o = s.oauth {
            if let exp = o.expiresAt, exp < nowTs() + 30, let r = o.refreshToken, let n = try? await McpAuth.refresh(o, r) {
                o = n; updateMcp(s.id) { $0.oauth = n }
            }
            return "Bearer " + o.accessToken
        }
        let t = s.token.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        return t.range(of: #"^(bearer|basic)\s"#, options: [.regularExpression, .caseInsensitive]) != nil ? t : "Bearer " + t
    }

    private func mcpRPC(_ s: McpServer, _ method: String, _ params: Any, notify: Bool = false) async throws -> [String: Any]? {
        guard let u = URL(string: s.url) else { throw ApiError(message: "That server address isn't valid.") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let a = await mcpAuthHeader(s) { req.setValue(a, forHTTPHeaderField: "Authorization") }
        if let sid = mcpSessions[s.id] { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        let id = notify ? nil : mcpRid
        if !notify { mcpRid += 1 }
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { body["id"] = id }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let h = resp as! HTTPURLResponse
        if let sid = h.value(forHTTPHeaderField: "Mcp-Session-Id") { mcpSessions[s.id] = sid }
        if h.statusCode == 401 { throw McpHTTP(status: 401, message: "Authorization required. Open Settings → MCP servers and tap Authorize.", www: h.value(forHTTPHeaderField: "WWW-Authenticate")) }
        if !(200..<300).contains(h.statusCode) {
            var t = ""; for try await l in bytes.lines { t += l; if t.count > 160 { break } }
            throw McpHTTP(status: h.statusCode, message: "MCP \(h.statusCode)\(t.isEmpty ? "" : " — \(t.prefix(160))")", www: nil)
        }
        if notify || h.statusCode == 202 { return nil }
        var msg: [String: Any]?
        if (h.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/event-stream") {
            for try await line in bytes.lines where line.hasPrefix("data:") {
                if let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], (j["id"] as? Int) == id { msg = j; break }
            }
        } else {
            var d = Data(); for try await b in bytes { d.append(b) }
            msg = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        guard let m = msg else { throw ApiError(message: "MCP: empty response") }
        if let e = m["error"] as? [String: Any] { throw ApiError(message: (e["message"] as? String) ?? "MCP error") }
        return m["result"] as? [String: Any] ?? [:]
    }

    private func mcpInit(_ s: McpServer) async throws {
        mcpSessions[s.id] = nil
        _ = try await mcpRPC(s, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "Koko Chat", "version": "1.0.0"]])
        _ = try? await mcpRPC(s, "notifications/initialized", [String: Any](), notify: true)
    }

    private func mcpSession<T>(_ s: McpServer, _ f: () async throws -> T) async throws -> T {
        if mcpSessions[s.id] == nil { try await mcpInit(s) }
        do { return try await f() }
        catch let e as McpHTTP where e.status == 404 || e.status == 400 { try await mcpInit(s); return try await f() }
    }

    func mcpListTools(_ s: McpServer) async throws -> [McpTool] {
        mcpSessions[s.id] = nil
        return try await mcpSession(s) {
            var out: [McpTool] = []
            var cursor: String?
            repeat {
                let r = try await mcpRPC(s, "tools/list", cursor.map { ["cursor": $0] } ?? [String: Any]())
                for t in (r?["tools"] as? [[String: Any]]) ?? [] { out.append(McpTool(name: t["name"] as? String ?? "", description: t["description"] as? String, schema: t["inputSchema"].map { JSON(any: $0) })) }
                cursor = r?["nextCursor"] as? String
            } while cursor != nil
            return out
        }
    }

    func mcpCall(_ s: McpServer, _ name: String, _ args: [String: Any]) async throws -> String {
        let r = try await mcpSession(s) { try await mcpRPC(s, "tools/call", ["name": name, "arguments": args]) }
        var parts: [String] = []
        for c in (r?["content"] as? [[String: Any]]) ?? [] {
            switch c["type"] as? String {
            case "text": parts.append(c["text"] as? String ?? "")
            case "resource": parts.append(((c["resource"] as? [String: Any])?["text"] as? String) ?? "[resource]")
            default: parts.append("[\(c["type"] as? String ?? "?") content omitted]")
            }
        }
        if parts.isEmpty, let sc = r?["structuredContent"], let d = try? JSONSerialization.data(withJSONObject: sc) { parts.append(String(decoding: d, as: UTF8.self)) }
        let text = String(parts.joined(separator: "\n").prefix(30000))
        return r?["isError"] as? Bool == true ? "Error: \(text)" : (text.isEmpty ? "(no output)" : text)
    }

    private func mcpSlug(_ s: String) -> String {
        let r = s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return r.isEmpty ? "srv" : String(r.prefix(16))
    }
    private func mcpName(_ s: McpServer, _ t: McpTool) -> String {
        String("mcp_\(mcpSlug(s.name))__\(t.name.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression))".prefix(64))
    }

    func mcpToolSpecs() -> [ToolSpec] {
        var out: [ToolSpec] = []
        var seen = Set<String>()
        for s in settings.mcpServers where s.enabled {
            for t in s.tools where !s.disabledTools.contains(t.name) {
                let n = mcpName(s, t)
                if !seen.insert(n).inserted { continue }
                var params: [String: Any] = ["type": "object", "properties": [String: Any]()]
                if let sch = t.schema?.any as? [String: Any], sch["type"] as? String == "object" { params = sch }
                out.append(ToolSpec(name: n, description: String("[\(s.name)] \(t.description ?? t.name)".prefix(1000)), parameters: params))
            }
        }
        return out
    }
    func mcpBinding(_ name: String) -> (McpServer, String)? {
        for s in settings.mcpServers where s.enabled { for t in s.tools where mcpName(s, t) == name && !s.disabledTools.contains(t.name) { return (s, t.name) } }
        return nil
    }
}

struct McpHTTP: LocalizedError {
    var status: Int
    var message: String
    var www: String?
    var errorDescription: String? { message }
}

// MARK: - OAuth (discovery, dynamic client registration, PKCE)

@MainActor
final class McpAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = McpAuth()
    static let redirect = "kokochat://oauth/callback"
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }

    private static func getJSON(_ s: String) async -> [String: Any]? {
        guard let u = URL(string: s) else { return nil }
        var r = URLRequest(url: u); r.setValue("application/json", forHTTPHeaderField: "Accept"); r.timeoutInterval = 15
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
    private static func form(_ url: String, _ p: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        var c = URLComponents(); c.queryItems = p.map { URLQueryItem(name: $0.key, value: $0.value) }
        r.httpBody = (c.percentEncodedQuery ?? "").data(using: .utf8)
        let (d, resp) = try await URLSession.shared.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw ApiError(message: "Token request failed (\(h.statusCode)): \((j["error_description"] as? String) ?? (j["error"] as? String) ?? "")") }
        return j
    }
    private static func b64url(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    static func refresh(_ o: McpOAuth, _ refresh: String) async throws -> McpOAuth {
        var p = ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": o.clientId]
        if let r = o.resource { p["resource"] = r }
        let j = try await form(o.tokenEndpoint, p)
        guard let at = j["access_token"] as? String else { throw ApiError(message: "Could not refresh the sign-in.") }
        var n = o
        n.accessToken = at
        n.refreshToken = (j["refresh_token"] as? String) ?? refresh
        n.expiresAt = (j["expires_in"] as? Double).map { nowTs() + $0 }
        return n
    }

    func authorize(_ s: McpServer, www: String?) async throws -> McpOAuth {
        guard let u = URL(string: s.url), let origin = u.scheme.flatMap({ sc in u.host.map { "\(sc)://\($0)\(u.port.map { ":\($0)" } ?? "")" } }) else { throw ApiError(message: "Bad server address.") }
        let path = u.path.hasSuffix("/") ? String(u.path.dropLast()) : u.path
        let hinted = www.flatMap { $0.range(of: #"resource_metadata="([^"]+)""#, options: .regularExpression) }.map { String(www![$0]).replacingOccurrences(of: "resource_metadata=\"", with: "").dropLast() }.map(String.init)
        var prm: [String: Any]?
        if let h = hinted { prm = await Self.getJSON(h) }
        if prm == nil { prm = await Self.getJSON("\(origin)/.well-known/oauth-protected-resource\(path)") }
        if prm == nil { prm = await Self.getJSON("\(origin)/.well-known/oauth-protected-resource") }
        let issuer = ((prm?["authorization_servers"] as? [String])?.first) ?? origin
        let iu = URL(string: issuer)!
        let ipath = iu.path.hasSuffix("/") ? String(iu.path.dropLast()) : iu.path
        let io = "\(iu.scheme ?? "https")://\(iu.host ?? "")\(iu.port.map { ":\($0)" } ?? "")"
        var meta = await Self.getJSON("\(io)/.well-known/oauth-authorization-server\(ipath)")
        if meta == nil { meta = await Self.getJSON("\(io)/.well-known/openid-configuration\(ipath)") }
        if meta == nil { meta = await Self.getJSON("\(issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/.well-known/openid-configuration") }
        guard let m = meta, let authEp = m["authorization_endpoint"] as? String, let tokEp = m["token_endpoint"] as? String else { throw ApiError(message: "Could not discover OAuth endpoints for this server.") }
        let resource = (prm?["resource"] as? String) ?? s.url
        let scope = www.flatMap { $0.range(of: #"scope="([^"]+)""#, options: .regularExpression) }.map { String(www![$0]).replacingOccurrences(of: "scope=\"", with: "").dropLast() }.map(String.init) ?? ((prm?["scopes_supported"] as? [String])?.joined(separator: " ") ?? "")

        var clientId = s.oauth?.clientId ?? ""
        if clientId.isEmpty {
            guard let reg = m["registration_endpoint"] as? String, let ru = URL(string: reg) else { throw ApiError(message: "This server has no dynamic client registration.") }
            var r = URLRequest(url: ru); r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: ["client_name": "Koko Chat", "redirect_uris": [Self.redirect], "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"], "token_endpoint_auth_method": "none"])
            let (d, resp) = try await URLSession.shared.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode ?? 0 < 300, let cid = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["client_id"] as? String else { throw ApiError(message: "Client registration failed: \(String(decoding: d, as: UTF8.self).prefix(160))") }
            clientId = cid
        }
        let verifier = Self.b64url(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        let challenge = Self.b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.b64url(Data((0..<16).map { _ in UInt8.random(in: 0...255) }))
        var c = URLComponents(string: authEp)!
        var items = c.queryItems ?? []
        items += [.init(name: "response_type", value: "code"), .init(name: "client_id", value: clientId), .init(name: "redirect_uri", value: Self.redirect), .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state), .init(name: "resource", value: resource)]
        if !scope.isEmpty { items.append(.init(name: "scope", value: scope)) }
        c.queryItems = items
        let cb: URL = try await withCheckedThrowingContinuation { cont in
            let sess = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: "kokochat") { url, err in
                if let url { cont.resume(returning: url) }
                else if let e = err as? ASWebAuthenticationSessionError, e.code == .canceledLogin { cont.resume(throwing: ApiError(message: "The sign-in window was closed.")) }
                else { cont.resume(throwing: err ?? ApiError(message: "Sign-in failed.")) }
            }
            sess.presentationContextProvider = self
            session = sess
            if !sess.start() { cont.resume(throwing: ApiError(message: "The sign-in window could not open.")) }
        }
        let q = URLComponents(url: cb, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ n: String) -> String? { q.first { $0.name == n }?.value }
        if let e = v("error") { throw ApiError(message: "Sign-in failed: \(e)") }
        guard let code = v("code"), v("state") == state else { throw ApiError(message: "The sign-in answer did not match this request.") }
        let j = try await Self.form(tokEp, ["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "client_id": clientId, "code_verifier": verifier, "resource": resource])
        guard let at = j["access_token"] as? String else { throw ApiError(message: "No access token came back.") }
        return McpOAuth(clientId: clientId, accessToken: at, refreshToken: j["refresh_token"] as? String, expiresAt: (j["expires_in"] as? Double).map { nowTs() + $0 }, tokenEndpoint: tokEp, resource: resource)
    }
}

// MARK: - Settings screens

struct McpView: View {
    @Environment(Store.self) private var store
    @State private var adding = false
    var body: some View {
        List {
            Section(footer: Text("MCP servers give the AI extra tools (databases, GitHub, Notion, your own). Add the server's HTTP address; sign in with OAuth or paste a token.")) {
                ForEach(store.settings.mcpServers) { s in
                    NavigationLink { McpDetailView(id: s.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) { Text(s.name).font(.body.weight(.medium)); Text(s.url).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer()
                            Text("\(s.tools.count) tools").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if store.settings.mcpServers.isEmpty { Text("No servers yet").foregroundStyle(.secondary) }
            }
            Section { Button { adding = true } label: { Label("Add server", systemImage: "plus") } }
        }
        .navigationTitle("MCP servers")
        .sheet(isPresented: $adding) { NavigationStack { McpAddView() } }
    }
}

struct McpAddView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                TextField("https://example.com/mcp", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                SecureField("Token (optional)", text: $token).textInputAutocapitalization(.never)
            }
            Section { Button("Add") {
                store.settings.mcpServers.append(McpServer(name: name.isEmpty ? (URL(string: url)?.host ?? "Server") : name, url: url.trimmingCharacters(in: .whitespaces), token: token))
                store.touchState(); dismiss()
            }.disabled(URL(string: url.trimmingCharacters(in: .whitespaces))?.host == nil) }
        }
        .navigationTitle("Add MCP server").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}

struct McpDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var busy = false
    @State private var status: String?
    var s: McpServer? { store.settings.mcpServers.first { $0.id == id } }

    func refresh(www: String? = nil) async {
        guard let s else { return }
        busy = true; status = nil
        do {
            let tools = try await store.mcpListTools(s)
            store.updateMcp(id) { $0.tools = tools }
            status = "Found \(tools.count) tools"
        } catch let e as McpHTTP where e.status == 401 {
            status = e.message
        } catch { status = error.localizedDescription }
        busy = false
    }

    func authorize() async {
        guard let s else { return }
        busy = true; status = nil
        do {
            var www: String?
            do { _ = try await store.mcpListTools(s) } catch let e as McpHTTP where e.status == 401 { www = e.www }
            let o = try await McpAuth.shared.authorize(s, www: www)
            store.updateMcp(id) { $0.oauth = o }
            busy = false
            await refresh()
        } catch { status = error.localizedDescription; busy = false }
    }

    var body: some View {
        if let s {
            Form {
                Section {
                    Toggle("Enabled", isOn: Binding(get: { s.enabled }, set: { v in store.updateMcp(id) { $0.enabled = v } }))
                    TextField("Name", text: Binding(get: { s.name }, set: { v in store.updateMcp(id) { $0.name = v } }))
                    TextField("URL", text: Binding(get: { s.url }, set: { v in store.updateMcp(id) { $0.url = v } })).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField("Token", text: Binding(get: { s.token }, set: { v in store.updateMcp(id) { $0.token = v } })).textInputAutocapitalization(.never)
                }
                Section {
                    Button { Task { await authorize() } } label: { Label(s.oauth == nil ? "Authorize (OAuth)" : "Re-authorize", systemImage: "person.badge.key") }.disabled(busy)
                    if s.oauth != nil { Button("Sign out") { store.updateMcp(id) { $0.oauth = nil } } }
                    Button { Task { await refresh() } } label: { HStack { Label("Fetch tools", systemImage: "arrow.triangle.2.circlepath"); Spacer(); if busy { ProgressView() } } }.disabled(busy)
                    if let status { Text(status).font(.footnote).foregroundStyle(status.hasPrefix("Found") ? .green : .red) }
                }
                Section("\(s.tools.count) tools") {
                    ForEach(s.tools, id: \.name) { t in
                        Toggle(isOn: Binding(get: { !s.disabledTools.contains(t.name) }, set: { on in store.updateMcp(id) { $0.disabledTools = on ? $0.disabledTools.filter { $0 != t.name } : $0.disabledTools + [t.name] } })) {
                            VStack(alignment: .leading, spacing: 1) { Text(t.name).font(.system(size: 14, design: .monospaced)); if let d = t.description { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2) } }
                        }
                    }
                }
                Section { Button("Remove server", role: .destructive) { store.settings.mcpServers.removeAll { $0.id == id }; store.touchState(); dismiss() } }
            }
            .navigationTitle(s.name).navigationBarTitleDisplayMode(.inline)
        }
    }
}
