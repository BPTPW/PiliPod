import AVFoundation

actor AudioBeatAnalyzer {
    enum Stage: Sendable {
        case opening, decoding, inferringBeats, findingBeats
    }

    struct Progress: Sendable {
        let stage: Stage
        let fraction: Double
    }

    enum Failure: Error {
        case unreadableAudio
    }

    typealias Report = @Sendable (Progress) async -> Void

    private static let defaultLength: TimeInterval = 20

    private var playbackURL: URL?
    private var temporaryURL: URL?
    private var securityScopedURL: URL?
    private var detections: [BeatThisInference.Frame] = []
    private var excluded: [Range<TimeInterval>] = []
    private var cachedAnalysis: BeatThisPostProcessor.Result?
    private var duration: TimeInterval = 0

    deinit {
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        securityScopedURL?.stopAccessingSecurityScopedResource()
    }

    func open(_ source: URL) async throws -> (url: URL, duration: TimeInterval) {
        if let playbackURL { return (playbackURL, duration) }
        guard source.isFileURL else { throw Failure.unreadableAudio }
        let scoped = source.startAccessingSecurityScopedResource()
        var keepAccess = false
        defer {
            if scoped && !keepAccess { source.stopAccessingSecurityScopedResource() }
        }
        guard FileManager.default.isReadableFile(atPath: source.path) else {
            throw Failure.unreadableAudio
        }

        // The cache stores a complete fragmented MP4 audio track as audio.m4s.
        // Give AVFoundation an audio file extension and leave the cache entry intact.
        var url = source
        if source.pathExtension.lowercased() == "m4s" {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
            do {
                try FileManager.default.linkItem(at: source, to: url)
            } catch {
                do {
                    try FileManager.default.copyItem(at: source, to: url)
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    throw error
                }
            }
            temporaryURL = url
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let length = try await asset.load(.duration).seconds
            try Task.checkCancellation()
            guard length.isFinite, length > 0,
                  try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
                throw Failure.unreadableAudio
            }
            try Task.checkCancellation()
            duration = length
            playbackURL = url
            if scoped {
                securityScopedURL = source
                keepAccess = true
            }
            return (url, length)
        } catch {
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
            temporaryURL = nil
            throw error
        }
    }

    func decode(excluding excluded: [Range<TimeInterval>], report: Report) async throws -> AudioAnalysisWaveform {
        guard let playbackURL else { throw Failure.unreadableAudio }
        await report(.init(stage: .decoding, fraction: 0.05))
        let asset = AVURLAsset(url: playbackURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure.unreadableAudio
        }
        let inference = try BeatThisInference()
        let sampleRate = BeatThisInference.sampleRate
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }

        var peaks = [Float](repeating: 0, count: Int(ceil(duration / AudioAnalysisWaveform.interval)))
        var reportTime = -1.0
        var decoded = false
        while let buffer = try await provider.next() {
            try Task.checkCancellation()
            let timestamp = buffer.presentationTimeStamp.seconds
            guard timestamp.isFinite, timestamp >= -1, timestamp < duration else { continue }
            let start = Int((timestamp * Double(sampleRate)).rounded())
            let samples = try buffer.withUnsafeSampleBuffer { sampleBuffer in
                guard let description = sampleBuffer.formatDescription,
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      format.mFormatID == kAudioFormatLinearPCM,
                      format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      format.mBitsPerChannel == 32, format.mChannelsPerFrame == 1,
                      format.mSampleRate == Double(sampleRate) else {
                    throw Failure.unreadableAudio
                }
                return try sampleBuffer.withAudioBufferList { list, _ -> [Float] in
                    guard let buffer = list.first, let data = buffer.mData else { return [] }
                    let count = sampleBuffer.numSamples
                    guard count <= Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride else {
                        throw Failure.unreadableAudio
                    }
                    let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
                    return values.map { $0.isFinite ? $0 : 0 }
                }
            }
            guard !samples.isEmpty else { continue }
            decoded = true
            let samplesPerPeak = Double(sampleRate) * AudioAnalysisWaveform.interval
            for (offset, sample) in samples.enumerated() where start + offset >= 0 {
                let bin = Int(Double(start + offset) / samplesPerPeak)
                if peaks.indices.contains(bin) { peaks[bin] = max(peaks[bin], min(abs(sample), 1)) }
            }
            try inference.append(samples, at: start)
            if timestamp - reportTime >= 0.5 {
                reportTime = timestamp
                let stage: Stage = inference.frames.isEmpty ? .decoding : .inferringBeats
                await report(.init(stage: stage, fraction: 0.05 + 0.8 * min(timestamp / duration, 1)))
            }
        }
        guard decoded else { throw Failure.unreadableAudio }
        await report(.init(stage: .inferringBeats, fraction: 0.86))
        try inference.finish(duration: duration)
        try Task.checkCancellation()

        detections = inference.frames
        self.excluded = excluded + silentRanges(in: peaks)
        cachedAnalysis = nil
        return AudioAnalysisWaveform(duration: duration, peaks: peaks)
    }

    private func silentRanges(in peaks: [Float]) -> [Range<TimeInterval>] {
        // A sustained silent passage breaks the grid, even if the model emits a stray peak.
        let interval = AudioAnalysisWaveform.interval
        let minimumBins = Int(ceil(1.25 / interval))
        var result: [Range<TimeInterval>] = []
        var start: Int?
        for index in 0...peaks.count {
            if index < peaks.count, peaks[index] < 0.001 {
                if start == nil { start = index }
            } else if let first = start {
                if index - first >= minimumBins {
                    result.append((Double(first) * interval)..<(Double(index) * interval))
                }
                start = nil
            }
        }
        return result
    }

    func analyze(
        bounds: AudioBeatAnalysis.Bounds, report: Report
    ) async throws -> AudioBeatAnalysis {
        await report(.init(stage: .findingBeats, fraction: 0.9))
        let analysis: BeatThisPostProcessor.Result
        if let cachedAnalysis {
            analysis = cachedAnalysis
        } else {
            analysis = try BeatThisPostProcessor(frames: detections, duration: duration, excluded: excluded)
                .process()
            cachedAnalysis = analysis
        }
        let sections = analysis.sections
        let automatic = automaticRanges(in: sections)
        let headRange = bounds.headEnd.map { 0..<min(max(0, $0), duration) } ?? automatic.head
        let tailRange = bounds.tailStart.map { min(max(0, $0), duration)..<duration } ?? automatic.tail

        // Keep one grid on the media timeline when adjusting the visible ranges.
        let result = AudioBeatAnalysis(
            duration: duration, primaryBPM: analysis.primaryBPM, fullTrackSections: sections,
            head: region(headRange, sections: sections, showClosingBar: bounds.headEnd == nil),
            tail: region(tailRange, sections: sections, showClosingBar: bounds.tailStart == nil),
            diagnostics: analysis.diagnostics
        )
        await report(.init(stage: .findingBeats, fraction: 1))
        return result
    }

    private func automaticRanges(
        in sections: [AudioBeatAnalysis.Section]
    ) -> (head: Range<TimeInterval>, tail: Range<TimeInterval>) {
        var runs: [Range<TimeInterval>] = []
        for section in sections {
            let range = section.range
            if let previous = runs.last, range.lowerBound - previous.upperBound <= 1.5 {
                runs[runs.count - 1] = previous.lowerBound..<range.upperBound
            } else {
                runs.append(range)
            }
        }

        // Prefer a sustained rhythmic passage over an isolated cluster in an intro or sign-off.
        let sustained = runs.filter { $0.upperBound - $0.lowerBound >= 6 }
        let head = sustained.first ?? runs.first ?? 0..<duration
        let tail = sustained.last ?? runs.last ?? 0..<duration
        let downbeats = sections.flatMap { section in
            section.beats.compactMap { $0.isDownbeat ? $0.time : nil }
        }
        let headBars = downbeats.filter { head.contains($0) }
        let tailBars = downbeats.filter { tail.contains($0) }

        let headRange: Range<TimeInterval>
        if let first = headBars.first, let last = headBars.last, last > first {
            let target = first + Self.defaultLength
            let end = headBars.first { $0 >= target } ?? last
            headRange = first..<end
        } else {
            headRange = head.lowerBound..<min(head.lowerBound + Self.defaultLength, head.upperBound)
        }

        let tailRange: Range<TimeInterval>
        if let first = tailBars.first, let last = tailBars.last, last > first {
            let target = last - Self.defaultLength
            let start = tailBars.last { $0 <= target } ?? first
            tailRange = start..<last
        } else {
            tailRange = max(tail.upperBound - Self.defaultLength, tail.lowerBound)..<tail.upperBound
        }
        return (headRange, tailRange)
    }

    private func region(
        _ range: Range<TimeInterval>, sections: [AudioBeatAnalysis.Section], showClosingBar: Bool
    ) -> AudioBeatAnalysis.Region {
        let visible = sections.compactMap { section -> AudioBeatAnalysis.Section? in
            let start = max(section.range.lowerBound, range.lowerBound)
            let end = min(section.range.upperBound, range.upperBound)
            guard start < end else { return nil }
            let intersection = start..<end
            return .init(
                range: intersection, bpm: section.bpm, beatsPerBar: section.beatsPerBar,
                beats: section.beats.filter { intersection.contains($0.time) }
            )
        }
        let closingBar = showClosingBar && sections.contains { section in
            section.beats.contains { $0.time == range.upperBound && $0.isDownbeat }
        }
        return .init(range: range, sections: visible, closingBar: closingBar ? range.upperBound : nil)
    }
}
