import Foundation
import UIKit

struct ApiError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

struct ToolSpec {
    var name: String
    var description: String
    var parameters: [String: Any]
}

struct ToolCall {
    var id: String
    var name: String
    var args: String
}

struct StreamOutcome {
    var text = ""
    var calls: [ToolCall] = []
    var tokensIn = 0
    var tokensOut = 0
    /// what to add to the request so the next round carries this turn forward
    var carry: [[String: Any]] = []
}

struct RunCtx {
    var chatId: String
    var msgId: String
    var provider: Provider
    var key: String
    var model: String
    var system: String
    var effort: Effort
    var advanced: AdvancedSettings
    var tools: [ToolSpec]
}

// MARK: - Provider plumbing

func baseURL(_ p: Provider) -> String {
    if p.preset == "cloudflare", let a = p.accountId?.trimmingCharacters(in: .whitespaces), !a.isEmpty {
        return "https://api.cloudflare.com/client/v4/accounts/\(a)/ai/v1"
    }
    var b = p.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    while b.hasSuffix("/") { b.removeLast() }
    return b
}

func headers(_ p: Provider, key: String) -> [String: String] {
    var h = ["Content-Type": "application/json"]
    if p.apiMode == .anthropic {
        h["anthropic-version"] = "2023-06-01"
        if !key.isEmpty { h["x-api-key"] = key }
    } else if !key.isEmpty {
        h["Authorization"] = "Bearer \(key)"
    }
    if p.preset == "openrouter" { h["X-Title"] = "Koko Chat" }
    return h
}

func isGroq(_ p: Provider) -> Bool { p.preset == "groq" || p.baseUrl.contains("api.groq.com") }
func isAnthropicHost(_ p: Provider) -> Bool { p.preset == "anthropic" || p.baseUrl.contains("api.anthropic.com") }

func supportsReasoning(_ p: Provider, _ model: String) -> Bool {
    if p.forceReasoning == true { return true }
    func m(_ pat: String) -> Bool { model.range(of: pat, options: .regularExpression) != nil }
    if p.apiMode == .anthropic { return m("claude-(3-7|(opus|sonnet|haiku)-[4-9]|(opus|sonnet|haiku)-[4-9])") || m("claude-(opus|sonnet|haiku)-") }
    switch p.preset {
    case "openai": return m("^(o\\d|gpt-([5-9]|\\d{2,})|codex)") && !m("chat-latest")
    case "openrouter": return m("(o\\d|gpt-([5-9]|\\d{2,})|gpt-oss|deepseek-r1|claude|gemini|grok|qwen3)")
    case "gemini": return m("^gemini-(2\\.5|3|4)")
    case "groq": return m("(gpt-oss|qwen3)")
    case "xai": return m("(grok-3-mini|grok-4)")
    default: return false
    }
}

func parseModels(_ json: Any, _ p: Provider) -> [ModelInfo] {
    var raw: [[String: Any]] = []
    if let a = json as? [[String: Any]] { raw = a }
    else if let o = json as? [String: Any] { raw = (o["data"] as? [[String: Any]]) ?? (o["models"] as? [[String: Any]]) ?? [] }
    let preset = presetOf(p.preset)
    var list: [ModelInfo] = raw.compactMap { m in
        let id = String((m["id"] as? String ?? m["name"] as? String ?? "").replacingOccurrences(of: "models/", with: ""))
        if id.isEmpty { return nil }
        var info = ModelInfo(id: id)
        if let c = m["created"] as? Double { info.created = c }
        else if let s = m["created_at"] as? String, let d = ISO8601DateFormatter().date(from: s) { info.created = d.timeIntervalSince1970 }
        if let arch = m["architecture"] as? [String: Any], let ins = arch["input_modalities"] as? [String] { info.vision = ins.contains("image") }
        if let sp = m["supported_parameters"] as? [String], !sp.isEmpty { info.reasoning = sp.contains("reasoning"); info.tools = sp.contains("tools") }
        if let pr = m["pricing"] as? [String: Any] {
            if "\(pr["prompt"] ?? "")" == "0" && "\(pr["completion"] ?? "")" == "0" { info.free = true }
        }
        if id.hasSuffix(":free") { info.free = true }
        return info
    }
    if let f = preset.filter { list = list.filter { f($0.id) } }
    list.sort { ($0.created ?? 0) != ($1.created ?? 0) ? ($0.created ?? 0) > ($1.created ?? 0) : $0.id < $1.id }
    return list
}

