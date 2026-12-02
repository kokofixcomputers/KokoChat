import Foundation
import CryptoKit

/// A persistent Linux VM per chat, from Freestyle (freestyle.sh). The app talks to Freestyle's API directly with your key.
struct SandboxError: LocalizedError {
    var message: String
    var status = 0
    var errorDescription: String? { message }
}

enum SandboxTools {
    static let exec = ToolSpec(name: "sandbox_exec", description: "Run a shell command in your persistent Linux sandbox (a real VM, one per chat, created automatically on first use). It has internet access, keeps files between calls, and lets you install packages, run and test code, use git, build projects and start servers. Commands must be non-interactive. Each call is limited to 300 seconds, so start long-running servers in the background (nohup cmd > /tmp/app.log 2>&1 &) and check their log afterwards.", parameters: obj(["command": str("The shell command."), "timeout_seconds": ["type": "integer", "description": "1-300, default 60."], "workdir": str("Directory to run in (created if missing).")], ["command"]))
    static let write = ToolSpec(name: "sandbox_write_file", description: "Create or overwrite a text file in the sandbox. Prefer this over echo/heredocs for source files. Parent directories are created automatically.", parameters: obj(["path": str("Absolute path (or ~/relative)."), "content": str("File content."), "executable": ["type": "boolean"]], ["path", "content"]))
    static let read = ToolSpec(name: "sandbox_read_file", description: "Read a text file from the sandbox.", parameters: obj(["path": str("Absolute path (or ~/relative).")], ["path"]))
    static let expose = ToolSpec(name: "sandbox_expose_port", description: "DEPLOY: publish a server that is already running inside the sandbox at a public https URL (https://<name>.style.dev) and show it to the user as a live app. Start the server first (in the background), then call this.", parameters: obj(["port": ["type": "integer", "description": "Port the server listens on."], "name": str("Optional subdomain name.")], ["port"]))
    static let artifact = ToolSpec(name: "sandbox_artifact", description: "Show a file from the sandbox to the user as an artifact in the chat: an HTML page (rendered), SVG, markdown document, image (png/jpg/webp/gif), or code. Use this for results you built inside the sandbox (charts, reports, screenshots, pages).", parameters: obj(["path": str("File path in the sandbox."), "title": str("Title."), "kind": ["type": "string", "enum": ["html", "svg", "markdown", "code", "image", "diagram"]]], ["path"]))
    static let all = [exec, write, read, expose, artifact]
}

private let FS_BASE = "https://api.freestyle.sh"
private func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
private func clip(_ t: String, _ max: Int = 20_000) -> String { t.count > max ? String(t.prefix(max / 2)) + "\n…[\(t.count - max) characters omitted]…\n" + String(t.suffix(max / 2)) : t }

extension Store {
    var sandboxAvailable: Bool { settings.sandboxEnabled && !settings.sandboxKey.trimmingCharacters(in: .whitespaces).isEmpty }

