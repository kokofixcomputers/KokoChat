import SwiftUI
import PDFKit

// Knowledge base: files you give a chat (or a whole project) are split into passages and searched with the kb_search / kb_read
// tools. Search is keyword (BM25) and, when an embeddings model is set up, meaning-based too, mixed by rank like the web app.
// Like on the web the files stay on this device.

struct KbFile: Codable, Identifiable, Hashable {
    var id: String = uid()
    var name: String
    var size: Int
    var mime: String
    var chunks: Int
    var embedded: Bool
    var addedAt: Double = nowTs()
    var chatId: String?
    var projectId: String?
}

private struct KbStored: Codable {
    var chunks: [String]
    var pages: [Int]?
    var dim: Int?
    var embedModel: String?
}

struct KbHit { var file: KbFile; var text: String; var page: Int?; var index: Int; var score: Double }

@MainActor @Observable
final class KbStore {
    static let shared = KbStore()
    var files: [KbFile] = []
    var busy: String?

    private var dir: URL { Persistence.root.appendingPathComponent("kb", isDirectory: true) }
    private var indexURL: URL { dir.appendingPathComponent("index.json") }
    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: indexURL), let f = try? JSONDecoder().decode([KbFile].self, from: d) { files = f }
    }
    private func save() { if let d = try? JSONEncoder().encode(files) { try? d.write(to: indexURL, options: .atomic) } }

    func files(for chatId: String, projectId: String?) -> [KbFile] {
        files.filter { $0.chatId == chatId || (projectId != nil && $0.projectId == projectId) }
    }
    func assign(_ id: String, chat: String) { if let i = files.firstIndex(where: { $0.id == id }), files[i].chatId == nil, files[i].projectId == nil { files[i].chatId = chat; save() } }
    func remove(_ ids: [String]) {
        files.removeAll { ids.contains($0.id) }
        for id in ids { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).json")); try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).vec")) }
        save()
    }
    func removeForChat(_ chatId: String) { remove(files.filter { $0.chatId == chatId }.map(\.id)) }

    // MARK: extraction + chunking

    static func extract(_ url: URL) -> (text: String, pages: Int, mime: String)? {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        if url.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: url) {
            var out: [String] = []
            for i in 0..<doc.pageCount { out.append(doc.page(at: i)?.string ?? "") }
            return (out.joined(separator: "\u{0C}"), doc.pageCount, "application/pdf")
        }
        if let d = try? Data(contentsOf: url), d.count < 30_000_000, let s = String(data: d, encoding: .utf8) { return (s, 0, "text/plain") }
        return nil
    }

    static func chunk(_ text: String) -> (chunks: [String], pages: [Int]) {
        let size = 1000, overlap = 150
        var chunks: [String] = [], pages: [Int] = []
        for (pi, pageText) in text.components(separatedBy: "\u{0C}").enumerated() {
            let paras = pageText.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n").map { $0.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            var cur = ""
            func flush() {
                let t = cur.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { chunks.append(t); pages.append(pi + 1) }
                cur = cur.count > overlap ? String(cur.suffix(overlap)) : ""
            }
            for para in paras {
                if para.count > size {
                    let parts = para.replacingOccurrences(of: "(?<=[.!?。])\\s+", with: "\n", options: .regularExpression).components(separatedBy: "\n")
                    for part in parts {
                        if (cur + " " + part).count > size, !cur.trimmingCharacters(in: .whitespaces).isEmpty { flush() }
                        cur += (cur.isEmpty ? "" : " ") + part
                        while cur.count > Int(Double(size) * 1.6) { chunks.append(String(cur.prefix(size))); pages.append(pi + 1); cur = String(cur.dropFirst(size - overlap)) }
                    }
                } else {
                    if (cur + "\n\n" + para).count > size, !cur.trimmingCharacters(in: .whitespaces).isEmpty { flush() }
                    cur += (cur.isEmpty ? "" : "\n\n") + para
                }
            }
            let t = cur.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { chunks.append(t); pages.append(pi + 1) }
        }
        return (chunks, pages)
    }

    // MARK: embeddings

    func embedProvider(_ s: Settings, _ providers: [Provider]) -> (Provider, String)? {
        guard s.ragEmbed else { return nil }
        let p = providers.first { $0.id == s.ragProviderId } ?? providers.first { $0.preset == "openai" && !$0.apiKey.isEmpty } ?? providers.first { $0.apiMode != .anthropic && (!$0.apiKey.isEmpty || $0.isLocal) }
        guard let p, p.apiMode != .anthropic, !p.apiKey.isEmpty || p.isLocal else { return nil }
        return (p, s.ragModel.isEmpty ? "text-embedding-3-small" : s.ragModel)
    }

    private func embed(_ p: Provider, _ model: String, _ inputs: [String]) async throws -> [[Float]] {
        var out: [[Float]] = []
        var i = 0
        while i < inputs.count {
            let batch = inputs[i..<min(i + 64, inputs.count)].map { String($0.prefix(6000)) }
            let req = try jsonRequest(baseURL(p) + "/embeddings", p, key: p.apiKey, body: ["model": model, "input": batch])
            let (d, r) = try await URLSession.shared.data(for: req)
            guard (r as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw ApiError(message: "Embeddings failed") }
            let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
            let data = ((j["data"] as? [[String: Any]]) ?? []).sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }
            guard data.count == batch.count else { throw ApiError(message: "Embeddings returned an unexpected result") }
            for e in data { out.append(((e["embedding"] as? [Double]) ?? []).map(Float.init)) }
            i += 64
        }
        return out
    }

    // MARK: index

    @discardableResult
    func index(url: URL, settings: Settings, providers: [Provider], chatId: String? = nil, projectId: String? = nil) async throws -> KbFile {
        busy = "Reading \(url.lastPathComponent)"
        defer { busy = nil }
        guard let ex = Self.extract(url) else { throw ApiError(message: "Can't read \(url.lastPathComponent).") }
        guard !ex.text.replacingOccurrences(of: "\u{0C}", with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ApiError(message: ex.pages > 0 ? "No text found. This PDF may be scanned images." : "The file is empty.")
        }
        busy = "Splitting"
        let (chunks, pages) = Self.chunk(ex.text)
        var stored = KbStored(chunks: chunks, pages: ex.pages > 0 ? pages : nil, dim: nil, embedModel: nil)
        var file = KbFile(name: url.lastPathComponent, size: ex.text.utf8.count, mime: ex.mime, chunks: chunks.count, embedded: false, chatId: chatId, projectId: projectId)
        if let (p, model) = embedProvider(settings, providers), chunks.count <= 3000 {
            busy = "Embedding"
            if let vecs = try? await embed(p, model, chunks), let dim = vecs.first?.count, dim > 0 {
                var flat = [Float](); flat.reserveCapacity(dim * vecs.count)
                for v in vecs { flat += v }
                try? flat.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: dir.appendingPathComponent("\(file.id).vec"))
                stored.dim = dim; stored.embedModel = model; file.embedded = true
            }
        }
        try JSONEncoder().encode(stored).write(to: dir.appendingPathComponent("\(file.id).json"), options: .atomic)
        files.append(file); save()
        return file
    }

    // MARK: search

    private static let stop = Set("the a an and or of to in on for with is are was were be this that it as at by from how what which who when where why do does did can could should would about into your you i me my we our they them their not no".split(separator: " ").map(String.init))
    private static func tok(_ s: String) -> [String] {
        var out: [String] = []
        for w in s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where w.count > 1 && !stop.contains(String(w)) {
            var x = String(w)
            if x.count > 4 { for suf in ["ing", "ed", "es", "s"] where x.hasSuffix(suf) { x = String(x.dropLast(suf.count)); break } }
            out.append(x)
        }
        return out
    }

    private func load(_ f: KbFile) -> (KbStored, [Float]?)? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("\(f.id).json")), let s = try? JSONDecoder().decode(KbStored.self, from: d) else { return nil }
        var vecs: [Float]?
        if s.dim != nil, let vd = try? Data(contentsOf: dir.appendingPathComponent("\(f.id).vec")) { vecs = vd.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
        return (s, vecs)
    }

    func search(_ fs: [KbFile], query: String, k: Int, settings: Settings, providers: [Provider]) async -> [KbHit] {
        struct Doc { var f: KbFile; var s: KbStored; var v: [Float]?; var i: Int; var t: String; var w: [String] }
        var docs: [Doc] = []
        for f in fs { if let (s, v) = load(f) { for (i, t) in s.chunks.enumerated() { docs.append(Doc(f: f, s: s, v: v, i: i, t: t, w: Self.tok(t))) } } }
        if docs.isEmpty { return [] }
        let q = Self.tok(query)
        let n = Double(docs.count), avg = Double(docs.reduce(0) { $0 + $1.w.count }) / max(1, n)
        var df: [String: Int] = [:]
        for d in docs { for w in Set(d.w) { df[w, default: 0] += 1 } }
        let bm: [Double] = docs.map { d in
            var tf: [String: Int] = [:]
            for w in d.w { tf[w, default: 0] += 1 }
            var s = 0.0
            for w in q {
                let f = Double(tf[w] ?? 0); if f == 0 { continue }
                let dfw = Double(df[w] ?? 0)
                s += log(1 + (n - dfw + 0.5) / (dfw + 0.5)) * ((f * 2.2) / (f + 1.2 * (0.25 + 0.75 * Double(d.w.count) / max(1, avg))))
            }
            return s
        }
        var sem: [Double]?
        if let (p, model) = embedProvider(settings, providers), docs.contains(where: { $0.v != nil && $0.s.embedModel == model }),
           let qv = try? await embed(p, model, [query]).first {
            let qn = max(1e-9, sqrt(qv.reduce(0) { $0 + Double($1 * $1) }))
            sem = docs.map { d in
                guard let v = d.v, d.s.embedModel == model, let dim = d.s.dim, dim == qv.count else { return -1 }
                var dot = 0.0, nn = 0.0
                let o = d.i * dim
                for j in 0..<dim { let x = Double(v[o + j]); dot += x * Double(qv[j]); nn += x * x }
                return dot / (qn * max(1e-9, sqrt(nn)))
            }
        }
        func rank(_ a: [Double]) -> [Int] {
            var r = [Int](repeating: a.count, count: a.count)
            for (pos, e) in a.enumerated().sorted(by: { $0.element > $1.element }).enumerated() { r[e.offset] = pos }
            return r
        }
        let rb = rank(bm), rs = sem.map(rank)
        let scored: [(Int, Double)] = docs.indices.map { n in
            (n, (bm[n] > 0 ? 1 / Double(60 + rb[n]) : 0) + (rs != nil && sem![n] > 0.15 ? 1 / Double(60 + rs![n]) : 0))
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(k).map { KbHit(file: docs[$0.0].f, text: docs[$0.0].t, page: docs[$0.0].s.pages?[docs[$0.0].i], index: docs[$0.0].i, score: $0.1) }
    }

    func read(_ f: KbFile, from: Int, count: Int) -> (text: String, total: Int)? {
        guard let (s, _) = load(f) else { return nil }
        let start = max(0, from - 1)
        let part = s.chunks.enumerated().dropFirst(start).prefix(count).map { "[part \($0.offset + 1)\(s.pages != nil ? ", page \(s.pages![$0.offset])" : "")]\n\($0.element)" }
        return (part.joined(separator: "\n\n"), s.chunks.count)
    }
}

