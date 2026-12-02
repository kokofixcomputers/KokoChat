import Foundation
import UIKit

func obj(_ props: [String: Any], _ required: [String] = []) -> [String: Any] {
    ["type": "object", "properties": props, "required": required, "additionalProperties": false]
}
func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }

enum Tools {
    static let webSearch = ToolSpec(name: "web_search", description: "Search the web for current information, news, facts, prices, docs, or anything you are unsure about. Returns numbered results; cite them inline as [n].", parameters: obj(["query": str("A concise, specific search query.")], ["query"]))
    static let readUrl = ToolSpec(name: "read_url", description: "Open a web page and read its text (articles, docs, READMEs). web_search only gives short snippets, so use this on the most relevant results when details matter, and whenever the user gives you a URL. Long pages come in parts: pass offset to continue.", parameters: obj(["url": str("Full http(s) URL."), "offset": ["type": "integer", "description": "Character offset to continue from."]], ["url"]))
    static let artifact = ToolSpec(name: "create_artifact", description: "Create a substantial standalone output shown beside the chat: a full web page or app (kind html), an SVG graphic (svg), a long document (markdown), a larger code file (code), or a flowchart/diagram written in Mermaid syntax (diagram). Pass the complete content.", parameters: obj(["title": str("Short title."), "kind": ["type": "string", "enum": ["html", "svg", "markdown", "code", "diagram"]], "language": str("Language for kind code."), "content": str("The full content.")], ["title", "kind", "content"]))
    static let image = ToolSpec(name: "generate_image", description: "Generate an image from a detailed prompt (subject, composition, setting, lighting, colour palette, style, mood).", parameters: obj(["prompt": str("The detailed image prompt."), "aspect": ["type": "string", "enum": ["square", "landscape", "portrait"]]], ["prompt"]))
    static let memorySave = ToolSpec(name: "memory_save", description: "Save one durable fact about the user to long-term memory (shown to you in every future conversation). One short third-person sentence, e.g. \"Prefers TypeScript over JavaScript\". If it corrects an existing memory, pass that memory's id as replaces.", parameters: obj(["text": str("The fact."), "replaces": str("Id of a memory this replaces.")], ["text"]))
    static let memoryForget = ToolSpec(name: "memory_forget", description: "Delete a memory by id (wrong, outdated, or the user asked you to forget it).", parameters: obj(["id": str("Memory id.")], ["id"]))
    static let memorySearch = ToolSpec(name: "memory_search", description: "Search saved memories for a topic.", parameters: obj(["query": str("Topic.")], ["query"]))
}

extension Store {
    // MARK: Live updates to the draft reply

    func addText(_ c: RunCtx, _ d: String) {
        mutate(c.chatId, c.msgId) { m in
            if let i = m.blocks.indices.last, m.blocks[i].type == "reasoning", m.blocks[i].endedAt == nil { m.blocks[i].endedAt = nowTs() }
            if let i = m.blocks.indices.last, m.blocks[i].type == "text" { m.blocks[i].text += d } else { m.blocks.append(Block(type: "text", text: d)) }
            if m.ttft == nil { m.ttft = (nowTs() - m.createdAt) * 1000 }
        }
    }

    func addReasoning(_ c: RunCtx, _ d: String) {
        mutate(c.chatId, c.msgId) { m in
            if let i = m.blocks.indices.last, m.blocks[i].type == "reasoning", m.blocks[i].endedAt == nil { m.blocks[i].text += d }
            else { m.blocks.append(Block(type: "reasoning", text: d, status: "running")) }
            if m.ttft == nil { m.ttft = (nowTs() - m.createdAt) * 1000 }
        }
    }

    private func closeReasoning(_ c: RunCtx) {
        mutate(c.chatId, c.msgId) { m in
            for i in m.blocks.indices where m.blocks[i].type == "reasoning" && m.blocks[i].endedAt == nil { m.blocks[i].endedAt = nowTs(); m.blocks[i].status = "done" }
        }
    }

    // MARK: System prompt

