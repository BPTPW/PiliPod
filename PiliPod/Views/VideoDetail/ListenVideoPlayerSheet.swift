import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// A music-detail presentation backed by the video's existing player session.
struct ListenVideoPlayerSheet: View {
    let player: PlaybackSession
    let coverURL: URL?
    let title: String
    let artist: String
    let segments: [ProgressSegment]
    let onDismiss: () -> Void
    let onTogglePlayPause: () -> Void
    let onSeek: (TimeInterval) -> Void
    var onPreviousTrack: (() -> Void)? = nil
    var onNextTrack: (() -> Void)? = nil
    var trackCID = 0
    var isSmartMixing = false
    var incomingTrack: AudioAnalysisRecord?
    var smartMix: SmartMixEngine?

    @State private var systemVolume = SystemVolumeController()
    @State private var volume: Double = 0.5
    #if canImport(UIKit)
        @State private var artwork: LoadedArtwork?

        private struct LoadedArtwork {
            let url: URL
            let image: UIImage
            let palette: AmbientPalette
        }
    #endif
    @State private var dismissalOffset: CGFloat = 0
    @State private var isDismissing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismissPresentation

    private var snapshot: PlayerUIPlaybackSnapshot { player.uiSnapshot }
    private var isPlaying: Bool { smartMix?.displayedPlayer?.isPlaying ?? snapshot.isPlaying }
    private var displayedTitle: String { incomingTrack?.title ?? title }
    private var displayedArtist: String { incomingTrack?.artist ?? artist }
    private var displayedCoverURL: URL? {
        if let incomingTrack { return URL(string: incomingTrack.cover) }
        return coverURL
    }

