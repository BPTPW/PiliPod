import SwiftUI

struct AudioAnalysisPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AudioAnalysisViewModel
    private let isPreview: Bool

    init(model: AudioAnalysisViewModel, isPreview: Bool = false) {
        _model = State(initialValue: model)
        self.isPreview = isPreview
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if model.duration > 0 {
                        playerControls
                        if model.isCachingAudio {
                            ProgressView("正在缓存播放音频")
                                .analysisCard()
                        } else if let progress = model.progress {
                            analysisProgress(progress)
                        }
                        if let message = model.messageKey { statusMessage(message) }
                        timelines
                        if let diagnostics = model.result?.diagnostics {
                            analysisDiagnostics(diagnostics)
                        }
                    } else if model.isCachingAudio {
                        ProgressView("正在缓存播放音频")
                            .analysisCard()
                    } else if let progress = model.progress {
                        analysisProgress(progress)
                    } else {
                        ContentUnavailableView {
                            Label("音频分析", systemImage: "waveform")
                        } description: {
                            if let message = model.messageKey { Text(L10n.key(message)) }
                        } actions: {
                            if model.canRetry {
                                Button("重新分析", action: model.requestAnalysis)
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("音频分析")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task(id: model.analysisRevision) {
            if !isPreview { await model.analyze() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.pause() }
        }
        .onDisappear { model.stop() }
    }

    private var playerControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
                .lineLimit(2)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("播放位置")
                        .foregroundStyle(.secondary)
                    Text(audioAnalysisTime(model.currentTime))
                        .font(.title2.monospacedDigit())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("总时长")
                        .foregroundStyle(.secondary)
                    Text(formatSegmentTime(model.duration))
                        .font(.title2.monospacedDigit())
                }
            }
            .font(.caption)

            HStack(spacing: 32) {
                playbackButton("后退 10 秒", icon: "gobackward.10") { model.seek(to: model.currentTime - 10) }
                playbackButton(model.isPlaying ? "暂停" : "播放", icon: model.isPlaying ? "pause.fill" : "play.fill") {
                    model.togglePlayback()
                }
                .buttonStyle(.borderedProminent)
                playbackButton("前进 10 秒", icon: "goforward.10") { model.seek(to: model.currentTime + 10) }
            }
            .font(.title3)
            .frame(maxWidth: .infinity)
            .disabled(!model.canPlay)

            let timing = model.result?.timingSection(at: model.currentTime)
            HStack {
                metric("主要 BPM") { bpmValue(model.result?.primaryBPM) }
                Spacer()
                metric("实时 BPM") { bpmValue(timing?.bpm) }
                Spacer()
                metric("每小节拍数") {
                    if let beatsPerBar = timing?.beatsPerBar {
                        Text(beatsPerBar, format: .number)
                    } else {
                        Text("—")
                    }
                }
            }
        }
        .analysisCard()
    }

    private func playbackButton(
        _ title: LocalizedStringKey, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(minWidth: 32, minHeight: 32)
        }
    }

    private func metric(
        _ title: LocalizedStringKey, @ViewBuilder value: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            value().font(.headline.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func bpmValue(_ bpm: Double?) -> Text {
        if let bpm { return Text(bpm, format: .number.precision(.fractionLength(1))) }
        return Text("—")
    }

    private var currentSection: AudioBeatAnalysis.Section? {
        model.result?.section(at: model.currentTime)
    }

    private var currentBeat: Int? {
        model.result?.beatIndex(at: model.currentTime)
    }

    private var timelines: some View {
        let sections = (model.result?.head.sections ?? []) + (model.result?.tail.sections ?? [])
        let head = model.result?.head ?? .init(range: 0..<min(model.duration, 20), sections: [])
        let tail = model.result?.tail ?? .init(range: max(0, model.duration - 20)..<model.duration, sections: [])

        return VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                AudioAnalysisTimeline(
                    title: "总进度", range: 0..<model.duration,
                    sections: sections, waveform: model.waveform, currentTime: model.currentTime,
                    beatIndex: currentBeat, beatsPerBar: currentSection?.beatsPerBar,
                    canSeek: model.canPlay, supportsMarkers: false, onSeek: model.seek(to:)
                )
                HStack(alignment: .top) {
                    boundButton("设为头部结束", value: model.bounds.headEnd, action: model.setHeadEnd)
                        .disabled(!model.canSetHeadEnd)
                    boundButton("设为尾部开始", value: model.bounds.tailStart, action: model.setTailStart)
                        .disabled(!model.canSetTailStart)
                }
                HStack {
                    Button("重新分析", action: model.requestAnalysis)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canRetry)
                    if model.bounds.headEnd != nil || model.bounds.tailStart != nil {
                        Button("恢复自动范围", action: model.resetBounds)
                            .disabled(!model.canRetry)
                    }
                }
                if model.result != nil, sections.isEmpty {
                    statusMessage("首尾未检测到稳定节拍。")
                }
            }
            .analysisCard()

            regionTimeline("头部", region: head)
            regionTimeline("尾部", region: tail)
        }
    }

    private func regionTimeline(_ title: LocalizedStringKey, region: AudioBeatAnalysis.Region) -> some View {
        AudioAnalysisTimeline(
            title: title, range: region.range, sections: region.sections, waveform: model.waveform,
            currentTime: model.currentTime, beatIndex: currentBeat,
            beatsPerBar: currentSection?.beatsPerBar, canSeek: model.canPlay,
            supportsMarkers: true, closingBar: region.closingBar, onSeek: model.seek(to:)
        )
        .analysisCard()
    }

    private func boundButton(_ title: LocalizedStringKey, value: TimeInterval?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(title)
                if let value { Text(audioAnalysisTime(value)).font(.caption.monospacedDigit()) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }

    private func statusMessage(_ key: String) -> some View {
        Text(L10n.key(key)).font(.footnote).foregroundStyle(.secondary)
    }

    private func analysisDiagnostics(_ diagnostics: AudioBeatAnalysis.Diagnostics) -> some View {
        DisclosureGroup("Beat This! small0 · 分析详情") {
            VStack(spacing: 8) {
                LabeledContent("模型原始 BPM") { bpmValue(diagnostics.rawBPM) }
                LabeledContent("补齐节拍", value: diagnostics.insertedBeats.formatted())
                LabeledContent("移除多余节拍", value: diagnostics.removedBeats.formatted())
                if let fallbacks = diagnostics.casmFallbacks {
                    LabeledContent("CASM 节拍回退段数", value: fallbacks.beatPassages.formatted())
                    LabeledContent("CASM 小节首拍回退段数", value: fallbacks.downbeatPassages.formatted())
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .padding(.top, 8)
        }
        .analysisCard()
    }

    private func analysisProgress(_ progress: AudioBeatAnalyzer.Progress) -> some View {
        ProgressView(value: progress.fraction) {
            switch progress.stage {
            case .opening: Text("正在打开本地音频")
            case .decoding: Text("正在解码音频")
            case .inferringBeats: Text("正在本地识别节拍和小节首拍")
            case .findingBeats: Text("正在定位首尾节拍和小节")
            }
        }
        .analysisCard()
    }
}

private struct AudioAnalysisTimeline: View {
    let title: LocalizedStringKey
    let range: Range<TimeInterval>
    let sections: [AudioBeatAnalysis.Section]
    let waveform: AudioAnalysisWaveform?
    let currentTime: TimeInterval
    let beatIndex: Int?
    let beatsPerBar: Int?
    let canSeek: Bool
    let supportsMarkers: Bool
    var closingBar: TimeInterval? = nil
    let onSeek: (TimeInterval) -> Void

    @State private var dragTime: TimeInterval?

    private let analysisColor = Color("BiliPink")
    private let barColor = Color.blue
    private let beatColor = Color.orange

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                if let beatsPerBar {
                    HStack(spacing: 6) {
                        ForEach(0..<beatsPerBar, id: \.self) { index in
                            Circle()
                                .fill(index == beatIndex ? analysisColor : Color.secondary.opacity(0.25))
                                .frame(width: 8, height: 8)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }

            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let position = fraction(dragTime ?? currentTime)
                ZStack(alignment: .leading) {
                    VideoProgressTrack(
                        width: width, height: 28, playedProgress: position, bufferedProgress: 0,
                        segments: highlights,
                        playedColor: .primary.opacity(0.11), showsKnob: false,
                        minimumSegmentWidth: 0
                    )
                    Canvas { context, size in
                        drawWaveform(context, size: size)
                        drawMarkers(context, size: size)
                    }
                    if dragTime != nil || range.contains(currentTime) || currentTime == range.upperBound {
                        Capsule()
                            .fill(.primary)
                            .frame(width: 2, height: 34)
                            .offset(x: min(max(width * position - 1, 0), width - 2))
                    }
                }
                .background(Color.primary.opacity(0.055), in: .capsule)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard canSeek else { return }
                            dragTime = time(at: value.location.x, width: width)
                        }
                        .onEnded { value in
                            defer { dragTime = nil }
                            if canSeek { onSeek(time(at: value.location.x, width: width)) }
                        }
                )
            }
            .frame(height: 36)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: audioAnalysisTime(
                min(max(dragTime ?? currentTime, range.lowerBound), range.upperBound)
            )))
            .accessibilityAdjustableAction { direction in
                guard canSeek else { return }
                switch direction {
                case .increment: onSeek(min(max(currentTime + 1, range.lowerBound), range.upperBound))
                case .decrement: onSeek(max(min(currentTime - 1, range.upperBound), range.lowerBound))
                @unknown default: break
                }
            }

            HStack {
                Text(audioAnalysisTime(range.lowerBound))
                Spacer()
                Text(audioAnalysisTime(range.upperBound))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

        }
    }

    private var highlights: [ProgressSegment] {
        var merged: [Range<TimeInterval>] = []
        for coverage in sections.map(\.range).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let previous = merged.last, coverage.lowerBound <= previous.upperBound {
                merged[merged.count - 1] = previous.lowerBound..<max(previous.upperBound, coverage.upperBound)
            } else {
                merged.append(coverage)
            }
        }
        return merged.map {
            ProgressSegment(
                start: fraction($0.lowerBound), end: fraction($0.upperBound),
                color: analysisColor, opacity: 0.35
            )
        }
    }

    private func drawWaveform(_ context: GraphicsContext, size: CGSize) {
        guard let waveform, !range.isEmpty, !waveform.peaks.isEmpty else { return }
        let columns = max(1, Int(size.width / 3))
        let interval = AudioAnalysisWaveform.interval
        let count = waveform.peaks.count
        var path = Path()
        for column in 0..<columns {
            let left = range.lowerBound + (range.upperBound - range.lowerBound) * Double(column) / Double(columns)
            let right = range.lowerBound + (range.upperBound - range.lowerBound) * Double(column + 1) / Double(columns)
            let first = min(max(Int(left / interval), 0), count - 1)
            let end = min(max(Int(ceil(right / interval)), first + 1), count)
            let peak = waveform.peaks[first..<end].max() ?? 0
            let height = min(sqrt(CGFloat(peak)) * 16, 12)
            let x = size.width * (CGFloat(column) + 0.5) / CGFloat(columns)
            path.move(to: CGPoint(x: x, y: size.height / 2 - height))
            path.addLine(to: CGPoint(x: x, y: size.height / 2 + height))
        }
        context.stroke(path, with: .color(.secondary.opacity(0.6)), lineWidth: 1)
    }

    private func drawMarkers(_ context: GraphicsContext, size: CGSize) {
        guard supportsMarkers else { return }
        var bars = Path()
        var beats = Path()
        for section in sections {
            for beat in section.beats {
                let x = min(max(size.width * fraction(beat.time), 1), size.width - 1)
                if beat.isDownbeat {
                    bars.move(to: CGPoint(x: x, y: 1))
                    bars.addLine(to: CGPoint(x: x, y: size.height - 1))
                }
                beats.move(to: CGPoint(x: x, y: size.height - 12))
                beats.addLine(to: CGPoint(x: x, y: size.height - 2))
            }
        }
        if let closingBar {
            let x = min(max(size.width * fraction(closingBar), 1), size.width - 1)
            bars.move(to: CGPoint(x: x, y: 1))
            bars.addLine(to: CGPoint(x: x, y: size.height - 1))
        }
        context.stroke(beats, with: .color(beatColor), lineWidth: 1)
        context.stroke(bars, with: .color(barColor), lineWidth: 2)
    }

    private func fraction(_ time: TimeInterval) -> Double {
        normalizedProgress(time - range.lowerBound, duration: range.upperBound - range.lowerBound)
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        range.lowerBound + min(max(x / width, 0), 1) * (range.upperBound - range.lowerBound)
    }
}

private func audioAnalysisTime(_ seconds: TimeInterval) -> String {
    let time = Duration.seconds(seconds)
    if seconds >= 3600 {
        return time.formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2, fractionalSecondsLength: 2)))
    }
    return time.formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2, fractionalSecondsLength: 2)))
}

private extension View {
    func analysisCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }
}

#if DEBUG
    #Preview("已完成音频分析") {
        AudioAnalysisPage(model: .preview(), isPreview: true)
    }

    #Preview("缺少本地音频") {
        AudioAnalysisPage(
            model: .init(title: PreviewSamples.titles[0], source: nil),
            isPreview: true
        )
    }
#endif
