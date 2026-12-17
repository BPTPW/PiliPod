import SwiftUI

enum UserLevelStyle: String {
    case standard
    case simple

    static let storageKey = "userLevelStyle"
}

struct UserLevelBadge: View {
    let level: Int
    var isComment = false

    @AppStorage(UserLevelStyle.storageKey) private var style = UserLevelStyle.standard
    @ScaledMetric(relativeTo: .body) private var commentHeight: CGFloat = 10
    @ScaledMetric(relativeTo: .title3) private var profileHeight: CGFloat = 12

    private var height: CGFloat { isComment ? commentHeight : profileHeight }

    private var color: Color {
        let rgb: (Double, Double, Double) = switch level {
        case 0, 1: (0xC0, 0xC0, 0xC0)
        case 2: (0x8B, 0xD2, 0x9B)
        case 3: (0x7B, 0xCD, 0xEF)
        case 4: (0xFE, 0xBB, 0x8B)
        case 5: (0xEE, 0x67, 0x2A)
        default: (0xF0, 0x4C, 0x49)
        }
        return Color(.sRGB, red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255)
    }

    var body: some View {
        if level >= 0 {
            Group {
                switch style {
                case .standard:
                    StandardLevelIcon(level: level, color: color, height: height)
                case .simple:
                    if isComment {
                        Text("\(level)")
                            .foregroundStyle(.white)
                            .font(.system(size: height * 0.77, weight: .bold))
                            .minimumScaleFactor(0.5)
                            .frame(width: height, height: height)
                            .glassEffect(.regular.tint(color), in: .circle)
                    } else {
                        Text("Lv \(level)")
                            .foregroundStyle(.white)
                            .font(.system(size: height * 0.75, weight: .semibold))
                            .padding(.horizontal, height * 0.35)
                            .frame(height: height)
                            .glassEffect(.regular.tint(color), in: .capsule)
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(level)级")
        }
    }
}

// Based on PiliPlus's stepped background and seven-segment digits.
// https://github.com/bggRGjQaUbCoE/PiliPlus/blob/main/lib/common/widgets/svg/level_icon.dart
private struct StandardLevelIcon: View {
    let level: Int
    let color: Color
    let height: CGFloat

    var body: some View {
        let digits = String(level).compactMap(\.wholeNumberValue)
        let width = 930 + CGFloat(digits.count - 1) * 290
        Canvas { context, size in
            let scale = size.height / 466
            context.scaleBy(x: scale, y: scale)
            var background = Path()
            background.addRoundedRect(in: CGRect(x: 0, y: 48, width: width, height: 418),
                                      cornerSize: CGSize(width: 27, height: 27))
            background.addRoundedRect(in: CGRect(x: 576, y: 0, width: width - 576, height: 80),
                                      cornerSize: CGSize(width: 27, height: 27))
            context.fill(background, with: .color(color))
            context.fill(Self.letters, with: .color(.white))
            context.translateBy(x: 629, y: 55)
            for digit in digits {
                context.fill(Self.numbers[digit], with: .color(.white))
                context.translateBy(x: 290, y: 0)
            }
        }
        .frame(width: height * width / 466, height: height)
    }

    private static let letters = Path { path in
        let radius = CGSize(width: 20, height: 20)
        path.addRoundedRect(in: CGRect(x: 56, y: 106, width: 67, height: 309), cornerSize: radius)
        path.addRoundedRect(in: CGRect(x: 56, y: 347, width: 200, height: 68), cornerSize: radius)
        path.move(to: CGPoint(x: 296, y: 292))
        path.addLine(to: CGPoint(x: 296, y: 126))
        path.addQuadCurve(to: CGPoint(x: 316, y: 106), control: CGPoint(x: 296, y: 106))
        path.addLine(to: CGPoint(x: 343, y: 106))
        path.addQuadCurve(to: CGPoint(x: 363, y: 126), control: CGPoint(x: 363, y: 106))
        path.addLine(to: CGPoint(x: 363, y: 282))
        path.addLine(to: CGPoint(x: 419.5, y: 340))
        path.addLine(to: CGPoint(x: 476, y: 282))
        path.addLine(to: CGPoint(x: 476, y: 126))
        path.addQuadCurve(to: CGPoint(x: 496, y: 106), control: CGPoint(x: 476, y: 106))
        path.addLine(to: CGPoint(x: 523, y: 106))
        path.addQuadCurve(to: CGPoint(x: 543, y: 126), control: CGPoint(x: 543, y: 106))
        path.addLine(to: CGPoint(x: 543, y: 292))
        path.addLine(to: CGPoint(x: 539, y: 313))
        path.addLine(to: CGPoint(x: 444, y: 408))
        path.addQuadCurve(to: CGPoint(x: 395, y: 408), control: CGPoint(x: 419.5, y: 423))
        path.addLine(to: CGPoint(x: 300, y: 313))
        path.closeSubpath()
    }

    private static let numbers: [Path] = {
        // Clockwise from the top bar, followed by the middle bar.
        let segments = [
            CGRect(x: 0, y: 0, width: 248, height: 68),
            CGRect(x: 180, y: 0, width: 68, height: 214),
            CGRect(x: 180, y: 146, width: 68, height: 214),
            CGRect(x: 0, y: 292, width: 248, height: 68),
            CGRect(x: 0, y: 146, width: 68, height: 214),
            CGRect(x: 0, y: 0, width: 68, height: 214),
            CGRect(x: 0, y: 146, width: 248, height: 68),
        ]
        let masks = [0x7E, 0x30, 0x6D, 0x79, 0x33, 0x5B, 0x5F, 0x70, 0x7F, 0x7B]
        let radius = CGSize(width: 20, height: 20)
        return masks.enumerated().map { digit, mask in
            Path { path in
                if digit == 1 {
                    path.addRoundedRect(
                        in: CGRect(x: 44, y: 0, width: 114, height: 68),
                        cornerSize: radius
                    )
                    path.addRoundedRect(
                        in: CGRect(x: 90, y: 0, width: 68, height: 360),
                        cornerSize: radius
                    )
                    path.addRoundedRect(
                        in: CGRect(x: 44, y: 292, width: 160, height: 68),
                        cornerSize: radius
                    )
                } else {
                    for (index, rect) in segments.enumerated() where mask & (0x40 >> index) != 0 {
                        path.addRoundedRect(in: rect, cornerSize: radius)
                    }
                }
            }
        }
    }()
}

#if DEBUG
    #Preview {
        VStack(spacing: 16) {
            ForEach(0 ... 6, id: \.self) { level in
                HStack {
                    UserLevelBadge(level: level)
                    UserLevelBadge(level: level, isComment: true)
                }
            }
        }
    }
#endif
