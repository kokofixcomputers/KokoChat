import SwiftUI
import WebKit
import AVFoundation
import Speech
import PDFKit

struct HTMLView: UIViewRepresentable {
    let html: String
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.loadHTMLString(html, baseURL: URL(string: "https://koko.local/"))
        context.coordinator.last = html
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        if context.coordinator.last != html { context.coordinator.last = html; w.loadHTMLString(html, baseURL: URL(string: "https://koko.local/")) }
    }
    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var last = "" }
}

enum ArtifactHTML {
    static func mermaid(_ code: String) -> String {
        let esc = code.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head><body style="margin:0;padding:16px;font-family:-apple-system;background:transparent">
        <pre class="mermaid">\(esc)</pre>
        <script type="module">import mermaid from 'https://cdn.jsdelivr.net/npm/mermaid@11.4.0/dist/mermaid.esm.min.mjs';
        mermaid.initialize({startOnLoad:true, theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'default'});</script></body></html>
        """
    }
    static func svg(_ svg: String) -> String {
        "<html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><style>body{margin:0;display:flex;justify-content:center;padding:12px}svg{max-width:100%;height:auto}</style></head><body>\(svg)</body></html>"
    }
}

struct ArtifactSheet: View {
    @Environment(Store.self) private var store
    let artifact: Artifact
    @Environment(\.dismiss) private var dismiss
    @State private var source = false
    @State private var published: URL?
    @State private var publishing = false
    @State private var pubError: String?

    private func publish() {
        publishing = true
        Task {
            do { published = try await store.publishArtifact(artifact) }
            catch { pubError = (error as? SyncError)?.message ?? error.localizedDescription }
            publishing = false
        }
    }

    var canPreview: Bool { ["html", "svg", "diagram", "chart", "markdown", "image", "video", "app", "slides"].contains(artifact.kind) }

    var body: some View {
        NavigationStack {
            Group {
                if source || !canPreview {
                    ScrollView([.vertical, .horizontal]) {
                        Text(artifact.kind == "image" ? "(image)" : artifact.content).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding()
                    }
                } else {
                    switch artifact.kind {
                    case "html": HTMLView(html: artifact.content)
                    case "svg": HTMLView(html: ArtifactHTML.svg(artifact.content))
                    case "diagram": HTMLView(html: DiagramHTML.page(artifact.content))
                    case "chart": ChartArtifactView(content: artifact.content)
                    case "slides": SlidesArtifactView(artifact: artifact)
                    case "video": VideoArtifactView(artifact: artifact)
                    case "app": URLWebView(url: artifact.content)
                    case "markdown": ScrollView { MarkdownView(text: artifact.content).padding() }
                    case "image":
                        if let d = Data(base64Encoded: artifact.content), let img = UIImage(data: d) {
                            ScrollView { Image(uiImage: img).resizable().scaledToFit().padding() }
                        }
                    default: EmptyView()
                    }
                }
            }
            .navigationTitle(artifact.title)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(artifact.kind == "diagram" && !source)
            .alert("Published", isPresented: Binding(get: { published != nil }, set: { if !$0 { published = nil } })) {
                Button("Copy link") { UIPasteboard.general.string = published?.absoluteString }
                Button("Open") { if let u = published { UIApplication.shared.open(u) } }
                Button("Done", role: .cancel) {}
            } message: { Text(published?.absoluteString ?? "") }
            .alert("Could not publish", isPresented: Binding(get: { pubError != nil }, set: { if !$0 { pubError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(pubError ?? "") }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if canPreview && !["image", "video", "app"].contains(artifact.kind) {
                        Button { source.toggle() } label: { Image(systemName: source ? "eye" : "chevron.left.forwardslash.chevron.right") }
                    }
                    if ["html", "diagram", "chart"].contains(artifact.kind) {
                        Button { publish() } label: { if publishing { ProgressView() } else { Image(systemName: "globe") } }.disabled(publishing)
                    }
                    if artifact.kind == "image", let d = Data(base64Encoded: artifact.content), let img = UIImage(data: d) {
                        ShareLink(item: Image(uiImage: img), preview: SharePreview(artifact.title, image: Image(uiImage: img)))
                    } else if artifact.kind == "video" {
                        ShareLink(item: store.videoFile(artifact.content))
                    } else {
                        ShareLink(item: artifact.content)
                    }
                }
            }
        }
    }
}

// MARK: - Camera

struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coord { Coord(self) }
    final class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let i = info[.originalImage] as? UIImage { parent.onImage(i) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

// MARK: - Voice

@Observable @MainActor
final class Dictation {
    var listening = false
    var transcript = ""
    var denied = false
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle(onText: @escaping (String) -> Void) {
        if listening { stop(); return }
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioApplication.requestRecordPermission { ok in
                Task { @MainActor in
                    guard status == .authorized, ok else { self.denied = true; return }
                    self.start(onText)
                }
            }
        }
    }

    private func start(_ onText: @escaping (String) -> Void) {
        guard let rec = SFSpeechRecognizer(), rec.isAvailable else { denied = true; return }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.record, mode: .measurement, options: .duckOthers)
            try s.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            request = req
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buf, _ in req.append(buf) }
            engine.prepare()
            try engine.start()
            listening = true
            task = rec.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    if let r = result { onText(r.bestTranscription.formattedString) }
                    if error != nil || result?.isFinal == true { self?.stop() }
                }
            }
        } catch { stop() }
    }

    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil; task = nil
        listening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()
    var onChange: ((String?) -> Void)?
    private(set) var currentId: String?

    override init() { super.init(); synth.delegate = self }

    func toggle(id: String, text: String, rate: Double) {
        if currentId == id { synth.stopSpeaking(at: .immediate); currentId = nil; onChange?(nil); return }
        synth.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let clean = text.replacingOccurrences(of: "```[\\s\\S]*?```", with: " code block ", options: .regularExpression).replacingOccurrences(of: "[*_#`>]", with: "", options: .regularExpression)
        let u = AVSpeechUtterance(string: clean)
        u.rate = Float(rate)
        u.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier.replacingOccurrences(of: "_", with: "-")) ?? AVSpeechSynthesisVoice(language: "en-US")
        currentId = id
        onChange?(id)
        synth.speak(u)
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in self.currentId = nil; self.onChange?(nil) } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in } }
}

// MARK: - File text

enum FileText {
    static func extract(_ url: URL) -> (String, String)? {  // (text, mime)
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        if url.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: url) {
            var s = ""
            for i in 0..<min(doc.pageCount, 200) { s += (doc.page(at: i)?.string ?? "") + "\n\n" }
            return (String(s.prefix(400_000)), "application/pdf")
        }
        if let d = try? Data(contentsOf: url), d.count < 5_000_000, let s = String(data: d, encoding: .utf8) { return (s, "text/plain") }
        return nil
    }
}

struct URLWebView: UIViewRepresentable {
    let url: String
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration(); cfg.allowsInlineMediaPlayback = true
        let w = WKWebView(frame: .zero, configuration: cfg)
        if let u = URL(string: url) { w.load(URLRequest(url: u)) }
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {}
}
