import Foundation
import SwiftUI
import Security

func uid() -> String { UUID().uuidString.lowercased() }
func nowTs() -> Double { Date().timeIntervalSince1970 }

// MARK: - Keychain (API keys never touch the JSON files)

enum Keychain {
    private static func base(_ k: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "cc.kokodev.kokochat", kSecAttrAccount: k]
    }
    static func get(_ k: String) -> String {
        var q = base(k)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
    static func set(_ v: String, _ k: String) {
        let q = base(k)
        SecItemDelete(q as CFDictionary)
        guard !v.isEmpty else { return }
        var a = q
        a[kSecValueData] = Data(v.utf8)
        a[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(a as CFDictionary, nil)
    }
}

// MARK: - Providers

enum ApiMode: String, Codable, CaseIterable, Identifiable {
    case responses, chat, anthropic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .responses: return "OpenAI Responses"
        case .chat: return "Chat Completions"
        case .anthropic: return "Anthropic Messages"
        }
    }
}

struct ModelInfo: Codable, Hashable, Identifiable {
    var id: String
    var created: Double?
    var vision: Bool?
    var reasoning: Bool?
    var tools: Bool?
    var free: Bool?
}

struct Provider: Codable, Identifiable, Hashable {
    var id: String
    var preset: String
    var name: String
    var baseUrl: String
    var apiMode: ApiMode
    var models: [ModelInfo] = []
    var accountId: String?
    var forceReasoning: Bool?
    var apiKey: String {
        get { Keychain.get("key.\(id)") }
        set { Keychain.set(newValue, "key.\(id)") }
    }
    var isLocal: Bool { preset == "ollama" || preset == "lmstudio" || baseUrl.contains("localhost") || baseUrl.contains("127.0.0.1") }
}

struct Preset: Identifiable {
    var id: String
    var name: String
    var baseUrl: String
    var apiMode: ApiMode
    var keyOptional = false
    var hint = ""
    var keyUrl = ""
    var color: String
    var account = false
    var filter: ((String) -> Bool)? = nil
}