    private var supportsRealtimeEnergy: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    static var presentationBackground: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 99 / 255, green: 99 / 255, blue: 102 / 255), // 固定对应 Gray2
                Color(red: 58 / 255, green: 58 / 255, blue: 60 / 255), // 固定对应 Gray4
                Color(red: 72 / 255, green: 72 / 255, blue: 74 / 255), // 固定对应 Gray3
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ListenVideoDrawerSurface(
                    background: background,
                    topCornerRadius: 62
                )
                .frame(
                    width: geo.size.width,
                    height: geo.size.height + geo.safeAreaInsets.top
                )
                .offset(y: -geo.safeAreaInsets.top)

                let maximumArtworkSide = max(1, min(geo.size.width - 56, 360))
                let artworkSide = maximumArtworkSide * (isPlaying ? 1 : 0.88)

                VStack(spacing: 0) {
                    Spacer(minLength: max(geo.safeAreaInsets.top + 10, 34))

                    Button(action: requestDismissal) {
                        Capsule(style: .continuous)
                            .fill(.white.opacity(0.38))
                            .frame(width: 36, height: 5)
                            .frame(width: 72, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭听视频")

                    Spacer(minLength: 24)

                    ZStack {
                        Color.clear

                        coverArtwork
                            .frame(width: artworkSide, height: artworkSide)
                    }
                    .frame(width: maximumArtworkSide, height: maximumArtworkSide)
                    .animation(
                        reduceMotion
                            ? .easeOut(duration: 0.18)
                            : .spring(response: 0.58, dampingFraction: 0.56),
                        value: isPlaying
                    )

                    Spacer(minLength: 28)

                    VStack(alignment: .leading, spacing: 7) {
                        MarqueeTitle(text: displayedTitle)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(Color.white)

                        Text(displayedArtist.isEmpty ? "--" : displayedArtist)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.56))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 28)

                    TimelineView(.animation(minimumInterval: 1 / 20, paused: incomingTrack == nil)) { _ in
                        ListenVideoProgressControl(
                            currentTime: incomingTrack == nil ? snapshot.currentTime : (smartMix?.incomingTime ?? 0),
                            duration: incomingTrack?.duration ?? snapshot.duration,
                            bufferedUntil: incomingTrack?.duration ?? snapshot.bufferedUntil,
                            segments: incomingTrack == nil ? segments : [],
                            showsSmartMixing: isSmartMixing,
                            trackCID: incomingTrack?.cid ?? trackCID,
                            onSeek: onSeek
                        )
                    }
                    .frame(width: maximumArtworkSide)
                    .padding(.top, 25)

                    HStack(spacing: 48) {
                        Button {
                            onPreviousTrack?()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 25, weight: .semibold))
                        }
                        .disabled(onPreviousTrack == nil)
                        .opacity(onPreviousTrack == nil ? 0.45 : 1)
                        .accessibilityLabel("上一曲")

                        ListenVideoPlayPauseButton(
                            isPlaying: isPlaying,
                            action: onTogglePlayPause
                        )

                        Button {
                            onNextTrack?()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 25, weight: .semibold))
                        }
                        .disabled(onNextTrack == nil)
                        .opacity(onNextTrack == nil ? 0.45 : 1)
                        .accessibilityLabel("下一曲")
                    }
                    .foregroundStyle(Color.white)
                    .padding(.top, 36)

                    ListenVideoVolumeControl(volume: $volume)
                        .padding(.horizontal, 28)
                        .padding(.top, 36)

                    Spacer(minLength: max(geo.safeAreaInsets.bottom, 20))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            }
            .contentShape(Rectangle())
            .simultaneousGesture(dismissGesture(height: geo.size.height))
            .overlay(alignment: .topLeading) {
                if player.listenVideoAudioDebugEnabled {
                    ListenVideoAudioDebugOverlay(
                        levels: player.listenVideoBandLevels,
                        snapshot: snapshot,
                        audio: player.listenVideoAudioDiagnostics,
                        supportsRealtimeEnergy: supportsRealtimeEnergy,
                        energyEnabled: player.listenVideoAudioEnergyEnabled
                    )
                    .padding(.top, max(geo.safeAreaInsets.top + 12, 46))
                    .padding(.leading, 14)
                }
            }
            .offset(y: dismissalOffset)
        }
        .ignoresSafeArea(edges: .top)
        .onAppear {
            volume = systemVolume.currentVolume
        }
        #if canImport(UIKit)
            .task(id: displayedCoverURL) {
                await loadArtwork(for: displayedCoverURL)
            }
        #endif
    }

    @ViewBuilder
    private var coverArtwork: some View {
        #if canImport(UIKit)
            if let artwork {
                ListenVideoArtwork(image: artwork.image, addsShadow: isPlaying)
                    .id(artwork.url)
                    .transition(.opacity)
            }
        #endif
    }

    private var background: some View {
        #if canImport(UIKit)
            let palette = artwork?.palette ?? AmbientPalette.fallback
        #else
            let palette = AmbientPalette.fallback
        #endif
        return ListenVideoDynamicBackground(
            palette: palette,
            levels: incomingTrack == nil ? player.listenVideoBandLevels : (smartMix?.incomingLevels ?? .init()),
            isPlaying: isPlaying && (incomingTrack != nil || !snapshot.isBuffering)
        )
    }

    #if canImport(UIKit)
        private func loadArtwork(for url: URL?) async {
            guard artwork?.url != url else { return }
            let loadedArtwork: LoadedArtwork?
            if let url, let image = await SharedRemoteImageStore.shared.image(for: url) {
                loadedArtwork = LoadedArtwork(
                    url: url,
                    image: image,
                    palette: ArtworkPaletteAnalyzer.palette(from: image) ?? .fallback
                )
            } else {
                loadedArtwork = nil
            }

            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: reduceMotion ? 0.18 : 0.45)) {
                artwork = loadedArtwork
            }
        }
    #endif

    private func dismissGesture(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard value.translation.height > 0,
                      value.translation.height > abs(value.translation.width)
                else { return }
                dismissalOffset = value.translation.height
            }
            .onEnded { value in
                let shouldDismiss = value.translation.height > height * 0.22
                    || value.predictedEndTranslation.height > height * 0.32

                guard shouldDismiss else {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        dismissalOffset = 0
                    }
                    return
                }

                finishDismissal(from: dismissalOffset, height: height)
            }
    }

    private func requestDismissal() {
        finishDismissal(from: dismissalOffset, height: UIScreen.main.bounds.height)
    }

    private func finishDismissal(from currentOffset: CGFloat, height: CGFloat) {
        guard !isDismissing else { return }
        isDismissing = true

        let remainingDistance = max(height - currentOffset, 0)
        let duration = max(0.12, min(0.28, 0.28 * remainingDistance / max(height, 1)))

        withAnimation(.easeOut(duration: duration)) {
            dismissalOffset = height
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            onDismiss()
            dismissPresentation()
        }
    }
}