func fetchModels(_ p: Provider) async throws -> [ModelInfo] {
    if p.preset == "cloudflare" {
        guard let acct = p.accountId?.trimmingCharacters(in: .whitespaces), acct.count == 32 else { throw ApiError(message: "Enter your Cloudflare account ID (32 letters and numbers, from the dashboard).") }
        var out: [ModelInfo] = []
        for page in 1...8 {
            var req = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/accounts/\(acct)/ai/models/search?per_page=100&page=\(page)")!)
            headers(p, key: p.apiKey).forEach { req.setValue($1, forHTTPHeaderField: $0) }
            let (d, r) = try await URLSession.shared.data(for: req)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw ApiError(message: "Cloudflare: \(String(data: d, encoding: .utf8)?.prefix(200) ?? "error")") }
            let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
            let list = j["result"] as? [[String: Any]] ?? []
            for m in list {
                let task = ((m["task"] as? [String: Any])?["name"] as? String) ?? ""
                if let id = m["name"] as? String, id.hasPrefix("@"), task.lowercased().contains("text generation") { out.append(ModelInfo(id: id)) }
            }
            if list.count < 100 { break }
        }
        return out.sorted { $0.id < $1.id }
    }
    let base = baseURL(p)
    guard let url = URL(string: base + "/models" + (p.apiMode == .anthropic ? "?limit=1000" : "")) else { throw ApiError(message: "That base URL isn't valid.") }
    var req = URLRequest(url: url)
    req.timeoutInterval = 30
    headers(p, key: p.apiKey).forEach { req.setValue($1, forHTTPHeaderField: $0) }
    let (d, r) = try await URLSession.shared.data(for: req)
    guard let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else {
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        throw ApiError(message: "\(code) \(String(data: d, encoding: .utf8)?.prefix(200) ?? "")")
    }
    let j = try JSONSerialization.jsonObject(with: d)
    return parseModels(j, p)
}

// MARK: - Advanced settings

func applyAdvanced(_ body: inout [String: Any], _ p: Provider, _ mode: ApiMode, _ adv: AdvancedSettings) {
    guard adv.enabled else { return }
    func clamp(_ v: Double?, _ lo: Double, _ hi: Double) -> Double? { v.map { min(hi, max(lo, $0)) } }
    if let t = clamp(adv.maxTokens, 256, 64000) {
        let n = Int(t)
        switch mode {
        case .responses: body["max_output_tokens"] = n
        case .anthropic:
            let budget = ((body["thinking"] as? [String: Any])?["budget_tokens"] as? Int) ?? 0
            body["max_tokens"] = max(n, budget + (budget > 0 ? 1024 : 0))
        case .chat: body[p.preset == "openai" ? "max_completion_tokens" : "max_tokens"] = n
        }
    }
    if !isAnthropicHost(p) && body["thinking"] == nil {
        if let v = clamp(adv.temperature, 0, 2) { body["temperature"] = v }
        if let v = clamp(adv.topP, 0, 1) { body["top_p"] = v }
    }
    if mode == .chat && p.preset != "gemini" && p.preset != "groq" {
        if p.preset != "openai", let k = clamp(adv.topK, 1, 200) { body["top_k"] = Int(k) }
        if let v = clamp(adv.frequencyPenalty, -2, 2) { body["frequency_penalty"] = v }
        if let v = clamp(adv.presencePenalty, -2, 2) { body["presence_penalty"] = v }
    }
}

// MARK: - HTTP + SSE

func jsonRequest(_ url: String, _ p: Provider, key: String, body: [String: Any]) throws -> URLRequest {
    guard let u = URL(string: url) else { throw ApiError(message: "That base URL isn't valid.") }
    var req = URLRequest(url: u)
    req.httpMethod = "POST"
    req.timeoutInterval = 300
    headers(p, key: key).forEach { req.setValue($1, forHTTPHeaderField: $0) }
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
}

func errorText(_ raw: String, _ code: Int) -> String {
    if let d = raw.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
        if let e = j["error"] as? [String: Any], let m = e["message"] as? String { return "\(code): \(m)" }
        if let e = j["error"] as? String { return "\(code): \(e)" }
        if let m = j["message"] as? String { return "\(code): \(m)" }
    }
    return "\(code) \(raw.prefix(300))"
}

func openStream(_ req: URLRequest) async throws -> URLSession.AsyncBytes {
    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
    guard let h = resp as? HTTPURLResponse else { throw ApiError(message: "No response from the server.") }
    if !(200..<300).contains(h.statusCode) {
        var body = ""
        for try await l in bytes.lines { body += l; if body.count > 2000 { break } }
        throw ApiError(message: errorText(body, h.statusCode))
    }
    return bytes
}