private func rx(_ id: String, _ pattern: String) -> Bool { id.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

let PRESETS: [Preset] = [
    Preset(id: "openai", name: "OpenAI", baseUrl: "https://api.openai.com/v1", apiMode: .responses, hint: "Uses the Responses API", keyUrl: "https://platform.openai.com/api-keys", color: "10a37f",
           filter: { rx($0, "^(gpt|o\\d|chatgpt|codex)") && !rx($0, "(embedding|whisper|tts|dall-e|moderation|transcribe|realtime|audio|image|search-preview|instruct|davinci|babbage)") }),
    Preset(id: "anthropic", name: "Anthropic", baseUrl: "https://api.anthropic.com/v1", apiMode: .anthropic, hint: "Claude models (Messages API)", keyUrl: "https://platform.claude.com/settings/keys", color: "d97757"),
    Preset(id: "1minrelay", name: "1minRelay v4", baseUrl: "https://v4.kokodev.cc/v1", apiMode: .responses, hint: "OpenAI-compatible relay", keyUrl: "https://v4.kokodev.cc", color: "7c3aed"),
    Preset(id: "openrouter", name: "OpenRouter", baseUrl: "https://openrouter.ai/api/v1", apiMode: .responses, keyUrl: "https://openrouter.ai/settings/keys", color: "6366f1"),
    Preset(id: "groq", name: "Groq", baseUrl: "https://api.groq.com/openai/v1", apiMode: .responses, keyUrl: "https://console.groq.com/keys", color: "f55036"),
    Preset(id: "together", name: "Together AI", baseUrl: "https://api.together.xyz/v1", apiMode: .responses, keyUrl: "https://api.together.ai/settings/api-keys", color: "0f6fff"),
    Preset(id: "deepseek", name: "DeepSeek", baseUrl: "https://api.deepseek.com/v1", apiMode: .responses, keyUrl: "https://platform.deepseek.com/api_keys", color: "4d6bfe"),
    Preset(id: "mistral", name: "Mistral", baseUrl: "https://api.mistral.ai/v1", apiMode: .responses, keyUrl: "https://console.mistral.ai/api-keys", color: "fa520f"),
    Preset(id: "xai", name: "xAI", baseUrl: "https://api.x.ai/v1", apiMode: .responses, keyUrl: "https://console.x.ai", color: "111827"),
    Preset(id: "gemini", name: "Google Gemini", baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai", apiMode: .chat, keyUrl: "https://aistudio.google.com/apikey", color: "3b82f6",
           filter: { rx($0, "^(gemini|gemma)") && !rx($0, "(embedding|tts|image|live|aqa|imagen|veo|robotics|transcribe|native-audio)") }),
    Preset(id: "cohere", name: "Cohere", baseUrl: "https://api.cohere.ai/compatibility/v1", apiMode: .chat, hint: "Command models (OpenAI-compatible API)", keyUrl: "https://dashboard.cohere.com/api-keys", color: "39594d",
           filter: { rx($0, "^(command|c4ai|aya)") && !rx($0, "(embed|rerank)") }),
    Preset(id: "qwen", name: "Alibaba Qwen", baseUrl: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", apiMode: .chat, hint: "DashScope (international)", keyUrl: "https://modelstudio.console.alibabacloud.com/?tab=playground#/api-key", color: "615ced"),
    Preset(id: "zai", name: "Z.ai (GLM)", baseUrl: "https://api.z.ai/api/paas/v4", apiMode: .responses, keyUrl: "https://z.ai/manage-apikey/apikey-list", color: "111827"),
    Preset(id: "ollama", name: "Ollama", baseUrl: "http://localhost:11434/v1", apiMode: .responses, keyOptional: true, hint: "Local, no key needed. On a phone use your computer's address.", keyUrl: "https://ollama.com/download", color: "78716c"),
    Preset(id: "lmstudio", name: "LM Studio", baseUrl: "http://localhost:1234/v1", apiMode: .responses, keyOptional: true, hint: "Local, no key needed. On a phone use your computer's address.", keyUrl: "https://lmstudio.ai/download", color: "8b5cf6"),
    Preset(id: "cloudflare", name: "Cloudflare Workers AI", baseUrl: "", apiMode: .chat, hint: "Needs your account ID and an API token", keyUrl: "https://dash.cloudflare.com/profile/api-tokens", color: "f6821f", account: true),
    Preset(id: "custom", name: "Custom provider", baseUrl: "", apiMode: .responses, keyOptional: true, hint: "Any endpoint: pick its API shape", color: "0ea5e9"),
]

func presetOf(_ id: String) -> Preset { PRESETS.first { $0.id == id } ?? PRESETS[PRESETS.count - 1] }

func makeProvider(_ presetId: String) -> Provider {
    let p = presetOf(presetId)
    return Provider(id: uid(), preset: p.id, name: p.name, baseUrl: p.baseUrl, apiMode: p.apiMode, accountId: p.account ? "" : nil)
}

func color(hex: String) -> Color {
    var v: UInt64 = 0
    Scanner(string: hex).scanHexInt64(&v)
    return Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
}

// MARK: - Chat data

struct Attachment: Codable, Identifiable, Hashable {
    var id: String = uid()
    var name: String
    var mime: String
    var kind: String          // "image", "text" or "kb" (indexed file; `text` holds its id)
    var text: String?
    var isImage: Bool { kind == "image" }
    var url: URL { Persistence.attachmentsDir.appendingPathComponent(id) }
    var imageData: Data? { isImage ? try? Data(contentsOf: url) : nil }
    var dataUrl: String? { imageData.map { "data:\(mime);base64,\($0.base64EncodedString())" } }
}

struct Source: Codable, Identifiable, Hashable {
    var n: Int
    var title: String
    var url: String
    var snippet: String
    var domain: String
    var id: Int { n }
}

struct Block: Codable, Identifiable, Hashable {
    var id: String = uid()
    var type: String            // reasoning | text | tool
    var text: String = ""
    var callId: String = ""
    var name: String = ""
    var args: String = ""
    var status: String = "running"   // running | done | error
    var result: String?
    var artifactId: String?
    var sources: [Source]?
    var newCount: Int?
    var todos: [Todo]?              // todo_write: the list as written at that moment
    var phase: String?             // ask_user: "asking" while waiting for the user
    var answers: [String: String]? // ask_user: question id -> answer
    var skipped: Bool?
    var diff: BlockDiff?            // code tools: what an edit changed
    var summary: String?
    var startedAt: Double = nowTs()
    var endedAt: Double?
}

struct DiffLine: Codable, Hashable { var t: String; var n: Int; var s: String }
struct BlockDiff: Codable, Hashable { var added: Int; var removed: Int; var lines: [DiffLine] }

struct Artifact: Codable, Identifiable, Hashable {
    var id: String = uid()
    var title: String
    var kind: String            // html | svg | markdown | code | diagram | image
    var language: String?
    var content: String
    var version: Int = 1
}

struct ChatSandbox: Codable, Hashable {
    var vmId: String
    var slug: String
    var createdAt: Double = nowTs()
    var info: String?
    var home: String?
    var urls: [SandboxURL] = []
}
struct SandboxURL: Codable, Hashable { var port: Int; var url: String }

struct CmpInfo: Codable, Hashable { var group: String; var lane: Int; var providerId: String?; var picked: Bool? }
struct ChatShare: Codable, Hashable, Identifiable { var id: String; var created: Double; var expires: Double?; var size: Int? }
struct CompareModel: Codable, Hashable { var providerId: String; var model: String }

struct Message: Codable, Identifiable, Hashable {
    var id: String = uid()
    var role: String            // user | assistant
    var createdAt: Double = nowTs()
    var text: String?
    var attachments: [Attachment] = []
    var blocks: [Block] = []
    var artifacts: [Artifact] = []
    var sources: [Source] = []
    var error: String?
    var model: String?
    var status: String = "done" // streaming | done | stopped | error
    var durationMs: Double?
    var ttft: Double?
    var tokensIn: Int?
    var tokensOut: Int?
    var edited: Bool = false
    var cmd: CmdInfo?
    var followUps: [String]?  // suggested next questions (latest reply only)
    var alts: [Message]?      // earlier versions of this reply (regenerate keeps them)
    var cmp: CmpInfo?        // compare mode: one lane per model
    var mode: String?        // "research"

    var plainText: String {
        if role == "user" { return text ?? "" }
        return blocks.filter { $0.type == "text" }.map(\.text).joined(separator: "\n\n")
    }
}

struct Chat: Codable, Identifiable, Hashable {
    var id: String = uid()
    var title: String = "New chat"
    var createdAt: Double = nowTs()
    var updatedAt: Double = nowTs()
    var messages: [Message] = []
    var providerId: String?
    var model: String?
    var pinned: Bool = false
    var titled: Bool = false
    var system: String?
    var projectId: String?
    var forkedFrom: String?
    var sandbox: ChatSandbox?
    var deleted: [String]?
    var shares: [ChatShare]?
    var todos: [Todo]?
    /// a Code session running on one of the user's computers (never synced; the phone only relays)
    var remote: RemoteInfo?
}

struct RemoteApproval: Codable, Hashable, Identifiable { var id: String; var kind: String; var title: String; var detail: String?; var risky: String?; var purpose: String?; var rule: String? }
struct RemoteInfo: Codable, Hashable { var hostId: String; var hostName: String = ""; var cwd: String = ""; var running = false; var perm = "auto"; var approvals: [RemoteApproval] = [] }

struct Project: Codable, Identifiable, Hashable {
    var id: String = uid()
    var name: String
    var instructions: String = ""
    var createdAt: Double = nowTs()
}

struct Memory: Codable, Identifiable, Hashable {
    var id: String = uid()
    var text: String
    var createdAt: Double = nowTs()
    var updatedAt: Double = nowTs()
    var source: String = "user"   // user | ai
}

struct PromptFieldMeta: Codable, Hashable {
    var kind: String?          // "text" | "select"
    var options: [String]?
    var def: String?
}

struct PromptField: Hashable { var key: String; var def: String; var kind: String; var options: [String] }

struct Prompt: Codable, Identifiable, Hashable {
    var id: String = uid()
    var name: String
    var slash: String
    var text: String
    var fields: [String: PromptFieldMeta]?
}

/// A message written with a slash command: shown as a command chip plus what was typed.
struct CmdInfo: Codable, Hashable {
    var slash: String
    var name: String
    var input: String
    var fields: [String: String] = [:]
}

struct UsageRecord: Codable, Identifiable, Hashable {
    var id: String = uid()
    var at: Double = nowTs()
    var provider: String
    var model: String
    var tokensIn: Int
    var tokensOut: Int
    var requests: Int
}

enum Effort: String, Codable, CaseIterable, Identifiable {
    case auto, minimal, low, medium, high
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

struct AdvancedSettings: Codable, Equatable {
    var enabled = false
    var temperature: Double?
    var topP: Double?
    var topK: Double?
    var maxTokens: Double?
    var frequencyPenalty: Double?
    var presencePenalty: Double?
}

struct Settings: Codable {
    var providerId: String?
    var model: String?
    var systemPrompt = ""
    var theme = "system"
    var accent = "green"
    var fontScale = 1.0
    var fontDesign = "default"
    var searchEnabled = true
    var searchDepth = "basic"
    var maxResults = 5
    var artifactsEnabled = true
    var effort: Effort = .auto
    var memoryEnabled = true
    var memoryAuto = true
    var imageEnabled = false
    var imageProviderId: String?
    var imageModel = "gpt-image-1"
    var replyStats = true
    var haptics = true
    var ttsRate = 0.5
    var advanced = AdvancedSettings()
    var onboarded = false
    var videoEnabled = false
    var videoProviderId: String?
    var videoModel = "sora-2"
    var videoAspect = "auto"
    var videoSeconds = 8
    var videoResolution = "720p"
    var sandboxEnabled = false
    var sandboxIdleMinutes = 10
    var sandboxTtlHours = 0
    var sandboxSnapshot = ""
    var sandboxSleep = true
    var mcpServers: [McpServer] = []
    var priceOverrides: [String: [Double]] = [:]
    var deepResearch = false
    var followUps = true
    var ragEmbed = false
    var ragProviderId = ""
    var ragModel = ""
    var notifyEnabled = true
    var notifyOnFinish = true
    var notifyOnApproval = true
    var notifySound = true
    var githubEnabled = false
    var wikipediaEnabled = false
    var hfEnabled = false
    var pypiEnabled = false
    var npmEnabled = false
    var googleEnabled = false
    var googleClientId = ""
    var googleCalendar = true
    var googleGmail = true
    var googleDrive = true
    var compareEnabled = false
    var compareModels: [CompareModel] = []

    var sandboxKey: String {
        get { Keychain.get("freestyle") }
        set { Keychain.set(newValue, "freestyle") }
    }
    var githubToken: String {
        get { Keychain.get("github") }
        set { Keychain.set(newValue, "github") }
    }
    var hfToken: String {
        get { Keychain.get("huggingface") }
        set { Keychain.set(newValue, "huggingface") }
    }
    var tavilyKey: String {
        get { Keychain.get("tavily") }
        set { Keychain.set(newValue, "tavily") }
    }

    static func load(_ data: Data) -> Settings {
        var base = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings()))) as? [String: Any] ?? [:]
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { for (k, v) in o { base[k] = v } }
        guard let d = try? JSONSerialization.data(withJSONObject: base), let s = try? JSONDecoder().decode(Settings.self, from: d) else { return Settings() }
        return s
    }
}

