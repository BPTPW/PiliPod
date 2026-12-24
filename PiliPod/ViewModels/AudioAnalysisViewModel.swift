import AVFoundation
import Observation

@MainActor
@Observable
final class AudioAnalysisViewModel: Identifiable {
    let title: String
    private(set) var duration: TimeInterval = 0
    private(set) var currentTime: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var canPlay = false
    private(set) var waveform: AudioAnalysisWaveform?
    private(set) var result: AudioBeatAnalysis?
    private(set) var progress: AudioBeatAnalyzer.Progress?
    private(set) var isCachingAudio = false
    private(set) var messageKey: String?
    private(set) var bounds = AudioBeatAnalysis.Bounds()
    private(set) var analysisRevision = 0

    private let source: URL?
    @ObservationIgnored private let audioRequests: [URLRequest]
    @ObservationIgnored private var cachedAudio: PlaybackAudioCache?
    @ObservationIgnored private let excluded: [Range<TimeInterval>]
    @ObservationIgnored private let analyzer = AudioBeatAnalyzer()
    @ObservationIgnored private let playback = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var pendingSeek: UUID?

    init(
        title: String, source: URL?, audioRequests: [URLRequest] = [],
        excluded: [Range<TimeInterval>] = []
    ) {
        self.title = title
        self.source = source
        self.audioRequests = audioRequests
        self.excluded = excluded
    }

    var canRetry: Bool {
        (source != nil || !audioRequests.isEmpty) && !isCachingAudio && progress == nil
    }

    var canSetHeadEnd: Bool {
        canPlay && progress == nil && currentTime > 0 && currentTime <= (bounds.tailStart ?? duration)
    }

    var canSetTailStart: Bool {
        canPlay && progress == nil && currentTime < duration && currentTime >= (bounds.headEnd ?? 0)
    }

    func setHeadEnd() {
        guard canSetHeadEnd else { return }
        bounds.headEnd = currentTime
    }

    func setTailStart() {
        guard canSetTailStart else { return }
        bounds.tailStart = currentTime
    }

    func resetBounds() {
        bounds = .init()
        requestAnalysis()
    }

    func requestAnalysis() {
        analysisRevision += 1
    }

    func analyze() async {
        guard source != nil || !audioRequests.isEmpty else {
            messageKey = "没有可用的播放音频流。"
            return
        }
        let requestedBounds = bounds
        let analyzer = analyzer
        let revision = analysisRevision
        let report: AudioBeatAnalyzer.Report = { [weak self] update in
            await self?.report(update, revision: revision)
        }
        messageKey = nil
        defer {
            if revision == analysisRevision {
                isCachingAudio = false
                progress = nil
            }
        }

        do {
            let localURL: URL
            if let source {
                localURL = source
            } else if let cachedAudio {
                localURL = cachedAudio.url
            } else {
                isCachingAudio = true
                let cache = try await PlaybackAudioCache.download(audioRequests)
                try Task.checkCancellation()
                cachedAudio = cache
                localURL = cache.url
                isCachingAudio = false
            }
            progress = .init(stage: .opening, fraction: 0)
            let asset = try await analyzer.open(localURL)
            try Task.checkCancellation()
            duration = asset.duration
            if playback.currentItem?.status == .failed { stop() }
            if playback.currentItem == nil { attachPlayback(url: asset.url) }
            if waveform == nil {
                waveform = try await analyzer.decode(excluding: excluded, report: report)
            }
            let analysis = try await analyzer.analyze(bounds: requestedBounds, report: report)
            try Task.checkCancellation()
            result = analysis
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if duration == 0 { cachedAudio = nil }
            messageKey = isCachingAudio ? "无法缓存播放音频。" : "无法分析此音频。"
        }
    }

    func togglePlayback() {
        guard canPlay else { return }
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        guard canPlay else { return }
        if currentTime >= duration - 0.04 { seek(to: 0) }
        playback.play()
        isPlaying = true
    }

    func seek(to time: TimeInterval) {
        guard canPlay else { return }
        let position = min(max(time, 0), duration)
        let request = UUID()
        pendingSeek = request
        currentTime = position
        playback.seek(
            to: CMTime(seconds: position, preferredTimescale: 60_000),
            toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingSeek == request else { return }
                self.pendingSeek = nil
            }
        }
    }

    func pause() {
        playback.pause()
        isPlaying = false
    }

    func stop() {
        pause()
        if let timeObserver {
            playback.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        itemObservation = nil
        pendingSeek = nil
        playback.replaceCurrentItem(with: nil)
        canPlay = false
    }

    private func report(_ update: AudioBeatAnalyzer.Progress, revision: Int) {
        guard !Task.isCancelled, revision == analysisRevision else { return }
        progress = update
    }

    private func attachPlayback(url: URL) {
        let item = AVPlayerItem(url: url)
        playback.replaceCurrentItem(with: item)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.playback.currentItem === item else { return }
                self.canPlay = item.status == .readyToPlay
                if item.status == .failed {
                    self.messageKey = "无法播放本地音频。"
                }
            }
        }
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = playback.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { [weak self] in
                guard let self, self.playback.currentItem != nil, self.pendingSeek == nil else { return }
                let seconds = time.seconds
                self.isPlaying = self.playback.rate > 0
                if seconds.isFinite {
                    self.currentTime = min(max(seconds, 0), self.duration)
                }
            }
        }
    }

#if DEBUG
    static func preview() -> AudioAnalysisViewModel {
        let model = AudioAnalysisViewModel(title: PreviewSamples.titles[0], source: nil)
        model.messageKey = nil
        model.duration = 68
        model.currentTime = 8.3
        model.canPlay = true
        let peaks: [Float] = (0..<1360).map { index in
            let left = abs(sin(Double(index) * 0.17))
            let right = abs(cos(Double(index) * 0.59))
            return Float(0.08 + 0.3 * left * right)
        }
        model.waveform = .init(duration: 68, peaks: peaks)
        func section(start: Double, count: Int, beatsPerBar: Int) -> AudioBeatAnalysis.Section {
            let beats = (0..<count).map { index in
                AudioBeatAnalysis.Beat(time: start + Double(index) * 0.5, indexInBar: index % beatsPerBar)
            }
            return .init(range: start..<start + Double(count) * 0.5, bpm: 120, beatsPerBar: beatsPerBar, beats: beats)
        }
        let head = section(start: 2, count: 42, beatsPerBar: 3)
        let tail = section(start: 45, count: 40, beatsPerBar: 4)
        model.result = .init(
            duration: 68, primaryBPM: 120, fullTrackSections: [head, tail],
            head: .init(range: head.range, sections: [head], closingBar: head.range.upperBound),
            tail: .init(range: tail.range, sections: [tail], closingBar: tail.range.upperBound),
            diagnostics: .init(rawBPM: 60, insertedBeats: 5, removedBeats: 2)
        )
        return model
    }
#endif
}