    @discardableResult
    private func fs(_ method: String, _ path: String, query: [String: String] = [:], json: Any? = nil, body: Data? = nil, ctype: String? = nil, timeout: Double = 120) async throws -> Data {
        var c = URLComponents(string: FS_BASE + path)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var req = URLRequest(url: c.url!)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer " + settings.sandboxKey.trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "Authorization")
        if let json { req.httpBody = try JSONSerialization.data(withJSONObject: json); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let body { req.httpBody = body; req.setValue(ctype, forHTTPHeaderField: "Content-Type") }
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(code) {
            var msg = "HTTP \(code)"
            if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { msg = (j["message"] as? String) ?? (j["error"] as? String) ?? msg }
            throw SandboxError(message: msg, status: code)
        }
        return d
    }
    private func fsJSON(_ method: String, _ path: String, json: Any? = nil, timeout: Double = 120) async throws -> [String: Any] {
        let d = try await fs(method, path, json: json, timeout: timeout)
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    private func vmState(_ id: String) async throws -> String { try await fsJSON("GET", "/v5/vms/\(id)")["state"] as? String ?? "" }

    private func waitRunning(_ id: String) async throws {
        var started = false
        for _ in 0..<40 {
            let s = try await vmState(id)
            if s == "running" { return }
            if !started && (s == "paused" || s == "stopped") { started = true; _ = try await fsJSON("POST", "/v5/vms/\(id)/start", json: [:]) }
            try await Task.sleep(nanoseconds: 1_200_000_000)
        }
        throw SandboxError(message: "The sandbox did not start in time.")
    }

    private func setSandbox(_ chatId: String, _ sb: ChatSandbox?) {
        guard let i = chatIndex(chatId) else { return }
        chats[i].sandbox = sb; touch(chatId)
    }

    /// The chat's VM (woken if paused), or a new one if none exists or it expired.
    func ensureSandbox(_ chatId: String, wake: Bool = true) async throws -> (ChatSandbox, Bool) {
        guard sandboxAvailable else { throw SandboxError(message: "No Freestyle API key. Ask the user to add one in Settings → Tools → Sandbox.") }
        if let sb = chat(chatId)?.sandbox {
            do {
                let s = try await vmState(sb.vmId)
                if s == "running" { return (sb, false) }
                if !wake { return (sb, false) }
                try await waitRunning(sb.vmId)
                return (sb, false)
            } catch let e as SandboxError where e.status == 404 || e.status == 410 { /* gone: make a new one */ }
        }
        let slug = "koko-\(chatId.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(8))-\(uid().prefix(5).lowercased())"
        var body: [String: Any] = ["firewall": ["rules": [["action": "allow", "source": [String: Any](), "destination": ["public": true]]]], "slug": slug, "metadata": ["app": "kokochat"]]
        if settings.sandboxIdleMinutes > 0 { body["idleTimeoutSeconds"] = settings.sandboxIdleMinutes * 60 }
        if settings.sandboxTtlHours > 0 { body["ttlSeconds"] = settings.sandboxTtlHours * 3600 }
        if !settings.sandboxSnapshot.trimmingCharacters(in: .whitespaces).isEmpty { body["snapshotId"] = settings.sandboxSnapshot.trimmingCharacters(in: .whitespaces) }
        let vm = try await fsJSON("POST", "/v5/vms", json: body)
        guard let vid = vm["id"] as? String else { throw SandboxError(message: "Freestyle did not return a VM.") }
        try await waitRunning(vid)
        var sb = ChatSandbox(vmId: vid, slug: (vm["slug"] as? String) ?? slug)
        if let r = try? await rawExec(vid, "echo \"user=$(whoami) home=$HOME cwd=$(pwd)\"; . /etc/os-release 2>/dev/null && echo \"os=$PRETTY_NAME\"; for t in python3 pip3 node npm git curl gcc make; do command -v $t >/dev/null 2>&1 && printf \"%s \" $t; done; echo", 30_000) {
            sb.info = ((r["stdout"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let m = sb.info?.range(of: #"home=(\S+)"#, options: .regularExpression) { sb.home = String(sb.info![m]).replacingOccurrences(of: "home=", with: "") }
        }
        setSandbox(chatId, sb)
        return (sb, true)
    }

    private func rawExec(_ vmId: String, _ command: String, _ timeoutMs: Int, env: [String: String] = [:]) async throws -> [String: Any] {
        var body: [String: Any] = ["command": command, "timeoutMs": timeoutMs]
        if !env.isEmpty { body["env"] = env }
        return try await fsJSON("POST", "/v5/vms/\(vmId)/exec-await", json: body, timeout: Double(timeoutMs) / 1000 + 30)
    }

    func sandboxExec(_ chatId: String, _ args: [String: Any]) async throws -> String {
        let (sb, fresh) = try await ensureSandbox(chatId)
        let command = String(describing: args["command"] ?? "")
        let secs = min(300, max(1, (args["timeout_seconds"] as? Int) ?? 60))
        let full = (args["workdir"] as? String).map { "mkdir -p \(shq($0)) && cd \(shq($0)) && \(command)" } ?? command
        let t0 = Date()
        let r = try await rawExec(sb.vmId, full, secs * 1000)
        let out = r["stdout"] as? String ?? "", err = r["stderr"] as? String ?? ""
        let code = r["statusCode"] as? Int
        var parts: [String] = []
        if fresh { parts.append("[A new sandbox was created for this chat: \(sb.info ?? "Linux VM")]\n") }
        if !out.isEmpty { parts.append("STDOUT:\n" + clip(out)) }
        if !err.isEmpty { parts.append("STDERR:\n" + clip(err)) }
        parts.append(code == nil ? "(killed: timed out after \(secs)s. Run long jobs in the background with nohup … & and poll their log.)" : "exit code: \(code!) (\(String(format: "%.1f", Date().timeIntervalSince(t0)))s)")
        return parts.joined(separator: "\n")
    }

    private func resolve(_ sb: ChatSandbox, _ p: String) -> String {
        if p.hasPrefix("~/") { return (sb.home ?? "/root") + p.dropFirst() }
        if !p.hasPrefix("/") { return (sb.home ?? "/root") + "/" + p }
        return p
    }

    func sandboxWrite(_ chatId: String, _ args: [String: Any]) async throws -> String {
        let (sb, _) = try await ensureSandbox(chatId)
        let abs = resolve(sb, String(describing: args["path"] ?? ""))
        let bytes = Data(String(describing: args["content"] ?? "").utf8)
        if bytes.count > 8 * 1024 * 1024 { throw SandboxError(message: "File is larger than 8 MB.") }
        var q = ["path": abs, "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()]
        if args["executable"] as? Bool == true { q["mode"] = "493" }
        do { try await fs("PUT", "/v5/vms/\(sb.vmId)/fs/write", query: q, body: bytes, ctype: "application/octet-stream") }
        catch {
            let dir = String(abs[..<(abs.lastIndex(of: "/") ?? abs.startIndex)])
            _ = try await rawExec(sb.vmId, "mkdir -p \(shq(dir.isEmpty ? "/" : dir))", 15_000)
            try await fs("PUT", "/v5/vms/\(sb.vmId)/fs/write", query: q, body: bytes, ctype: "application/octet-stream")
        }
        return "Wrote \(bytes.count) bytes to \(abs)"
    }

    func sandboxReadBytes(_ chatId: String, _ path: String) async throws -> (String, Data) {
        let (sb, _) = try await ensureSandbox(chatId, wake: false)
        let abs = resolve(sb, path)
        return (abs, try await fs("GET", "/v5/vms/\(sb.vmId)/fs/read", query: ["path": abs]))
    }

    func sandboxRead(_ chatId: String, _ args: [String: Any]) async throws -> String {
        let (_, d) = try await sandboxReadBytes(chatId, String(describing: args["path"] ?? ""))
        return clip(String(decoding: d, as: UTF8.self))
    }

    func sandboxExpose(_ chatId: String, _ args: [String: Any], ctx: RunCtx, callId: String) async throws -> String {
        guard let port = args["port"] as? Int, (1...65535).contains(port) else { throw SandboxError(message: "Port must be between 1 and 65535.") }
        let (sb, _) = try await ensureSandbox(chatId)
        func probe() async -> String {
            let r = try? await rawExec(sb.vmId, "curl -s -o /dev/null -m 5 -w \"%{http_code}\" http://127.0.0.1:\(port)/ || echo none", 15_000)
            return ((r?["stdout"] as? String) ?? "unknown").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var url = sb.urls.first { $0.port == port }?.url
        if url == nil {
            let base = ((args["name"] as? String) ?? "\(sb.slug)-\(port)").lowercased().replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            var last: Error?
            for i in 0..<4 {
                let sub = i == 0 ? String(base.prefix(40)) : "\(base.prefix(35))-\(uid().prefix(4).lowercased())"
                do {
                    _ = try await fsJSON("POST", "/v5/tls", json: ["action": "allow", "domain": "\(sub).style.dev", "source": ["public": true], "destination": ["vmId": sb.vmId, "port": port]])
                    url = "https://\(sub).style.dev"
                    var n = sb; n.urls.append(SandboxURL(port: port, url: url!)); setSandbox(chatId, n)
                    break
                } catch let e as SandboxError where e.status == 400 || e.status == 409 { last = e }
            }
            if url == nil { throw last ?? SandboxError(message: "Could not publish the port.") }
        }
        let a = Artifact(title: "Live app :\(port)", kind: "app", content: url!)
        mutate(ctx.chatId, ctx.msgId) { m in
            m.artifacts.append(a)
            if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].artifactId = a.id }
        }
        return "Published at \(url!) (the server answered with: \(await probe())). It is shown to the user."
    }

    func sandboxArtifact(_ chatId: String, _ args: [String: Any], ctx: RunCtx, callId: String) async throws -> String {
        let (abs, bytes) = try await sandboxReadBytes(chatId, String(describing: args["path"] ?? ""))
        let ext = (abs as NSString).pathExtension.lowercased()
        let name = (abs as NSString).lastPathComponent
        let title = (args["title"] as? String) ?? name
        var kind = args["kind"] as? String
        let a: Artifact
        if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext) || kind == "image" {
            if bytes.count > 6 * 1024 * 1024 { throw SandboxError(message: "Image is larger than 6 MB.") }
            a = Artifact(title: title, kind: "image", content: bytes.base64EncodedString())
        } else {
            if bytes.count > 600_000 { throw SandboxError(message: "File is too large to show as an artifact (over 600 KB).") }
            if kind == nil { kind = ["html", "htm"].contains(ext) ? "html" : ext == "svg" ? "svg" : ["md", "markdown"].contains(ext) ? "markdown" : "code" }
            a = Artifact(title: title, kind: kind!, language: kind == "code" ? ext : nil, content: String(decoding: bytes, as: UTF8.self))
        }
        mutate(ctx.chatId, ctx.msgId) { m in
            m.artifacts.append(a)
            if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].artifactId = a.id }
        }
        return "Shown to the user: \(title)"
    }

    func pauseSandbox(_ chatId: String) async {
        guard let sb = chat(chatId)?.sandbox else { return }
        _ = try? await fsJSON("POST", "/v5/vms/\(sb.vmId)/pause", json: [:])
    }

    /// After each reply the VM is paused so it stops costing compute; the next command wakes it. A VM serving a deployed app stays awake.
    func sleepAfterTurn(_ chatId: String) {
        guard sandboxAvailable, settings.sandboxSleep, let sb = chat(chatId)?.sandbox, sb.urls.isEmpty else { return }
        Task { await pauseSandbox(chatId) }
    }

    func deleteSandbox(_ chatId: String) {
        guard let sb = chat(chatId)?.sandbox else { return }
        setSandbox(chatId, nil)
        Task { _ = try? await fs("DELETE", "/v5/vms/\(sb.vmId)") }
    }
}
