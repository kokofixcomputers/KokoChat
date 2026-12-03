import SwiftUI
import UIKit

// MARK: - Parsing

enum MDBlock: Identifiable {
    case heading(Int, String)
    case para(String)
    case code(String, String)
    case list([(Int, String, String)])
    case quote(String)
    case table([[String]])
    case hr
    case math(String)
    var id: String { UUID().uuidString }
}

enum MDParser {
    static func parse(_ src: String) -> [MDBlock] {
        let lines = src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [MDBlock] = []
        var i = 0
        func isTableSep(_ s: String) -> Bool { s.range(of: "^\\s*\\|?\\s*:?-{2,}:?\\s*(\\|\\s*:?-{2,}:?\\s*)*\\|?\\s*$", options: .regularExpression) != nil }
        func isBlockStart(_ s: String) -> Bool {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("```") || t.hasPrefix("#") || t.hasPrefix(">") || t.hasPrefix("$$") || t.range(of: "^([-*+]|\\d+[.)])\\s", options: .regularExpression) != nil || t.range(of: "^(-{3,}|\\*{3,}|_{3,})$", options: .regularExpression) != nil
        }
        func cells(_ s: String) -> [String] {
            var t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { i += 1; continue }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                let fence = String(t.prefix(3))
                let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                i += 1
                out.append(.code(lang, body.joined(separator: "\n")))
                continue
            }
            if t.hasPrefix("\\[") {
                var body: [String] = []
                var first = String(t.dropFirst(2))
                if first.hasSuffix("\\]") { first.removeLast(2); out.append(.math(first)); i += 1; continue }
                if !first.isEmpty { body.append(first) }
                i += 1
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    if l.hasSuffix("\\]") { let x = String(l.dropLast(2)); if !x.isEmpty { body.append(x) }; i += 1; break }
                    body.append(lines[i]); i += 1
                }
                out.append(.math(body.joined(separator: "\n")))
                continue
            }
            if t.hasPrefix("$$") {
                var body: [String] = []
                var first = String(t.dropFirst(2))
                if first.hasSuffix("$$") { first.removeLast(2); out.append(.math(first)); i += 1; continue }
                if !first.isEmpty { body.append(first) }
                i += 1
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    if l.hasSuffix("$$") { let x = String(l.dropLast(2)); if !x.isEmpty { body.append(x) }; i += 1; break }
                    body.append(lines[i]); i += 1
                }
                out.append(.math(body.joined(separator: "\n")))
                continue
            }
            if let m = t.range(of: "^#{1,6}\\s+", options: .regularExpression) {
                let level = t[m].filter { $0 == "#" }.count
                out.append(.heading(level, String(t[m.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
                i += 1; continue
            }
            if t.range(of: "^(-{3,}|\\*{3,}|_{3,})$", options: .regularExpression) != nil { out.append(.hr); i += 1; continue }
            if t.contains("|"), i + 1 < lines.count, isTableSep(lines[i + 1]) {
                var rows = [cells(line)]
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { rows.append(cells(lines[i])); i += 1 }
                out.append(.table(rows))
                continue
            }
            if t.hasPrefix(">") {
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var l = lines[i].trimmingCharacters(in: .whitespaces); l.removeFirst()
                    q.append(l.hasPrefix(" ") ? String(l.dropFirst()) : l); i += 1
                }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if t.range(of: "^([-*+]|\\d+[.)])\\s", options: .regularExpression) != nil {
                var items: [(Int, String, String)] = []
                while i < lines.count {
                    let l = lines[i]
                    guard let r = l.range(of: "^(\\s*)([-*+]|\\d+[.)])\\s+", options: .regularExpression) else {
                        // continuation of the previous item
                        if !l.trimmingCharacters(in: .whitespaces).isEmpty, l.hasPrefix("  "), !items.isEmpty, !isBlockStart(l) { items[items.count - 1].2 += " " + l.trimmingCharacters(in: .whitespaces); i += 1; continue }
                        break
                    }
                    let head = String(l[r])
                    let indent = head.prefix { $0 == " " || $0 == "\t" }.count / 2
                    var marker = head.trimmingCharacters(in: .whitespaces)
                    if ["-", "*", "+"].contains(marker) { marker = "•" }
                    var text = String(l[r.upperBound...])
                    if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) } else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4) }
                    items.append((indent, marker, text))
                    i += 1
                }
                out.append(.list(items))
                continue
            }
            var para = [line]
            i += 1
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, !isBlockStart(lines[i]),
                  !(lines[i].contains("|") && i + 1 < lines.count && isTableSep(lines[i + 1])) { para.append(lines[i]); i += 1 }
            out.append(.para(para.joined(separator: "\n")))
        }
        return out
    }
}

