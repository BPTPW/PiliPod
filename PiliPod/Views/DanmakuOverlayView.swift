import CoreImage
import SwiftUI
import UIKit

struct DanmakuEngineConfig: Sendable, Equatable {
    var isEnabled = true
    var blockLevel: Int = 0
    var liveMinimumScore: Int = 0
    var blockScroll = false
    var blockTop = false
    var blockBottom = false
    var blockColorful = false
    var allowOverlapWhenMassive = false
    var forceAllScroll = false
    var topRegionRatio: Double = 1.0
    var bottomRegionRatio: Double = 1.0
    var opacity: Double = 1.0
    var fontWeightValue: Int = 6
    var strokeWidth: Double = 0.8
    var fontScale: Double = 1.0
    var fullscreenFontScale: Double = 1.2
    var scrollDuration: Double = 7.0
    var staticDuration: Double = 4.0
    var lineHeightMultiplier: Double = 1.6

    func clamped() -> DanmakuEngineConfig {
        var c = self
        c.blockLevel = min(max(c.blockLevel, 0), 10)
        c.liveMinimumScore = min(max(c.liveMinimumScore, 0), 10)
        c.topRegionRatio = min(max(c.topRegionRatio, 0.1), 1.0)
        c.bottomRegionRatio = min(max(c.bottomRegionRatio, 0.1), 1.0)
        c.opacity = min(max(c.opacity, 0.0), 1.0)
        c.fontWeightValue = min(max(c.fontWeightValue, 1), 9)
        c.strokeWidth = min(max(c.strokeWidth, 0.0), 2.0)
        c.fontScale = min(max(c.fontScale, 0.5), 2.5)
        c.fullscreenFontScale = min(max(c.fullscreenFontScale, 0.5), 2.5)
        c.scrollDuration = min(max(c.scrollDuration, 1.0), 30.0)
        c.staticDuration = min(max(c.staticDuration, 1.0), 30.0)
        c.lineHeightMultiplier = min(max(c.lineHeightMultiplier, 1.0), 3.0)
        return c
    }

    var uiFontWeight: UIFont.Weight {
        switch fontWeightValue {
        case 1: .ultraLight; case 2: .thin; case 3: .light; case 4: .regular
        case 5: .medium; case 6: .semibold; case 7: .bold; case 8: .heavy
        default: .black
        }
    }
}

extension DanmakuEngineConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case isEnabled, blockLevel, blockScroll, blockTop, blockBottom, blockColorful
        case liveMinimumScore
        case allowOverlapWhenMassive, forceAllScroll, topRegionRatio, bottomRegionRatio
        case opacity, fontWeightValue, strokeWidth, fontScale, fullscreenFontScale
        case scrollDuration, staticDuration, lineHeightMultiplier
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        blockLevel = try c.decodeIfPresent(Int.self, forKey: .blockLevel) ?? 0
        liveMinimumScore = try c.decodeIfPresent(Int.self, forKey: .liveMinimumScore) ?? 0
        blockScroll = try c.decodeIfPresent(Bool.self, forKey: .blockScroll) ?? false
        blockTop = try c.decodeIfPresent(Bool.self, forKey: .blockTop) ?? false
        blockBottom = try c.decodeIfPresent(Bool.self, forKey: .blockBottom) ?? false
        blockColorful = try c.decodeIfPresent(Bool.self, forKey: .blockColorful) ?? false
        allowOverlapWhenMassive = try c.decodeIfPresent(
            Bool.self,
            forKey: .allowOverlapWhenMassive
        ) ?? false
        forceAllScroll = try c.decodeIfPresent(Bool.self, forKey: .forceAllScroll) ?? false
        topRegionRatio = try c.decodeIfPresent(Double.self, forKey: .topRegionRatio) ?? 1
        bottomRegionRatio = try c.decodeIfPresent(Double.self, forKey: .bottomRegionRatio) ?? 1
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        fontWeightValue = try c.decodeIfPresent(Int.self, forKey: .fontWeightValue) ?? 6
        strokeWidth = try c.decodeIfPresent(Double.self, forKey: .strokeWidth) ?? 0.8
        fontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1
        fullscreenFontScale = try c
            .decodeIfPresent(Double.self, forKey: .fullscreenFontScale) ?? 1.2
        scrollDuration = try c.decodeIfPresent(Double.self, forKey: .scrollDuration) ?? 7
        staticDuration = try c.decodeIfPresent(Double.self, forKey: .staticDuration) ?? 4
        lineHeightMultiplier = try c
            .decodeIfPresent(Double.self, forKey: .lineHeightMultiplier) ?? 1.6
    }
}

enum DanmakuConfigStore {
    private static let key = "pili.danmaku.config.v1"
    static func load() -> DanmakuEngineConfig {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(
                  DanmakuEngineConfig.self,
                  from: data
              ) else { return DanmakuEngineConfig().clamped() }
        return value.clamped()
    }

