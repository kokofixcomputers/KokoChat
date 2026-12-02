import SwiftUI

private func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
}
extension UIColor {
    convenience init(hex: UInt32) { self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
}

/// The website's palette: --bg, --surface, --surface-2, --line, --muted, --faint
enum Theme {
    static let bg = dyn(0xf4f4f5, 0x0d0d0e)
    static let surface = dyn(0xffffff, 0x17171a)
    static let surface2 = dyn(0xf1f1f3, 0x202024)
    static let line = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.09) : UIColor(red: 15 / 255, green: 17 / 255, blue: 20 / 255, alpha: 0.09) })
    static let muted = dyn(0x5f6368, 0xa1a1aa)
    static let faint = dyn(0x9a9ea5, 0x6b6b73)
    static let fg = dyn(0x0d0d0f, 0xf4f4f5)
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
