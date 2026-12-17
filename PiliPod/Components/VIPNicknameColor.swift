import SwiftUI

extension Color {
    static func vipNickname(_ hex: String?, fallback: Color = .primary) -> Color {
        guard let hex, hex.utf8.count == 7, hex.first == "#",
              hex.dropFirst().allSatisfy(\.isHexDigit),
              let rgb = UInt32(hex.dropFirst(), radix: 16)
        else { return fallback }

        return Color(
            .sRGB,
            red: Double(rgb >> 16) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}

#if DEBUG
    #Preview {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: PreviewSamples.author).foregroundStyle(Color.vipNickname("#FB7299"))
            Text(verbatim: PreviewSamples.author).foregroundStyle(Color.vipNickname(nil))
        }
    }
#endif
