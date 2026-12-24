import AVFoundation
import Accelerate

actor AudioBeatAnalyzer {
    enum Stage: Sendable {
        case opening, decoding, estimatingTempo, findingBeats
    }

    struct Progress: Sendable {
        let stage: Stage
        let fraction: Double
    }

    enum Failure: Error {
        case unreadableAudio
    }

    typealias Report = @Sendable (Progress) async -> Void

    private struct Frame {
        var onset: Float = 0
        var bass: Float = 0
        var level: Float = 0
    }

    private struct Estimate {
        let frames: Range<Int>
        let period: Double
        let phase: Double
        var bpm: Double { 60 / (period * AudioBeatAnalyzer.hopDuration) }
    }

    private static let sampleRate = 24_000
    private static let hop = 240
    private static let hopDuration = Double(hop) / Double(sampleRate)
    private static let defaultLength: TimeInterval = 20

    private var playbackURL: URL?
    private var temporaryURL: URL?
    private var securityScopedURL: URL?
    private var frames: [Frame] = []
    private var automaticSections: [AudioBeatAnalysis.Section]?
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
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let extractor = FeatureExtractor() else {
            throw Failure.unreadableAudio
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }

        var peak = [Float](repeating: 0, count: Int(ceil(duration / AudioAnalysisWaveform.interval)))
        var features = [Frame](repeating: Frame(), count: Int(ceil(duration / Self.hopDuration)))
        var reportTime = -1.0
        var decoded = false
        while let buffer = try await provider.next() {
            try Task.checkCancellation()
            let timestamp = buffer.presentationTimeStamp.seconds
            guard timestamp.isFinite else { continue }
            try buffer.withUnsafeSampleBuffer { sampleBuffer in
                guard let description = sampleBuffer.formatDescription,
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      format.mFormatID == kAudioFormatLinearPCM,
                      format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      format.mBitsPerChannel == 32, format.mChannelsPerFrame == 1,
                      format.mSampleRate == Double(Self.sampleRate) else {
                    throw Failure.unreadableAudio
                }
                try sampleBuffer.withAudioBufferList { list, _ in
                    guard let buffer = list.first, let data = buffer.mData else { return }
                    let count = sampleBuffer.numSamples
                    guard count <= Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride else { return }
                    let time = timestamp * Double(Self.sampleRate)
                    guard time >= -Double(Self.sampleRate), time <= (duration + 1) * Double(Self.sampleRate) else {
                        return
                    }
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
                    extractor.append(samples, at: Int(time.rounded())) { index, frame in
                        guard features.indices.contains(index) else { return }
                        features[index].level = frame.level
                        // Center the trailing FFT window on the media timeline.
                        let onsetIndex = index - FeatureExtractor.centerOffset
                        if features.indices.contains(onsetIndex) {
                            features[onsetIndex].onset = frame.onset
                            features[onsetIndex].bass = frame.bass
                        }
                        let peakIndex = index / 5
                        if peak.indices.contains(peakIndex) {
                            peak[peakIndex] = max(peak[peakIndex], frame.level)
                        }
                    }
                    decoded = decoded || !samples.isEmpty
                }
            }
            if timestamp - reportTime >= 0.5 {
                reportTime = timestamp
                await report(.init(stage: .decoding, fraction: 0.05 + 0.61 * min(max(timestamp / duration, 0), 1)))
            }
        }
        try Task.checkCancellation()
        guard decoded else { throw Failure.unreadableAudio }

        for range in excluded {
            let first = Int(min(max(range.lowerBound, 0), duration) / Self.hopDuration)
            let end = min(Int(ceil(min(max(range.upperBound, 0), duration) / Self.hopDuration)), features.count)
            for index in first..<end { features[index] = Frame() }
        }
        frames = features
        automaticSections = nil
        return AudioAnalysisWaveform(duration: duration, peaks: peak)
    }

    func analyze(bounds: AudioBeatAnalysis.Bounds, report: Report) async throws -> AudioBeatAnalysis {
        let isManual = bounds.headEnd != nil || bounds.tailStart != nil
        let sections: [AudioBeatAnalysis.Section]
        if let automaticSections {
            sections = automaticSections
        } else {
            let tempo = try await estimateTempo(
                in: frames.indices, stage: .estimatingTempo, progress: 0.67..<(isManual ? 0.77 : 0.89), report: report
            )
            sections = try makeSections(tempo)
            automaticSections = sections
        }

        let automatic = automaticRanges(in: sections)
        let headRange = bounds.headEnd.map { 0..<min(max(0, $0), duration) } ?? automatic.head
        let tailRange = bounds.tailStart.map { min(max(0, $0), duration)..<duration } ?? automatic.tail

        let firstStep = isManual ? 0.78 : 0.9
        await report(.init(stage: .findingBeats, fraction: firstStep))
        let headSections = if bounds.headEnd != nil {
            try await analyzeRegion(headRange, progress: firstStep..<0.88, report: report)
        } else {
            sections
        }
        let tailSections = if bounds.tailStart != nil {
            try await analyzeRegion(tailRange, progress: 0.88..<0.98, report: report)
        } else {
            sections
        }
        let result = AudioBeatAnalysis(
            duration: duration, primaryBPM: dominantBPM(in: sections), fullTrackSections: sections,
            head: region(headRange, sections: headSections),
            tail: region(tailRange, sections: tailSections)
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
        return (
            head.lowerBound..<min(head.lowerBound + Self.defaultLength, head.upperBound),
            max(tail.upperBound - Self.defaultLength, tail.lowerBound)..<tail.upperBound
        )
    }

    private func analyzeRegion(
        _ range: Range<TimeInterval>, progress: Range<Double>, report: Report
    ) async throws -> [AudioBeatAnalysis.Section] {
        let first = min(Int(ceil(range.lowerBound / Self.hopDuration)), frames.count)
        let end = min(Int(ceil(range.upperBound / Self.hopDuration)), frames.count)
        let tempo = try await estimateTempo(in: first..<end, stage: .findingBeats, progress: progress, report: report)
        return try makeSections(tempo)
    }

    private func estimateTempo(
        in range: Range<Int>, stage: Stage, progress: Range<Double>, report: Report
    ) async throws -> [Estimate] {
        await report(.init(stage: stage, fraction: progress.lowerBound))
        let portionLength = 400
        let contextLength = 1100
        var result: [Estimate] = []
        for first in stride(from: range.lowerBound, to: range.upperBound, by: portionLength) {
            try Task.checkCancellation()
            let portion = first..<min(first + portionLength, range.upperBound)
            let center = (portion.lowerBound + portion.upperBound) / 2
            let contextStart = max(range.lowerBound, min(center - contextLength / 2, range.upperBound - contextLength))
            let context = contextStart..<min(contextStart + contextLength, range.upperBound)
            if let estimate = estimate(in: context, for: portion) {
                result.append(estimate)
            }
            let processed = first - range.lowerBound
            if processed % (portionLength * 4) == 0 {
                let progressRange = progress.upperBound - progress.lowerBound
                let fraction = progress.lowerBound + progressRange * Double(processed) / Double(range.count)
                await report(.init(stage: stage, fraction: fraction))
            }
        }
        return result
    }

    private func estimate(in context: Range<Int>, for portion: Range<Int>) -> Estimate? {
        guard context.count >= 250 else { return nil }

        // Positive spectral flux emphasizes attacks and suppresses sustained notes.
        let onset = context.map { frames[$0].onset }
        let mean = onset.reduce(0, +) / Float(onset.count)
        let weighted = onset.map { max($0 - mean, 0) }
        let energy = vDSP.sumOfSquares(weighted)
        guard energy > 0.02 else { return nil }

        let minLag = 29
        let maxLag = min(110, context.count / 3)
        var correlation = [Double](repeating: 0, count: maxLag * 2 + 2)
        weighted.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for lag in (minLag - 1)..<correlation.count {
                let count = vDSP_Length(weighted.count - lag)
                var product: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &product, count)
                correlation[lag] = Double(product / energy) * Double(weighted.count) / Double(count)
            }
        }
        let candidates = (minLag...maxLag).filter {
            correlation[$0] >= correlation[$0 - 1] && correlation[$0] >= correlation[$0 + 1]
        }
        func score(_ lag: Int) -> Double {
            let bpm = 6000 / Double(lag)
            let preference = max(0, 1 - abs(log2(bpm / 115)))
            return correlation[lag] + 0.4 * correlation[lag * 2] + 0.08 * preference
        }
        guard let lag = candidates.max(by: { score($0) < score($1) }),
              correlation[lag] >= 0.18, score(lag) >= 0.28 else { return nil }

        let left = correlation[lag - 1], middle = correlation[lag], right = correlation[lag + 1]
        let curvature = left - 2 * middle + right
        let adjustment = curvature < 0 ? 0.5 * (left - right) / curvature : 0
        let period = Double(lag) + adjustment
        let phase = (0..<lag).max { a, b in
            pulseScore(a, period: period, onset: weighted) < pulseScore(b, period: period, onset: weighted)
        } ?? 0
        return Estimate(
            frames: portion, period: period, phase: Double(context.lowerBound + phase)
        )
    }

    private func pulseScore(_ phase: Int, period: Double, onset: [Float]) -> Float {
        var score: Float = 0
        var count: Float = 0
        for step in stride(from: Double(phase), to: Double(onset.count - 3), by: period) {
            let index = Int(step.rounded())
            let start = max(index - 2, 0)
            score += onset[start...index + 2].max() ?? 0
            count += 1
        }
        return count > 0 ? score / count : 0
    }

    private func dominantBPM(in sections: [AudioBeatAnalysis.Section]) -> Double? {
        var bins: [Int: Double] = [:]
        for section in sections {
            let bpm = Int(section.bpm.rounded())
            let length = section.range.upperBound - section.range.lowerBound
            for offset in -2...2 {
                bins[bpm + offset, default: 0] += length * Double(3 - abs(offset))
            }
        }
        guard let center = bins.keys.sorted().max(by: { bins[$0, default: 0] < bins[$1, default: 0] }) else {
            return nil
        }
        let nearby = sections.filter { abs($0.bpm - Double(center)) <= 3 }
        var length: Double = 0
        var weightedBPM: Double = 0
        for section in nearby {
            let weight = section.range.upperBound - section.range.lowerBound
            length += weight
            weightedBPM += section.bpm * weight
        }
        return length > 0 ? weightedBPM / length : nil
    }

    private func makeSections(_ estimates: [Estimate]) throws -> [AudioBeatAnalysis.Section] {
        var sections: [AudioBeatAnalysis.Section] = []
        for estimate in estimates {
            try Task.checkCancellation()
            // A tempo can be clear in the context and absent in the actual four-second block.
            let activity = estimate.frames.map { frames[$0].level }
            guard let loudest = activity.max(), loudest > 0.002 else { continue }
            let floor = max(loudest * 0.08, 0.002)
            guard let first = activity.firstIndex(where: { $0 >= floor }),
                  let last = activity.lastIndex(where: { $0 >= floor }) else { continue }
            let start = Double(estimate.frames.lowerBound + first) * Self.hopDuration
            let end = min(Double(estimate.frames.lowerBound + last + 1) * Self.hopDuration, duration)
            guard start < end else { continue }

            let firstPulse = ceil((start / Self.hopDuration - estimate.phase) / estimate.period)
            var firstFrame = estimate.phase + firstPulse * estimate.period
            let previous = sections.last
            let previousBeat = previous.flatMap { section in
                start - section.range.upperBound <= 0.35 && abs(section.bpm - estimate.bpm) < section.bpm * 0.12
                    ? section.beats.last : nil
            }
            if let previousBeat, firstFrame * Self.hopDuration - previousBeat.time < 0.5 * 60 / estimate.bpm {
                firstFrame += estimate.period
            }
            let pulses = stride(from: firstFrame, to: end / Self.hopDuration, by: estimate.period).map { $0 }
            let accents = pulses.map { pulse -> Float in
                let index = Int(pulse.rounded())
                let range = max(0, index - 3)..<min(frames.count, index + 4)
                return frames[range].map(\.bass).max() ?? 0
            }
            let strongest = accents.max() ?? 0
            let audiblePulses = pulses.filter { pulse in
                let index = Int(pulse.rounded())
                let range = max(0, index - 4)..<min(frames.count, index + 5)
                return frames[range].contains { $0.level >= floor && $0.onset > 0.035 }
            }
            guard audiblePulses.count >= 2, audiblePulses.count * 2 >= pulses.count else { continue }

            var firstBeat = (accents.firstIndex(of: strongest) ?? 0) % AudioBeatAnalysis.beatsPerBar
            let barLength = AudioBeatAnalysis.beatsPerBar
            if let previousBeat {
                let distance = firstFrame * Self.hopDuration - previousBeat.time
                let steps = max(1, Int((distance / (estimate.period * Self.hopDuration)).rounded()))
                firstBeat = (barLength - (previousBeat.indexInBar + steps) % barLength) % barLength
            }
            let beats = pulses.enumerated().map { offset, pulse in
                AudioBeatAnalysis.Beat(
                    time: pulse * Self.hopDuration,
                    indexInBar: (offset + AudioBeatAnalysis.beatsPerBar - firstBeat) % AudioBeatAnalysis.beatsPerBar
                )
            }
            // Keep longer silence and excluded material uncolored, even inside an otherwise rhythmic block.
            let activeFrames = (first...last).filter { activity[$0] >= floor }
            var activeStart = first
            var previousActive = first
            for frame in activeFrames.dropFirst() {
                if frame - previousActive >= 50 {
                    appendSection(activeStart...previousActive)
                    activeStart = frame
                }
                previousActive = frame
            }
            appendSection(activeStart...last)

            func appendSection(_ active: ClosedRange<Int>) {
                let lower = Double(estimate.frames.lowerBound + active.lowerBound) * Self.hopDuration
                let upper = min(Double(estimate.frames.lowerBound + active.upperBound + 1) * Self.hopDuration, duration)
                guard upper > lower else { return }
                let range = lower..<upper
                let included = beats.filter { range.contains($0.time) }
                guard !included.isEmpty else { return }
                sections.append(.init(range: range, bpm: estimate.bpm, beats: included))
            }
        }
        return sections
    }

    private func region(
        _ range: Range<TimeInterval>, sections: [AudioBeatAnalysis.Section]
    ) -> AudioBeatAnalysis.Region {
        let visible = sections.compactMap { section -> AudioBeatAnalysis.Section? in
            let start = max(section.range.lowerBound, range.lowerBound)
            let end = min(section.range.upperBound, range.upperBound)
            guard start < end else { return nil }
            let intersection = start..<end
            return .init(range: intersection, bpm: section.bpm, beats: section.beats.filter { intersection.contains($0.time) })
        }
        return .init(range: range, sections: visible)
    }

    private final class FeatureExtractor {
        private static let size = 1024
        static let centerOffset = size / (2 * AudioBeatAnalyzer.hop)

        private let setup: FFTSetup
        private let window: [Float]
        private var ring = [Float](repeating: 0, count: size)
        private var real = [Float](repeating: 0, count: size)
        private var imaginary = [Float](repeating: 0, count: size)
        private var previous = [Float](repeating: 0, count: size / 2)
        private var nextSample: Int?
        private var validSamples = 0
        private var hopEnergy: Float = 0

        init?() {
            guard let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) else { return nil }
            self.setup = setup
            window = vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: Self.size, isHalfWindow: false)
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        func append(_ samples: UnsafeBufferPointer<Float>, at start: Int, emit: (Int, Frame) -> Void) {
            // Decoder timestamps include any initial priming and timeline discontinuities.
            if let nextSample, abs(nextSample - start) > 1 {
                validSamples = 0
                hopEnergy = 0
                for index in previous.indices { previous[index] = 0 }
            }
            for (offset, value) in samples.enumerated() {
                let position = start + offset
                guard position >= 0 else { continue }
                let sample = value.isFinite ? value : 0
                ring[position % Self.size] = sample
                hopEnergy += sample * sample
                validSamples = min(validSamples + 1, Self.size)
                let next = position + 1
                guard next % AudioBeatAnalyzer.hop == 0 else { continue }
                let level = sqrt(hopEnergy / Float(AudioBeatAnalyzer.hop))
                hopEnergy = 0
                let index = next / AudioBeatAnalyzer.hop - 1
                guard validSamples == Self.size else {
                    emit(index, Frame(level: level))
                    continue
                }
                let spectrum = flux(endingAt: next)
                emit(index, Frame(onset: spectrum.onset, bass: spectrum.bass, level: level))
            }
            nextSample = start + samples.count
        }

        private func flux(endingAt end: Int) -> (onset: Float, bass: Float) {
            for index in 0..<Self.size {
                real[index] = ring[(end + index) % Self.size] * window[index]
                imaginary[index] = 0
            }
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    guard let re = real.baseAddress, let im = imaginary.baseAddress else { return }
                    var split = DSPSplitComplex(realp: re, imagp: im)
                    vDSP_fft_zip(setup, &split, 1, 10, FFTDirection(FFT_FORWARD))
                }
            }

            var bass: Float = 0
            var mid: Float = 0
            var treble: Float = 0
            for bin in 2..<256 {
                let magnitude = sqrt(real[bin] * real[bin] + imaginary[bin] * imaginary[bin])
                let value = log1p(magnitude)
                let increase = max(0, value - previous[bin])
                previous[bin] = value
                switch bin {
                case 2..<8: bass += increase
                case 8..<80: mid += increase
                default: treble += increase
                }
            }
            let low = bass / 6
            return (low * 0.50 + mid / 72 * 0.35 + treble / 176 * 0.15, low)
        }
    }
}
