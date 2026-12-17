import SwiftUI

struct ChatBubble: View {
    enum Side {
        case left
        case right
    }

    let message: String
    var hasPreviousMessage = false
    var hasNextMessage = false
    var side: Side = .right
    let backgroundColor: Color
    let foregroundColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .body) private var cornerRadius: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var verticalPadding: CGFloat = 8

    private let connectedRadius: CGFloat = 5
    private let tailWidth: CGFloat = 8

    private var isOnLeadingEdge: Bool {
        (side == .left) == (layoutDirection == .leftToRight)
    }

    var body: some View {
        let shapeAnimation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.23)

        Text(message)
            .font(.body)
            .foregroundStyle(foregroundColor)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, verticalPadding)
            .frame(minWidth: cornerRadius * 2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(isOnLeadingEdge ? .leading : .trailing, tailWidth)
            .background {
                ChatBubbleShape(
                    cornerRadius: cornerRadius,
                    upperOuterRadius: hasPreviousMessage ? connectedRadius : cornerRadius,
                    lowerOuterRadius: hasNextMessage ? connectedRadius : cornerRadius,
                    tailWidth: tailWidth,
                    tailProgress: hasNextMessage ? 0 : 1,
                    side: side
                )
                .fill(backgroundColor)
                .animation(shapeAnimation, value: hasPreviousMessage)
                .animation(shapeAnimation, value: hasNextMessage)
            }
            .frame(maxWidth: .infinity, alignment: isOnLeadingEdge ? .leading : .trailing)
    }
}

@Animatable
private struct ChatBubbleShape: Shape {
    var cornerRadius: CGFloat
    var upperOuterRadius: CGFloat
    var lowerOuterRadius: CGFloat
    var tailWidth: CGFloat
    var tailProgress: CGFloat
    @AnimatableIgnored var side: ChatBubble.Side

    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let left = rect.minX
        let right = rect.maxX - tailWidth
        let top = rect.minY
        let bottom = rect.maxY
        let radiusLimit = min((right - left) / 2, rect.height / 2)
        guard radiusLimit > 0 else { return Path() }

        let radius = min(cornerRadius, radiusLimit)
        let upperRadius = min(upperOuterRadius, radiusLimit)
        let lowerRadius = min(lowerOuterRadius, radiusLimit)

        var path = Path()
        path.move(to: CGPoint(x: left + radius, y: top))
        path.addArc(
            tangent1End: CGPoint(x: right, y: top),
            tangent2End: CGPoint(x: right, y: bottom),
            radius: upperRadius
        )
        path.addLine(to: CGPoint(x: right, y: bottom - lowerRadius))

        // Split the quarter-circle Bézier in half so its midpoint can extend into a tail.
        let midpoint = lowerRadius * 0.29289 * (1 - tailProgress)
        let tailExtension = tailWidth * tailProgress
        path.addCurve(
            to: CGPoint(x: right - midpoint + tailExtension, y: bottom - midpoint),
            control1: CGPoint(x: right, y: bottom - lowerRadius * 0.72386),
            control2: CGPoint(
                x: right - lowerRadius * 0.11193 * (1 - tailProgress) + tailExtension * 0.2,
                y: bottom - lowerRadius * (0.47386 - 0.35 * tailProgress)
            )
        )
        path.addCurve(
            to: CGPoint(x: right - lowerRadius, y: bottom),
            control1: CGPoint(
                x: right - lowerRadius * 0.47386 * (1 - tailProgress) + tailExtension * 0.6,
                y: bottom - lowerRadius * 0.11193 * (1 - tailProgress)
            ),
            control2: CGPoint(x: right - lowerRadius * 0.72386, y: bottom)
        )
        path.addArc(
            tangent1End: CGPoint(x: left, y: bottom),
            tangent2End: CGPoint(x: left, y: top),
            radius: radius
        )
        path.addArc(
            tangent1End: CGPoint(x: left, y: top),
            tangent2End: CGPoint(x: right, y: top),
            radius: radius
        )
        path.closeSubpath()

        if side == .left {
            return path.applying(
                CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.minX + rect.maxX, ty: 0)
            )
        }
        return path
    }
}

#if DEBUG
    #Preview {
        VStack(spacing: 4) {
            ChatBubble(
                message: "明天一起去拍日出吗？",
                side: .left,
                backgroundColor: .gray.opacity(0.2),
                foregroundColor: .primary
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            ChatBubble(
                message: "好呀！",
                hasNextMessage: true,
                backgroundColor: .blue,
                foregroundColor: .white
            )
            .frame(maxWidth: .infinity, alignment: .trailing)
            ChatBubble(message: "我会带上相机和三脚架，我们五点在海边见。", hasPreviousMessage: true,
                       backgroundColor: .blue, foregroundColor: .white)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding()
    }
#endif
