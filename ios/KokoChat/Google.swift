import SwiftUI
import AuthenticationServices
import CryptoKit

// Google Workspace (Calendar, Gmail, Drive + Docs/Sheets/Slides text), read-only.
// Same tool names/args as the web. Sign-in: OAuth with PKCE through ASWebAuthenticationSession using the user's own
// *iOS* OAuth client id (Google Cloud → Credentials → OAuth client → iOS, any bundle id cc.kokodev.kokochat). No secret.

@MainActor @Observable
final class GoogleAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleAuth()
    var email: String = UserDefaults.standard.string(forKey: "google.email") ?? ""
    var busy = false
    var error: String?
    private var access = ""
    private var expires = Date.distantPast
    private var session: ASWebAuthenticationSession?

    var connected: Bool { !Keychain.get("google.refresh").isEmpty }

    static let scopes = ["calendar": "https://www.googleapis.com/auth/calendar.readonly", "gmail": "https://www.googleapis.com/auth/gmail.readonly", "drive": "https://www.googleapis.com/auth/drive.readonly"]
    static func scope(_ s: Settings) -> String {
        (["openid", "email"] + [s.googleCalendar ? scopes["calendar"]! : nil, s.googleGmail ? scopes["gmail"]! : nil, s.googleDrive ? scopes["drive"]! : nil].compactMap { $0 }).joined(separator: " ")
    }
    private func scheme(_ id: String) -> String { id.split(separator: ".").reversed().joined(separator: ".") }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    func connect(_ s: Settings) async {
        let cid = s.googleClientId.trimmingCharacters(in: .whitespaces)
        guard !cid.isEmpty else { error = "Add your Google iOS OAuth client id first."; return }
        busy = true; error = nil; defer { busy = false }
        var raw = [UInt8](repeating: 0, count: 48); _ = SecRandomCopyBytes(kSecRandomDefault, raw.count, &raw)
        func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
        let verifier = b64(Data(raw)), challenge = b64(Data(SHA256.hash(data: Data(verifier.utf8))))
        let redirect = "\(scheme(cid)):/oauth2redirect"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [.init(name: "client_id", value: cid), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scope(s)), .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"), .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent")]
        let callback: URL? = await withCheckedContinuation { cont in
            let ses = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: scheme(cid)) { url, err in
                if let e = err as? ASWebAuthenticationSessionError, e.code != .canceledLogin { Task { @MainActor in self.error = e.localizedDescription } }
                cont.resume(returning: url)
            }
            ses.presentationContextProvider = self
            session = ses
            if !ses.start() { cont.resume(returning: nil) }
        }
        guard let cb = callback, let code = URLComponents(url: cb, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else {
            if error == nil { error = "Sign-in was cancelled." }; return
        }
        do {
            let j = try await token(["client_id": cid, "code": code, "code_verifier": verifier, "redirect_uri": redirect, "grant_type": "authorization_code"])
            if let r = j["refresh_token"] as? String { Keychain.set(r, "google.refresh") }
            apply(j)
            if let u = try? await getJSON("https://www.googleapis.com/oauth2/v3/userinfo", auth: access) { email = u["email"] as? String ?? ""; UserDefaults.standard.set(email, forKey: "google.email") }
        } catch { self.error = (error as? IntegrationError)?.message ?? error.localizedDescription }
    }

    func disconnect() {
        let t = Keychain.get("google.refresh")
        Keychain.set("", "google.refresh"); access = ""; expires = .distantPast; email = ""; UserDefaults.standard.removeObject(forKey: "google.email")
        if !t.isEmpty, let u = URL(string: "https://oauth2.googleapis.com/revoke?token=\(t)") { var r = URLRequest(url: u); r.httpMethod = "POST"; URLSession.shared.dataTask(with: r).resume() }
    }

    private func apply(_ j: [String: Any]) {
        access = j["access_token"] as? String ?? ""
        expires = Date().addingTimeInterval((j["expires_in"] as? Double) ?? 3600)
    }
    private func token(_ form: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!); r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&").data(using: .utf8)
        let (d, _) = try await URLSession.shared.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        if let e = j["error"] as? String { throw IntegrationError(message: "Google sign-in failed: \(j["error_description"] as? String ?? e)") }
        return j
    }
    func bearer(_ s: Settings) async throws -> String {
        if !access.isEmpty, expires > Date().addingTimeInterval(60) { return access }
        let r = Keychain.get("google.refresh")
        guard !r.isEmpty else { throw IntegrationError(message: "Google is not connected. Connect it in Settings → Integrations.") }
        let j = try await token(["client_id": s.googleClientId.trimmingCharacters(in: .whitespaces), "refresh_token": r, "grant_type": "refresh_token"])
        apply(j); return access
    }
}