    static func save(_ config: DanmakuEngineConfig) {
        guard let data = try? JSONEncoder().encode(config.clamped()) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

private enum DanmakuRenderKind { case scroll, top, bottom, advanced }

private struct DanmakuAdvancedMotion {
    /// Coordinates in mode-7 payloads are absolute positions. In particular, an
    /// `L` command is not a delta from the preceding point.
    let positions: [CGPoint]
    let motionDuration: Double
    let motionDelay: Double
    let startOpacity: CGFloat
    let endOpacity: CGFloat
    let rotateAroundZ: Bool
    let rotateAroundY: Bool
}

private struct DanmakuPreparedItem {
    let id: Int64
    let appearTime: Double
    let kind: DanmakuRenderKind
    let text: String
    let color: UIColor
    let duration: Double
    let width: CGFloat
    let fontSize: CGFloat
    let advancedMotion: DanmakuAdvancedMotion?
    let liveSegments: [LiveDanmakuSegment]
}

struct LiveDanmakuOverlayEntry {
    let id: Int64
    let receivedAt: TimeInterval
    let message: LiveDanmakuMessage
}

private struct DanmakuActiveItem {
    let item: DanmakuPreparedItem
    let topY: CGFloat
    let lineHeight: CGFloat
}

private struct DanmakuWindowStamp: Equatable {
    let count: Int
    let firstID: Int64
    let firstProgress: Int64
    let lastID: Int64
    let lastProgress: Int64

    init(_ elements: [Bilibili_Community_Service_Dm_V1_DanmakuElem]) {
        count = elements.count
        firstID = elements.first?.id ?? 0
        firstProgress = Int64(elements.first?.progress ?? 0)
        lastID = elements.last?.id ?? 0
        lastProgress = Int64(elements.last?.progress ?? 0)
    }
}

/// A bounded scheduler. Window replacement is incremental; config/layout/seek rebuild explicitly.
@MainActor
private final class DanmakuEngine {
    private static let maxLiveActiveItems = 100
    private var config: DanmakuEngineConfig
    private var itemsByID: [Int64: DanmakuPreparedItem] = [:]
    private var ordered: [DanmakuPreparedItem] = []
    private(set) var activeItems: [DanmakuActiveItem] = []
    private var attemptedIDs: Set<Int64> = []
    private var cursor = 0
    private var lastTick = 0.0
    private var width: CGFloat = 0
    private var height: CGFloat = 0
    private var lineHeight: CGFloat = 28
    private var topFree: [Double] = []
    private var bottomFree: [Double] = []
    private var scrollFree: [Double] = []

    init(config: DanmakuEngineConfig) { self.config = config.clamped() }

    func setConfig(_ value: DanmakuEngineConfig) { config = value.clamped() }

    func updateLayout(size: CGSize, isFullscreen: Bool, isLive: Bool = false) {
        guard size.width > 0, size.height > 0 else { return }
        let largest = isLive ? baseFontSize(36) * config.fontScale : ordered.map(\.fontSize)
            .max() ?? 18
        let fullscreenRatio = config.fullscreenFontScale / max(config.fontScale, 0.01)
        let nextLineHeight = max(
            12,
            (isFullscreen ? largest * fullscreenRatio : largest) * config.lineHeightMultiplier
        )
        let nextTopCount = laneCount(
            height: size.height,
            lineHeight: nextLineHeight,
            ratio: config.topRegionRatio
        )
        let nextBottomCount = laneCount(
            height: size.height,
            lineHeight: nextLineHeight,
            ratio: config.bottomRegionRatio
        )
        guard width != size.width || height != size
            .height || lineHeight != nextLineHeight || topFree.count != nextTopCount || bottomFree
            .count != nextBottomCount else { return }
        width = size.width; height = size.height; lineHeight = nextLineHeight
        topFree = Array(repeating: 0, count: nextTopCount)
        bottomFree = Array(repeating: 0, count: nextBottomCount)
        scrollFree = Array(repeating: 0, count: nextTopCount)
    }

    func installWindow(
        _ elements: [Bilibili_Community_Service_Dm_V1_DanmakuElem],
        at currentTime: Double
    ) {
        installPreparedWindow(prepare(elements), at: currentTime)
    }

    func installLiveWindow(
        _ entries: [LiveDanmakuOverlayEntry], at currentTime: Double, isFullscreen: Bool
    ) {
        let scale = isFullscreen ? config.fullscreenFontScale : config.fontScale
        let items = entries.compactMap { entry -> DanmakuPreparedItem? in
            let message = entry.message
            let score = message.recommendationScore ?? config.liveMinimumScore
            guard message.showsInPlayer, !message.content.isEmpty,
                  config.liveMinimumScore == 0 || score >= config.liveMinimumScore
            else { return nil }

            let mode = message.playerMode == 4 || message.playerMode == 5 ? message.playerMode : 1
            let kind = kind(for: mode, forceScroll: config.forceAllScroll)
            guard !isBlocked(kind, color: message.color) else { return nil }
            let duration = kind == .scroll ? config.scrollDuration : config.staticDuration
            // Start the animation when the batch reaches the overlay. Preserve that
            // time across layout changes so an existing message keeps its position.
            let appearTime = itemsByID[entry.id]?.appearTime ?? currentTime
            guard currentTime < appearTime + duration else { return nil }
            if itemsByID[entry.id] == nil, currentTime >= entry.receivedAt + duration { return nil }
            let size = baseFontSize(message.fontSize)
            let font = UIFont.systemFont(ofSize: size * scale, weight: config.uiFontWeight)
            let width = message.segments.reduce(CGFloat.zero) { width, segment in
                switch segment {
                case let .text(text):
                    width + (text as NSString).size(withAttributes: [.font: font]).width
                case let .emoticon(emoticon):
                    width + emoticon.renderSize(font: font).width
                }
            }
            return DanmakuPreparedItem(
                id: entry.id, appearTime: appearTime, kind: kind, text: message.content,
                color: UIColor(rgb: message.color), duration: duration, width: ceil(width),
                fontSize: size * config.fontScale, advancedMotion: nil,
                liveSegments: message.segments
            )
        }
        installPreparedWindow(items, at: currentTime)
        attemptedIDs.formIntersection(itemsByID.keys)
        if activeItems.count > Self.maxLiveActiveItems {
            activeItems.removeFirst(activeItems.count - Self.maxLiveActiveItems)
        }
    }

    private func installPreparedWindow(_ prepared: [DanmakuPreparedItem], at currentTime: Double) {
        let nextByID = Dictionary(
            prepared.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let windowChanged = Set(itemsByID.keys) != Set(nextByID.keys)
        let newItems = nextByID.values.filter { itemsByID[$0.id] == nil }
        itemsByID = nextByID
        ordered = nextByID.values.sorted { lhs, rhs in
            lhs.appearTime == rhs.appearTime ? lhs.id < rhs.id : lhs.appearTime < rhs.appearTime
        }

        // A late protobuf response may contain items already on screen. Admit only live,
        // fully filtered items without resetting existing lanes or active labels.
        for item in newItems.sorted(by: { lhs, rhs in
            lhs.appearTime == rhs.appearTime ? lhs.id < rhs.id : lhs.appearTime < rhs.appearTime
        })
            where item.appearTime <= currentTime && currentTime < item.appearTime + item.duration
        {
            activate(item, at: currentTime)
            attemptedIDs.insert(item.id)
        }
        // updateUIView can run on every player-time observation. Advancing the
        // cursor here would skip items before CADisplayLink gets to activate them.
        // Rebase it only when a protobuf window actually changes.
        if windowChanged {
            cursor = ordered.partitioningIndex { $0.appearTime > lastTick }
        }
    }

    func rebuild(at time: Double) {
        activeItems.removeAll(); attemptedIDs.removeAll()
        topFree = Array(repeating: 0, count: topFree.count)
        bottomFree = Array(repeating: 0, count: bottomFree.count)
        scrollFree = Array(repeating: 0, count: scrollFree.count)
        let longestLifetime = ordered.map(\.duration).max() ?? 0
        let start = max(
            0,
            time - max(max(config.scrollDuration, config.staticDuration), longestLifetime)
        )
        for item in ordered where item.appearTime >= start && item.appearTime <= time {
            attemptedIDs.insert(item.id)
            // Replay the whole visible-duration horizon so lane occupancy stays
            // consistent even when an earlier static item has just expired.
            activate(item, at: time)
        }
        activeItems.removeAll { time >= $0.item.appearTime + $0.item.duration }
        lastTick = time
        cursor = ordered.partitioningIndex { $0.appearTime > time }
    }

    func tick(at time: Double) {
        guard width > 0, height > 0 else { return }
        activeItems.removeAll { time >= $0.item.appearTime + $0.item.duration }
        while cursor < ordered.count, ordered[cursor].appearTime <= time {
            let item = ordered[cursor]; cursor += 1
            guard !attemptedIDs.contains(item.id) else { continue }
            attemptedIDs.insert(item.id)
            guard time < item.appearTime + item.duration else { continue }
            activate(item, at: time)
        }
        lastTick = time
    }

    private func laneCount(height: CGFloat, lineHeight: CGFloat, ratio: Double) -> Int {
        max(1, Int(height * ratio / max(lineHeight, 1)))
    }

    private func activate(_ item: DanmakuPreparedItem, at _: Double) {
        if item.kind == .advanced {
            activeItems.append(DanmakuActiveItem(item: item, topY: 0, lineHeight: 0))
            return
        }
        let lanes: [Double]
        switch item.kind {
        case .scroll: lanes = scrollFree
        case .top: lanes = topFree
        case .bottom: lanes = bottomFree
        case .advanced: return
        }
        guard !lanes.isEmpty else { return }
        let lane: Int
        if config.allowOverlapWhenMassive { lane = Int.random(in: 0 ..< lanes.count) }
        else if let available = lanes
            .firstIndex(where: { $0 <= item.appearTime }) { lane = available }
        else { return }
        if !config.allowOverlapWhenMassive {
            switch item.kind {
            case .scroll: scrollFree[lane] = item.appearTime + item.duration * min(
                    max(item.width / max(width + item.width, 1), 0),
                    1
                )
            case .top: topFree[lane] = item.appearTime + item.duration
            case .bottom: bottomFree[lane] = item.appearTime + item.duration
            case .advanced: break
            }
        }
        let y: CGFloat = item
            .kind == .bottom ? height - CGFloat(lane + 1) * lineHeight : CGFloat(lane) * lineHeight
        activeItems.append(DanmakuActiveItem(item: item, topY: y, lineHeight: lineHeight))
    }

    private func prepare(_ elements: [Bilibili_Community_Service_Dm_V1_DanmakuElem])
        -> [DanmakuPreparedItem]
    {
        let c = config.clamped()
        var ids = Set<Int64>(); var result: [DanmakuPreparedItem] = []
        for element in elements where !element.content.isEmpty && ids.insert(element.id).inserted {
            guard element.weight >= Int32(c.blockLevel) else { continue }
            let kind = kind(for: Int(element.mode), forceScroll: c.forceAllScroll)
            guard !isBlocked(kind, color: Int(element.color)) else { continue }
            let fontSize = baseFontSize(Int(element.fontsize)) * c.fontScale
            let font = UIFont.systemFont(ofSize: fontSize, weight: c.uiFontWeight)
            let advancedMotion = kind == .advanced ? parseAdvancedMotion(element.content) : nil
            // Invalid mode-7 payloads are ignored instead of displaying their raw
            // JSON in the player.
            guard kind != .advanced || advancedMotion != nil else { continue }
            let text = advancedText(in: element.content) ?? element.content
            let duration: Double
            if let advancedMotion {
                // The lifetime normally includes the motion, but keep the item on
                // screen long enough for malformed/short lifetime payloads too.
                duration = max(
                    advancedLifetime(in: element.content) ?? 0,
                    advancedMotion.motionDelay + advancedMotion.motionDuration
                )
            } else {
                duration = kind == .scroll ? c.scrollDuration : c.staticDuration
            }
            let item = DanmakuPreparedItem(
                id: element.id,
                appearTime: max(0, Double(element.progress) / 1000),
                kind: kind,
                text: text,
                color: UIColor(rgb: Int(element.color)),
                duration: duration,
                width: ceil((text as NSString).size(withAttributes: [.font: font]).width),
                fontSize: fontSize,
                advancedMotion: advancedMotion,
                liveSegments: []
            )
            result.append(item)
        }
        return result
    }

    private func isBlocked(_ kind: DanmakuRenderKind, color: Int) -> Bool {
        (config.blockScroll && kind == .scroll) || (config.blockTop && kind == .top)
            || (config.blockBottom && kind == .bottom) ||
            (config.blockColorful && color != 0xFFFFFF)
    }

    private func kind(for mode: Int, forceScroll: Bool) -> DanmakuRenderKind {
        if mode == 7 { return .advanced }
        if forceScroll { return .scroll }
        return mode == 4 ? .bottom : (mode == 5 ? .top : .scroll)
    }

    private func baseFontSize(_ value: Int) -> CGFloat { value < 25 ? 12 : (value < 36 ? 17 : 24) }

    private func advancedPayload(_ content: String) -> [Any]? {
        guard let data = content.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [Any],
              payload.count >= 14
        else { return nil }
        return payload
    }

    private func advancedText(in content: String) -> String? {
        advancedPayload(content)?[4] as? String
    }

    private func advancedLifetime(in content: String) -> Double? {
        advancedPayload(content).flatMap { number($0[3]) }
    }

    private func parseAdvancedMotion(_ content: String) -> DanmakuAdvancedMotion? {
        guard let payload = advancedPayload(content),
              let startX = number(payload[0]), let startY = number(payload[1]),
              let opacity = payload[2] as? String,
              let movementMilliseconds = number(payload[9]),
              let delayMilliseconds = number(payload[10])
        else { return nil }

        let opacityValues = opacity.split(separator: "-", maxSplits: 1).compactMap { Double($0) }
        let startOpacity = CGFloat(min(max(opacityValues.first ?? 1, 0), 1))
        let endOpacity = CGFloat(min(
            max(opacityValues.dropFirst().first ?? Double(startOpacity), 0),
            1
        ))
        let trajectory = payload.count > 14 ? (payload[14] as? String)
            .flatMap(parseTrajectory) : nil
        let positions: [CGPoint]
        if let trajectory, !trajectory.isEmpty {
            positions = trajectory
        } else if let endX = number(payload[7]), let endY = number(payload[8]) {
            positions = [
                CGPoint(x: CGFloat(startX), y: CGFloat(startY)),
                CGPoint(x: CGFloat(endX), y: CGFloat(endY)),
            ]
        } else {
            positions = [CGPoint(x: CGFloat(startX), y: CGFloat(startY))]
        }
        return DanmakuAdvancedMotion(
            positions: positions,
            motionDuration: max(movementMilliseconds / 1000, 0.001),
            motionDelay: max(delayMilliseconds / 1000, 0),
            startOpacity: startOpacity,
            endOpacity: endOpacity,
            rotateAroundZ: boolean(payload[5]),
            rotateAroundY: boolean(payload[6])
        )
    }

    private func number(_ value: Any) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String, let number = Double(string) { return number }
        return nil
    }

    private func boolean(_ value: Any) -> Bool {
        if let value = value as? Bool { return value }
        return (value as? NSNumber)?.boolValue ?? false
    }

    private func parseTrajectory(_ path: String) -> [CGPoint] {
        let expression =
            #"[MmLl]\\s*(-?(?:\\d+(?:\\.\\d*)?|\\.\\d+))\\s*,\\s*(-?(?:\\d+(?:\\.\\d*)?|\\.\\d+))"#
        guard let regex = try? NSRegularExpression(pattern: expression) else { return [] }
        let range = NSRange(path.startIndex..., in: path)
        return regex.matches(in: path, range: range).compactMap { match in
            guard let xRange = Range(match.range(at: 1), in: path), let yRange = Range(
                match.range(at: 2),
                in: path
            ),
                let x = Double(path[xRange]), let y = Double(path[yRange])
            else { return nil }
            return CGPoint(x: CGFloat(x), y: CGFloat(y))
        }
    }
}

/// Renders an exterior alpha-mask outline, rather than stroking every glyph path.
private final class DanmakuOutlinedLabel: UILabel {
    var outlineWidth: CGFloat = 0
    var outlineColor: UIColor = .black
    private static let outlineContext = CIContext(options: nil)
    private var cachedOutline: UIImage?
    var emoticonLoadTask: Task<Void, Never>?

    func invalidateOutlineCache() {
        cachedOutline = nil
    }

    override func drawText(in rect: CGRect) {
        guard outlineWidth > 0, let text = attributedText, rect.width > 0, rect.height > 0 else {
            super.drawText(in: rect)
            return
        }

        let canvas = CGRect(origin: .zero, size: bounds.size)
        if let cachedOutline {
            cachedOutline.draw(in: canvas)
            super.drawText(in: rect)
            return
        }

        let maskText = NSMutableAttributedString(attributedString: text)
        maskText.addAttribute(
            .foregroundColor,
            value: UIColor.white,
            range: NSRange(location: 0, length: maskText.length)
        )
        // Use UILabel itself for the mask. NSAttributedString.draw(in:) bypasses
        // UILabel's alignment and baseline layout, which‘ shifts centered text.
        let mask = UIGraphicsImageRenderer(size: canvas.size).image { _ in
            let maskLabel = UILabel(frame: canvas)
            maskLabel.attributedText = maskText
            maskLabel.textAlignment = textAlignment
            maskLabel.numberOfLines = numberOfLines
            maskLabel.lineBreakMode = lineBreakMode
            maskLabel.backgroundColor = .clear
            maskLabel.layer.render(in: UIGraphicsGetCurrentContext()!)
        }
        guard let input = CIImage(image: mask),
              let morphology = CIFilter(name: "CIMorphologyMaximum"),
              let colorMatrix = CIFilter(name: "CIColorMatrix")
        else {
            super.drawText(in: rect)
            return
        }

        morphology.setValue(input, forKey: kCIInputImageKey)
        morphology.setValue(outlineWidth * UIScreen.main.scale, forKey: kCIInputRadiusKey)
        guard let expanded = morphology.outputImage?.cropped(to: input.extent) else {
            super.drawText(in: rect)
            return
        }
        colorMatrix.setValue(expanded, forKey: kCIInputImageKey)
        colorMatrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputRVector")
        colorMatrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputGVector")
        colorMatrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBVector")
        colorMatrix.setValue(
            CIVector(x: 0, y: 0, z: 0, w: outlineColor.alphaComponent),
            forKey: "inputAVector"
        )
        colorMatrix.setValue(
            CIVector(x: outlineColor.redComponent, y: outlineColor.greenComponent,
                     z: outlineColor.blueComponent, w: 0),
            forKey: "inputBiasVector"
        )
        if let image = colorMatrix.outputImage,
           let cgImage = Self.outlineContext.createCGImage(image, from: image.extent)
        {
            let outline = UIImage(cgImage: cgImage, scale: mask.scale, orientation: .up)
            cachedOutline = outline
            outline.draw(in: canvas)
        }
        super.drawText(in: rect)
    }
}

private extension LiveDanmakuEmoticon {
    func renderSize(font: UIFont) -> CGSize {
        let aspectRatio = min(max(width / max(height, 1), 0.25), 4)
        return CGSize(width: ceil(font.pointSize * aspectRatio), height: ceil(font.pointSize))
    }
}

private extension UIColor {
    var redComponent: CGFloat { var red: CGFloat = 0; getRed(
        &red,
        green: nil,
        blue: nil,
        alpha: nil
    ); return red }
    var greenComponent: CGFloat { var green: CGFloat = 0; getRed(
        nil,
        green: &green,
        blue: nil,
        alpha: nil
    ); return green }
    var blueComponent: CGFloat { var blue: CGFloat = 0; getRed(
        nil,
        green: nil,
        blue: &blue,
        alpha: nil
    ); return blue }
    var alphaComponent: CGFloat { var alpha: CGFloat = 0; getRed(
        nil,
        green: nil,
        blue: nil,
        alpha: &alpha
    ); return alpha }
}

final class DanmakuUIKitOverlay: UIView {
    private let engine: DanmakuEngine
    private var displayLink: CADisplayLink?
    private var timeProvider: (() -> Double)?
    private var isPlayingProvider: (() -> Bool)?
    private var rateProvider: (() -> Double)?
    private var seekRevisionProvider: (() -> Int)?
    private var isFullscreen = false
    private var labels: [Int64: DanmakuOutlinedLabel] = [:]
    private var reusePool: [DanmakuOutlinedLabel] = []
    private var lastRate = 1.0
    private var lastSeekRevision = 0
    private var appliedConfig: DanmakuEngineConfig
    private var lastLaidOutSize: CGSize = .zero
    private var installedWindowStamp: DanmakuWindowStamp?
    private var installedLiveIDs: [Int64] = []
    private var installedKeywords: [String] = []
    private var isLive = false

    init(config: DanmakuEngineConfig) {
        appliedConfig = config.clamped(); engine = DanmakuEngine(config: config); super
            .init(frame: .zero); isUserInteractionEnabled = false; clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { displayLink?.invalidate() }

    func configure(
        player: PlaybackSession,
        elements: [Bilibili_Community_Service_Dm_V1_DanmakuElem],
        config: DanmakuEngineConfig,
        isFullscreen: Bool
    ) {
        timeProvider = { player.currentTime }; isPlayingProvider = { player.isPlaying
        }; rateProvider = { player.playbackRate }; seekRevisionProvider = {
            player.playbackSeekRevision
        }
        let requiresRebuild = appliedConfig != config.clamped() || self.isFullscreen != isFullscreen
        self.isFullscreen = isFullscreen
        appliedConfig = config.clamped()
        engine.setConfig(config)
        let windowStamp = DanmakuWindowStamp(elements)
        if windowStamp != installedWindowStamp || requiresRebuild {
            engine.installWindow(elements, at: player.currentTime)
            installedWindowStamp = windowStamp
        }
        engine.updateLayout(size: bounds.size, isFullscreen: isFullscreen)
        if displayLink == nil || requiresRebuild {
            rebuild(at: player.currentTime)
            lastSeekRevision = player.playbackSeekRevision
        } else {
            syncLabels(at: player.currentTime, rate: player.playbackRate)
        }
        startDisplayLink()
    }

    func configureLive(
        entries: [LiveDanmakuOverlayEntry], config: DanmakuEngineConfig, isFullscreen: Bool,
        keywords: [String]
    ) {
        let requiresRebuild = !isLive || appliedConfig != config || self
            .isFullscreen != isFullscreen
            || installedKeywords != keywords
        installedKeywords = keywords
        isLive = true
        self.isFullscreen = isFullscreen
        appliedConfig = config
        engine.setConfig(config)
        timeProvider = { ProcessInfo.processInfo.systemUptime }
        isPlayingProvider = { true }
        rateProvider = { 1 }
        seekRevisionProvider = { 0 }
        let time = ProcessInfo.processInfo.systemUptime

        engine.updateLayout(size: bounds.size, isFullscreen: isFullscreen, isLive: true)
        let entryIDs = entries.map(\.id)
        if requiresRebuild || installedLiveIDs != entryIDs {
            engine.installLiveWindow(entries, at: time, isFullscreen: isFullscreen)
            installedLiveIDs = entryIDs
        }
        if requiresRebuild {
            rebuild(at: time)
        } else {
            engine.tick(at: time)
            syncLabels(at: time, rate: 1)
        }
        startDisplayLink()
        displayLink?.isPaused = engine.activeItems.isEmpty
    }

    func stopRendering() {
        displayLink?.invalidate()
        displayLink = nil
        recycleAllLabels()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, bounds.size != lastLaidOutSize,
              let time = timeProvider?() else { return }
        lastLaidOutSize = bounds.size
        engine.updateLayout(size: bounds.size, isFullscreen: isFullscreen, isLive: isLive)
        rebuild(at: time)
        if isLive { displayLink?.isPaused = engine.activeItems.isEmpty }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }; let link = CADisplayLink(
            target: self,
            selector: #selector(step)
        ); link.add(to: .main, forMode: .common); displayLink = link
    }

    @objc private func step(_: CADisplayLink) {
        guard let time = timeProvider?(), let playing = isPlayingProvider?(),
              let rate = rateProvider?(), let seekRevision = seekRevisionProvider?() else { return }
        // Animations intentionally ignore ordinary clock corrections; a seek is the
        // only clock event that reconstructs their screen position.
        let didSeek = seekRevision != lastSeekRevision
        if didSeek || abs(rate - lastRate) > 0.001 { rebuild(at: time) }
        else if playing {
            resumeAnimations()
            engine.tick(at: time)
            syncLabels(at: time, rate: rate)
        }
        if !playing { pauseAnimations() }
        if isLive, engine.activeItems.isEmpty { displayLink?.isPaused = true }
        lastSeekRevision = seekRevision
        lastRate = max(rate, 0.01)
    }

    private func rebuild(at time: Double) {
        engine.rebuild(at: time); recycleAllLabels(); syncLabels(
            at: time,
            rate: max(rateProvider?() ?? 1, 0.01)
        )
    }

    private func syncLabels(at time: Double, rate: Double) {
        let active = engine.activeItems
        let ids = Set(active.map { $0.item.id })
        let expiredLabels = labels.filter { !ids.contains($0.key) }
        for (id, label) in expiredLabels {
            label.emoticonLoadTask?.cancel()
            label.emoticonLoadTask = nil
            label.layer.removeAllAnimations()
            label.removeFromSuperview()
            labels.removeValue(forKey: id)
            reusePool.append(label)
        }
        for activeItem in active {
            let item = activeItem.item
            guard labels[item.id] == nil else { continue }
            let label = dequeueLabel()
            labels[item.id] = label
            addSubview(label)
            configure(label, for: item)
            position(label, for: activeItem, at: time, rate: rate)
        }
    }

    private func dequeueLabel() -> DanmakuOutlinedLabel { reusePool
        .popLast() ?? DanmakuOutlinedLabel()
    }

    private func recycleAllLabels() {
        for label in labels
            .values
        {
            label.emoticonLoadTask?.cancel()
            label.emoticonLoadTask = nil
            label.layer.removeAllAnimations(); label.removeFromSuperview(); reusePool.append(label)
        }; labels.removeAll()
    }

    private func pauseAnimations() {
        for label in labels.values
            where label.layer.speed != 0
        {
            let paused = label.layer.convertTime(
                CACurrentMediaTime(),
                from: nil
            ); label.layer.speed = 0; label.layer.timeOffset = paused
        }
    }

    private func resumeAnimations() {
        for label in labels.values where label.layer.speed == 0 {
            let paused = label.layer.timeOffset
            label.layer.speed = 1
            label.layer.timeOffset = 0
            label.layer.beginTime = 0
            label.layer.beginTime = label.layer
                .convertTime(CACurrentMediaTime(), from: nil) - paused
        }
    }

    private func configure(_ label: DanmakuOutlinedLabel, for item: DanmakuPreparedItem) {
        let config = appliedConfig
        let font = UIFont.systemFont(
            ofSize: item.fontSize * (isFullscreen ? config.fullscreenFontScale / max(
                config.fontScale,
                0.01
            ) : 1),
            weight: config.uiFontWeight
        )
        label.outlineWidth = config.strokeWidth
        label.alpha = isLive ? config.opacity : 1
        let textOpacity = isLive ? 1 : config.opacity
        label.outlineColor = UIColor.black.withAlphaComponent(textOpacity)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: item.color.withAlphaComponent(textOpacity),
        ]
        label.attributedText = NSAttributedString(
            string: item.text,
            attributes: attributes
        )
        let urls = Set(item.liveSegments.compactMap { segment -> URL? in
            guard case let .emoticon(emoticon) = segment else { return nil }
            return emoticon.url
        })
        if !urls.isEmpty {
            label.attributedText = liveAttributedText(
                item,
                font: font,
                attributes: attributes,
                images: [:]
            )
            label.emoticonLoadTask = Task { [weak label, weak self] in
                var images: [URL: UIImage] = [:]
                for url in urls {
                    let image = await SharedRemoteImageStore.shared.image(for: url)
                    guard !Task.isCancelled else { return }
                    if let image, let label, let self {
                        images[url] = image
                        label.attributedText = liveAttributedText(
                            item, font: font, attributes: attributes, images: images
                        )
                        label.invalidateOutlineCache()
                        label.setNeedsDisplay()
                    }
                }
            }
        }
        label.invalidateOutlineCache()
        label.textAlignment = .center; label.numberOfLines = 1
        if let motion = item.advancedMotion {
            // The payload's two flip flags are rotations around the z and y axes.
            // A 180° z rotation in UIKit is equivalent to flipping both axes;
            // a y rotation flips the horizontal axis.
            var transform = CGAffineTransform.identity
            if motion.rotateAroundZ { transform = transform.rotated(by: .pi) }
            if motion.rotateAroundY { transform = transform.scaledBy(x: -1, y: 1) }
            label.transform = transform
            label.layer.anchorPoint = CGPoint(x: 0, y: 0)
        } else {
            label.transform = .identity
            label.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        }
        let textSize = label.attributedText?.size() ?? .zero
        let padding = max(4, ceil(config.strokeWidth * 2))
        label.bounds = CGRect(
            x: 0,
            y: 0,
            width: ceil(textSize.width) + padding * 2,
            height: max(ceil(textSize.height) + padding * 2, 1)
        )
    }

    private func liveAttributedText(
        _ item: DanmakuPreparedItem, font: UIFont,
        attributes: [NSAttributedString.Key: Any], images: [URL: UIImage]
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        for segment in item.liveSegments {
            switch segment {
            case let .text(text):
                result.append(NSAttributedString(string: text, attributes: attributes))
            case let .emoticon(emoticon):
                let size = emoticon.renderSize(font: font)
                let attachment = NSTextAttachment()
                attachment.bounds = CGRect(
                    x: 0, y: (font.capHeight - size.height) / 2, width: size.width,
                    height: size.height
                )
                attachment.image = UIGraphicsImageRenderer(size: size).image { _ in
                    if let url = emoticon.url, let image = images[url], image.size.width > 0,
                       image.size.height > 0
                    {
                        let scale = min(
                            size.width / image.size.width,
                            size.height / image.size.height
                        )
                        let fitted = CGSize(
                            width: image.size.width * scale,
                            height: image.size.height * scale
                        )
                        image.draw(in: CGRect(
                            x: (size.width - fitted.width) / 2,
                            y: (size.height - fitted.height) / 2,
                            width: fitted.width, height: fitted.height
                        ))
                    } else {
                        let text = emoticon.placeholder as NSString
                        let natural = text.size(withAttributes: attributes)
                        let scale = min(
                            1,
                            size.width / max(natural.width, 1),
                            size.height / max(natural.height, 1)
                        )
                        var fallback = attributes
                        fallback[.font] = font.withSize(font.pointSize * scale)
                        let fitted = text.size(withAttributes: fallback)
                        text.draw(at: CGPoint(
                            x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2
                        ), withAttributes: fallback)
                    }
                }
                let run = NSMutableAttributedString(attachment: attachment)
                run.addAttributes(attributes, range: NSRange(location: 0, length: run.length))
                result.append(run)
            }
        }
        return result
    }

    private func position(
        _ label: DanmakuOutlinedLabel,
        for active: DanmakuActiveItem,
        at time: Double,
        rate: Double
    ) {
        label.layer.removeAllAnimations(); label.layer.speed = 1; label.layer.timeOffset = 0
        let item = active.item; let y = active.topY + active.lineHeight / 2
        if let motion = item.advancedMotion {
            positionAdvanced(label, motion: motion, item: item, at: time, rate: rate)
            return
        }
        guard item.kind == .scroll else { label.center = CGPoint(x: bounds.midX, y: y); return }
        let progress = min(max((time - item.appearTime) / item.duration, 0), 1)
        let rightEdge = bounds.width + (isLive ? 2 : 0)
        let start = rightEdge + label.bounds.width / 2 - (rightEdge + label.bounds.width) * progress
        let end = -label.bounds.width / 2
        label.center = CGPoint(x: end, y: y)
        let animation = CABasicAnimation(keyPath: "position.x"); animation
            .fromValue = start; animation.toValue = end; animation
            .duration = max((1 - progress) * item.duration / rate, 0.001); animation
            .timingFunction = CAMediaTimingFunction(name: .linear)
        label.layer.add(animation, forKey: "danmaku.scroll")
    }

    private func positionAdvanced(
        _ label: DanmakuOutlinedLabel,
        motion: DanmakuAdvancedMotion,
        item: DanmakuPreparedItem,
        at time: Double,
        rate: Double
    ) {
        let elapsed = min(max(time - item.appearTime, 0), item.duration)
        let positions = motion.positions
        guard let last = positions.last else { return }
        let duration = max(item.duration, 0.001)
        let effectiveOpacity = CGFloat(appliedConfig.opacity)
        let opacityAtElapsed = advancedOpacity(motion, elapsed: elapsed, lifetime: duration) *
            effectiveOpacity
        label.alpha = opacityAtElapsed
        label.layer.position = advancedPosition(motion, elapsed: elapsed)

        let remaining = max(duration - elapsed, 0.001)
        let positionAnimation = CAKeyframeAnimation(keyPath: "position")
        positionAnimation.values = advancedAnimationPositions(motion, from: elapsed)
            .map(NSValue.init(cgPoint:))
        positionAnimation.keyTimes = advancedAnimationKeyTimes(
            motion,
            from: elapsed,
            lifetime: duration
        ).map(NSNumber.init(value:))
        positionAnimation.duration = remaining / rate
        positionAnimation.timingFunctions = [CAMediaTimingFunction(name: .linear)]
        positionAnimation.fillMode = .forwards
        positionAnimation.isRemovedOnCompletion = false
        label.layer.add(positionAnimation, forKey: "danmaku.advanced.position")

        let opacityAnimation = CABasicAnimation(keyPath: "opacity")
        opacityAnimation.fromValue = opacityAtElapsed
        opacityAnimation.toValue = motion.endOpacity * effectiveOpacity
        opacityAnimation.duration = remaining / rate
        opacityAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
        opacityAnimation.fillMode = .forwards
        opacityAnimation.isRemovedOnCompletion = false
        label.layer.add(opacityAnimation, forKey: "danmaku.advanced.opacity")
        // Keep the model layer at its final state while the presentation layer
        // follows the replayed animation after seeks and configuration updates.
        label.layer.position = last
        label.layer.opacity = Float(motion.endOpacity * effectiveOpacity)
    }

    private func advancedPosition(_ motion: DanmakuAdvancedMotion, elapsed: Double) -> CGPoint {
        let points = motion.positions
        guard points.count > 1 else { return points[0] }
        let progress = min(max((elapsed - motion.motionDelay) / motion.motionDuration, 0), 1)
        let scaled = progress * Double(points.count - 1)
        let index = min(Int(scaled), points.count - 2)
        let fraction = CGFloat(scaled - Double(index))
        let start = points[index]; let end = points[index + 1]
        return CGPoint(
            x: start.x + (end.x - start.x) * fraction,
            y: start.y + (end.y - start.y) * fraction
        )
    }

    private func advancedOpacity(_ motion: DanmakuAdvancedMotion, elapsed: Double,
                                 lifetime: Double) -> CGFloat
    {
        let progress = min(max(elapsed / max(lifetime, 0.001), 0), 1)
        return motion.startOpacity + (motion.endOpacity - motion.startOpacity) * CGFloat(progress)
    }

    private func advancedAnimationPositions(_ motion: DanmakuAdvancedMotion,
                                            from elapsed: Double) -> [CGPoint]
    {
        let current = advancedPosition(motion, elapsed: elapsed)
        let startOfMotion = motion.motionDelay
        let endOfMotion = motion.motionDelay + motion.motionDuration
        if elapsed < startOfMotion { return [
            current,
            motion.positions.first!,
            motion.positions.last!,
            motion.positions.last!,
        ] }
        if elapsed < endOfMotion {
            let remainingPoints = max(2, motion.positions.count)
            let samples = (0 ..< remainingPoints).map { index -> CGPoint in
                advancedPosition(
                    motion,
                    elapsed: elapsed + (endOfMotion - elapsed) * Double(index) /
                        Double(remainingPoints - 1)
                )
            }
            return (samples.isEmpty ? [current, motion.positions.last!] : samples) +
                [motion.positions.last!]
        }
        return [current, motion.positions.last!]
    }

    private func advancedAnimationKeyTimes(
        _ motion: DanmakuAdvancedMotion,
        from elapsed: Double,
        lifetime: Double
    ) -> [Double] {
        let remaining = max(lifetime - elapsed, 0.001)
        let startOfMotion = motion.motionDelay
        let endOfMotion = motion.motionDelay + motion.motionDuration
        if elapsed < startOfMotion {
            let delayFraction = min(max((startOfMotion - elapsed) / remaining, 0), 1)
            let endFraction = min(max((endOfMotion - elapsed) / remaining, delayFraction), 1)
            return [0, delayFraction, endFraction, 1]
        }
        if elapsed < endOfMotion {
            let count = max(2, motion.positions.count)
            let endFraction = min(max((endOfMotion - elapsed) / remaining, 0), 1)
            return (0 ..< count).map { Double($0) / Double(count - 1) * endFraction } + [1]
        }
        return [0, 1]
    }
}

struct DanmakuOverlayView: UIViewRepresentable {
    let player: PlaybackSession
    let elements: [Bilibili_Community_Service_Dm_V1_DanmakuElem]
    let config: DanmakuEngineConfig
    let isFullscreen: Bool