// MARK: - Inline text

private struct CiteKey: EnvironmentKey { static let defaultValue: [Source] = [] }
extension EnvironmentValues { var citeSources: [Source] { get { self[CiteKey.self] } set { self[CiteKey.self] = newValue } } }

func inlineText(_ raw: String, size: CGFloat = 16, sources: [Source] = []) -> Text {
    let s = Latex.inline(raw)
    var opts = AttributedString.MarkdownParsingOptions()
    opts.interpretedSyntax = .inlineOnlyPreservingWhitespace
    opts.failurePolicy = .returnPartiallyParsedIfPossible
    guard var a = try? AttributedString(markdown: s, options: opts) else { return Text(s) }
    for run in a.runs {
        if run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = .system(size: size * 0.92, design: .monospaced)
            a[run.range].backgroundColor = Color.secondary.opacity(0.18)
        }
    }
    // [1] [2][3] citations from web search become small linked badges
    let plain = String(a.characters)
    if let rx = try? NSRegularExpression(pattern: #"\[(\d{1,3})\]"#) {
        let ms = rx.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
        for m in ms.reversed() {
            guard let r = Range(m.range, in: plain), let nr = Range(m.range(at: 1), in: plain), let n = Int(plain[nr]) else { continue }
            let lo = a.characters.index(a.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: r.lowerBound))
            let hi = a.characters.index(lo, offsetBy: plain.distance(from: r.lowerBound, to: r.upperBound))
            if a[lo..<hi].runs.contains(where: { $0.inlinePresentationIntent?.contains(.code) == true }) { continue }
            // round circled digits: bigger tap targets, clearly separated, no merged square background
            let glyph = (1...20).contains(n) ? String(UnicodeScalar(0x2460 + n - 1)!) : "(\(n))"
            var badge = AttributedString("\u{2009}" + glyph + "\u{2009}")
            badge.font = .system(size: size * 1.05, weight: .semibold)
            badge.foregroundColor = Color.accentColor
            if let src = sources.first(where: { $0.n == n }), let u = URL(string: src.url) { badge.link = u }
            a.replaceSubrange(lo..<hi, with: badge)
        }
    }
    return Text(a)
}

// MARK: - Views