func sseEvents(_ bytes: URLSession.AsyncBytes, _ handle: ([String: Any]) throws -> Void) async throws {
    for try await line in bytes.lines {
        try Task.checkCancellation()
        guard line.hasPrefix("data:") else { continue }
        let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if d == "[DONE]" { break }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? [String: Any] else { continue }
        try handle(o)
    }
}

func toolsJSON(_ tools: [ToolSpec], _ mode: ApiMode) -> [[String: Any]] {
    tools.map { t in
        switch mode {
        case .chat: return ["type": "function", "function": ["name": t.name, "description": t.description, "parameters": t.parameters]]
        case .responses: return ["type": "function", "name": t.name, "description": t.description, "parameters": t.parameters]
        case .anthropic: return ["name": t.name, "description": t.description, "input_schema": t.parameters]
        }
    }
}

func prettyJSON(_ any: Any) -> String {
    guard JSONSerialization.isValidJSONObject(any), let d = try? JSONSerialization.data(withJSONObject: any), let s = String(data: d, encoding: .utf8) else { return "{}" }
    return s
}

// MARK: - The three API shapes

extension Store {
    func streamChat(_ c: RunCtx, messages: [[String: Any]]) async throws -> StreamOutcome {
        var body: [String: Any] = ["model": c.model, "messages": [["role": "system", "content": c.system]] + messages, "stream": true, "stream_options": ["include_usage": true]]
        if !c.tools.isEmpty { body["tools"] = toolsJSON(c.tools, .chat) }
        if c.effort != .auto && supportsReasoning(c.provider, c.model) { body["reasoning_effort"] = c.effort.rawValue }
        applyAdvanced(&body, c.provider, .chat, c.advanced)
        let req = try jsonRequest(baseURL(c.provider) + "/chat/completions", c.provider, key: c.key, body: body)
        let bytes = try await openStream(req)
        var out = StreamOutcome()
        var calls: [Int: ToolCall] = [:]
        try await sseEvents(bytes) { o in
            if let e = o["error"] as? [String: Any] { throw ApiError(message: (e["message"] as? String) ?? "The server returned an error.") }
            if let u = o["usage"] as? [String: Any] {
                out.tokensIn = (u["prompt_tokens"] as? Int) ?? out.tokensIn
                out.tokensOut = (u["completion_tokens"] as? Int) ?? out.tokensOut
            }
            guard let ch = (o["choices"] as? [[String: Any]])?.first, let d = ch["delta"] as? [String: Any] else { return }
            if let r = (d["reasoning_content"] as? String) ?? (d["reasoning"] as? String), !r.isEmpty { self.addReasoning(c, r) }
            if let t = d["content"] as? String, !t.isEmpty { out.text += t; self.addText(c, t) }
            for tc in (d["tool_calls"] as? [[String: Any]]) ?? [] {
                let i = (tc["index"] as? Int) ?? 0
                var cur = calls[i] ?? ToolCall(id: "", name: "", args: "")
                if let id = tc["id"] as? String, !id.isEmpty { cur.id = id }
                var argDelta = ""
                if let f = tc["function"] as? [String: Any] {
                    if let n = f["name"] as? String { cur.name += n }
                    if let a = f["arguments"] as? String { cur.args += a; argDelta = a }
                }
                calls[i] = cur
                if !cur.name.isEmpty { self.liveTool(c, i, id: cur.id, name: cur.name, args: argDelta) }
            }
        }
        out.calls = calls.keys.sorted().map { var x = calls[$0]!; if x.id.isEmpty { x.id = "call_" + uid().prefix(12) }; return x }
        var asst: [String: Any] = ["role": "assistant", "content": out.text.isEmpty ? NSNull() : out.text]
        if !out.calls.isEmpty { asst["tool_calls"] = out.calls.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.args.isEmpty ? "{}" : $0.args]] as [String: Any] } }
        out.carry = [asst]
        return out
    }

    func chatToolResults(_ calls: [ToolCall], _ results: [String]) -> [[String: Any]] {
        zip(calls, results).map { ["role": "tool", "tool_call_id": $0.id, "content": $1] }
    }

    func streamResponses(_ c: RunCtx, input: [[String: Any]]) async throws -> StreamOutcome {
        var body: [String: Any] = ["model": c.model, "input": input, "instructions": c.system, "stream": true]
        if !c.tools.isEmpty { body["tools"] = toolsJSON(c.tools, .responses) }
        let reasoning = supportsReasoning(c.provider, c.model)
        if isGroq(c.provider) {
            if reasoning && c.effort != .auto { body["reasoning"] = ["effort": c.effort == .minimal ? "low" : c.effort.rawValue] }
        } else {
            body["store"] = false
            if reasoning {
                var r: [String: Any] = ["summary": "auto"]
                if c.effort != .auto { r["effort"] = c.effort.rawValue }
                body["reasoning"] = r
                body["include"] = ["reasoning.encrypted_content"]
            }
        }
        applyAdvanced(&body, c.provider, .responses, c.advanced)
        let req = try jsonRequest(baseURL(c.provider) + "/responses", c.provider, key: c.key, body: body)
        let bytes = try await openStream(req)
        var out = StreamOutcome()
        var calls: [Int: ToolCall] = [:]
        var reasoningItems: [[String: Any]] = []
        try await sseEvents(bytes) { o in
            let type = (o["type"] as? String) ?? ""
            switch type {
            case "response.output_text.delta":
                if let d = o["delta"] as? String { out.text += d; self.addText(c, d) }
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let d = o["delta"] as? String { self.addReasoning(c, d) }
            case "response.reasoning_summary_part.done":
                self.addReasoning(c, "\n\n")
            case "response.output_item.added":
                if let item = o["item"] as? [String: Any], item["type"] as? String == "function_call" {
                    let i = (o["output_index"] as? Int) ?? calls.count
                    calls[i] = ToolCall(id: (item["call_id"] as? String) ?? (item["id"] as? String) ?? "call_" + uid().prefix(12), name: (item["name"] as? String) ?? "", args: "")
                    self.liveTool(c, i, id: calls[i]!.id, name: calls[i]!.name)
                }
            case "response.function_call_arguments.delta":
                if let i = o["output_index"] as? Int, let d = o["delta"] as? String, calls[i] != nil { calls[i]!.args += d; self.liveTool(c, i, args: d) }
            case "response.output_item.done":
                guard let item = o["item"] as? [String: Any] else { break }
                let i = (o["output_index"] as? Int) ?? calls.count
                if item["type"] as? String == "function_call" {
                    calls[i] = ToolCall(id: (item["call_id"] as? String) ?? calls[i]?.id ?? "call_" + uid().prefix(12), name: (item["name"] as? String) ?? calls[i]?.name ?? "", args: (item["arguments"] as? String) ?? calls[i]?.args ?? "")
                } else if item["type"] as? String == "reasoning" {
                    reasoningItems.append(item)
                }
            case "response.completed", "response.incomplete":
                if let r = o["response"] as? [String: Any], let u = r["usage"] as? [String: Any] {
                    out.tokensIn = (u["input_tokens"] as? Int) ?? 0
                    out.tokensOut = (u["output_tokens"] as? Int) ?? 0
                }
            case "response.failed", "error":
                let e = (o["response"] as? [String: Any])?["error"] as? [String: Any] ?? o["error"] as? [String: Any]
                throw ApiError(message: (e?["message"] as? String) ?? (o["message"] as? String) ?? "The server returned an error.")
            default: break
            }
        }
        out.calls = calls.keys.sorted().map { calls[$0]! }
        var carry = reasoningItems
        if !out.text.isEmpty { carry.append(["role": "assistant", "content": [["type": "output_text", "text": out.text]]]) }
        for call in out.calls { carry.append(["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.args.isEmpty ? "{}" : call.args]) }
        out.carry = carry
        return out
    }

    func responsesToolResults(_ calls: [ToolCall], _ results: [String]) -> [[String: Any]] {
        zip(calls, results).map { ["type": "function_call_output", "call_id": $0.id, "output": $1] }
    }

    func streamAnthropic(_ c: RunCtx, messages: [[String: Any]]) async throws -> StreamOutcome {
        var body: [String: Any] = ["model": c.model, "system": c.system, "messages": messages, "stream": true, "max_tokens": 8192]
        if !c.tools.isEmpty { body["tools"] = toolsJSON(c.tools, .anthropic) }
        if c.effort != .auto && supportsReasoning(c.provider, c.model) {
            let budget = ["minimal": 1024, "low": 2048, "medium": 8000, "high": 16000][c.effort.rawValue] ?? 2048
            body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            body["max_tokens"] = budget + 8192
        }
        applyAdvanced(&body, c.provider, .anthropic, c.advanced)
        let req = try jsonRequest(baseURL(c.provider) + "/messages", c.provider, key: c.key, body: body)
        let bytes = try await openStream(req)
        var out = StreamOutcome()
        var blocks: [Int: [String: Any]] = [:]
        var partial: [Int: String] = [:]
        try await sseEvents(bytes) { o in
            let type = (o["type"] as? String) ?? ""
            switch type {
            case "message_start":
                if let u = (o["message"] as? [String: Any])?["usage"] as? [String: Any] {
                    out.tokensIn = ((u["input_tokens"] as? Int) ?? 0) + ((u["cache_read_input_tokens"] as? Int) ?? 0) + ((u["cache_creation_input_tokens"] as? Int) ?? 0)
                }
            case "content_block_start":
                if let i = o["index"] as? Int, let b = o["content_block"] as? [String: Any] {
                    blocks[i] = b; partial[i] = ""
                    if b["type"] as? String == "tool_use" { self.liveTool(c, i, id: (b["id"] as? String) ?? "", name: (b["name"] as? String) ?? "") }
                }
            case "content_block_delta":
                guard let i = o["index"] as? Int, let d = o["delta"] as? [String: Any] else { break }
                switch d["type"] as? String {
                case "text_delta":
                    if let t = d["text"] as? String { out.text += t; var b = blocks[i] ?? [:]; b["text"] = ((b["text"] as? String) ?? "") + t; blocks[i] = b; self.addText(c, t) }
                case "thinking_delta":
                    if let t = d["thinking"] as? String { var b = blocks[i] ?? [:]; b["thinking"] = ((b["thinking"] as? String) ?? "") + t; blocks[i] = b; self.addReasoning(c, t) }
                case "signature_delta":
                    if let s = d["signature"] as? String { var b = blocks[i] ?? [:]; b["signature"] = ((b["signature"] as? String) ?? "") + s; blocks[i] = b }
                case "input_json_delta":
                    if let s = d["partial_json"] as? String { partial[i, default: ""] += s; self.liveTool(c, i, args: s) }
                default: break
                }
            case "message_delta":
                if let u = o["usage"] as? [String: Any], let n = u["output_tokens"] as? Int { out.tokensOut = n }
            case "error":
                throw ApiError(message: ((o["error"] as? [String: Any])?["message"] as? String) ?? "The server returned an error.")
            default: break
            }
        }
        var content: [[String: Any]] = []
        for i in blocks.keys.sorted() {
            var b = blocks[i]!
            if b["type"] as? String == "tool_use" {
                let raw = partial[i] ?? ""
                let input = (try? JSONSerialization.jsonObject(with: Data((raw.isEmpty ? "{}" : raw).utf8))) as? [String: Any] ?? [:]
                b["input"] = input
                out.calls.append(ToolCall(id: (b["id"] as? String) ?? uid(), name: (b["name"] as? String) ?? "", args: prettyJSON(input)))
                content.append(b)
            } else if b["type"] as? String == "text" {
                if !((b["text"] as? String) ?? "").isEmpty { content.append(b) }
            } else {
                content.append(b)
            }
        }
        out.carry = [["role": "assistant", "content": content]]
        return out
    }

    func anthropicToolResults(_ calls: [ToolCall], _ results: [String]) -> [[String: Any]] {
        [["role": "user", "content": zip(calls, results).map { ["type": "tool_result", "tool_use_id": $0.id, "content": $1] as [String: Any] }]]
    }

    // MARK: One-shot completion (chat titles)

    func completeText(_ p: Provider, model: String, system: String, prompt: String) async throws -> String {
        let key = p.apiKey
        var body: [String: Any]
        let url: String
        switch p.apiMode {
        case .chat:
            url = "/chat/completions"
            body = ["model": model, "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]]]
        case .responses:
            url = "/responses"
            body = ["model": model, "instructions": system, "input": prompt]
            if !isGroq(p) { body["store"] = false }
        case .anthropic:
            url = "/messages"
            body = ["model": model, "system": system, "max_tokens": 80, "messages": [["role": "user", "content": prompt]]]
        }
        let req = try jsonRequest(baseURL(p) + url, p, key: key, body: body)
        let (d, r) = try await URLSession.shared.data(for: req)
        guard let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw ApiError(message: errorText(String(data: d, encoding: .utf8) ?? "", (r as? HTTPURLResponse)?.statusCode ?? 0)) }
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
        switch p.apiMode {
        case .chat:
            return (((j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
        case .responses:
            if let t = j["output_text"] as? String { return t }
            var s = ""
            for item in (j["output"] as? [[String: Any]]) ?? [] {
                for c in (item["content"] as? [[String: Any]]) ?? [] { if let t = c["text"] as? String { s += t } }
            }
            return s
        case .anthropic:
            return ((j["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
        }
    }
}