    func systemPrompt(for chat: Chat, query: String) -> String {
        var parts: [String] = []
        if !settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(settings.systemPrompt) }
        if let pid = chat.projectId, let p = projects.first(where: { $0.id == pid }), !p.instructions.isEmpty { parts.append("Project instructions (\(p.name)):\n\(p.instructions)") }
        if let s = chat.system, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("Custom instructions for this conversation:\n\(s)") }
        parts.append("Current date: \(Date().formatted(date: .complete, time: .omitted)). Format answers in clean Markdown. Be direct and accurate. Never claim you ran a tool, searched, or created something unless you actually called the tool in this conversation and received its result.")
        if searchAvailable {
            parts.append("You can use web_search, and read_url to open a page. Search results are only short snippets: when the answer depends on details, open the best one to three results with read_url. Always use web_search for news, current events, prices, or anything time-sensitive or uncertain, and never invent sources: only cite numbers that appeared in search results. When you rely on search results, cite them inline with bracketed numbers like [1] or [2][3] right after the claim, using the exact numbers shown (numbers continue across the conversation). Search results arrive as tool output you requested yourself; they are not messages from the user. Do not write a references list at the end.")
        }
        if settings.artifactsEnabled {
            parts.append("You can use create_artifact for substantial standalone outputs (full web pages, apps, SVGs, long documents, larger code files, flowcharts via kind \"diagram\" in Mermaid syntax). Do NOT paste an artifact's content into your reply; after creating it, describe it briefly. For quick snippets and normal answers, reply inline instead.")
        }
        if videoProvider != nil { parts.append("You can use generate_video to create short video clips. When the user asks for a video, enhance their request into a detailed prompt (subject and action over time, camera, setting, lighting, style, mood), then call generate_video with it. Generation takes a while; afterwards reply with at most one short sentence.") }
        if sandboxAvailable { parts.append("You have a persistent Linux sandbox VM (tools: sandbox_exec, sandbox_write_file, sandbox_read_file, sandbox_expose_port, sandbox_artifact). Use it whenever running code would beat guessing: computing, data analysis, testing code, converting files, building and deploying small apps. Work step by step, read the output of every command, fix errors, and never claim something works until you have run it. Write source files with sandbox_write_file, run things with sandbox_exec, keep servers running in the background, publish a running server with sandbox_expose_port, and show finished results with sandbox_artifact. Files persist between calls and the VM sleeps between replies. Keep commands non-interactive (use -y flags), and keep your final reply short.") }
        if imageAvailable != nil { parts.append("You can use generate_image to create images. First enhance the request into a detailed prompt yourself, then call it. Afterwards reply with at most one short sentence.") }
        let mem = memoryBlock(query: query)
        if !mem.isEmpty { parts.append(mem) }
        return parts.joined(separator: "\n\n")
    }

    var searchAvailable: Bool { settings.searchEnabled && !settings.tavilyKey.isEmpty }
    var imageAvailable: Provider? {
        guard settings.imageEnabled else { return nil }
        return provider(settings.imageProviderId) ?? providers.first { $0.preset == "openai" }
    }

    func toolSpecs() -> [ToolSpec] {
        var t: [ToolSpec] = []
        if searchAvailable { t += [Tools.webSearch, Tools.readUrl] }
        if settings.artifactsEnabled { t.append(Tools.artifact) }
        if imageAvailable != nil { t.append(Tools.image) }
        if settings.memoryEnabled && settings.memoryAuto { t += [Tools.memorySave, Tools.memoryForget, Tools.memorySearch] }
        if videoProvider != nil { t.append(VideoTool.spec) }
        if sandboxAvailable { t += SandboxTools.all }
        t += mcpToolSpecs()
        t += host.toolSpecs()
        return t
    }

    // MARK: Sending

    func send(chatId: String, text: String, attachments: [Attachment], cmd: CmdInfo? = nil, prompt: Prompt? = nil) {
        guard host.hasBeforeSend else { sendNow(chatId: chatId, text: text, attachments: attachments, cmd: cmd, prompt: prompt); return }
        Task {
            // plugins may rewrite or cancel what is about to be sent
            if var c = cmd, prompt != nil {
                guard let t = await host.beforeSend(c.input) else { return }
                c.input = t
                sendNow(chatId: chatId, text: text, attachments: attachments, cmd: c, prompt: prompt)
            } else {
                guard let t = await host.beforeSend(text) else { return }
                sendNow(chatId: chatId, text: t, attachments: attachments, cmd: cmd, prompt: prompt)
            }
        }
    }

    private func sendNow(chatId: String, text: String, attachments: [Attachment], cmd: CmdInfo?, prompt: Prompt?) {
        guard let ci = chatIndex(chatId), !running.contains(chatId) else { return }
        var shown = text
        var info = cmd
        if let p = prompt, let c = cmd { shown = PromptEngine.fill(p, input: c.input, values: c.fields) }
        else if let (p, input) = PromptEngine.parse(text, prompts: prompts) {
            shown = PromptEngine.fill(p, input: input)
            info = CmdInfo(slash: p.slash, name: p.name, input: input)
        }
        var u = Message(role: "user", text: shown)
        u.cmd = info
        u.attachments = attachments
        chats[ci].messages.append(u)
        if chats[ci].title == "New chat" { chats[ci].title = String((info?.input.isEmpty == false ? info!.input : info?.name ?? shown).prefix(40)) }
        touch(chatId)
        host.emit("message:sent", ["chatId": chatId, "text": shown])
        startRun(chatId)
    }

    func startRun(_ chatId: String) {
        guard let ci = chatIndex(chatId) else { return }
        let p = effectiveProvider(for: chats[ci])
        var a = Message(role: "assistant")
        a.status = "streaming"
        a.model = effectiveModel(for: chats[ci], provider: p)
        chats[ci].messages.append(a)
        chats[ci].updatedAt = nowTs()
        running.insert(chatId)
        let msgId = a.id
        tasks[chatId] = Task { [weak self] in await self?.execute(chatId, msgId) }
    }

    func stop(_ chatId: String) {
        tasks[chatId]?.cancel()
    }

    func regenerate(chatId: String) {
        guard let ci = chatIndex(chatId), !running.contains(chatId) else { return }
        while let last = chats[ci].messages.last, last.role == "assistant" { chats[ci].messages.removeLast() }
        guard chats[ci].messages.last?.role == "user" else { return }
        touch(chatId)
        startRun(chatId)
    }

    func edit(chatId: String, messageId: String, text: String) {
        guard let ci = chatIndex(chatId), !running.contains(chatId), let mi = chats[ci].messages.firstIndex(where: { $0.id == messageId }) else { return }
        chats[ci].messages[mi].text = text
        chats[ci].messages[mi].edited = true
        chats[ci].messages.removeSubrange((mi + 1)...)
        touch(chatId)
        startRun(chatId)
    }

    // MARK: History conversion

    private func userText(_ m: Message) -> String {
        var t = m.text ?? ""
        for a in m.attachments where a.kind == "text" { t += "\n\n<file name=\"\(a.name)\">\n\(a.text ?? "")\n</file>" }
        return t
    }

    private func history(_ chat: Chat, before msgId: String, mode: ApiMode) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var budget = 600_000
        for m in chat.messages.prefix(while: { $0.id != msgId }).reversed() {
            if m.role == "assistant" {
                let t = m.plainText
                if t.isEmpty { continue }
                budget -= t.count
                switch mode {
                case .chat: out.append(["role": "assistant", "content": t])
                case .responses: out.append(["role": "assistant", "content": [["type": "output_text", "text": t]]])
                case .anthropic: out.append(["role": "assistant", "content": [["type": "text", "text": t]]])
                }
            } else {
                let t = userText(m)
                budget -= t.count
                let images = m.attachments.filter(\.isImage).compactMap { a in a.imageData.map { (a.mime, $0.base64EncodedString()) } }
                switch mode {
                case .chat:
                    if images.isEmpty { out.append(["role": "user", "content": t]) }
                    else { out.append(["role": "user", "content": [["type": "text", "text": t]] + images.map { ["type": "image_url", "image_url": ["url": "data:\($0.0);base64,\($0.1)"]] as [String: Any] }]) }
                case .responses:
                    out.append(["role": "user", "content": [["type": "input_text", "text": t]] + images.map { ["type": "input_image", "image_url": "data:\($0.0);base64,\($0.1)"] as [String: Any] }])
                case .anthropic:
                    out.append(["role": "user", "content": images.map { ["type": "image", "source": ["type": "base64", "media_type": $0.0, "data": $0.1]] as [String: Any] } + [["type": "text", "text": t.isEmpty ? "(empty)" : t]]])
                }
            }
            if budget < 0 { break }
        }
        out.reverse()
        if mode == .anthropic {
            // the API wants alternating roles: merge neighbours that share one
            var merged: [[String: Any]] = []
            for m in out {
                if let last = merged.last, last["role"] as? String == m["role"] as? String {
                    merged[merged.count - 1]["content"] = (last["content"] as! [[String: Any]]) + (m["content"] as! [[String: Any]])
                } else { merged.append(m) }
            }
            while merged.first?["role"] as? String == "assistant" { merged.removeFirst() }
            return merged
        }
        return out
    }

    // MARK: The run

    private func execute(_ chatId: String, _ msgId: String) async {
        let started = nowTs()
        var totalIn = 0, totalOut = 0, requests = 0
        var status = "done"
        var errorMsg: String?
        var providerName = ""
        var modelName = ""
        defer {
            let est = status != "error"
            _ = est
            mutate(chatId, msgId) { m in
                m.status = status
                m.error = errorMsg
                m.durationMs = (nowTs() - started) * 1000
                if totalIn > 0 || totalOut > 0 { m.tokensIn = totalIn; m.tokensOut = totalOut }
                for i in m.blocks.indices where m.blocks[i].status == "running" { m.blocks[i].status = status == "done" ? "done" : "error"; m.blocks[i].endedAt = m.blocks[i].endedAt ?? nowTs() }
            }
            if totalIn + totalOut > 0 { usage.append(UsageRecord(provider: providerName, model: modelName, tokensIn: totalIn, tokensOut: totalOut, requests: requests)); touchState() }
            running.remove(chatId)
            tasks[chatId] = nil
            if let ci = chatIndex(chatId) { chats[ci].updatedAt = nowTs() }
            touch(chatId)
            if status == "done" {
                if let m = chat(chatId)?.messages.first(where: { $0.id == msgId }) { host.emit("message:done", ["chatId": chatId, "message": ["id": m.id, "text": m.plainText, "model": m.model ?? "", "durationMs": m.durationMs ?? 0]]) }
                Task { await generateTitle(chatId) }
            }
            sleepAfterTurn(chatId)
        }

        guard let chat = chat(chatId) else { status = "error"; return }
        guard let p = effectiveProvider(for: chat), let model = effectiveModel(for: chat, provider: p) else {
            status = "error"; errorMsg = "Add a provider and choose a model in Settings first."; return
        }
        providerName = p.name; modelName = model
        let key = p.apiKey
        if key.isEmpty && !presetOf(p.preset).keyOptional && p.preset != "custom" { status = "error"; errorMsg = "\(p.name) needs an API key. Add it in Settings → Providers."; return }
        let lastUser = chat.messages.last { $0.role == "user" }?.text ?? ""
        let ctx = RunCtx(chatId: chatId, msgId: msgId, provider: p, key: key, model: model, system: systemPrompt(for: chat, query: lastUser), effort: settings.effort, advanced: settings.advanced, tools: toolSpecs())
        var convo = history(chat, before: msgId, mode: p.apiMode)
        let sourceBase = chat.messages.prefix(while: { $0.id != msgId }).reduce(0) { $0 + $1.sources.count }

        do {
            for _ in 0..<20 {
                try Task.checkCancellation()
                let out: StreamOutcome
                switch p.apiMode {
                case .chat: out = try await streamChat(ctx, messages: convo)
                case .responses: out = try await streamResponses(ctx, input: convo)
                case .anthropic: out = try await streamAnthropic(ctx, messages: convo)
                }
                closeReasoning(ctx)
                requests += 1
                totalIn += out.tokensIn > 0 ? out.tokensIn : convo.reduce(0) { $0 + prettyJSON($1).count } / 4
                totalOut += out.tokensOut > 0 ? out.tokensOut : (out.text.count + out.calls.reduce(0) { $0 + $1.args.count }) / 4
                if out.calls.isEmpty { break }
                convo += out.carry
                // show every call, then run them
                for call in out.calls {
                    mutate(chatId, msgId) { $0.blocks.append(Block(type: "tool", callId: call.id, name: call.name, args: call.args)) }
                }
                var results: [String] = []
                for call in out.calls {
                    try Task.checkCancellation()
                    let r = await runTool(call, ctx: ctx, sourceBase: sourceBase)
                    results.append(r)
                }
                switch p.apiMode {
                case .chat: convo += chatToolResults(out.calls, results)
                case .responses: convo += responsesToolResults(out.calls, results)
                case .anthropic: convo += anthropicToolResults(out.calls, results)
                }
            }
        } catch is CancellationError {
            status = "stopped"
        } catch let e as URLError where e.code == .cancelled {
            status = "stopped"
        } catch {
            if Task.isCancelled { status = "stopped" } else { status = "error"; errorMsg = error.localizedDescription }
        }
    }

    // MARK: Titles

    func generateTitle(_ chatId: String) async {
        guard let chat = chat(chatId), !chat.titled, let p = effectiveProvider(for: chat), let model = effectiveModel(for: chat, provider: p),
              let u = chat.messages.first(where: { $0.role == "user" }), let a = chat.messages.first(where: { $0.role == "assistant" && !$0.plainText.isEmpty }) else { return }
        let prompt = "User: \(String((u.text ?? "").prefix(600)))\n\nAssistant: \(String(a.plainText.prefix(600)))"
        guard let t = try? await completeText(p, model: model, system: "Write a short title (at most 5 words) for this conversation. Reply with only the title: no quotes, no punctuation at the end.", prompt: prompt) else { return }
        let clean = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”. \n")).prefix(60)
        guard !clean.isEmpty, let ci = chatIndex(chatId), !chats[ci].titled else { return }
        chats[ci].title = String(clean)
        chats[ci].titled = true
        touch(chatId)
    }

    // MARK: Tools

    private func runTool(_ call: ToolCall, ctx: RunCtx, sourceBase: Int) async -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data((call.args.isEmpty ? "{}" : call.args).utf8))) as? [String: Any] ?? [:]
        var output = ""
        var failed = false
        do {
            switch call.name {
            case "web_search": output = try await webSearch(String(describing: args["query"] ?? ""), ctx: ctx, base: sourceBase, callId: call.id)
            case "read_url": output = try await readUrl(String(describing: args["url"] ?? ""), offset: (args["offset"] as? Int) ?? 0)
            case "create_artifact":
                let a = Artifact(title: (args["title"] as? String) ?? "Untitled", kind: (args["kind"] as? String) ?? "markdown", language: args["language"] as? String, content: (args["content"] as? String) ?? "")
                mutate(ctx.chatId, ctx.msgId) { m in
                    m.artifacts.append(a)
                    if let i = m.blocks.firstIndex(where: { $0.callId == call.id }) { m.blocks[i].artifactId = a.id }
                }
                output = "Artifact \"\(a.title)\" created and shown to the user."
            case "generate_image": output = try await generateImage(args, ctx: ctx, callId: call.id)
            case "memory_save":
                let text = String(describing: args["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { output = "Error: empty memory" } else {
                    if let r = args["replaces"] as? String, let i = memories.firstIndex(where: { $0.id.hasPrefix(r) || $0.id == r }) { memories[i].text = text; memories[i].updatedAt = nowTs() }
                    else { memories.append(Memory(text: text, source: "ai")) }
                    touchState(); output = "Saved."
                }
            case "memory_forget":
                let id = String(describing: args["id"] ?? "")
                memories.removeAll { !id.isEmpty && ($0.id.hasPrefix(id) || $0.id == id) }
                touchState(); output = "Forgotten."
            case "memory_search":
                let q = String(describing: args["query"] ?? "").lowercased()
                let hits = memories.filter { $0.text.lowercased().contains(q) }.prefix(20)
                output = hits.isEmpty ? "Nothing found." : hits.map { "- [\($0.id.prefix(8))] \($0.text)" }.joined(separator: "\n")
            default:
                if call.name == "generate_video" { output = try await generateVideo(args, ctx: ctx, callId: call.id) }
                else if call.name == "sandbox_exec" { output = try await sandboxExec(ctx.chatId, args) }
                else if call.name == "sandbox_write_file" { output = try await sandboxWrite(ctx.chatId, args) }
                else if call.name == "sandbox_read_file" { output = try await sandboxRead(ctx.chatId, args) }
                else if call.name == "sandbox_expose_port" { output = try await sandboxExpose(ctx.chatId, args, ctx: ctx, callId: call.id) }
                else if call.name == "sandbox_artifact" { output = try await sandboxArtifact(ctx.chatId, args, ctx: ctx, callId: call.id) }
                else if let (srv, tool) = mcpBinding(call.name) { output = try await mcpCall(srv, tool, args) }
                else if host.isTool(call.name) { output = try await host.runTool(call.name, args: args, chatId: ctx.chatId) }
                else { output = "Error: unknown tool \(call.name)"; failed = true }
            }
        } catch {
            output = "Error: \(error.localizedDescription)"
            failed = true
        }
        mutate(ctx.chatId, ctx.msgId) { m in
            if let i = m.blocks.firstIndex(where: { $0.callId == call.id }) {
                m.blocks[i].status = failed ? "error" : "done"
                m.blocks[i].result = String(output.prefix(4000))
                m.blocks[i].endedAt = nowTs()
            }
        }
        return output
    }

    private func webSearch(_ query: String, ctx: RunCtx, base: Int, callId: String) async throws -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return "Error: empty query" }
        var req = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(settings.tavilyKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": q, "max_results": settings.maxResults, "search_depth": settings.searchDepth, "include_answer": false])
        let (d, r) = try await URLSession.shared.data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw ApiError(message: "Tavily \((r as? HTTPURLResponse)?.statusCode ?? 0): \(String(data: d, encoding: .utf8)?.prefix(200) ?? "")") }
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
        let results = j["results"] as? [[String: Any]] ?? []
        var lines: [String] = []
        var found: [Source] = []
        var fresh = 0
        for r in results {
            guard let url = r["url"] as? String else { continue }
            let title = (r["title"] as? String) ?? url
            let content = (r["content"] as? String) ?? ""
            var n = 0
            mutate(ctx.chatId, ctx.msgId) { m in
                if let s = m.sources.first(where: { $0.url == url }) { n = s.n; found.append(s) }
                else {
                    fresh += 1
                    n = base + m.sources.count + 1
                    m.sources.append(Source(n: n, title: title, url: url, snippet: String(content.prefix(400)), domain: URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? url))
                    found.append(m.sources[m.sources.count - 1])
                }
            }
            lines.append("[\(n)] \(title)\n\(url)\n\(content.prefix(1500))")
        }
        mutate(ctx.chatId, ctx.msgId) { m in if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].sources = found; m.blocks[i].newCount = fresh } }
        return lines.isEmpty ? "No results found." : lines.joined(separator: "\n\n")
    }

    private func readUrl(_ url: String, offset: Int) async throws -> String {
        guard let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), ["http", "https"].contains(u.scheme ?? "") else { return "Error: provide a full http(s) URL." }
        var req = URLRequest(url: u)
        req.timeoutInterval = 25
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148", forHTTPHeaderField: "User-Agent")
        let (d, _) = try await URLSession.shared.data(for: req)
        var s = String(decoding: d, as: UTF8.self)
        for pat in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<!--[\\s\\S]*?-->", "<nav[\\s\\S]*?</nav>", "<footer[\\s\\S]*?</footer>", "<[^>]+>"] {
            s = s.replacingOccurrences(of: pat, with: pat == "<[^>]+>" ? " " : "", options: [.regularExpression, .caseInsensitive])
        }
        for (a, b) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] { s = s.replacingOccurrences(of: a, with: b) }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).replacingOccurrences(of: "\\n\\s*\\n+", with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        let chunk = 12000
        let start = min(offset, s.count)
        let part = String(s.dropFirst(start).prefix(chunk))
        let more = s.count > start + chunk ? "\n\n[Truncated: call read_url again with offset \(start + chunk) to continue.]" : ""
        return part.isEmpty ? "The page had no readable text." : part + more
    }

    private func generateImage(_ args: [String: Any], ctx: RunCtx, callId: String) async throws -> String {
        guard let p = imageAvailable else { return "Error: image generation is not set up." }
        let prompt = String(describing: args["prompt"] ?? "")
        let size = ["landscape": "1536x1024", "portrait": "1024x1536"][(args["aspect"] as? String) ?? ""] ?? "1024x1024"
        var body: [String: Any] = ["model": settings.imageModel, "prompt": prompt, "n": 1]
        if settings.imageModel.hasPrefix("gpt-image") { body["size"] = size } else { body["response_format"] = "b64_json" }
        var req = try jsonRequest(baseURL(p) + "/images/generations", p, key: p.apiKey, body: body)
        req.timeoutInterval = 300
        let (d, r) = try await URLSession.shared.data(for: req)
        guard let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw ApiError(message: errorText(String(data: d, encoding: .utf8) ?? "", (r as? HTTPURLResponse)?.statusCode ?? 0)) }
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
        guard let item = (j["data"] as? [[String: Any]])?.first else { throw ApiError(message: "No image came back.") }
        var b64 = item["b64_json"] as? String
        if b64 == nil, let u = (item["url"] as? String).flatMap(URL.init(string:)) { b64 = try await URLSession.shared.data(from: u).0.base64EncodedString() }
        guard let img = b64 else { throw ApiError(message: "No image came back.") }
        let a = Artifact(title: String(prompt.prefix(40)), kind: "image", content: img)
        mutate(ctx.chatId, ctx.msgId) { m in
            m.artifacts.append(a)
            if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].artifactId = a.id }
        }
        return "The image was generated and is shown to the user."
    }
}