private struct ListenVideoAudioDebugOverlay: View {
    let levels: ListenVideoBandLevels
    let snapshot: PlayerUIPlaybackSnapshot
    let audio: ListenVideoAudioDiagnostics

    let supportsRealtimeEnergy: Bool
    let energyEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("背景调试")
                .font(.system(size: 11, weight: .semibold))

            Group {
                Text(snapshot.isAudioOnlyHLS ? "纯音频 HLS" : "纯音频流未就绪")
                if !supportsRealtimeEnergy {
                    Text("当前播放不支持实时音频能量")
                } else if !energyEnabled {
                    Text("背景随音乐闪烁已关闭")
                } else {
                    bandMeter("高频", level: levels.high, tint: .white)
                    bandMeter("中频", level: levels.mid, tint: .cyan)
                    bandMeter("低频", level: levels.low, tint: .purple)
                    if let sampleRate = audio.sampleRate, let channelCount = audio.channelCount {
                        Text("PCM \(sampleRate.formatted(.number.grouping(.never))) Hz · \(channelCount) 声道")
                        Text("已分析 \(audio.bufferCount) 个音频缓冲区")
                    }
                    if snapshot.isBuffering {
                        Text("音频缓冲中")
                    } else if !snapshot.isPlaying {
                        Text("已暂停")
                    } else if audio.bufferCount == 0 {
                        Text("等待音频样本")
                    } else {
                        if let offset = audio.sampleOffset {
                            Text("采样偏差 \(offset.formatted(.number.precision(.fractionLength(2)))) 秒")
                        } else {
                            Text("音频样本暂未更新")
                        }
                        Text("分析预读 \(audio.secondsAhead.formatted(.number.precision(.fractionLength(2)))) 秒")
                    }
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white.opacity(0.76))
        }
        .font(.system(size: 11))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 250)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
    }

    private func bandMeter(_ title: LocalizedStringKey, level: Float, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .frame(minWidth: 34, alignment: .leading)
            ProgressView(value: Double(level))
                .progressViewStyle(.linear)
                .tint(tint)
                .accessibilityLabel(Text(title))
        }
    }
}

private struct ListenVideoPlayPauseButton: View {
    let isPlaying: Bool
    let action: () -> Void

    @State private var scale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: animateToggle) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 42, weight: .semibold))
                .frame(width: 64, height: 64)
                .scaleEffect(scale)
                .contentTransition(.identity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "暂停" : "播放")
    }

    private func animateToggle() {
        withAnimation(.easeIn(duration: 0.12)) {
            scale = 0.5
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            action()
            withAnimation(
                reduceMotion
                    ? .easeOut(duration: 0.16)
                    : .spring(response: 0.32, dampingFraction: 0.56)
            ) {
                scale = 1
            }
        }
    }
}

private struct ListenVideoDrawerSurface<Background: View>: View {
    let background: Background
    let topCornerRadius: CGFloat

    var body: some View {
        background
            .clipShape(TopRoundedRectangle(cornerRadius: topCornerRadius))
    }
}

private struct ListenVideoDynamicBackground: View, Animatable {
    private var palette: AmbientPalette
    let levels: ListenVideoBandLevels
    let isPlaying: Bool

    @State private var flowClock = FlowClock()
    @State private var settleUntil: Date?
    @State private var pauseShade = PulseTransition()
    @State private var lowPulse = PulseTransition()
    @State private var midPulse = PulseTransition()
    @State private var highPulse = PulseTransition()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    init(palette: AmbientPalette, levels: ListenVideoBandLevels, isPlaying: Bool) {
        self.palette = palette == .fallback ? Self.fallbackPalette : palette
        self.levels = levels
        self.isPlaying = isPlaying
    }

    typealias RGB = AnimatablePair<Double, AnimatablePair<Double, Double>>
    typealias PaletteRow = AnimatablePair<RGB, RGB>