enum KbTools {
    static let specs: [ToolSpec] = [
        ToolSpec(name: "kb_search", description: "Search inside the user's uploaded files and project files (PDFs, documents, notes). Returns the most relevant passages with file name and page. Use it for any question about their files; search again with different wording if the first results are not enough.",
                 parameters: obj(["query": str("What to look for, in natural language."), "file": str("Only search this file (name)."), "limit": ["type": "number", "description": "Passages to return, default 6, max 12."]], ["query"])),
        ToolSpec(name: "kb_read", description: "Read consecutive parts of one uploaded file in order (each part is about 1,000 characters). Use it to read a whole short file or to continue after a search hit.",
                 parameters: obj(["file": str("File name."), "from": ["type": "number", "description": "First part number, starting at 1."], "count": ["type": "number", "description": "Parts to read, default 4, max 10."]], ["file"])),
    ]
    static let prompt = "The user has uploaded files for this conversation (listed under \"Files\" above). Use kb_search to find relevant passages before answering anything about them, and kb_read to read a file in order. Quote or paraphrase what you find and mention the file name (and page when given). If the files do not contain the answer, say so instead of guessing."
    static func owns(_ t: String) -> Bool { t == "kb_search" || t == "kb_read" }

    static func describe(_ tool: String, _ a: [String: Any]) -> (String, String, String, String) {
        if tool == "kb_search" { return ("Searching your files for", "Searched your files for", (a["query"] as? String).map { "“\($0)”" } ?? "", "doc.text.magnifyingglass") }
        return ("Reading", "Read", (a["file"] as? String) ?? "a file", "doc.text")
    }