private func getJSON(_ url: String, auth: String) async throws -> [String: Any] {
    guard let (d, _) = Optional(try await gget(url, auth: auth)) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
}

private func gget(_ url: String, auth: String) async throws -> (Data, HTTPURLResponse) {
    var r = URLRequest(url: URL(string: url)!); r.timeoutInterval = 30
    r.setValue("Bearer \(auth)", forHTTPHeaderField: "Authorization")
    let (d, resp): (Data, URLResponse)
    do { (d, resp) = try await URLSession.shared.data(for: r) } catch { throw IntegrationError(message: "Could not reach Google.") }
    let h = resp as! HTTPURLResponse
    if (200..<300).contains(h.statusCode) { return (d, h) }
    let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    let msg = ((j?["error"] as? [String: Any])?["message"] as? String) ?? ""
    switch h.statusCode {
    case 401: throw IntegrationError(message: "Your Google session expired. Reconnect in Settings → Integrations.")
    case 403 where msg.range(of: "has not been used|is disabled|accessNotConfigured", options: .regularExpression) != nil: throw IntegrationError(message: "That Google API is not enabled for your OAuth project. Enable it in the Google Cloud console (\(msg.prefix(120))).")
    case 403: throw IntegrationError(message: "Google denied access\(msg.isEmpty ? "" : ": " + msg.prefix(160)). Reconnect and approve all permissions.")
    case 404: throw IntegrationError(message: "Not found.")
    case 429: throw IntegrationError(message: "Google is rate limiting requests. Try again shortly.")
    default: throw IntegrationError(message: msg.isEmpty ? "Google returned \(h.statusCode)." : "Google: \(msg.prefix(200))")
    }
}

enum GoogleTools {
    private static func P(_ t: String, _ d: String = "") -> [String: Any] { ["type": t, "description": d] }
    static func specs(_ s: Settings) -> [ToolSpec] {
        var out: [ToolSpec] = []
        if s.googleCalendar { out.append(ToolSpec(name: "google_calendar", description: "Read the user's Google Calendar: upcoming or past events in a date range, optionally filtered by text. Use it for questions about schedule, availability and meetings.", parameters: obj(["from": P("string", "Start (ISO date/time). Default: now."), "to": P("string", "End (ISO date/time). Default: 14 days after the start."), "query": P("string", "Free-text filter."), "calendar": P("string", "Calendar id (default \"primary\")."), "limit": P("number", "Default 25, max 100.")], []))) }
        if s.googleGmail {
            out.append(ToolSpec(name: "gmail_search", description: "Search the user's Gmail using Gmail search syntax (from:, subject:, after:2025/01/01, is:unread, has:attachment, label:…). Returns sender, subject, date and a snippet for each message.", parameters: obj(["query": P("string"), "limit": P("number", "Default 10, max 20.")], ["query"])))
            out.append(ToolSpec(name: "gmail_read", description: "Read one email in full (headers, text body, attachment names). Use an id from gmail_search.", parameters: obj(["id": P("string")], ["id"])))
        }
        if s.googleDrive {
            out.append(ToolSpec(name: "drive_search", description: "Search the user's Google Drive for files by name or content. Returns names, types, owners and ids.", parameters: obj(["query": P("string"), "type": ["type": "string", "enum": ["any", "doc", "sheet", "slides", "pdf", "folder"]], "limit": P("number", "Default 10, max 25.")], ["query"])))
            out.append(ToolSpec(name: "drive_read", description: "Read the text of a Google Drive file by id: Google Docs and Slides as text, Sheets as CSV, and plain text/markdown/CSV/JSON files. (PDFs and other binary files cannot be read.)", parameters: obj(["id": P("string")], ["id"])))
        }
        return out
    }
    static let prompt = "You can read the user's Google Workspace: Calendar (google_calendar), Gmail (gmail_search, gmail_read) and Drive (drive_search, drive_read). When they ask about their schedule, emails, documents or files, look at the real data instead of guessing. Search first, then read the specific item. Be careful with private information: quote only what is relevant. Access is read-only. If a call says Google is not connected or the session expired, tell them to reconnect in Settings → Integrations."
    static func enabled(_ s: Settings) -> Bool { s.googleEnabled && !s.googleClientId.trimmingCharacters(in: .whitespaces).isEmpty && !specs(s).isEmpty }
    static func owns(_ t: String) -> Bool { t == "google_calendar" || t.hasPrefix("gmail_") || t.hasPrefix("drive_") }