    var animatableData: AnimatablePair<PaletteRow, PaletteRow> {
        get {
            AnimatablePair(
                PaletteRow(Self.components(of: palette.topLeading), Self.components(of: palette.topTrailing)),
                PaletteRow(Self.components(of: palette.bottomLeading), Self.components(of: palette.bottomTrailing))
            )
        }
        set {
            palette = AmbientPalette(
                topLeading: Self.color(from: newValue.first.first),
                topTrailing: Self.color(from: newValue.first.second),
                bottomLeading: Self.color(from: newValue.second.first),
                bottomTrailing: Self.color(from: newValue.second.second)
            )
        }
    }

    private static func components(of color: AmbientColor) -> RGB {
        RGB(color.red, AnimatablePair(color.green, color.blue))
    }

    private static func color(from components: RGB) -> AmbientColor {
        AmbientColor(red: components.first, green: components.second.first, blue: components.second.second)
    }

    private var isAnimating: Bool { !reduceMotion && isPlaying }

    var body: some View {
        let colors = BackgroundColors(palette: palette)

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !flowClock.isRunning && settleUntil == nil)) {
            context in
            let phase = flowClock.phase(at: context.date)
            let low = lowPulse.value(at: context.date)
            let mid = midPulse.value(at: context.date)
            let high = highPulse.value(at: context.date)
            let horizontalFlow = Float(sin(phase * 0.72))
            let verticalFlow = Float(cos(phase * 0.56))
            let edgeFlow = Float(sin(phase * 0.46 + 0.9))
            let points: [SIMD2<Float>] = [
                SIMD2<Float>(0, 0),
                SIMD2<Float>(0.52 + edgeFlow * 0.20, 0),
                SIMD2<Float>(1, 0),
                SIMD2<Float>(0, 0.48 - verticalFlow * 0.19),
                SIMD2<Float>(
                    0.49 + horizontalFlow * (0.22 + Float(low) * 0.07),
                    0.51 + verticalFlow * (0.18 + Float(low) * 0.05)
                ),
                SIMD2<Float>(1, 0.49 + edgeFlow * 0.20),
                SIMD2<Float>(0, 1),
                SIMD2<Float>(0.50 - horizontalFlow * 0.20, 1),
                SIMD2<Float>(1, 1),
            ]

            MeshGradient(
                width: 3,
                height: 3,
                points: points,
                colors: colors.mesh(points: points, phase: phase, low: low, mid: mid, high: high)
            )
            .scaleEffect(1.10)
            .blur(radius: 42, opaque: true)
            .overlay(Color.black.opacity(0.24 + pauseShade.value(at: context.date)))
            .clipped()
            .overlay {
                if let ditherTile = Self.ditherTile {
                    Image(decorative: ditherTile, scale: displayScale)
                        .resizable(resizingMode: .tile)
                        .interpolation(.none)
                        .opacity(0.028)
                        .blendMode(.overlay)
                }
            }
            .drawingGroup(opaque: true, colorMode: .extendedLinear)
            .allowsHitTesting(false)
        }
        .onChange(of: levels) { _, levels in
            guard isAnimating, flowClock.isRunning else { return }
            let now = Date()
            lowPulse.update(levels.low, at: now)
            midPulse.update(levels.mid, at: now)
            highPulse.update(levels.high, at: now)
        }
        .onChange(of: isAnimating, initial: true) { _, animating in
            let now = Date()
            flowClock.setRunning(animating, at: now)
            if animating {
                settleUntil = nil
                pauseShade.move(to: 0, at: now, duration: 0.38)
                lowPulse.update(levels.low, at: now)
                midPulse.update(levels.mid, at: now)
                highPulse.update(levels.high, at: now)
            } else {
                let duration = 0.8
                pauseShade.move(to: 0.035, at: now, duration: duration)
                lowPulse.settle(at: now, duration: duration)
                midPulse.settle(at: now, duration: duration)
                highPulse.settle(at: now, duration: duration)
                settleUntil = now.addingTimeInterval(duration)
            }
        }
        .task(id: settleUntil) {
            guard let deadline = settleUntil else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                guard settleUntil == deadline else { return }
                settleUntil = nil
            } catch {
                return
            }
        }
    }

    // A fixed tile sampled at device-pixel scale keeps the noise still as the colors move.
    private static let ditherTile: CGImage? = {
        let side = 128
        var seed: UInt32 = 42
        let pixels = (0 ..< side * side).map { _ -> UInt8 in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return seed >> 31 == 0 ? 0 : 255
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: side,
            height: side,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }()

    private struct FlowClock {
        private var elapsed = 0.0
        private var startedAt: Date?

        var isRunning: Bool { startedAt != nil }

        func phase(at date: Date) -> Double {
            guard let startedAt else { return elapsed }
            return elapsed + max(date.timeIntervalSince(startedAt), 0)
        }

        mutating func setRunning(_ running: Bool, at date: Date) {
            elapsed = phase(at: date)
            startedAt = running ? date : nil
        }
    }

    private struct PulseTransition {
        private var start = Date()
        private var from = 0.0
        private var target = 0.0
        private var duration = 0.24

        mutating func update(_ level: Float, at date: Date) {
            let next = min(pow(max(Double(level), 0), 0.75), 1)
            guard next != target else { return }
            move(to: next, at: date, duration: next > value(at: date) ? 0.04 : 0.24)
        }

        mutating func settle(at date: Date, duration: Double) {
            move(to: value(at: date) * 0.72, at: date, duration: duration)
        }

        mutating func move(to next: Double, at date: Date, duration: Double) {
            from = value(at: date)
            start = date
            target = next
            self.duration = duration
        }

        func value(at date: Date) -> Double {
            let progress = min(max(date.timeIntervalSince(start) / duration, 0), 1)
            return target + (from - target) * pow(1 - progress, 2)
        }
    }

    private struct BackgroundColors {
        let palette: AmbientPalette
        let contrastBoost: Double

        init(palette: AmbientPalette) {
            self.palette = palette
            let source = [palette.topLeading, palette.topTrailing, palette.bottomLeading, palette.bottomTrailing]
            let lumaSpread = Self.spread(source.map(Self.luminance))
            let channelSpread = max(
                Self.spread(source.map(\.red)),
                Self.spread(source.map(\.green)),
                Self.spread(source.map(\.blue))
            )
            contrastBoost = max(1 - max(lumaSpread, channelSpread * 0.65) / 0.26, 0)
        }

        func mesh(points: [SIMD2<Float>], phase: Double, low: Double, mid: Double, high: Double) -> [Color] {
            let centerX = 0.5 + sin(phase * 0.39) * 0.15
            let centerY = 0.5 + sin(phase * 0.31) * 0.12

            return points.map { point in
                let x = Double(point.x) - centerX
                let y = Double(point.y) - centerY
                // Bend the palette around a drifting center. Each vertex samples the
                // resulting flow, so a single cover color can cross the entire mesh.
                let angle = phase * 0.51 + hypot(x, y) * 1.6 + sin(phase * 0.57 + y * 4) * 0.38
                let u = Self.smooth(0.5 + x * cos(angle) - y * sin(angle))
                let v = Self.smooth(0.5 + x * sin(angle) + y * cos(angle))
                let top = Self.mix(palette.topLeading, palette.topTrailing, fraction: u)
                let bottom = Self.mix(palette.bottomLeading, palette.bottomTrailing, fraction: u)
                let tint = Self.mix(top, bottom, fraction: v)

                let base = 0.27 + Self.luminance(tint) * 0.29
                let light = base + (u * 0.35 + (1 - v) * 0.65) * (0.12 + contrastBoost * 0.08)
                let pulse = low * v * 0.33 + mid * u * 0.34 + high * (1 - v) * 0.46
                return Self.shade(tint, brightness: light + (0.84 - light) * pulse)
            }
        }

        private static func smooth(_ value: Double) -> Double {
            let t = min(max(value, 0), 1)
            return t * t * (3 - 2 * t)
        }

        private static func mix(_ start: AmbientColor, _ end: AmbientColor, fraction: Double) -> AmbientColor {
            AmbientColor(
                red: start.red + (end.red - start.red) * fraction,
                green: start.green + (end.green - start.green) * fraction,
                blue: start.blue + (end.blue - start.blue) * fraction
            )
        }

        private static func luminance(_ color: AmbientColor) -> Double {
            color.red * 0.2126 + color.green * 0.7152 + color.blue * 0.0722
        }

        private static func spread(_ values: [Double]) -> Double {
            (values.max() ?? 0) - (values.min() ?? 0)
        }

        private static func shade(_ color: AmbientColor, brightness: Double) -> Color {
            let current = luminance(color)
            let peak = max(color.red, color.green, color.blue)
            let chromaScale = min(
                (1 - brightness) / max(peak - current, 0.001),
                brightness / max(current, 0.001)
            )
            func adjusted(_ component: Double) -> Double {
                brightness + (component - current) * chromaScale
            }
            return Color(.sRGB, red: adjusted(color.red), green: adjusted(color.green), blue: adjusted(color.blue))
        }
    }

    private static let fallbackPalette = AmbientPalette(
        topLeading: AmbientColor(red: 0.38, green: 0.18, blue: 0.30),
        topTrailing: AmbientColor(red: 0.16, green: 0.29, blue: 0.42),
        bottomLeading: AmbientColor(red: 0.12, green: 0.20, blue: 0.26),
        bottomTrailing: AmbientColor(red: 0.30, green: 0.20, blue: 0.16)
    )
}