let ACCENTS: [(String, String)] = [("green", "10a37f"), ("blue", "3b82f6"), ("violet", "8b5cf6"), ("rose", "f43f5e"), ("orange", "f97316"), ("slate", "64748b")]

let DEFAULT_PROMPTS: [Prompt] = [
    Prompt(id: "p-summarize", name: "Summarize", slash: "summarize", text: "Summarize the following in a few clear bullet points, then give a one-sentence takeaway:\n\n{text}"),
    Prompt(id: "p-translate", name: "Translate", slash: "translate", text: "Translate the following to {language}. Keep the tone and formatting, and only output the translation:\n\n{text}", fields: ["language": PromptFieldMeta(kind: "select", options: ["English", "Spanish", "French", "German", "Italian", "Portuguese", "Japanese", "Korean", "Chinese"], def: "English")]),
    Prompt(id: "p-explain", name: "Explain simply", slash: "eli5", text: "Explain this simply, as if to a curious 12-year-old, with one good analogy:\n\n{text}"),
    Prompt(id: "p-grammar", name: "Fix grammar and style", slash: "fix", text: "Fix the grammar, spelling and clarity of the text below without changing its meaning. Return only the improved text:\n\n{text}"),
    Prompt(id: "p-review", name: "Code review", slash: "review", text: "Review this code like a careful senior engineer. List real bugs first, then risks, then small improvements, each with a short fix:\n\n{text}"),
    Prompt(id: "p-email", name: "Write an email", slash: "email", text: "Write a concise, {tone} email about the following. Give a subject line and the body:\n\n{text}", fields: ["tone": PromptFieldMeta(kind: "select", options: ["polite", "friendly", "formal", "direct", "apologetic"], def: "polite")]),
    Prompt(id: "p-currency", name: "Convert currency", slash: "convert", text: "Convert {amount} from {from} to {to}. Use a recent exchange rate (search for it if you can), show the rate and the date it is from, and give the result.", fields: ["amount": PromptFieldMeta(kind: "text", def: "100"), "from": PromptFieldMeta(kind: "select", options: ["USD", "EUR", "GBP", "CAD", "AUD", "JPY", "CHF", "CNY", "INR"], def: "USD"), "to": PromptFieldMeta(kind: "select", options: ["EUR", "USD", "GBP", "CAD", "AUD", "JPY", "CHF", "CNY", "INR"], def: "EUR")]),
    Prompt(id: "p-prosCons", name: "Pros and cons", slash: "proscons", text: "Give a balanced list of pros and cons for the following, then a short recommendation:\n\n{text}"),
    Prompt(id: "p-brainstorm", name: "Brainstorm ideas", slash: "ideas", text: "Brainstorm {count} varied, specific ideas for the following. Group them and mark the three most promising:\n\n{text}", fields: ["count": PromptFieldMeta(kind: "select", options: ["5", "10", "20"], def: "10")]),
]

