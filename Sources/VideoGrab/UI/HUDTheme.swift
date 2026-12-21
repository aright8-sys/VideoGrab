import SwiftUI

enum HUDTheme {
    static let obsidian = Color(red: 0.065, green: 0.069, blue: 0.084)
    static let surface = Color.white.opacity(0.075)
    static let secondary = Color.white.opacity(0.70)
    static let hairline = Color.white.opacity(0.12)
    static let accent = Color(red: 0.39, green: 0.71, blue: 1)
    static let success = Color(red: 0.32, green: 0.87, blue: 0.66)
    static let warning = Color(red: 0.99, green: 0.72, blue: 0.34)
    static let brand = LinearGradient(colors: [Color(red: 0.16, green: 0.54, blue: 1), .vgBlue],
                                      startPoint: .top, endPoint: .bottom)
    static let card = RoundedRectangle(cornerRadius: 12, style: .continuous)
    static let field = RoundedRectangle(cornerRadius: 10, style: .continuous)
}

extension Color {
    static let vgBlue = Color(red: 0.055, green: 0.405, blue: 0.89)
}