private struct TopRoundedRectangle: Shape {
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(max(cornerRadius, 0), min(rect.width, rect.height) / 2)
        var path = Path()

        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + radius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + radius),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

#if canImport(UIKit)
    private struct ListenVideoArtwork: View {
        let image: UIImage
        let addsShadow: Bool

        var body: some View {
            GeometryReader { geo in
                let size = fittedSize(for: image.size, in: geo.size)

                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(
                        color: .black.opacity(addsShadow ? 0.28 : 0),
                        radius: addsShadow ? 22 : 0,
                        x: 0,
                        y: addsShadow ? 14 : 0
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

        private func fittedSize(for imageSize: CGSize, in container: CGSize) -> CGSize {
            guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
            let imageRatio = imageSize.width / imageSize.height
            let containerRatio = container.width / max(container.height, 1)
            if imageRatio > containerRatio {
                return CGSize(width: container.width, height: container.width / imageRatio)
            }
            return CGSize(width: container.height * imageRatio, height: container.height)
        }
    }
#endif

private struct ListenVideoProgressControl: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let bufferedUntil: TimeInterval
    let segments: [ProgressSegment]
    let showsSmartMixing: Bool
    let trackCID: Int
    let onSeek: (TimeInterval) -> Void

    @State private var isDragging = false
    @State private var dragProgress: Double?
    @State private var dragStartProgress: Double?

    private var displayedProgress: Double {
        dragProgress ?? normalizedProgress(currentTime, duration: duration)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let scale: CGFloat = isDragging ? 1.055 : 1
            let opacity = isDragging ? 0.9 : 0.28

            VStack(spacing: 5) {
                VideoProgressTrack(
                    width: width,
                    height: isDragging ? 12 : 7,
                    playedProgress: displayedProgress,
                    bufferedProgress: normalizedProgress(bufferedUntil, duration: duration),
                    segments: segments,
                    playedColor: .white.opacity(isDragging ? 0.95 : 0.68),
                    showsKnob: false,
                    bufferedOpacity: isDragging ? 0.5 : 0.34,
                    style: .system,
                    knobOpacity: isDragging ? 1 : 0.86
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .frame(height: 22)

                HStack {
                    Text(formatTime(duration * displayedProgress))
                    Spacer()
                    Text("-\(formatTime(max(duration - duration * displayedProgress, 0)))")
                }
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(opacity))
                .frame(width: width)
                .overlay {
                    Text("智能混音")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                        .opacity(showsSmartMixing ? 1 : 0)
                        .animation(.easeInOut(duration: 0.35), value: showsSmartMixing)
                        .accessibilityHidden(!showsSmartMixing)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(scale)
            .contentShape(Rectangle())
            .gesture(dragGesture(width: width))
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 54)
        .onChange(of: trackCID) { _, _ in
            isDragging = false
            dragProgress = nil
            dragStartProgress = nil
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.76), value: isDragging)
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                }
                let base = dragStartProgress ?? dragProgress ?? normalizedProgress(
                    currentTime,
                    duration: duration
                )
                dragStartProgress = base
                dragProgress = min(max(base + value.translation.width / width, 0), 1)
            }
            .onEnded { value in
                let base = dragStartProgress ?? dragProgress ?? normalizedProgress(
                    currentTime,
                    duration: duration
                )
                let progress = min(max(base + value.translation.width / width, 0), 1)
                dragProgress = nil
                dragStartProgress = nil
                isDragging = false
                guard duration > 0 else { return }
                onSeek(duration * progress)
            }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainingSeconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}

private struct ListenVideoVolumeControl: View {
    @Binding var volume: Double

    @State private var systemVolume = SystemVolumeController()
    @State private var isDragging = false
    @State private var dragStartVolume: Double?

    var body: some View {
        GeometryReader { geo in
            let iconWidth: CGFloat = 18
            let spacing: CGFloat = 13
            let trackWidth = max(1, geo.size.width - iconWidth * 2 - spacing * 2)

            HStack(spacing: spacing) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .frame(width: iconWidth)

                VideoProgressTrack(
                    width: trackWidth,
                    height: isDragging ? 10 : 6,
                    playedProgress: volume,
                    bufferedProgress: 0,
                    segments: [],
                    playedColor: .white.opacity(isDragging ? 0.95 : 0.68),
                    showsKnob: false,
                    bufferedOpacity: isDragging ? 0.5 : 0.34,
                    style: .system,
                    knobOpacity: isDragging ? 1 : 0.82
                )
                .frame(width: trackWidth, height: 22)
                .padding(.vertical, 4)

                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .frame(width: iconWidth)
            }
            .scaleEffect(isDragging ? 1.055 : 1)
            .contentShape(Rectangle())
            .gesture(dragGesture(width: trackWidth))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 32)
        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: isDragging)
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    dragStartVolume = volume
                }
                let base = dragStartVolume ?? volume
                let nextVolume = min(max(base + Double(value.translation.width / width), 0), 1)
                volume = nextVolume
                systemVolume.setVolume(nextVolume)
            }
            .onEnded { _ in
                dragStartVolume = nil
                isDragging = false
            }
    }
}

