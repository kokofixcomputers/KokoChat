import SwiftUI
import WebKit

// Maths. Display formulas ($$…$$, \[…\]) are drawn with KaTeX (bundled, no network) in a small web view.
// Inline formulas ($…$, \(…\)) can't live inside a line of text, so they become readable Unicode (x², α, ½ …).

enum Latex {
    private static let sym: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡", "sim": "∼", "propto": "∝",
        "infty": "∞", "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮", "partial": "∂", "nabla": "∇", "forall": "∀", "exists": "∃", "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆",
        "supset": "⊃", "cup": "∪", "cap": "∩", "emptyset": "∅", "to": "→", "rightarrow": "→", "leftarrow": "←", "Rightarrow": "⇒", "Leftarrow": "⇐", "leftrightarrow": "↔", "Leftrightarrow": "⇔",
        "mapsto": "↦", "ldots": "…", "cdots": "⋯", "dots": "…", "angle": "∠", "degree": "°", "circ": "∘", "neg": "¬", "land": "∧", "lor": "∨", "ll": "≪", "gg": "≫", "perp": "⊥", "parallel": "∥",
        "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "prime": "′", "quad": " ", "qquad": "  ", "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "sin": "sin", "cos": "cos", "tan": "tan", "log": "log", "ln": "ln", "exp": "exp", "lim": "lim", "max": "max", "min": "min", "det": "det", "mod": "mod", "gcd": "gcd",
        "{": "{", "}": "}", ",": " ", ";": " ", ":": " ", "!": "", " ": " ", "%": "%", "$": "$", "&": "&", "#": "#", "_": "_",
    ]
    private static let sup: [Character: String] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "x": "ˣ"]
    private static let sub: [Character: String] = ["0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉", "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ", "n": "ₙ", "m": "ₘ", "x": "ₓ", "t": "ₜ"]

    /// the text of the first balanced {…} at `s[i]`, or one character
    private static func arg(_ s: [Character], _ i: inout Int) -> String {
        while i < s.count, s[i] == " " { i += 1 }
        guard i < s.count else { return "" }
        if s[i] == "{" {
            var depth = 0, j = i
            while j < s.count { if s[j] == "{" { depth += 1 } else if s[j] == "}" { depth -= 1; if depth == 0 { break } }; j += 1 }
            let inner = String(s[(i + 1)..<min(j, s.count)])
            i = min(j + 1, s.count)
            return inner
        }
        if s[i] == "\\" {
            var j = i + 1
            while j < s.count, s[j].isLetter { j += 1 }
            let r = String(s[i..<max(j, i + 2 > s.count ? s.count : i + 2)])
            i = max(j, min(i + 2, s.count)); return r
        }
        defer { i += 1 }
        return String(s[i])
    }

    static func unicode(_ tex: String) -> String {
        let s = Array(tex)
        var out = "", i = 0
        func script(_ t: String, _ map: [Character: String], _ mark: String) -> String {
            let x = convert(t)
            if x.allSatisfy({ map[$0] != nil }) { return x.map { map[$0]! }.joined() }
            return x.count == 1 ? mark + x : mark + "(" + x + ")"
        }
        func convert(_ t: String) -> String { unicode(t) }
        while i < s.count {
            let c = s[i]
            switch c {
            case "\\":
                var j = i + 1
                while j < s.count, s[j].isLetter { j += 1 }
                var name = String(s[(i + 1)..<j])
                if name.isEmpty, j < s.count { name = String(s[j]); j += 1 }
                i = j
                switch name {
                case "frac", "dfrac", "tfrac":
                    let a = convert(arg(s, &i)), b = convert(arg(s, &i))
                    let fr: [String: String] = ["1/2": "½", "1/3": "⅓", "2/3": "⅔", "1/4": "¼", "3/4": "¾", "1/5": "⅕", "1/8": "⅛"]
                    out += fr["\(a)/\(b)"] ?? ((a.count > 1 ? "(\(a))" : a) + "/" + (b.count > 1 ? "(\(b))" : b))
                case "sqrt": 
                    if i < s.count, s[i] == "[" { while i < s.count, s[i] != "]" { i += 1 }; i += 1 }
                    let a = convert(arg(s, &i)); out += "√" + (a.count > 1 ? "(\(a))" : a)
                case "text", "mathrm", "mathbf", "mathit", "mathbb", "mathcal", "operatorname", "textbf", "boldsymbol", "bm", "mathsf", "mathtt": out += convert(arg(s, &i))
                case "left", "right", "big", "Big", "bigg", "Bigg", "displaystyle", "textstyle": if i < s.count, s[i] == "." { i += 1 }
                case "overline", "bar": out += convert(arg(s, &i)) + "\u{0304}"
                case "hat": out += convert(arg(s, &i)) + "\u{0302}"
                case "vec": out += convert(arg(s, &i)) + "\u{20D7}"
                case "dot": out += convert(arg(s, &i)) + "\u{0307}"
                case "tilde": out += convert(arg(s, &i)) + "\u{0303}"
                case "\\": out += "; "
                default: out += sym[name] ?? name
                }
            case "^": i += 1; out += script(arg(s, &i), sup, "^")
            case "_": i += 1; out += script(arg(s, &i), sub, "_")
            case "{", "}": i += 1
            case "&": out += " "; i += 1
            case "~": out += " "; i += 1
            default: out.append(c); i += 1
            }
        }
        return out
    }

    /// Replace $…$ and \(…\) in a line of prose (outside `code`) with readable Unicode.
    static func inline(_ text: String) -> String {
        guard text.contains("$") || text.contains("\\(") else { return text }
        // leave `code` spans alone
        let parts = text.components(separatedBy: "`")
        var out = ""
        for (n, p) in parts.enumerated() {
            if n > 0 { out += "`" }
            if n % 2 == 1 { out += p; continue }
            var t = p
            for pat in [#"\\\((.+?)\\\)"#, #"\$\$(.+?)\$\$"#, #"(?<![\\$\d])\$(?=[^\s$])([^$\n]*?[^\s$\\])\$(?![\d$])"#] {
                guard let rx = try? NSRegularExpression(pattern: pat) else { continue }
                for m in rx.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
                    guard let r = Range(m.range, in: t), let g = Range(m.range(at: 1), in: t) else { continue }
                    let body = String(t[g])
                    // "$5 and $10" is money, not maths
                    if pat.contains("(?<!"), body.range(of: #"[\\^_=+*/<>]|[A-Za-z]"#, options: .regularExpression) == nil { continue }
                    t.replaceSubrange(r, with: unicode(body))
                }
            }
            out += t
        }
        return out
    }
}