    static func describe(_ tool: String, _ a: [String: Any]) -> (String, String, String, String) {
        let q = (a["query"] as? String).map { "“\($0)”" } ?? ""
        switch tool {
        case "google_calendar": return ("Checking Google Calendar", "Checked Google Calendar", q, "calendar")
        case "gmail_search": return ("Searching Gmail for", "Searched Gmail for", q, "envelope")
        case "gmail_read": return ("Reading email", "Read email", "", "envelope")
        case "drive_search": return ("Searching Google Drive for", "Searched Google Drive for", q, "externaldrive")
        default: return ("Reading Google Drive file", "Read Google Drive file", "", "externaldrive")
        }
    }

    private static func clip(_ t: String, _ n: Int = 20_000) -> String { t.count > n ? String(t.prefix(n)) + "\n…[truncated, \(t.count) characters total]" : t }
    private static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
    private static func dec64(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    private static func hdr(_ m: [String: Any], _ n: String) -> String {
        ((m["payload"] as? [String: Any])?["headers"] as? [[String: Any]])?.first { ($0["name"] as? String)?.lowercased() == n.lowercased() }?["value"] as? String ?? ""
    }
    private static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); if let d = f.date(from: s) { return d }
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]; if let d = f.date(from: s) { return d }
        let g = DateFormatter(); g.locale = Locale(identifier: "en_US_POSIX"); g.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] { g.dateFormat = fmt; if let d = g.date(from: s) { return d } }
        return nil
    }

    @MainActor static func run(_ tool: String, _ a: [String: Any], store: Store) async throws -> String {
        let t = try await GoogleAuth.shared.bearer(store.settings)
        func J(_ u: String) async throws -> [String: Any] { (try? JSONSerialization.jsonObject(with: try await gget(u, auth: t).0)) as? [String: Any] ?? [:] }
        func S(_ k: String) -> String { (a[k] as? String ?? (a[k] as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func N(_ k: String, _ d: Int) -> Int { let v = (a[k] as? NSNumber)?.intValue ?? Int(S(k)) ?? 0; return v > 0 ? v : d }
        switch tool {
        case "google_calendar":
            let from = S("from").isEmpty ? Date() : iso(S("from"))
            guard let f = from, let to = S("to").isEmpty ? f.addingTimeInterval(14 * 86400) : iso(S("to")) else { throw IntegrationError(message: "Use ISO dates like 2025-03-01 or 2025-03-01T09:00:00.") }
            let iso8 = ISO8601DateFormatter()
            var u = "https://www.googleapis.com/calendar/v3/calendars/\(enc(S("calendar").isEmpty ? "primary" : S("calendar")))/events?timeMin=\(enc(iso8.string(from: f)))&timeMax=\(enc(iso8.string(from: to)))&singleEvents=true&orderBy=startTime&maxResults=\(min(100, N("limit", 25)))"
            if !S("query").isEmpty { u += "&q=\(enc(S("query")))" }
            let evs = (try await J(u)["items"] as? [[String: Any]]) ?? []
            let df = DateFormatter(); df.dateFormat = "EEE, MMM d, h:mm a"
            let head = "Now: \(df.string(from: Date())) (\(TimeZone.current.identifier)). Events \(S("from").isEmpty ? "from now" : S("from")) – \(S("to").isEmpty ? "+14 days" : S("to")):"
            if evs.isEmpty { return "\(head)\nNo events." }
            return head + "\n" + evs.map { e in
                let st = e["start"] as? [String: Any] ?? [:], en = e["end"] as? [String: Any] ?? [:]
                var when = "?"
                if let d = st["date"] as? String { when = "\(d) (all day)" } else if let s = (st["dateTime"] as? String).flatMap(iso), let ee = (en["dateTime"] as? String).flatMap(iso) { let tf = DateFormatter(); tf.dateFormat = "h:mm a"; when = "\(df.string(from: s)) – \(tf.string(from: ee))" }
                var line = "- \(when) — \(e["summary"] as? String ?? "(no title)")"
                if let l = e["location"] as? String { line += " @ \(l)" }
                if let at = e["attendees"] as? [[String: Any]], !at.isEmpty { line += " · \(at.count) attendees (\(at.prefix(5).map { ($0["displayName"] as? String) ?? ($0["email"] as? String) ?? "" }.joined(separator: ", ")))" }
                if let h = e["hangoutLink"] as? String { line += " · \(h)" }
                if let d = e["description"] as? String { line += "\n    " + String(d.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300)) }
                return line
            }.joined(separator: "\n")
        case "gmail_search":
            let list = (try await J("https://gmail.googleapis.com/gmail/v1/users/me/messages?q=\(enc(S("query")))&maxResults=\(min(20, N("limit", 10)))")["messages"] as? [[String: Any]]) ?? []
            if list.isEmpty { return "No emails matched." }
            var lines: [String] = []
            for m in list {
                guard let id = m["id"] as? String else { continue }
                let x = try await J("https://gmail.googleapis.com/gmail/v1/users/me/messages/\(id)?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=Date")
                lines.append("id \(id) | \(hdr(x, "Date").prefix(25)) | \(hdr(x, "From")) | \(hdr(x, "Subject").isEmpty ? "(no subject)" : hdr(x, "Subject")) — \(String((x["snippet"] as? String ?? "").prefix(140)))")
            }
            return lines.joined(separator: "\n")
        case "gmail_read":
            guard !S("id").isEmpty else { throw IntegrationError(message: "Provide the message id from gmail_search.") }
            let m = try await J("https://gmail.googleapis.com/gmail/v1/users/me/messages/\(enc(S("id")))?format=full")
            var plain = "", html = "", atts: [String] = []
            func walk(_ p: [String: Any]?) {
                guard let p else { return }
                let body = p["body"] as? [String: Any]
                if let f = p["filename"] as? String, !f.isEmpty { atts.append("\(f) (\(p["mimeType"] as? String ?? ""))") }
                else if let d = body?["data"] as? String { if p["mimeType"] as? String == "text/plain" { plain += dec64(d) } else if p["mimeType"] as? String == "text/html" { html += dec64(d) } }
                (p["parts"] as? [[String: Any]])?.forEach { walk($0) }
            }
            walk(m["payload"] as? [String: Any])
            let stripped = html.replacingOccurrences(of: "<(style|script)[\\s\\S]*?</\\1>", with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: "<br\\s*/?>|</(p|div|tr|li|h\\d)>", with: "\n", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            let text = (plain.isEmpty ? stripped : plain).trimmingCharacters(in: .whitespacesAndNewlines)
            return clip("From: \(hdr(m, "From"))\nTo: \(hdr(m, "To"))\nDate: \(hdr(m, "Date"))\nSubject: \(hdr(m, "Subject"))\(atts.isEmpty ? "" : "\nAttachments: " + atts.joined(separator: "; "))\n\n\(text.isEmpty ? "(no text body)" : text)")
        case "drive_search":
            let qs = S("query"); func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") }
            let mimes = ["doc": "application/vnd.google-apps.document", "sheet": "application/vnd.google-apps.spreadsheet", "slides": "application/vnd.google-apps.presentation", "pdf": "application/pdf", "folder": "application/vnd.google-apps.folder"]
            var cl = ["trashed=false"]
            if !qs.isEmpty { cl.append("(name contains '\(esc(qs))' or fullText contains '\(esc(qs))')") }
            if let m = mimes[S("type")] { cl.append("mimeType='\(m)'") }
            let files = (try await J("https://www.googleapis.com/drive/v3/files?q=\(enc(cl.joined(separator: " and ")))&pageSize=\(min(25, N("limit", 10)))&orderBy=\(enc("modifiedTime desc"))&fields=\(enc("files(id,name,mimeType,modifiedTime,owners(displayName),webViewLink,size)"))")["files"] as? [[String: Any]]) ?? []
            if files.isEmpty { return "No files matched." }
            return files.map { f in "\(f["name"] as? String ?? "") — \((f["mimeType"] as? String ?? "").replacingOccurrences(of: "application/vnd.google-apps.", with: "google ").replacingOccurrences(of: "application/", with: "")) — modified \(String((f["modifiedTime"] as? String ?? "").prefix(10))) — \(((f["owners"] as? [[String: Any]])?.first?["displayName"] as? String) ?? "?") — id \(f["id"] as? String ?? "")" }.joined(separator: "\n")
        case "drive_read":
            let id = S("id"); guard !id.isEmpty else { throw IntegrationError(message: "Provide the file id from drive_search.") }
            let f = try await J("https://www.googleapis.com/drive/v3/files/\(enc(id))?fields=id,name,mimeType,size,webViewLink")
            let m = f["mimeType"] as? String ?? "", name = f["name"] as? String ?? id
            let u: String
            if m == "application/vnd.google-apps.document" || m == "application/vnd.google-apps.presentation" { u = "https://www.googleapis.com/drive/v3/files/\(enc(id))/export?mimeType=text%2Fplain" }
            else if m == "application/vnd.google-apps.spreadsheet" { u = "https://www.googleapis.com/drive/v3/files/\(enc(id))/export?mimeType=text%2Fcsv" }
            else if m.range(of: "^text/|json|csv|markdown|xml|javascript|yaml", options: .regularExpression) != nil { u = "https://www.googleapis.com/drive/v3/files/\(enc(id))?alt=media" }
            else { throw IntegrationError(message: "\"\(name)\" is a \(m.replacingOccurrences(of: "application/", with: "")) file, which cannot be read as text.") }
            let text = String(data: try await gget(u, auth: t).0, encoding: .utf8) ?? ""
            return clip("\(name):\n\(text)", 30_000)
        default: throw IntegrationError(message: "Unknown Google action \(tool)")
        }
    }
}

struct GoogleSettingsSection: View {
    @Environment(Store.self) private var store
    private var auth: GoogleAuth { GoogleAuth.shared }
    var body: some View {
        @Bindable var store = store
        Section("Google Workspace") {
            Toggle("Calendar, Gmail and Drive (read-only)", isOn: $store.settings.googleEnabled)
            TextField("iOS OAuth client id (….apps.googleusercontent.com)", text: $store.settings.googleClientId).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote.monospaced())
            Toggle("Calendar", isOn: $store.settings.googleCalendar)
            Toggle("Gmail", isOn: $store.settings.googleGmail)
            Toggle("Drive, Docs, Sheets, Slides", isOn: $store.settings.googleDrive)
            if auth.connected {
                HStack { Text(auth.email.isEmpty ? "Connected" : auth.email).foregroundStyle(.secondary); Spacer(); Button("Disconnect", role: .destructive) { auth.disconnect() } }
            }
            Button(auth.connected ? "Reconnect (after changing permissions)" : "Connect Google") { Task { await auth.connect(store.settings) } }
                .disabled(auth.busy || store.settings.googleClientId.trimmingCharacters(in: .whitespaces).isEmpty)
            if let e = auth.error { Text(e).font(.footnote).foregroundStyle(.red) }
            Text("In the Google Cloud console create a project, enable the Calendar, Gmail and Drive APIs, then create an OAuth client of type iOS with bundle id cc.kokodev.kokochat and paste its client id. On a personal project add yourself as a test user; Google shows an \"unverified app\" warning, which is expected. The calendar/mail/drive toggles apply the next time you connect.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