private struct MarqueeTitle: View {
    let text: String

    var body: some View {
        GeometryReader { geo in
            let estimatedWidth = CGFloat(text.count) * 18
            let isScrollable = estimatedWidth > geo.size.width
            let travel = max(estimatedWidth - geo.size.width, 0)

            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let cycle = 10.0
                let phase = context.date
                    .timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: cycle)
                let progress = min(max((phase - 1) / (cycle - 2), 0), 1)

                Text(text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: isScrollable ? -travel * progress : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: 28)
        .clipped()
        .accessibilityLabel(text)
    }
}

#if DEBUG
    #Preview("Listen Video Debug Overlay") {
        ListenVideoAudioDebugOverlay(
            levels: ListenVideoBandLevels(low: 0.72, mid: 0.48, high: 0.26),
            snapshot: PlayerUIPlaybackSnapshot(currentTime: 18.62, isPlaying: true, isAudioOnlyHLS: true),
            audio: ListenVideoAudioDiagnostics(
                sampleOffset: -0.02, secondsAhead: 0.29, bufferCount: 812, sampleRate: 24_000, channelCount: 1
            ),
            supportsRealtimeEnergy: true, energyEnabled: true
        )
        .padding()
    }

    #Preview("Listen Video Low-Contrast Background") {
        ListenVideoDynamicBackground(
            palette: AmbientPalette(
                topLeading: AmbientColor(red: 0.32, green: 0.34, blue: 0.36),
                topTrailing: AmbientColor(red: 0.34, green: 0.35, blue: 0.36),
                bottomLeading: AmbientColor(red: 0.32, green: 0.33, blue: 0.35),
                bottomTrailing: AmbientColor(red: 0.31, green: 0.33, blue: 0.34)
            ),
            levels: ListenVideoBandLevels(low: 0.62, mid: 0.31, high: 0.25), isPlaying: true
        )
        .ignoresSafeArea()
    }

    #Preview {
        ListenVideoPlayerSheet(
            player: PlaybackSession(), coverURL: URL(string: PreviewSamples.cover),
            title: PreviewSamples.titles[0], artist: PreviewSamples.author,
            segments: PreviewSamples.segments,
            onDismiss: {}, onTogglePlayPause: {}, onSeek: { _ in }
        )
    }
#endif
