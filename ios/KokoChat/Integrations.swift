import SwiftUI

// Integrations from the web app that need no sign-in flow: GitHub, Wikipedia, Hugging Face, PyPI, npm.
// Same tool names and arguments as the web, so chats and prompts carry over.

struct IntegrationError: LocalizedError { var message: String; var errorDescription: String? { message } }

struct IntegrationDef {
    var id: String
    var name: String
    var icon: String
    var tools: [ToolSpec]
    var prompt: String
    var enabled: (Settings) -> Bool
    func owns(_ tool: String) -> Bool { tools.contains { $0.name == tool } }
}

private func T(_ name: String, _ desc: String, _ props: [String: Any], _ req: [String] = []) -> ToolSpec { ToolSpec(name: name, description: desc, parameters: obj(props, req)) }
private func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
private func flag(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
private func pick(_ vals: [String], _ d: String = "") -> [String: Any] { ["type": "string", "enum": vals, "description": d] }
private let REPO = str("The repository: \"owner/repo\" or a github.com URL.")

enum Integrations {
    static let all: [IntegrationDef] = [
        IntegrationDef(id: "github", name: "GitHub", icon: "chevron.left.forwardslash.chevron.right", tools: [
            T("github_repo", "Get an overview of a GitHub repository: description, stats, languages, top-level files and the README. Use this first whenever the user mentions a repo or pastes a github.com link.", ["repo": REPO], ["repo"]),
            T("github_files", "List the files and folders of a GitHub repository (one directory, or the whole tree with recursive=true).", ["repo": REPO, "path": str("Directory to list (default: repository root)."), "ref": str("Branch, tag or commit."), "recursive": flag("List every file under the path.")], ["repo"]),
            T("github_read_file", "Read the contents of a file in a GitHub repository (source code, config, docs). For big files use startLine/endLine.", ["repo": REPO, "path": str("File path, e.g. src/index.ts"), "ref": str("Branch, tag or commit."), "startLine": num(""), "endLine": num("")], ["repo", "path"]),
            T("github_commits", "Read a repository's commit history (optionally for one file/folder, author or date range), or the full details and diff of a single commit when `sha` is given.", ["repo": REPO, "sha": str("A commit SHA to inspect in detail."), "ref": str("Branch or tag."), "path": str("Only commits touching this file or folder."), "author": str("GitHub username or email."), "since": str("ISO date, e.g. 2025-01-01."), "limit": num("Default 20, max 50.")], ["repo"]),
            T("github_issues", "Read issues and pull requests of a repository: list or search them, or open one by number (with its comments, and for PRs the changed files).", ["repo": REPO, "number": num("Issue or pull request number to read in detail."), "state": pick(["open", "closed", "all"]), "kind": pick(["issue", "pr", "any"]), "query": str("Search text."), "labels": str("Comma-separated labels."), "limit": num("Default 15, max 30.")], ["repo"]),
            T("github_search", "Search GitHub for repositories (works for everyone) or for code (needs a GitHub token). Use it to find a repo when the user only gives a name or topic.", ["query": str(""), "type": pick(["repositories", "code"]), "repo": str("For code search: limit to this repository.")], ["query"]),
        ], prompt: "You can read GitHub through the github_* tools: repository overviews and READMEs, file trees, file contents, commit history and diffs, issues and pull requests, and repository search. Whenever the user mentions a repository (\"owner/repo\", a github.com link, or a project by name) look at the real repository instead of guessing, and base your answer on what you read.", enabled: { $0.githubEnabled }),
        IntegrationDef(id: "wikipedia", name: "Wikipedia", icon: "book.closed", tools: [
            T("wikipedia_search", "Search Wikipedia articles. Use it for encyclopedic facts, history, science, people, places, definitions.", ["query": str(""), "lang": str("Language code, default \"en\"."), "limit": num("Default 5, max 10.")], ["query"]),
            T("wikipedia_page", "Read a Wikipedia article as plain text (use the exact title from a search). Optionally read just one section.", ["title": str(""), "lang": str(""), "section": str("Only this section heading.")], ["title"]),
        ], prompt: "You can read Wikipedia (wikipedia_search, wikipedia_page). Use it for encyclopedic facts instead of relying on memory when accuracy matters, and cite the article titles you used.", enabled: { $0.wikipediaEnabled }),
        IntegrationDef(id: "huggingface", name: "Hugging Face", icon: "face.smiling", tools: [
            T("huggingface_search", "Search the Hugging Face Hub for models, datasets, Spaces (apps) or papers.", ["query": str(""), "type": pick(["models", "datasets", "spaces", "papers"], "Default \"models\"."), "limit": num("Default 8, max 20."), "sort": pick(["downloads", "likes", "trending"])], ["query"]),
            T("huggingface_info", "Read a Hugging Face model, dataset or Space: metadata, tags, license, files and its README / model card.", ["id": str("e.g. \"meta-llama/Llama-3.1-8B\" or \"squad\"."), "type": pick(["model", "dataset", "space"], "Default \"model\".")], ["id"]),
        ], prompt: "You can browse the Hugging Face Hub (huggingface_search, huggingface_info): find models, datasets, Spaces and papers, and read model cards. Look things up rather than guessing model names, sizes or licenses.", enabled: { $0.hfEnabled }),
        IntegrationDef(id: "pypi", name: "PyPI", icon: "shippingbox", tools: [
            T("pypi_package", "Look up a Python package on PyPI: latest version, summary, release history, dependencies, links and its README.", ["name": str(""), "version": str("A specific version (default: latest).")], ["name"]),
        ], prompt: "You can look up Python packages on PyPI (pypi_package). Check it for current versions, Python compatibility and dependencies instead of guessing.", enabled: { $0.pypiEnabled }),
        IntegrationDef(id: "npm", name: "npm", icon: "cube", tools: [
            T("npm_package", "Look up a package on npm: latest version, description, dependencies, dist-tags, weekly downloads and its README.", ["name": str("e.g. \"react\" or \"@types/node\"."), "version": str("Version or dist-tag (default: latest).")], ["name"]),
            T("npm_search", "Search npm for packages by keyword.", ["query": str(""), "limit": num("Default 8, max 20.")], ["query"]),
        ], prompt: "You can look up and search npm packages (npm_package, npm_search). Check them for current versions, dependencies and TypeScript support instead of guessing.", enabled: { $0.npmEnabled }),
    ]

    @MainActor static func specs(_ s: Settings) -> [ToolSpec] { all.filter { $0.enabled(s) }.flatMap(\.tools) + (GoogleTools.enabled(s) ? GoogleTools.specs(s) : []) }
    @MainActor static func prompts(_ s: Settings) -> [String] { all.filter { $0.enabled(s) }.map(\.prompt) + (GoogleTools.enabled(s) ? [GoogleTools.prompt] : []) }
    static func owner(_ tool: String) -> IntegrationDef? { all.first { $0.owns(tool) } }

    /// how a call reads to the user
    static func describe(_ tool: String, _ a: [String: Any]) -> (present: String, past: String, subject: String, icon: String)? {
        if GoogleTools.owns(tool) { return GoogleTools.describe(tool, a) }
        if KbTools.owns(tool) { return KbTools.describe(tool, a) }
        guard let d = owner(tool) else { return nil }
        func s(_ k: String) -> String { (a[k] as? String) ?? "" }
        let repo = GH.parse(s("repo")).map { "\($0.owner)/\($0.repo)" } ?? s("repo")
        switch tool {
        case "github_repo": return ("Fetching GitHub repository", "Fetched GitHub repository", repo, d.icon)
        case "github_files": return ("Browsing files in", "Browsed files in", repo, d.icon)
        case "github_read_file": return ("Reading", "Read", "\(s("path")) in \(repo)", d.icon)
        case "github_commits": return ("Checking commit history of", "Checked commit history of", repo, d.icon)
        case "github_issues": return ("Reading issues and PRs in", "Read issues and PRs in", repo, d.icon)
        case "github_search": return ("Searching GitHub for", "Searched GitHub for", "“\(s("query"))”", d.icon)
        case "wikipedia_search": return ("Searching Wikipedia for", "Searched Wikipedia for", "“\(s("query"))”", d.icon)
        case "wikipedia_page": return ("Reading Wikipedia article", "Read Wikipedia article", s("title"), d.icon)
        case "huggingface_search": return ("Searching Hugging Face for", "Searched Hugging Face for", "“\(s("query"))”", d.icon)
        case "huggingface_info": return ("Reading Hugging Face", "Read Hugging Face", s("id"), d.icon)
        case "pypi_package": return ("Looking up PyPI package", "Looked up PyPI package", s("name"), d.icon)
        case "npm_package": return ("Looking up npm package", "Looked up npm package", s("name"), d.icon)
        case "npm_search": return ("Searching npm for", "Searched npm for", "“\(s("query"))”", d.icon)
        default: return (d.name, d.name, "", d.icon)
        }
    }

    @MainActor static func run(_ tool: String, _ a: [String: Any], store: Store) async throws -> String {
        if GoogleTools.owns(tool) { return try await GoogleTools.run(tool, a, store: store) }
        if tool.hasPrefix("github_") { return try await GH.run(tool, a, token: store.settings.githubToken) }
        if tool.hasPrefix("wikipedia_") { return try await Knowledge.wiki(tool, a) }
        if tool.hasPrefix("huggingface_") { return try await Knowledge.hf(tool, a, token: store.settings.hfToken) }
        if tool == "pypi_package" { return try await Knowledge.pypi(a) }
        return try await Knowledge.npm(tool, a)
    }
}

// MARK: - HTTP

private func clip(_ t: String, _ n: Int = 20_000) -> String { t.count > n ? String(t.prefix(n)) + "\n…[truncated, \(t.count) characters total]" : t }
private func kb(_ n: Int) -> String { n < 1024 ? "\(n) B" : n < 1_048_576 ? String(format: n < 10240 ? "%.1f KB" : "%.0f KB", Double(n) / 1024) : String(format: "%.1f MB", Double(n) / 1_048_576) }
private func day(_ s: Any?) -> String { (s as? String).map { String($0.prefix(10)) } ?? "?" }
private func short(_ n: Any?) -> String {
    guard let v = (n as? NSNumber)?.doubleValue else { return "?" }
    return v >= 1e6 ? String(format: "%.1fM", v / 1e6) : v >= 1e3 ? String(format: v >= 1e4 ? "%.0fk" : "%.1fk", v / 1e3) : String(Int(v))
}
private func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?/"))) ?? s }
private func str(_ a: [String: Any], _ k: String) -> String { ((a[k] as? String) ?? (a[k] as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
private func int(_ a: [String: Any], _ k: String) -> Int { (a[k] as? NSNumber)?.intValue ?? Int(str(a, k)) ?? 0 }
private func dict(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }
private func list(_ v: Any?) -> [[String: Any]] { (v as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }

private func fetch(_ url: String, what: String, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
    guard let u = URL(string: url) else { throw IntegrationError(message: "Bad address.") }
    var r = URLRequest(url: u); r.timeoutInterval = 30
    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
    let (d, resp): (Data, URLResponse)
    do { (d, resp) = try await URLSession.shared.data(for: r) } catch { throw IntegrationError(message: "Could not reach \(what).") }
    return (d, resp as! HTTPURLResponse)
}
private func json(_ d: Data) -> Any? { try? JSONSerialization.jsonObject(with: d) }

private func getJSON(_ url: String, what: String, headers: [String: String] = [:]) async throws -> Any {
    let (d, r) = try await fetch(url, what: what, headers: headers)
    if r.statusCode == 404 { throw IntegrationError(message: "Not found.") }
    if r.statusCode == 429 { throw IntegrationError(message: "\(what) is rate limiting requests right now. Try again in a minute.") }
    guard (200..<300).contains(r.statusCode), let j = json(d) else { throw IntegrationError(message: "\(what) returned \(r.statusCode).") }
    return j
}

// MARK: - Wikipedia, Hugging Face, PyPI, npm

enum Knowledge {
    static func lang(_ a: [String: Any]) -> String {
        let l = str(a, "lang").lowercased()
        return l.range(of: "^[a-z]{2,3}(-[a-z]+)?$", options: .regularExpression) != nil ? l : "en"
    }
    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#039;", with: "'")
    }

    static func wiki(_ tool: String, _ a: [String: Any]) async throws -> String {
        let l = lang(a), api = "https://\(l).wikipedia.org/w/api.php"
        if tool == "wikipedia_search" {
            let query = str(a, "query"); if query.isEmpty { throw IntegrationError(message: "Provide a search query.") }
            let limit = min(10, max(1, int(a, "limit") == 0 ? 5 : int(a, "limit")))
            let j = dict(try await getJSON("\(api)?action=query&list=search&srsearch=\(q(query))&srlimit=\(limit)&format=json", what: "Wikipedia"))
            let hits = list(dict(j["query"])["search"])
            return hits.isEmpty ? "No Wikipedia articles matched." : hits.map { "\($0["title"] as? String ?? "") — \(stripHTML($0["snippet"] as? String ?? "")) (\(short($0["wordcount"])) words)" }.joined(separator: "\n")
        }
        let title = str(a, "title"); if title.isEmpty { throw IntegrationError(message: "Provide the article title.") }
        let j = dict(try await getJSON("\(api)?action=query&prop=extracts%7Cinfo&explaintext=1&exsectionformat=wiki&redirects=1&inprop=url&titles=\(q(title))&format=json", what: "Wikipedia"))
        guard let page = dict(dict(j["query"])["pages"]).values.first as? [String: Any], page["missing"] == nil else { throw IntegrationError(message: "No Wikipedia article titled \"\(title)\". Try wikipedia_search first.") }
        var text = page["extract"] as? String ?? ""
        let url = page["fullurl"] as? String ?? ""
        let pt = page["title"] as? String ?? title
        let sec = str(a, "section").lowercased()
        if !sec.isEmpty {
            let rx = try NSRegularExpression(pattern: "^==+\\s*(.+?)\\s*==+\\s*$", options: .anchorsMatchLines)
            let ns = text as NSString
            let marks = rx.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { (name: ns.substring(with: $0.range(at: 1)), at: $0.range.location, end: $0.range.location + $0.range.length) }
            guard let i = marks.firstIndex(where: { $0.name.lowercased().contains(sec) }) else { return "No section like \"\(sec)\". Sections: \(marks.map(\.name).joined(separator: ", "))" }
            let to = i + 1 < marks.count ? marks[i + 1].at : ns.length
            text = ns.substring(with: NSRange(location: marks[i].end, length: to - marks[i].end)).trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(pt) — section \"\(marks[i].name)\":\n\(clip(text))"
        }
        return "\(pt)\n\(url)\n\n\(clip(text))"
    }

    static func hf(_ tool: String, _ a: [String: Any], token: String) async throws -> String {
        let HF = "https://huggingface.co"
        let h = token.isEmpty ? [:] : ["Authorization": "Bearer \(token)"]
        if tool == "huggingface_search" {
            let query = str(a, "query"); if query.isEmpty { throw IntegrationError(message: "Provide a search query.") }
            let type = ["models", "datasets", "spaces", "papers"].contains(str(a, "type")) ? str(a, "type") : "models"
            let limit = min(20, max(1, int(a, "limit") == 0 ? 8 : int(a, "limit")))
            if type == "papers" {
                let items = Array(list(try await getJSON("\(HF)/api/papers/search?q=\(q(query))", what: "Hugging Face", headers: h)).prefix(limit))
                return items.isEmpty ? "No papers matched." : items.map { x in
                    let p = dict(x["paper"])
                    return "\(p["id"] as? String ?? x["id"] as? String ?? "") — \(x["title"] as? String ?? p["title"] as? String ?? "") (\(day(p["publishedAt"] ?? x["publishedAt"]))): \(String((p["summary"] as? String ?? "").replacingOccurrences(of: "\n", with: " ").prefix(220)))"
                }.joined(separator: "\n")
            }
            let sort = str(a, "sort") == "likes" ? "likes" : str(a, "sort") == "trending" ? "trendingScore" : "downloads"
            let items = list(try await getJSON("\(HF)/api/\(type)?search=\(q(query))&limit=\(limit)&sort=\(sort)&direction=-1", what: "Hugging Face", headers: h))
            return items.isEmpty ? "No \(type) matched." : items.map { x in
                "\(x["id"] as? String ?? x["modelId"] as? String ?? "") — \([x["pipeline_tag"], x["library_name"]].compactMap { $0 as? String }.joined(separator: ", ")) · ↓\(short(x["downloads"])) ♥\(short(x["likes"]))"
            }.joined(separator: "\n")
        }
        var id = str(a, "id")
        for p in ["https://huggingface.co/datasets/", "https://huggingface.co/spaces/", "https://huggingface.co/"] where id.hasPrefix(p) { id = String(id.dropFirst(p.count)); break }
        if id.isEmpty { throw IntegrationError(message: "Provide the model, dataset or Space id.") }
        let kind = ["dataset", "space"].contains(str(a, "type")) ? str(a, "type") : "model"
        let info: [String: Any]
        do { info = dict(try await getJSON("\(HF)/api/\(kind)s/\(id)", what: "Hugging Face", headers: h)) }
        catch let e as IntegrationError where e.message == "Not found." { throw IntegrationError(message: "No Hugging Face \(kind) \"\(id)\". Try huggingface_search.") }
        let web = "\(HF)/\(kind == "model" ? "" : kind + "s/")\(id)"
        let readme = (try? await fetch("\(web)/raw/main/README.md", what: "Hugging Face", headers: h)).flatMap { $0.1.statusCode == 200 ? String(data: $0.0, encoding: .utf8) : nil } ?? ""
        let files = list(info["siblings"]).prefix(30).compactMap { $0["rfilename"] as? String }.joined(separator: ", ")
        let head = [
            "\(kind.capitalized): \(info["id"] as? String ?? id)",
            (info["pipeline_tag"] as? String).map { "Task: \($0)" } ?? "", (info["library_name"] as? String).map { "Library: \($0)" } ?? "",
            "Downloads: \(short(info["downloads"])) · Likes: \(short(info["likes"])) · Updated: \(day(info["lastModified"]))",
            ((dict(info["cardData"])["license"] ?? info["license"]) as? String).map { "License: \($0)" } ?? "",
            files.isEmpty ? "" : "Files: \(files)",
        ].filter { !$0.isEmpty }.joined(separator: "\n")
        let body = readme.replacingOccurrences(of: "^---[\\s\\S]*?---\\s*", with: "", options: .regularExpression)
        return "\(head)\n\n\(readme.isEmpty ? "(no README)" : clip(body, 10_000))"
    }

    static func pypi(_ a: [String: Any]) async throws -> String {
        let name = str(a, "name"); if name.isEmpty { throw IntegrationError(message: "Provide the package name.") }
        let v = str(a, "version")
        let j: [String: Any]
        do { j = dict(try await getJSON("https://pypi.org/pypi/\(q(name))\(v.isEmpty ? "" : "/" + q(v))/json", what: "PyPI")) }
        catch let e as IntegrationError where e.message == "Not found." { throw IntegrationError(message: "No PyPI package named \"\(name)\".") }
        let i = dict(j["info"])
        let rel = dict(j["releases"]).compactMap { (ver, files) -> (String, String)? in
            guard let f = (files as? [[String: Any]])?.first else { return nil }
            return (ver, f["upload_time"] as? String ?? "")
        }.sorted { $0.1 > $1.1 }.prefix(12)
        let deps = (i["requires_dist"] as? [String]) ?? []
        let out = [
            "\(i["name"] as? String ?? name) \(i["version"] as? String ?? "") — \(i["summary"] as? String ?? "")",
            "Requires Python: \(i["requires_python"] as? String ?? "unspecified") · Author: \(i["author"] as? String ?? i["author_email"] as? String ?? "?")",
            dict(i["project_urls"]).isEmpty ? "" : "Links: " + dict(i["project_urls"]).map { "\($0.key): \($0.value)" }.joined(separator: " · "),
            rel.isEmpty ? "" : "Recent releases: " + rel.map { "\($0.0) (\(day($0.1)))" }.joined(separator: ", "),
            deps.isEmpty ? "Dependencies: none declared" : "Dependencies: " + deps.prefix(25).joined(separator: "; "),
            (i["description"] as? String).map { "\nDescription:\n\(clip($0, 8000))" } ?? "",
        ].filter { !$0.isEmpty }.joined(separator: "\n")
        return out
    }

    static func npm(_ tool: String, _ a: [String: Any]) async throws -> String {
        if tool == "npm_search" {
            let query = str(a, "query"); if query.isEmpty { throw IntegrationError(message: "Provide a search query.") }
            let limit = min(20, max(1, int(a, "limit") == 0 ? 8 : int(a, "limit")))
            let j = dict(try await getJSON("https://registry.npmjs.org/-/v1/search?text=\(q(query))&size=\(limit)", what: "npm"))
            let items = list(j["objects"])
            return items.isEmpty ? "No packages matched." : items.map { o in
                let p = dict(o["package"])
                return "\(p["name"] as? String ?? "")@\(p["version"] as? String ?? "") — \(p["description"] as? String ?? "") (updated \(day(p["date"])))"
            }.joined(separator: "\n")
        }
        let name = str(a, "name"); if name.isEmpty { throw IntegrationError(message: "Provide the package name.") }
        let ver = str(a, "version").isEmpty ? "latest" : str(a, "version")
        let path = name.hasPrefix("@") ? "@" + q(String(name.dropFirst())) : q(name)
        let doc: [String: Any]
        do { doc = dict(try await getJSON("https://registry.npmjs.org/\(path)/\(q(ver))", what: "npm")) }
        catch let e as IntegrationError where e.message == "Not found." { throw IntegrationError(message: "No npm package \"\(name)\".") }
        let tags = dict(try? await getJSON("https://registry.npmjs.org/-/package/\(path)/dist-tags", what: "npm"))
        let dl = dict(try? await getJSON("https://api.npmjs.org/downloads/point/last-week/\(name)", what: "npm"))
        let version = doc["version"] as? String ?? ver
        let readme = (try? await fetch("https://cdn.jsdelivr.net/npm/\(name)@\(version)/README.md", what: "npm")).flatMap { $0.1.statusCode == 200 ? String(data: $0.0, encoding: .utf8) : nil } ?? ""
        let deps = dict(doc["dependencies"]).map { "\($0.key)@\($0.value)" }.sorted()
        let lic = doc["license"] as? String ?? dict(doc["license"])["type"] as? String ?? "?"
        let out = [
            "\(doc["name"] as? String ?? name)@\(version) — \(doc["description"] as? String ?? "")",
            "License: \(lic)\(dl["downloads"] != nil ? " · Weekly downloads: \(short(dl["downloads"]))" : "")",
            (doc["homepage"] as? String).map { "Homepage: \($0)" } ?? "",
            tags.isEmpty ? "" : "Dist-tags: " + tags.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", "),
            deps.isEmpty ? "Dependencies: none" : "Dependencies (\(deps.count)): " + deps.prefix(25).joined(separator: ", "),
            readme.isEmpty ? "" : "\nREADME:\n\(clip(readme, 8000))",
        ].filter { !$0.isEmpty }.joined(separator: "\n")
        return out
    }
}

// MARK: - GitHub

enum GH {
    struct Repo { var owner: String; var repo: String; var ref: String?; var path: String?; var number: Int? }

    static func parse(_ input: String) -> Repo? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        func m(_ p: String) -> [String]? {
            guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let x = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (0..<x.numberOfRanges).map { Range(x.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
        if let g = m(#"^git@github\.com:([\w.-]+)/([\w.-]+?)(?:\.git)?$"#) { return Repo(owner: g[1], repo: g[2]) }
        if let g = m(#"^(?:https?://)?(?:www\.)?github\.com/([\w.-]+)/([\w.-]+?)(?:\.git)?(?:/(tree|blob|issues|pull|pulls|commit|commits)(?:/([^?#]*))?)?(?:[?#].*)?$"#) {
            var r = Repo(owner: g[1], repo: g[2])
            let rest = g[4]
            if (g[3] == "tree" || g[3] == "blob") && !rest.isEmpty {
                let parts = rest.split(separator: "/").map(String.init)
                r.ref = parts.first?.removingPercentEncoding
                if parts.count > 1 { r.path = parts.dropFirst().joined(separator: "/") }
            } else if (g[3] == "issues" || g[3] == "pull") && !rest.isEmpty { r.number = Int(rest.split(separator: "/").first ?? "") }
            else if g[3] == "commit" && !rest.isEmpty { r.ref = rest.split(separator: "/").first.map(String.init) }
            return r
        }
        if let g = m(#"^([\w.-]+)/([\w.-]+?)(?:\.git)?$"#) { return Repo(owner: g[1], repo: g[2]) }
        return nil
    }

    private static func call(_ path: String, token: String, what: String, raw: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var h = ["Accept": raw ? "application/vnd.github.raw+json" : "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"]
        if !token.isEmpty { h["Authorization"] = "Bearer \(token)" }
        let (d, r) = try await fetch("https://api.github.com" + path, what: "GitHub", headers: h)
        if (200..<300).contains(r.statusCode) { return (d, r) }
        switch r.statusCode {
        case 404: throw IntegrationError(message: "Not found\(token.isEmpty ? ". If it is a private repository, add a GitHub token in Settings → Integrations" : " (or the token cannot see it)").")
        case 401: throw IntegrationError(message: "The GitHub token was rejected. Check it in Settings → Integrations.")
        case 403, 429:
            if r.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || r.statusCode == 429 { throw IntegrationError(message: "GitHub's rate limit was reached.\(token.isEmpty ? " Adding a GitHub token in Settings → Integrations raises the limit from 60 to 5,000 requests per hour." : "")") }
            throw IntegrationError(message: "GitHub refused access\(token.isEmpty ? "; it may be private. Add a GitHub token in Settings → Integrations" : " (the token may lack permission)").")
        default: throw IntegrationError(message: "GitHub returned \(r.statusCode) for \(what).")
        }
    }
    private static func gj(_ path: String, _ token: String, _ what: String) async throws -> Any { json(try await call(path, token: token, what: what).0) ?? [:] }
    private static func enc(_ p: String) -> String { p.split(separator: "/").map { q(String($0)) }.joined(separator: "/") }
    private static func listing(_ items: [[String: Any]]) -> String {
        items.sorted { a, b in
            let ta = a["type"] as? String ?? "", tb = b["type"] as? String ?? ""
            return ta == tb ? (a["name"] as? String ?? "") < (b["name"] as? String ?? "") : ta == "dir"
        }.map { e in
            let dir = e["type"] as? String == "dir"
            return "\(dir ? "dir " : "file") \(e["path"] as? String ?? "")\(dir ? "/" : " (\(kb(e["size"] as? Int ?? 0)))")"
        }.joined(separator: "\n")
    }

    static func run(_ tool: String, _ a: [String: Any], token: String) async throws -> String {
        guard let r = parse(str(a, "repo")) ?? (tool == "github_search" ? Repo(owner: "", repo: "") : nil) else { throw IntegrationError(message: "Provide the repository as \"owner/repo\" or a github.com URL.") }
        let base = "/repos/\(r.owner)/\(r.repo)"
        switch tool {
        case "github_repo":
            let qs = r.ref.map { "?ref=\(q($0))" } ?? ""
            let what = "The repository \(r.owner)/\(r.repo)"
            let info = dict(try await gj(base, token, what))
            let root = list(try? await gj("\(base)/contents\(qs)", token, what))
            let readme = (try? await call("\(base)/readme\(qs)", token: token, what: "The README", raw: true)).flatMap { String(data: $0.0, encoding: .utf8) } ?? ""
            let langs = dict(try? await gj("\(base)/languages", token, what)).compactMapValues { ($0 as? NSNumber)?.doubleValue }
            let total = max(langs.values.reduce(0, +), 1)
            let langLine = langs.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key) \(Int($0.value / total * 100))%" }.joined(separator: ", ")
            return [
                "Repository: \(info["full_name"] as? String ?? "")\(info["fork"] as? Bool == true ? " (fork)" : "")\(info["archived"] as? Bool == true ? " (archived)" : "")\(info["private"] as? Bool == true ? " (private)" : "")",
                (info["description"] as? String).map { "Description: \($0)" } ?? "",
                "Stars: \(info["stargazers_count"] ?? 0) · Forks: \(info["forks_count"] ?? 0) · Open issues/PRs: \(info["open_issues_count"] ?? 0)",
                "Default branch: \(info["default_branch"] as? String ?? "") · License: \(dict(info["license"])["spdx_id"] as? String ?? "none")",
                "Created: \(day(info["created_at"])) · Last push: \(day(info["pushed_at"]))",
                langLine.isEmpty ? "" : "Languages: \(langLine)",
                (info["topics"] as? [String]).flatMap { $0.isEmpty ? nil : "Topics: " + $0.joined(separator: ", ") } ?? "",
                root.isEmpty ? "" : "\nTop-level files:\n\(listing(root))",
                readme.isEmpty ? "\n(No README found.)" : "\nREADME:\n\(clip(readme, 9000))",
            ].filter { !$0.isEmpty }.joined(separator: "\n")
        case "github_files":
            let ref = str(a, "ref").isEmpty ? (r.ref ?? "") : str(a, "ref")
            let path = (str(a, "path").isEmpty ? (r.path ?? "") : str(a, "path")).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let what = "\(r.owner)/\(r.repo)\(path.isEmpty ? "" : "/" + path)"
            if a["recursive"] as? Bool == true {
                let j = dict(try await gj("\(base)/git/trees/\(q(ref.isEmpty ? "HEAD" : ref))?recursive=1", token, what))
                let files = list(j["tree"]).filter { $0["type"] as? String == "blob" && (path.isEmpty || ($0["path"] as? String ?? "") == path || ($0["path"] as? String ?? "").hasPrefix(path + "/")) }
                let shown = files.prefix(600).map { "\($0["path"] as? String ?? "") (\(kb($0["size"] as? Int ?? 0)))" }
                return "\(files.count) files under \(what):\n" + shown.joined(separator: "\n") + (files.count > 600 ? "\n…and \(files.count - 600) more" : "")
            }
            let any = try await gj("\(base)/contents\(path.isEmpty ? "" : "/" + enc(path))\(ref.isEmpty ? "" : "?ref=" + q(ref))", token, what)
            guard let items = any as? [[String: Any]] else { return "\(what) is a file, not a directory. Use the file reader." }
            return "Contents of \(what)\(ref.isEmpty ? "" : " at " + ref):\n\(listing(items))"
        case "github_read_file":
            let path = (str(a, "path").isEmpty ? (r.path ?? "") : str(a, "path")).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if path.isEmpty { throw IntegrationError(message: "Provide the file path.") }
            let ref = str(a, "ref").isEmpty ? (r.ref ?? "") : str(a, "ref")
            let (d, resp) = try await call("\(base)/contents/\(enc(path))\(ref.isEmpty ? "" : "?ref=" + q(ref))", token: token, what: "\(path) in \(r.owner)/\(r.repo)", raw: true)
            if (resp.value(forHTTPHeaderField: "content-type") ?? "").contains("application/json") && !(resp.value(forHTTPHeaderField: "content-type") ?? "").contains("raw"), let items = json(d) as? [[String: Any]] { return "\(path) is a directory:\n\(listing(items))" }
            if d.prefix(4000).contains(0) { return "\(path) is a binary file (\(kb(d.count))); it cannot be shown as text." }
            let text = String(decoding: d, as: UTF8.self)
            let start = int(a, "startLine"), end = int(a, "endLine")
            if start > 0 || end > 0 {
                let lines = text.components(separatedBy: "\n")
                let s = max(1, start == 0 ? 1 : start), e = min(lines.count, end == 0 ? s + 400 : end)
                return "\(path) lines \(s)-\(e) of \(lines.count):\n" + clip(lines[(s - 1)..<max(s - 1, e)].enumerated().map { "\(s + $0.offset): \($0.element)" }.joined(separator: "\n"), 30_000)
            }
            return "\(path) (\(kb(d.count))):\n\(clip(text, 30_000))"
        case "github_commits":
            let ref = str(a, "ref").isEmpty ? r.ref : str(a, "ref")
            var sha = str(a, "sha")
            if sha.isEmpty, let rf = r.ref, rf.range(of: "^[0-9a-f]{7,40}$", options: [.regularExpression, .caseInsensitive]) != nil { sha = rf }
            if !sha.isEmpty {
                let c = dict(try await gj("\(base)/commits/\(q(sha))", token, "Commit \(sha.prefix(7)) in \(r.owner)/\(r.repo)"))
                let cm = dict(c["commit"]), st = dict(c["stats"])
                let files = list(c["files"]).prefix(25).map { f in "--- \(f["filename"] as? String ?? "") (\(f["status"] as? String ?? ""), +\(f["additions"] ?? 0) −\(f["deletions"] ?? 0))\n\(clip(f["patch"] as? String ?? "(no text diff)", 2500))" }
                return clip("Commit \((c["sha"] as? String ?? "").prefix(10)) by \(dict(cm["author"])["name"] as? String ?? "?") on \(day(dict(cm["author"])["date"]))\n\(cm["message"] as? String ?? "")\n\nStats: +\(st["additions"] ?? 0) −\(st["deletions"] ?? 0)\n\n" + files.joined(separator: "\n\n"), 30_000)
            }
            var qs = ["per_page=\(min(50, max(1, int(a, "limit") == 0 ? 20 : int(a, "limit"))))"]
            if let ref { qs.append("sha=\(q(ref))") }
            let path = str(a, "path").isEmpty ? (r.path ?? "") : str(a, "path")
            if !path.isEmpty { qs.append("path=\(q(path))") }
            if !str(a, "author").isEmpty { qs.append("author=\(q(str(a, "author")))") }
            if !str(a, "since").isEmpty { qs.append("since=\(q(str(a, "since")))T00:00:00Z") }
            let items = list(try await gj("\(base)/commits?" + qs.joined(separator: "&"), token, "The commit history of \(r.owner)/\(r.repo)"))
            if items.isEmpty { return "No commits matched." }
            return "Latest \(items.count) commits:\n" + items.map { c in
                let cm = dict(c["commit"])
                return "\((c["sha"] as? String ?? "").prefix(7)) \(day(dict(cm["author"])["date"])) \(dict(cm["author"])["name"] as? String ?? "?") — \((cm["message"] as? String ?? "").components(separatedBy: "\n").first ?? "")"
            }.joined(separator: "\n")
        case "github_issues":
            let n = int(a, "number") != 0 ? int(a, "number") : (r.number ?? 0)
            if n > 0 {
                let what = "#\(n) in \(r.owner)/\(r.repo)"
                let issue = dict(try await gj("\(base)/issues/\(n)", token, what))
                let comments = list(try? await gj("\(base)/issues/\(n)/comments?per_page=20", token, what))
                var extra = ""
                if issue["pull_request"] != nil {
                    let pr = dict(try? await gj("\(base)/pulls/\(n)", token, what))
                    let files = list(try? await gj("\(base)/pulls/\(n)/files?per_page=30", token, what))
                    extra = "\nPull request: \(dict(pr["head"])["label"] as? String ?? "") → \(dict(pr["base"])["label"] as? String ?? "") · \(pr["merged"] as? Bool == true ? "merged" : pr["state"] as? String ?? "") · +\(pr["additions"] ?? 0) −\(pr["deletions"] ?? 0) in \(pr["changed_files"] ?? 0) files\n" + files.map { "  \($0["status"] as? String ?? "") \($0["filename"] as? String ?? "") (+\($0["additions"] ?? 0) −\($0["deletions"] ?? 0))" }.joined(separator: "\n")
                }
                let cm = comments.map { "— \(dict($0["user"])["login"] as? String ?? "?") (\(day($0["created_at"]))):\n\(clip($0["body"] as? String ?? "", 1500))" }.joined(separator: "\n\n")
                return clip("\(issue["pull_request"] != nil ? "PR" : "Issue") #\(n): \(issue["title"] as? String ?? "")\nState: \(issue["state"] as? String ?? "") · by \(dict(issue["user"])["login"] as? String ?? "?") · \(day(issue["created_at"]))\(extra)\n\n\(clip(issue["body"] as? String ?? "(no description)", 6000))\(cm.isEmpty ? "" : "\n\nComments:\n" + cm)", 30_000)
            }
            let limit = min(30, max(1, int(a, "limit") == 0 ? 15 : int(a, "limit")))
            let state = ["open", "closed", "all"].contains(str(a, "state")) ? str(a, "state") : "open"
            let kind = ["issue", "pr", "any"].contains(str(a, "kind")) ? str(a, "kind") : "any"
            var items: [[String: Any]]
            if !str(a, "query").isEmpty {
                var parts = ["repo:\(r.owner)/\(r.repo)", str(a, "query")]
                if state != "all" { parts.append("state:\(state)") }
                if kind == "issue" { parts.append("is:issue") } else if kind == "pr" { parts.append("is:pr") }
                items = list(dict(try await gj("/search/issues?q=\(q(parts.joined(separator: " ")))&per_page=\(limit)", token, "Issues in \(r.owner)/\(r.repo)"))["items"])
            } else {
                var qs = "state=\(state)&per_page=\(min(100, limit * 2))"
                if !str(a, "labels").isEmpty { qs += "&labels=\(q(str(a, "labels")))" }
                items = Array(list(try await gj("\(base)/issues?\(qs)", token, "Issues in \(r.owner)/\(r.repo)")).filter { kind == "any" ? true : kind == "pr" ? $0["pull_request"] != nil : $0["pull_request"] == nil }.prefix(limit))
            }
            if items.isEmpty { return "No matching issues or pull requests." }
            return items.map { "#\($0["number"] ?? 0) [\($0["pull_request"] != nil ? "PR" : "issue"), \($0["state"] as? String ?? "")] \($0["title"] as? String ?? "") — \(dict($0["user"])["login"] as? String ?? "?"), \(day($0["created_at"])), \($0["comments"] ?? 0) comments" }.joined(separator: "\n")
        default: // github_search
            let query = str(a, "query"); if query.isEmpty { throw IntegrationError(message: "Provide a search query.") }
            if str(a, "type") == "code" {
                if token.isEmpty { return "GitHub code search needs a personal access token. Ask the user to add one in Settings → Integrations, or browse the files directly instead." }
                let repo = parse(str(a, "repo"))
                let j = dict(try await gj("/search/code?q=\(q(query + (repo.map { " repo:\($0.owner)/\($0.repo)" } ?? "")))&per_page=15", token, "Code search"))
                let items = list(j["items"])
                return items.isEmpty ? "No code matched." : "\(j["total_count"] ?? 0) matches (top \(items.count)):\n" + items.map { "\(dict($0["repository"])["full_name"] as? String ?? ""): \($0["path"] as? String ?? "")" }.joined(separator: "\n")
            }
            let j = dict(try await gj("/search/repositories?q=\(q(query))&per_page=10&sort=stars", token, "Repository search"))
            let items = list(j["items"])
            return items.isEmpty ? "No repositories matched." : items.map { "\($0["full_name"] as? String ?? "") ★\(short($0["stargazers_count"])) \($0["language"] as? String ?? "") — \($0["description"] as? String ?? "")" }.joined(separator: "\n")
        }
    }
}

// MARK: - Settings screen

struct IntegrationsView: View {
    @Environment(Store.self) private var store
    @State private var gh = ""
    @State private var hf = ""
    var body: some View {
        @Bindable var store = store
        Form {
            Section("GitHub") {
                Toggle("Read GitHub repositories", isOn: $store.settings.githubEnabled)
                SecureField("Personal access token (optional)", text: $gh).textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: gh) { _, v in store.settings.githubToken = v }
                Text("Without a token GitHub allows 60 requests an hour and public repositories only. A token raises that to 5,000, unlocks private repos and code search.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Hugging Face") {
                Toggle("Browse models, datasets, Spaces and papers", isOn: $store.settings.hfEnabled)
                SecureField("Access token (optional)", text: $hf).textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: hf) { _, v in store.settings.hfToken = v }
            }
            Section("Knowledge") {
                Toggle("Wikipedia", isOn: $store.settings.wikipediaEnabled)
                Toggle("PyPI packages", isOn: $store.settings.pypiEnabled)
                Toggle("npm packages", isOn: $store.settings.npmEnabled)
            }
            GoogleSettingsSection()
            Section { Text("Notion is available on the website only.").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Integrations")
        .onAppear { gh = store.settings.githubToken; hf = store.settings.hfToken }
        .onChange(of: store.settings.githubEnabled) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.hfEnabled) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.wikipediaEnabled) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.pypiEnabled) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.npmEnabled) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.googleEnabled) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.googleClientId) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.googleCalendar) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.googleGmail) { _, _ in store.saveSettings() }
        .onChange(of: store.settings.googleDrive) { _, _ in store.saveSettings() }
    }
}
