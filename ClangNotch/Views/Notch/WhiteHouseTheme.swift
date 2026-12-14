import AppKit
import SwiftUI

/// The White House skin: navy panel, gold trim, ivory text, deep red for what needs signing.
enum WhiteHouse {
    static let navy = Color(red: 0x0e / 255, green: 0x23 / 255, blue: 0x40 / 255)
    static let gold = Color(red: 0xb0 / 255, green: 0x8d / 255, blue: 0x4c / 255)
    static let lightGold = Color(red: 0xd9 / 255, green: 0xc1 / 255, blue: 0x8f / 255)
    static let red = Color(red: 0x9b / 255, green: 0x23 / 255, blue: 0x35 / 255)
    /// The red brightened for the glow's sweep and for text on the dark panel.
    static let brightRed = Color(red: 0.86, green: 0.30, blue: 0.36)
    /// Ivory text on the dark notch; navy on a light one (设置 › 노치 색 › 라이트).
    static let ivory = dynamic(dark: NSColor(srgbRed: 0xf6 / 255, green: 0xf1 / 255, blue: 0xe6 / 255, alpha: 1),
                               light: NSColor(srgbRed: 0x0e / 255, green: 0x23 / 255, blue: 0x40 / 255, alpha: 1))

    /// Headings in the system serif (New York).
    static func serif(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// The 待签法案 seal: a gold star in a double gold ring.
struct WhiteHouseSeal: View {
    var size: CGFloat = 14
    /// Lights the ring red while something waits on a signature.
    var urgent = false

    var body: some View {
        ZStack {
            Circle()
                .fill(WhiteHouse.navy)
            Circle()
                .strokeBorder(urgent ? WhiteHouse.brightRed : WhiteHouse.gold, lineWidth: max(1, size * 0.09))
            Circle()
                .strokeBorder(WhiteHouse.lightGold.opacity(0.55), lineWidth: max(0.5, size * 0.04))
                .padding(size * 0.16)
            Image(systemName: "star.fill")
                .font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(WhiteHouse.lightGold)
        }
        .frame(width: size, height: size)
    }
}
