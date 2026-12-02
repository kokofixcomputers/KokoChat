import Foundation
import AuthenticationServices
import UIKit

/// "Sign in with 1minRelay" (OAuth), the same flow as the website: the relay's consent page opens in a system sign-in sheet, the one-time
/// code that comes back is swapped for the relay key by the Koko sync server (it holds the app secret), and the key is saved on the provider.
@MainActor
final class OneMinAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = OneMinAuth()
    static let redirectHost = "kokochat.pages.dev"
    static let redirectPath = "/oauth/1min"
    static let redirect = "https://\(redirectHost)\(redirectPath)"
    static let syncBase = "https://kokochat-sync.kokodev.workers.dev"
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }

    private func api(_ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: Self.syncBase + path)!)
        req.timeoutInterval = 20
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (d, r) = try await URLSession.shared.data(for: req)
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        if let h = r as? HTTPURLResponse, h.statusCode >= 400 { throw PluginError(j["error"] as? String ?? "The sign-in server answered \(h.statusCode).") }
        return j
    }

    func signIn() async throws -> String {
        guard #available(iOS 17.4, *) else { throw PluginError("Sign in with 1minRelay needs iOS 17.4 or newer. Enter your key by hand instead.") }
        let cfg = try await api("/v1/oauth/1min/config")
        guard let cid = cfg["client_id"] as? String, let auth = cfg["authorize_url"] as? String else { throw PluginError("Sign in is not set up on the server yet.") }
        let state = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        var c = URLComponents(string: auth)!
        c.queryItems = [.init(name: "response_type", value: "code"), .init(name: "client_id", value: cid), .init(name: "redirect_uri", value: Self.redirect), .init(name: "scope", value: "relay_key"), .init(name: "state", value: state)]
        let cb = try await run(c.url!)
        let q = URLComponents(url: cb, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ n: String) -> String? { q.first { $0.name == n }?.value }
        if let e = v("error") { throw PluginError(e == "access_denied" ? "You did not allow access." : "Sign-in failed: \(e)") }
        guard let code = v("code") else { throw PluginError("Sign-in did not return a code.") }
        guard v("state") == state else { throw PluginError("The sign-in answer did not match this request. Please try again.") }
        let out = try await api("/v1/oauth/1min/exchange", body: ["code": code, "redirect_uri": Self.redirect])
        guard let key = out["relay_key"] as? String, !key.isEmpty else { throw PluginError("No relay key was shared. Sign in again and choose a key when asked.") }
        return key
    }

    @available(iOS 17.4, *)
    private func run(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: url, callback: .https(host: Self.redirectHost, path: Self.redirectPath)) { cb, err in
                if let cb { cont.resume(returning: cb) }
                else if let e = err as? ASWebAuthenticationSessionError, e.code == .canceledLogin { cont.resume(throwing: PluginError("The sign-in window was closed.")) }
                else { cont.resume(throwing: err ?? PluginError("Sign-in failed.")) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            if !s.start() { cont.resume(throwing: PluginError("The sign-in window could not open.")) }
        }
    }
}