    @MainActor static func run(_ tool: String, _ a: [String: Any], store: Store, chatId: String) async throws -> String {
        let files = store.kbFiles(for: chatId)
        if files.isEmpty { return "No files are available in this conversation (they may have been uploaded on another device)." }
        func pick(_ v: Any?) -> KbFile? {
            let n = ((v as? String) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            if n.isEmpty { return nil }
            return files.first { $0.name.lowercased() == n } ?? files.first { $0.name.lowercased().contains(n) }
        }
        if tool == "kb_search" {
            let query = ((a["query"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            if query.isEmpty { throw IntegrationError(message: "Provide a search query.") }
            let only = pick(a["file"])
            if a["file"] != nil, only == nil, !((a["file"] as? String) ?? "").isEmpty { return "No file named \"\(a["file"] as? String ?? "")\". Files: \(files.map(\.name).joined(separator: ", "))" }
            let limit = min(12, max(1, (a["limit"] as? NSNumber)?.intValue ?? 6))
            let hits = await KbStore.shared.search(only.map { [$0] } ?? files, query: query, k: limit, settings: store.settings, providers: store.providers)
            if hits.isEmpty { return "Nothing matched \"\(query)\" in \(only?.name ?? "the files"). Try different words, or read the file in order with kb_read." }
            return hits.map { "[\($0.file.name)\($0.page.map { ", page \($0)" } ?? ""), part \($0.index + 1) of \($0.file.chunks)]\n\($0.text)" }.joined(separator: "\n\n---\n\n")
        }
        guard let f = pick(a["file"]) else { return "No file named \"\(a["file"] as? String ?? "")\". Files: \(files.map(\.name).joined(separator: ", "))" }
        guard let r = KbStore.shared.read(f, from: max(1, (a["from"] as? NSNumber)?.intValue ?? 1), count: min(10, max(1, (a["count"] as? NSNumber)?.intValue ?? 4))) else { return "\(f.name) is not stored on this device any more." }
        return "\(f.name) (\(r.total) parts)\n\n\(r.text)"
    }
}

extension Store {
    func kbFiles(for chatId: String) -> [KbFile] { KbStore.shared.files(for: chatId, projectId: chat(chatId)?.projectId) }
}

struct KnowledgeView: View {
    @Environment(Store.self) private var store
    @State private var kb = KbStore.shared
    var body: some View {
        @Bindable var store = store
        Form {
            Section(header: Text("Files"), footer: Text("PDFs and long text files you add to a chat or project are split into passages that the AI searches instead of reading everything. Files stay on this device. Add files from the + menu in a chat, or open a project to add them to it.")) {
                if kb.files.isEmpty { Text("No files yet.").foregroundStyle(.secondary) }
                ForEach(kb.files) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.name).font(.subheadline.weight(.medium))
                        Text("\(f.chunks) parts · \(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file))\(f.embedded ? " · meaning search" : "") · \(f.projectId != nil ? "project" : f.chatId.flatMap { store.chat($0)?.title } ?? "chat")").font(.caption).foregroundStyle(.secondary)
                    }
                }.onDelete { idx in kb.remove(idx.map { kb.files[$0].id }) }
            }
            Section(header: Text("Meaning-based search"), footer: Text("Uses an embeddings model so searches match ideas, not just words. Without it, keyword search is used. Applies to files you add from now on.")) {
                Toggle("Use embeddings", isOn: $store.settings.ragEmbed)
                if store.settings.ragEmbed {
                    Picker("Provider", selection: $store.settings.ragProviderId) {
                        Text("Automatic").tag("")
                        ForEach(store.providers.filter { $0.apiMode != .anthropic }) { Text($0.name).tag($0.id) }
                    }
                    TextField("text-embedding-3-small", text: $store.settings.ragModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
        }
        .navigationTitle("Knowledge base")
        .onChange(of: store.settings.ragEmbed) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.ragProviderId) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.ragModel) { _, _ in store.saveSettings() }
    }
}