/// "{text}" is where your own message goes; every other {name} or {name: default} is a field you fill in or pick.
enum PromptEngine {
    static let fieldRx = try! NSRegularExpression(pattern: "\\{\\{?\\s*([a-zA-Z_][\\w-]*)\\s*(?:[|:]([^{}]*))?\\}\\}?")
    static let reserved: Set<String> = ["text", "input", "date"]

    static func fields(_ text: String, _ meta: [String: PromptFieldMeta]? = nil) -> [PromptField] {
        var out: [PromptField] = []
        let ns = text as NSString
        for m in fieldRx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1))
            if reserved.contains(key) || out.contains(where: { $0.key == key }) { continue }
            let tokDef = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces) : ""
            let mt = meta?[key]
            let select = mt?.kind == "select"
            let options = select ? (mt?.options ?? []).filter { !$0.isEmpty } : []
            var def = (mt?.def ?? tokDef).trimmingCharacters(in: .whitespaces)
            if def.isEmpty && select { def = options.first ?? "" }
            out.append(PromptField(key: key, def: def, kind: select ? "select" : "text", options: options))
        }
        return out
    }

    static func usesInput(_ text: String) -> Bool {
        let ns = text as NSString
        return fieldRx.matches(in: text, range: NSRange(location: 0, length: ns.length)).contains { ["text", "input"].contains(ns.substring(with: $0.range(at: 1))) }
    }

    private static func render(_ text: String, main: String, values: [String: String], meta: [String: PromptFieldMeta]?) -> String {
        let defs = Dictionary(uniqueKeysWithValues: fields(text, meta).map { ($0.key, $0.def) })
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in fieldRx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let key = ns.substring(with: m.range(at: 1))
            let tokDef = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces) : ""
            if key == "text" || key == "input" { out += main.isEmpty ? tokDef : main }
            else if key == "date" { out += Date().formatted(date: .complete, time: .omitted) }
            else { let v = (values[key] ?? "").trimmingCharacters(in: .whitespaces); out += v.isEmpty ? (defs[key] ?? tokDef) : v }
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static func fill(_ p: Prompt, input: String, values: [String: String] = [:]) -> String {
        let filled = render(p.text, main: input, values: values, meta: p.fields)
        return usesInput(p.text) ? filled : input.isEmpty ? filled : "\(filled)\n\n\(input)"
    }

    /// A one-line look for the command box: your fields filled in, the text slot shown as an ellipsis.
    static func preview(_ p: Prompt, values: [String: String] = [:]) -> String {
        render(p.text, main: "…", values: values, meta: p.fields).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// "/translate bonjour" -> the prompt and what followed it.
    static func parse(_ text: String, prompts: [Prompt]) -> (Prompt, String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("/") else { return nil }
        let body = t.dropFirst()
        let slash = String(body.prefix { !$0.isWhitespace }).lowercased()
        guard let p = prompts.first(where: { $0.slash == slash }) else { return nil }
        return (p, String(body.dropFirst(slash.count)).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
