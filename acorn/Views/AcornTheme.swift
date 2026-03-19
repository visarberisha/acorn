import SwiftUI

enum AcornTheme {
    static let primaryText = Color(red: 0.18, green: 0.18, blue: 0.17)
    static let mutedText = Color(red: 0.44, green: 0.43, blue: 0.41)
    static let hairline = Color.white.opacity(0.52)
    static let accentBlue = Color(red: 0.39, green: 0.60, blue: 0.95)
    static let accentRed = Color(red: 0.86, green: 0.38, blue: 0.33)
    static let userBubble = Color(red: 0.84, green: 0.92, blue: 1.0).opacity(0.72)

    static let sidebarBackground = LinearGradient(
        colors: [
            Color(red: 0.94, green: 0.93, blue: 0.90),
            Color(red: 0.92, green: 0.91, blue: 0.87)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let windowBackground = LinearGradient(
        colors: [
            Color(red: 0.97, green: 0.96, blue: 0.93),
            Color(red: 0.95, green: 0.94, blue: 0.91),
            Color(red: 0.98, green: 0.97, blue: 0.95)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