    func makeUIView(context _: Context)
        -> DanmakuUIKitOverlay { DanmakuUIKitOverlay(config: config) }
    func updateUIView(_ uiView: DanmakuUIKitOverlay, context _: Context) {
        uiView.isHidden = !config.isEnabled; guard config.isEnabled
        else { return }; uiView.configure(
            player: player,
            elements: elements,
            config: config,
            isFullscreen: isFullscreen
        )
    }

    static func dismantleUIView(_ uiView: DanmakuUIKitOverlay, coordinator _: ()) {
        uiView.stopRendering()
    }
}

struct LiveDanmakuOverlayView: UIViewRepresentable {
    let keywords: [String]
    let entries: [LiveDanmakuOverlayEntry]
    let config: DanmakuEngineConfig
    let isFullscreen: Bool

    func makeUIView(context _: Context) -> DanmakuUIKitOverlay {
        DanmakuUIKitOverlay(config: config)
    }

    func updateUIView(_ uiView: DanmakuUIKitOverlay, context _: Context) {
        uiView.configureLive(
            entries: entries,
            config: config,
            isFullscreen: isFullscreen,
            keywords: keywords
        )
    }

    static func dismantleUIView(_ uiView: DanmakuUIKitOverlay, coordinator _: ()) {
        uiView.stopRendering()
    }
}

private extension UIColor {
    convenience init(rgb: Int) { self.init(
        red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255,
        alpha: 1
    ) }
}

private extension Array {
    func partitioningIndex(where predicate: (Element) -> Bool)
        -> Int
    { var low = 0; var high = count; while low <
        high {
            let mid = (low + high) / 2; if predicate(self[mid]) { high = mid }
            else { low = mid + 1 }
        }; return low
    }
}

#if DEBUG
    #Preview {
        DanmakuOverlayView(
            player: PlaybackSession(), elements: PreviewSamples.danmaku,
            config: DanmakuEngineConfig(), isFullscreen: false
        )
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(.black)
    }
#endif
