import SwiftUI

private func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
}
extension UIColor {
    convenience init(hex: UInt32) { self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
}

/// The website's palette: --bg, --surface, --surface-2, --line, --muted, --faint
/// Colours a plugin sets with api.css.setVariable (--bg, --surface, --accent ...). Reading it inside a view body keeps the view updated.
@Observable @MainActor
final class ThemeOverrides {
    static let shared = ThemeOverrides()
    private var vars: [String: [String: UIColor]] = [:]
    private var order: [String] = []
    static let known: Set<String> = ["bg", "surface", "surface-2", "line", "muted", "faint", "fg", "accent"]

    func set(plugin: String, name: String, value: String?) {
        let n = name.hasPrefix("--") ? String(name.dropFirst(2)) : name
        guard Self.known.contains(n) else { return }
        if let value, let c = Self.parse(value) {
            vars[plugin, default: [:]][n] = c
            order.removeAll { $0 == plugin }; order.append(plugin)
        } else { vars[plugin]?[n] = nil }
    }
    func clear(_ plugin: String) { vars[plugin] = nil; order.removeAll { $0 == plugin } }
    func uiColor(_ n: String) -> UIColor? {
        for p in order.reversed() { if let c = vars[p]?[n] { return c } }
        return nil
    }
    func color(_ n: String) -> Color? { uiColor(n).map { Color($0) } }

    static func parse(_ raw: String) -> UIColor? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s == "white" { return .white }; if s == "black" { return .black }; if s == "transparent" { return .clear }
        if s.hasPrefix("#") {
            var h = String(s.dropFirst())
            if h.count == 3 || h.count == 4 { h = h.map { "\($0)\($0)" }.joined() }
            guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
            let hasA = h.count == 8
            let r = Double((v >> (hasA ? 24 : 16)) & 255) / 255, g = Double((v >> (hasA ? 16 : 8)) & 255) / 255, b = Double((v >> (hasA ? 8 : 0)) & 255) / 255
            return UIColor(red: r, green: g, blue: b, alpha: hasA ? Double(v & 255) / 255 : 1)
        }
        if s.hasPrefix("rgb"), let l = s.firstIndex(of: "("), let r = s.lastIndex(of: ")") {
            let parts = s[s.index(after: l)..<r].split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).compactMap { Double($0.replacingOccurrences(of: "%", with: "")) }
            guard parts.count >= 3 else { return nil }
            return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: parts.count > 3 ? parts[3] : 1)
        }
        return nil
    }
}

enum Theme {
    private static let _bg = dyn(0xf4f4f5, 0x0d0d0e)
    private static let _surface = dyn(0xffffff, 0x17171a)
    private static let _surface2 = dyn(0xf1f1f3, 0x202024)
    private static let _line = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.09) : UIColor(red: 15 / 255, green: 17 / 255, blue: 20 / 255, alpha: 0.09) })
    private static let _muted = dyn(0x5f6368, 0xa1a1aa)
    private static let _faint = dyn(0x9a9ea5, 0x6b6b73)
    private static let _fg = dyn(0x0d0d0f, 0xf4f4f5)
    @MainActor static var bg: Color { ThemeOverrides.shared.color("bg") ?? _bg }
    @MainActor static var surface: Color { ThemeOverrides.shared.color("surface") ?? _surface }
    @MainActor static var surface2: Color { ThemeOverrides.shared.color("surface-2") ?? _surface2 }
    @MainActor static var line: Color { ThemeOverrides.shared.color("line") ?? _line }
    @MainActor static var muted: Color { ThemeOverrides.shared.color("muted") ?? _muted }
    @MainActor static var faint: Color { ThemeOverrides.shared.color("faint") ?? _faint }
    @MainActor static var fg: Color { ThemeOverrides.shared.color("fg") ?? _fg }
}

struct GlassCard: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        content
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
    }
}
extension View {
    func glass(_ radius: CGFloat = 20) -> some View { modifier(GlassCard(radius: radius)) }
}

struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .foregroundStyle(LinearGradient(colors: [Theme.muted, Theme.fg, Theme.muted], startPoint: UnitPoint(x: phase - 1, y: 0.5), endPoint: UnitPoint(x: phase, y: 0.5)))
            .onAppear { withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) { phase = 2 } }
    }
}
extension View { func shimmer(_ on: Bool = true) -> some View { Group { if on { self.modifier(Shimmer()) } else { self } } } }

func fmtDuration(_ s: Double) -> String {
    let t = Int(s.rounded())
    return t < 60 ? "\(t)s" : "\(t / 60)m \(t % 60)s"
}