struct MarkdownView: View {
    @Environment(\.citeSources) private var sources
    let text: String
    var size: CGFloat = 16
    var body: some View {
        let blocks = MDParser.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .heading(let l, let t):
                    inlineText(t, size: size, sources: sources).font(.system(size: size * [1.5, 1.35, 1.2, 1.1, 1.05, 1.0][min(l, 6) - 1], weight: .semibold))
                        .padding(.top, l <= 2 ? 6 : 2)
                case .para(let t):
                    inlineText(t, size: size, sources: sources).font(.system(size: size)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                case .code(let lang, let code):
                    CodeBlockView(lang: lang, code: code)
                case .list(let items):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(it.1).foregroundStyle(.secondary).font(.system(size: size)).frame(minWidth: 18, alignment: .trailing)
                                inlineText(it.2, size: size, sources: sources).font(.system(size: size)).fixedSize(horizontal: false, vertical: true)
                            }.padding(.leading, CGFloat(it.0) * 18)
                        }
                    }
                case .quote(let t):
                    HStack(spacing: 10) {
                        Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 3)
                        MarkdownView(text: t, size: size).foregroundStyle(.secondary)
                    }
                case .table(let rows):
                    TableView(rows: rows, size: size)
                case .hr:
                    Divider()
                case .math(let m):
                    MathBlockView(tex: m.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TableView: View {
    @Environment(\.citeSources) private var sources
    let rows: [[String]]
    let size: CGFloat
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { ri, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            inlineText(cell, size: size, sources: sources).font(.system(size: size * 0.92, weight: ri == 0 ? .semibold : .regular))
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .frame(minWidth: 70, maxWidth: 260, alignment: .leading)
                                .background(ri == 0 ? Color.secondary.opacity(0.14) : Color.clear)
                                .overlay(alignment: .bottom) { Divider() }
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct CodeBlockView: View {
    let lang: String
    let code: String
    @State private var copied = false
    @State private var showPreview = false
    var previewable: Bool { ["html", "svg"].contains(lang.lowercased()) }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if previewable { Button("Preview") { showPreview = true }.font(.caption) }
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption) }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Theme.surface2)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(Highlighter.highlight(code, lang: lang))
                    .font(.system(size: 13, design: .monospaced))
                    .padding(12)
                    .textSelection(.enabled)
            }
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
        .sheet(isPresented: $showPreview) {
            NavigationStack { HTMLView(html: code).ignoresSafeArea(edges: .bottom).navigationTitle("Preview").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showPreview = false } } } }
        }
    }
}

enum Highlighter {
    static let keywords: Set<String> = ["func", "let", "var", "const", "class", "struct", "enum", "import", "from", "return", "if", "else", "for", "while", "in", "switch", "case", "break", "continue", "def", "lambda", "try", "catch", "except", "finally", "throw", "throws", "async", "await", "new", "this", "self", "super", "public", "private", "protected", "static", "final", "interface", "type", "extends", "implements", "export", "default", "function", "true", "false", "null", "nil", "None", "True", "False", "do", "guard", "where", "fn", "pub", "mut", "impl", "use", "match", "package", "void", "int", "string", "bool", "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "AND", "OR", "NOT", "and", "or", "not", "is", "with", "as", "yield", "typeof", "instanceof"]

    static func highlight(_ code: String, lang: String) -> AttributedString {
        let ns = NSMutableAttributedString(string: code, attributes: [.foregroundColor: UIColor.label])
        let full = NSRange(location: 0, length: (code as NSString).length)
        func paint(_ pattern: String, _ color: UIColor, opts: NSRegularExpression.Options = []) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return }
            for m in re.matches(in: code, range: full) { ns.addAttribute(.foregroundColor, value: color, range: m.range) }
        }
        let hashComment = ["python", "py", "bash", "sh", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml", "r", "perl"].contains(lang.lowercased())
        paint("\\b\\d+(\\.\\d+)?\\b", .systemOrange)
        if let re = try? NSRegularExpression(pattern: "\\b[A-Za-z_][A-Za-z_0-9]*\\b") {
            for m in re.matches(in: code, range: full) where keywords.contains((code as NSString).substring(with: m.range)) { ns.addAttribute(.foregroundColor, value: UIColor.systemPink, range: m.range) }
        }
        paint("\"(\\\\.|[^\"\\\\\\n])*\"|'(\\\\.|[^'\\\\\\n])*'|`[^`]*`", .systemGreen)
        paint(hashComment ? "#[^\\n]*" : "//[^\\n]*", .systemGray)
        paint("/\\*[\\s\\S]*?\\*/", .systemGray)
        if lang.lowercased().contains("html") || lang.lowercased() == "xml" { paint("</?[A-Za-z][^>]*>", .systemBlue) }
        return (try? AttributedString(ns, including: \.uiKit)) ?? AttributedString(code)
    }
}