/// KaTeX copied once into Caches (the app bundle is read-only, and each formula needs its own small page next to the fonts).
enum Katex {
    static let dir: URL? = {
        guard let src = Bundle.main.url(forResource: "katex", withExtension: nil) else { return nil }
        let dst = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("katex-0.16.11")
        if !FileManager.default.fileExists(atPath: dst.appendingPathComponent("katex.min.js").path) {
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.copyItem(at: src, to: dst)
        }
        return dst
    }()
}

/// A display formula drawn by KaTeX.
struct MathBlockView: View {
    let tex: String
    @State private var height: CGFloat = 36
    var body: some View {
        MathWeb(tex: tex, height: $height).frame(height: height).frame(maxWidth: .infinity)
    }
}

private struct MathWeb: UIViewRepresentable {
    let tex: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coord { Coord(self) }
    final class Coord: NSObject, WKScriptMessageHandler {
        var parent: MathWeb
        init(_ p: MathWeb) { parent = p }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let h = m.body as? Double { DispatchQueue.main.async { self.parent.height = max(24, CGFloat(h)) } }
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "h")
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isOpaque = false; v.backgroundColor = .clear; v.scrollView.backgroundColor = .clear
        v.scrollView.isScrollEnabled = false; v.scrollView.bounces = false
        load(v)
        return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {
        context.coordinator.parent = self
        if v.accessibilityValue != tex { load(v) }
    }
    private func load(_ v: WKWebView) {
        v.accessibilityValue = tex
        guard let dir = Katex.dir else { return }
        let json = (try? String(data: JSONSerialization.data(withJSONObject: [tex], options: []), encoding: .utf8)) ?? "[\"\"]"
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <link rel="stylesheet" href="katex.min.css"><script src="katex.min.js"></script>
        <style>:root{color-scheme:light dark}html,body{margin:0;background:transparent}body{color:#111;font-size:19px}@media(prefers-color-scheme:dark){body{color:#f2f2f2}}
        #m{overflow-x:auto;overflow-y:hidden;padding:4px 2px}.katex-display{margin:0}</style></head>
        <body><div id="m"></div><script>
        var t=\(json)[0];var el=document.getElementById('m');
        try{katex.render(t,el,{displayMode:true,throwOnError:false,trust:false})}catch(e){el.textContent=t}
        function post(){window.webkit.messageHandlers.h.postMessage(document.getElementById('m').getBoundingClientRect().height+8)}
        post();if(document.fonts&&document.fonts.ready)document.fonts.ready.then(post);setTimeout(post,150);
        </script></body></html>
        """
        let file = dir.appendingPathComponent("m-\(abs(tex.hashValue)).html")
        try? html.write(to: file, atomically: true, encoding: .utf8)
        v.loadFileURL(file, allowingReadAccessTo: dir)
    }
}
