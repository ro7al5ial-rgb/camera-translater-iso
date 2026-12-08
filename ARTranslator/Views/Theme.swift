import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    // Same palette as res/values/colors.xml
    static let bgDark = Color(hex: 0x080D18)
    static let glassBg = Color(hex: 0x10192D, alpha: 0.8)
    static let glassStroke = Color.white.opacity(0.2)
    static let pillBg = Color(hex: 0x1E293B, alpha: 0.85)
    static let accent = Color(hex: 0x38BDF8)
    static let accentGreen = Color(hex: 0x22C55E)
    static let accentAmber = Color(hex: 0xF59E0B)
    static let accentRed = Color(hex: 0xEF4444)
    static let textPrimary = Color(hex: 0xF8FAFC)
    static let textMuted = Color(hex: 0x94A3B8)
}

struct GlassPill: ViewModifier {
    var radius: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius).fill(Color.pillBg))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Color.glassStroke, lineWidth: 1))
    }
}

extension View {
    func glassPill(radius: CGFloat = 14) -> some View { modifier(GlassPill(radius: radius)) }
}

struct ChipButton: View {
    let title: String
    var primary = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .foregroundColor(primary ? Color.bgDark : Color.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 14).fill(primary ? Color.accent : Color.pillBg))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(primary ? Color.clear : Color.glassStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}
