import SwiftUI
import WebKit

// Presentations. The layout engine and .pptx writer are the same TypeScript the web app uses, bundled into
// slides/slides.js and run in a hidden web view, so decks look identical on both and sync as plain JSON.

@MainActor
final class SlidesEngine: NSObject, WKNavigationDelegate {
    static let shared = SlidesEngine()
    private var web: WKWebView?
    private var loaded = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func ensure() async {
        if loaded { return }
        if web == nil {
            let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10), configuration: WKWebViewConfiguration())
            v.navigationDelegate = self
            web = v
            let js = (Bundle.main.url(forResource: "slides", withExtension: "js", subdirectory: "slides").flatMap { try? String(contentsOf: $0, encoding: .utf8) })
                ?? (Bundle.main.url(forResource: "slides", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }) ?? ""
            v.loadHTMLString("<!doctype html><html><body><script>\(js)</script></body></html>", baseURL: nil)
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.loaded = true; self.waiting.forEach { $0.resume() }; self.waiting = [] }
    }

    func call(_ fn: String, _ json: String) async throws -> String {
        await ensure()
        do {
            let r = try await web!.callAsyncJavaScript("return await KokoSlides[fn](json)", arguments: ["fn": fn, "json": json], in: nil, contentWorld: .page)
            return (r as? String) ?? ""
        } catch {
            let ns = error as NSError
            throw NSError(domain: "slides", code: 1, userInfo: [NSLocalizedDescriptionKey: (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? error.localizedDescription])
        }
    }

    func layout(_ json: String) async throws -> [SlideOps] {
        let s = try await call("layout", json)
        return try JSONDecoder().decode(LaidOut.self, from: Data(s.utf8)).slides
    }
    func advice(_ json: String) async -> [String] {
        guard let s = try? await call("advice", json), let a = try? JSONDecoder().decode([String].self, from: Data(s.utf8)) else { return [] }
        return a
    }
    func pptx(_ json: String, name: String) async throws -> URL {
        let b64 = try await call("pptx", json)
        guard let d = Data(base64Encoded: b64) else { throw NSError(domain: "slides", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not build the file."]) }
        let safe = name.replacingOccurrences(of: "[^A-Za-z0-9 _-]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "Presentation" : safe) + ".pptx")
        try d.write(to: url)
        return url
    }
}

struct LaidOut: Decodable { var slides: [SlideOps] }
struct SlideOps: Decodable { var bg: String; var ops: [SlideOp]; var notes: String? }
struct SlideOp: Decodable {
    var t: String
    var x, y, w, h: Double?
    var fill, color, text, font, align, valign, line, data, head, headText, zebra: String?
    var radius, alpha, lineW, size, spacing, width: Double?
    var bold, italic, dash: Bool?
    var x1, y1, x2, y2, cx, cy, r, a0, a1: Double?
    var columns: [String]?
    var rows: [[String]]?
}

extension Color {
    init(hexString s: String) {
        var v: UInt64 = 0
        Scanner(string: s.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// One slide drawn on a 960 x 540 point stage (13.333 x 7.5 in at 72 pt/in), scaled to fit.
struct SlideCanvas: View {
    let slide: SlideOps
    static let W: CGFloat = 960, H: CGFloat = 540
    private let k: CGFloat = 72

    func fontFor(_ f: String?, size: CGFloat, bold: Bool, italic: Bool) -> Font {
        var font: Font
        switch f {
        case "Georgia": font = .custom("Georgia", size: size)
        case "Arial": font = .custom("ArialMT", size: size)
        default: font = .system(size: size)
        }
        if bold { font = font.weight(.bold) }
        if italic { font = font.italic() }
        return font
    }

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width / Self.W
            ZStack(alignment: .topLeading) {
                Color(hexString: slide.bg)
                ForEach(Array(slide.ops.enumerated()), id: \.offset) { _, op in draw(op) }
            }
            .frame(width: Self.W, height: Self.H, alignment: .topLeading)
            .clipped()
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .aspectRatio(Self.W / Self.H, contentMode: .fit)
    }

    @ViewBuilder func draw(_ op: SlideOp) -> some View {
        switch op.t {
        case "rect":
            let r = (op.radius ?? 0) * k
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(Color(hexString: op.fill ?? "000000").opacity(op.alpha ?? 1))
                .overlay { if let l = op.line { RoundedRectangle(cornerRadius: r, style: .continuous).stroke(Color(hexString: l), lineWidth: op.lineW ?? 1) } }
                .frame(width: (op.w ?? 0) * k, height: (op.h ?? 0) * k)
                .offset(x: (op.x ?? 0) * k, y: (op.y ?? 0) * k)
        case "ellipse":
            Ellipse().fill(Color(hexString: op.fill ?? "000000").opacity(op.alpha ?? 1))
                .frame(width: (op.w ?? 0) * k, height: (op.h ?? 0) * k)
                .offset(x: (op.x ?? 0) * k, y: (op.y ?? 0) * k)
        case "line":
            Path { p in
                p.move(to: CGPoint(x: (op.x1 ?? 0) * k, y: (op.y1 ?? 0) * k))
                p.addLine(to: CGPoint(x: (op.x2 ?? 0) * k, y: (op.y2 ?? 0) * k))
            }.stroke(Color(hexString: op.color ?? "000000"), style: StrokeStyle(lineWidth: op.width ?? 1, lineCap: .round, dash: op.dash == true ? [4, 4] : []))
        case "text":
            let w = (op.w ?? 0) * k, h = (op.h ?? 0) * k
            Text(op.text ?? "")
                .font(fontFor(op.font, size: CGFloat(op.size ?? 14), bold: op.bold == true, italic: op.italic == true))
                .foregroundStyle(Color(hexString: op.color ?? "000000"))
                .lineSpacing(max(0, ((op.spacing ?? 1.2) - 1.2) * CGFloat(op.size ?? 14)))
                .multilineTextAlignment(op.align == "center" ? .center : op.align == "right" ? .trailing : .leading)
                .frame(width: w, height: h, alignment: textAlign(op))
                .offset(x: (op.x ?? 0) * k, y: (op.y ?? 0) * k)
                .allowsHitTesting(false)
                .accessibilityLabel(op.text ?? "")
        case "image":
            if let d = op.data, let comma = d.firstIndex(of: ","), let data = Data(base64Encoded: String(d[d.index(after: comma)...])), let img = UIImage(data: data) {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: (op.w ?? 0) * k, height: (op.h ?? 0) * k)
                    .clipShape(RoundedRectangle(cornerRadius: 0.24 * k, style: .continuous))
                    .offset(x: (op.x ?? 0) * k, y: (op.y ?? 0) * k)
            }
        case "wedge":
            WedgeShape(a0: op.a0 ?? 0, a1: op.a1 ?? 0).fill(Color(hexString: op.fill ?? "000000"))
                .frame(width: (op.r ?? 0) * 2 * k, height: (op.r ?? 0) * 2 * k)
                .offset(x: ((op.cx ?? 0) - (op.r ?? 0)) * k, y: ((op.cy ?? 0) - (op.r ?? 0)) * k)
        case "table":
            tableView(op)
        default: EmptyView()
        }
    }

    func textAlign(_ op: SlideOp) -> Alignment {
        let v: VerticalAlignment = op.valign == "middle" ? .center : op.valign == "bottom" ? .bottom : .top
        let h: HorizontalAlignment = op.align == "center" ? .center : op.align == "right" ? .trailing : .leading
        return Alignment(horizontal: h, vertical: v)
    }

    func tableView(_ op: SlideOp) -> some View {
        let cols = op.columns ?? [], rows = op.rows ?? []
        let rh = ((op.h ?? 1) * k) / CGFloat(rows.count + 1)
        let size = CGFloat(op.size ?? 12)
        let line = Color(hexString: op.line ?? "CCCCCC")
        func cell(_ s: String, bg: Color, fg: Color, bold: Bool) -> some View {
            Text(s).font(fontFor(op.font, size: size, bold: bold, italic: false)).foregroundStyle(fg).lineLimit(2).minimumScaleFactor(0.6)
                .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: rh, maxHeight: rh, alignment: .leading)
                .background(bg).overlay(Rectangle().stroke(line, lineWidth: 0.5))
        }
        return VStack(spacing: 0) {
            HStack(spacing: 0) { ForEach(Array(cols.enumerated()), id: \.offset) { _, c in cell(c, bg: Color(hexString: op.head ?? "000000"), fg: Color(hexString: op.headText ?? "FFFFFF"), bold: true) } }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                HStack(spacing: 0) { ForEach(Array(cols.indices), id: \.self) { j in cell(j < r.count ? r[j] : "", bg: i % 2 == 0 ? Color(hexString: op.zebra ?? "FFFFFF") : .clear, fg: Color(hexString: op.text ?? "000000"), bold: false) } }
            }
        }
        .frame(width: (op.w ?? 0) * k)
        .offset(x: (op.x ?? 0) * k, y: (op.y ?? 0) * k)
    }
}

struct WedgeShape: Shape {
    var a0: Double, a1: Double
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY), r = rect.width / 2
        if a1 - a0 >= 359.9 { p.addEllipse(in: rect); return p }
        p.move(to: c)
        p.addArc(center: c, radius: r, startAngle: .degrees(a0), endAngle: .degrees(a1), clockwise: false)
        p.closeSubpath()
        return p
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// The preview of a presentation artifact: swipe through slides, see speaker notes, export to .pptx.
struct SlidesArtifactView: View {
    let artifact: Artifact
    @State private var slides: [SlideOps] = []
    @State private var error: String?
    @State private var page = 0
    @State private var exporting = false
    @State private var file: URL?
    @State private var showNotes = false
    @State private var full = false

    var body: some View {
        VStack(spacing: 12) {
            if let error {
                ContentUnavailableView("Can't show this deck", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if slides.isEmpty {
                ProgressView().frame(maxHeight: .infinity)
            } else {
                TabView(selection: $page) {
                    ForEach(Array(slides.enumerated()), id: \.offset) { i, s in
                        SlideCanvas(slide: s).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 8, y: 3).padding(.horizontal, 14).tag(i)
                            .onTapGesture { full = true }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(maxHeight: 420)
                HStack {
                    Text("Slide \(page + 1) of \(slides.count)").font(.footnote).foregroundStyle(Theme.muted)
                    Spacer()
                    if slides.indices.contains(page), let n = slides[page].notes, !n.isEmpty {
                        Button { showNotes.toggle() } label: { Label("Notes", systemImage: "note.text") }.font(.footnote)
                    }
                }.padding(.horizontal, 16)
                if showNotes, slides.indices.contains(page), let n = slides[page].notes {
                    ScrollView { Text(n).font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                        .frame(maxHeight: 130).glass(14).padding(.horizontal, 14)
                }
                Spacer(minLength: 0)
                Button { Task { await export() } } label: {
                    HStack { if exporting { ProgressView().tint(.white) } else { Image(systemName: "square.and.arrow.down") }; Text(exporting ? "Building…" : "Export .pptx").fontWeight(.semibold) }
                        .frame(maxWidth: .infinity).padding(.vertical, 13).background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                }.disabled(exporting).padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .padding(.top, 12)
        .task(id: artifact.content) {
            do { slides = try await SlidesEngine.shared.layout(artifact.content); page = min(page, max(0, slides.count - 1)); error = nil }
            catch { self.error = error.localizedDescription }
        }
        .sheet(item: Binding(get: { file.map { IdentURL(url: $0) } }, set: { if $0 == nil { file = nil } })) { ShareSheet(items: [$0.url]) }
        .fullScreenCover(isPresented: $full) {
            ZStack {
                Color.black.ignoresSafeArea()
                TabView(selection: $page) {
                    ForEach(Array(slides.enumerated()), id: \.offset) { i, s in SlideCanvas(slide: s).tag(i) }
                }.tabViewStyle(.page(indexDisplayMode: .never))
                VStack { HStack { Spacer(); Button { full = false } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.8)) }.padding() }; Spacer() }
            }
        }
    }

    func export() async {
        exporting = true; defer { exporting = false }
        do { file = try await SlidesEngine.shared.pptx(artifact.content, name: artifact.title) }
        catch { self.error = error.localizedDescription }
    }
}

struct IdentURL: Identifiable { let url: URL; var id: String { url.path } }

enum SlidesTool {
    static let spec = ToolSpec(
        name: "create_presentation",
        description: "Create a designed slide presentation (PowerPoint .pptx) that the user can preview and export. Describe the deck as JSON; the app does the design (colours, shapes, cards, charts), so you only supply short, well-chosen content. Each slide has a \"layout\" and the fields that layout uses: title {title, subtitle, tag}; section {number, title, subtitle}; bullets {title, bullets[3-5 short lines], side?{stat,label}}; cards {title, cards[2-6]{icon(one emoji),title,text}}; stats {title, stats[2-4]{value,label,note}, summary?}; compare {title, left{heading,points[]}, right{heading,points[]}}; steps {title, steps[2-6]{title,text}}; quote {quote, author}; image {title, bullets[] or text, image{emoji?}, imageSide}; chart {title, chart{type:bar|line|pie|doughnut, labels[], series[{name,values[]}]}, takeaway}; table {title, columns[], rows[][]}; closing {title, subtitle, contact}. Every slide may have \"notes\" (speaker notes). Themes: midnight, clean, sunset, forest, violet, mono, ocean, rose. Pass artifactId to revise an existing presentation (send the whole deck again).",
        parameters: obj([
            "title": str("Deck title (shown in the footer and as the file name)."),
            "theme": ["type": "string", "enum": ["midnight", "clean", "sunset", "forest", "violet", "mono", "ocean", "rose"]],
            "accent": str("Optional brand colour as a hex code like #E11D74; replaces the theme accent."),
            "font": ["type": "string", "enum": ["modern", "serif", "classic"]],
            "slides": ["type": "array", "description": "The slides, in order.", "items": ["type": "object"]],
            "artifactId": str("Optional. Reuse an existing presentation id to replace it."),
        ], ["title", "slides"]))

    static let prompt = "When the user wants a presentation, slide deck or PowerPoint, use create_presentation instead of making an HTML artifact: it produces a real designed .pptx. Make decks that look designed, not like documents: one idea per slide; 8 to 14 slides for a normal talk; start with a title slide and end with a closing slide; use section slides to start chapters; prefer cards, stats, steps, compare, chart and quote layouts over bullet lists; at most 4 short bullets (under 12 words) on a bullets slide; write headlines that state the point (\"Revenue doubled in Q3\") rather than the topic; use real numbers in stats and charts; add speaker notes saying what to present; choose a theme that suits the subject."

    @MainActor static func run(_ args: [String: Any], store: Store, ctx: RunCtx, callId: String) async -> String {
        var deck: [String: Any] = [:]
        for k in ["title", "theme", "accent", "font", "slides"] { if let v = args[k] { deck[k] = v } }
        guard let data = try? JSONSerialization.data(withJSONObject: deck), let json = String(data: data, encoding: .utf8) else { return "Error: could not read the deck." }
        do { _ = try await SlidesEngine.shared.layout(json) } catch { return "Error: \(error.localizedDescription)" }
        let tips = await SlidesEngine.shared.advice(json)
        let want = args["artifactId"] as? String
        var a = Artifact(title: (args["title"] as? String) ?? "Presentation", kind: "slides", language: nil, content: json)
        var updated = false
        store.mutate(ctx.chatId, ctx.msgId) { m in
            if let w = want, let i = m.artifacts.firstIndex(where: { $0.id == w }) {
                m.artifacts[i].title = a.title; m.artifacts[i].content = json; m.artifacts[i].version += 1; a = m.artifacts[i]; updated = true
            } else { m.artifacts.append(a) }
            if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].artifactId = a.id }
        }
        let n = (args["slides"] as? [Any])?.count ?? 0
        return "Presentation \(updated ? "updated" : "created") (\(n) slides, id \(a.id)). The user can preview it and export it as a .pptx file.\(tips.isEmpty ? "" : "\nImprove it if you can (call create_presentation again with artifactId \(a.id)):\n- " + tips.joined(separator: "\n- "))\nDo not repeat the slide contents in your reply; mention in one or two sentences what the deck covers."
    }
}
