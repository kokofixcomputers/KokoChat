import Foundation
import SwiftUI
import AVKit

enum VideoTool {
    static let spec = ToolSpec(
        name: "generate_video",
        description: "Generate a short video clip from a text description and show it to the user (they can play and share it). Use whenever the user asks you to create, animate or generate a video, clip, animation or moving scene. It takes one to several minutes. The `prompt` is sent to the video model verbatim, so write a rich, enhanced prompt yourself.",
        parameters: obj([
            "prompt": str("The FINAL enhanced video prompt, written by you: one vivid paragraph (under 150 words) with subject and action over time, camera framing and movement, setting, lighting, colour palette, style, mood, and any sound or ambience. Keep every detail the user gave."),
            "title": str("A short title for the video (2-5 words)."),
            "aspect": ["type": "string", "enum": ["landscape", "portrait"], "description": "landscape (16:9) or portrait (9:16)."],
            "seconds": ["type": "number", "description": "Length in seconds, 3 to 15 (default 8)."],
        ], ["prompt"]))
}

extension Store {
    var videoProvider: Provider? {
        guard settings.videoEnabled else { return nil }
        return provider(settings.videoProviderId) ?? providers.first { settings.videoModel.hasPrefix("gemini-") ? $0.preset == "gemini" : $0.preset == "openai" || $0.preset == "1minrelay" } ?? providers.first
    }

    func videoFile(_ name: String) -> URL { Persistence.attachmentsDir.appendingPathComponent(name) }

    private func setProgress(_ ctx: RunCtx, _ callId: String, _ text: String) {
        mutate(ctx.chatId, ctx.msgId) { m in if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].result = text } }
    }

    func generateVideo(_ args: [String: Any], ctx: RunCtx, callId: String) async throws -> String {
        guard let p = videoProvider else { return "Error: no video provider is set up. Ask the user to set one in Settings → Tools → Video generation." }
        let prompt = String(describing: args["prompt"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty { return "Error: empty prompt" }
        let model = settings.videoModel
        let aspect = settings.videoAspect != "auto" ? settings.videoAspect : (args["aspect"] as? String) == "portrait" ? "portrait" : "landscape"
        let seconds = min(15, max(3, Int((args["seconds"] as? Double) ?? Double(settings.videoSeconds))))
        setProgress(ctx, callId, "Starting…")
        let data: Data
        if model.hasPrefix("gemini-") || p.preset == "gemini" { data = try await geminiVideo(p, model, prompt, aspect, seconds) }
        else { data = try await openaiVideo(p, model, prompt, aspect, seconds) { self.setProgress(ctx, callId, $0) } }
        let id = uid()
        let fname = "video-\(id).mp4"
        try data.write(to: videoFile(fname))
        let a = Artifact(id: id, title: (args["title"] as? String) ?? String(prompt.prefix(40)), kind: "video", content: fname)
        mutate(ctx.chatId, ctx.msgId) { m in
            m.artifacts.append(a)
            if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].artifactId = a.id }
        }
        return "The video was generated and is shown to the user."
    }

    private func videoError(_ d: Data, _ code: Int) -> ApiError {
        var msg = "HTTP \(code)"
        if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { msg = ((j["error"] as? [String: Any])?["message"] as? String) ?? (j["message"] as? String) ?? msg }
        return ApiError(message: msg)
    }

    private func openaiVideo(_ p: Provider, _ model: String, _ prompt: String, _ aspect: String, _ seconds: Int, progress: @escaping (String) -> Void) async throws -> Data {
        let base = baseURL(p)
        let secs = seconds <= 6 ? "4" : seconds <= 10 ? "8" : "12"
        var req = try jsonRequest(base + "/videos", p, key: p.apiKey, body: ["model": model, "prompt": prompt, "seconds": secs, "size": aspect == "portrait" ? "720x1280" : "1280x720"])
        req.timeoutInterval = 120
        var (d, r) = try await URLSession.shared.data(for: req)
        var code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw videoError(d, code) }
        var job = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        guard let jid = job["id"] as? String else { throw ApiError(message: "The video API did not return a job.") }
        for _ in 0..<180 {
            let st = job["status"] as? String ?? "queued"
            if st == "completed" { break }
            if st == "failed" { throw ApiError(message: ((job["error"] as? [String: Any])?["message"] as? String) ?? "Video generation failed.") }
            progress("\(st.capitalized) \((job["progress"] as? Int).map { "\($0)%" } ?? "")")
            try await Task.sleep(nanoseconds: (st == "queued" ? 3 : 5) * 1_000_000_000)
            var g = URLRequest(url: URL(string: base + "/videos/\(jid)")!)
            headers(p, key: p.apiKey).forEach { g.setValue($1, forHTTPHeaderField: $0) }
            (d, r) = try await URLSession.shared.data(for: g)
            code = (r as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw videoError(d, code) }
            job = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        }
        guard job["status"] as? String == "completed" else { throw ApiError(message: "Video generation timed out.") }
        progress("Downloading…")
        var c = URLRequest(url: URL(string: base + "/videos/\(jid)/content")!)
        c.timeoutInterval = 300
        headers(p, key: p.apiKey).forEach { c.setValue($1, forHTTPHeaderField: $0) }
        (d, r) = try await URLSession.shared.data(for: c)
        code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw videoError(d, code) }
        return d
    }

    /// Gemini answers synchronously with the clip as base64.
    private func geminiVideo(_ p: Provider, _ model: String, _ prompt: String, _ aspect: String, _ seconds: Int) async throws -> Data {
        var root = baseURL(p)
        if root.hasSuffix("/openai") { root.removeLast(7) }
        guard let u = URL(string: root + "/interactions?key=" + (p.apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) else { throw ApiError(message: "Bad provider address.") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"; req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "input": prompt, "response_format": ["type": "video", "aspect_ratio": aspect == "portrait" ? "9:16" : "16:9", "resolution": settings.videoResolution, "duration": "\(seconds)s"]])
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw videoError(d, code) }
        let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        for step in (j["steps"] as? [[String: Any]]) ?? [] where step["type"] as? String == "model_output" {
            for part in (step["content"] as? [[String: Any]]) ?? [] where part["type"] as? String == "video" {
                if let b = part["data"] as? String, let v = Data(base64Encoded: b) { return v }
            }
        }
        throw ApiError(message: "The model returned no video. It may have declined the request; try rephrasing.")
    }
}

struct VideoArtifactView: View {
    @Environment(Store.self) private var store
    let artifact: Artifact
    var body: some View {
        let url = store.videoFile(artifact.content)
        if FileManager.default.fileExists(atPath: url.path) { VideoPlayer(player: AVPlayer(url: url)).ignoresSafeArea(edges: .bottom) }
        else { ContentUnavailableView("Video not on this device", systemImage: "film") }
    }
}
