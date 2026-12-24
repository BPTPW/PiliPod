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
        var isExcluded = false
    }

    private struct Estimate {
        let frames: Range<Int>
        let period: Double
        let phase: Double
        var bpm: Double { 60 / (period * AudioBeatAnalyzer.hopDuration) }
    }

    private struct Pulse {
        let frame: Double
        let onset: Float
        let bass: Float
    }

    private struct BeatBlock {
        let range: Range<TimeInterval>
        let bpm: Double
        let pulses: [Pulse]
    }

    private struct Meter {
        let beatsPerBar: Int
        let downbeat: Int
    }

    private static let sampleRate = 24_000
    private static let hop = 240
    private static let hopDuration = Double(hop) / Double(sampleRate)
    private static let defaultLength: TimeInterval = 20

    private var playbackURL: URL?
    private var temporaryURL: URL?
    private var securityScopedURL: URL?
    private var frames: [Frame] = []
    private var automaticAnalysis: (sections: [AudioBeatAnalysis.Section], bpm: Double?)?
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
            for index in first..<end { features[index] = Frame(isExcluded: true) }
        }
        frames = features
        automaticAnalysis = nil
        return AudioAnalysisWaveform(duration: duration, peaks: peak)
    }

    func analyze(bounds: AudioBeatAnalysis.Bounds, report: Report) async throws -> AudioBeatAnalysis {
        let isManual = bounds.headEnd != nil || bounds.tailStart != nil
        let sections: [AudioBeatAnalysis.Section]
        let primaryBPM: Double?
        if let automaticAnalysis {
            (sections, primaryBPM) = automaticAnalysis
        } else {
            let tempo = try await estimateTempo(
                in: frames.indices, referenceBPM: nil, stage: .estimatingTempo,
                progress: 0.67..<0.76, report: report
            )
            let initialBlocks = try makeBeatBlocks(tempo)
            primaryBPM = dominantBPM(in: initialBlocks)
            if let primaryBPM {
                let corrected = try await estimateTempo(
                    in: frames.indices, referenceBPM: primaryBPM, stage: .estimatingTempo,
                    progress: 0.76..<(isManual ? 0.78 : 0.89), report: report
                )
                sections = try makeSections(makeBeatBlocks(corrected))
            } else {
                sections = try makeSections(initialBlocks)
            }
            automaticAnalysis = (sections, primaryBPM)
        }

        let automatic = automaticRanges(in: sections)
        let headRange = bounds.headEnd.map { 0..<min(max(0, $0), duration) } ?? automatic.head
        let tailRange = bounds.tailStart.map { min(max(0, $0), duration)..<duration } ?? automatic.tail

        let firstStep = isManual ? 0.78 : 0.9
        await report(.init(stage: .findingBeats, fraction: firstStep))
        let headSections = if bounds.headEnd != nil {
            try await analyzeRegion(headRange, referenceBPM: primaryBPM, progress: firstStep..<0.88, report: report)
        } else {
            sections
        }
        let tailSections = if bounds.tailStart != nil {
            try await analyzeRegion(tailRange, referenceBPM: primaryBPM, progress: 0.88..<0.98, report: report)
        } else {
            sections
        }
        let result = AudioBeatAnalysis(
            duration: duration, primaryBPM: primaryBPM, fullTrackSections: sections,
            head: region(headRange, sections: headSections, showClosingBar: bounds.headEnd == nil),
            tail: region(tailRange, sections: tailSections, showClosingBar: bounds.tailStart == nil)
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
            section.beats.compactMap { $0.indexInBar == 0 ? $0.time : nil }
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

    private func analyzeRegion(
        _ range: Range<TimeInterval>, referenceBPM: Double?, progress: Range<Double>, report: Report
    ) async throws -> [AudioBeatAnalysis.Section] {
        let first = min(Int(ceil(range.lowerBound / Self.hopDuration)), frames.count)
        let end = min(Int(ceil(range.upperBound / Self.hopDuration)), frames.count)
        let tempo = try await estimateTempo(
            in: first..<end, referenceBPM: referenceBPM, stage: .findingBeats, progress: progress, report: report
        )
        return try makeSections(makeBeatBlocks(tempo))
    }

    private func estimateTempo(
        in range: Range<Int>, referenceBPM: Double?, stage: Stage, progress: Range<Double>, report: Report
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
            if let estimate = estimate(in: context, for: portion, referenceBPM: referenceBPM) {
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

    private func estimate(
        in context: Range<Int>, for portion: Range<Int>, referenceBPM: Double?
    ) -> Estimate? {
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
        var period = Double(lag) + adjustment
        if let referenceBPM {
            // Only reinterpret octave errors. Other local tempo changes keep their measured rate.
            let ratio = (60 / (period * Self.hopDuration)) / referenceBPM
            if abs(ratio / 2 - 1) <= 0.12 {
                period *= 2
            } else if abs(ratio * 2 - 1) <= 0.12 {
                period /= 2
            }
        }
        var phase = 0
        var bestPhaseScore: Float = -1
        for candidate in 0..<Int(ceil(period)) {
            let score = pulseScore(candidate, period: period, onset: weighted)
            if score > bestPhaseScore {
                phase = candidate
                bestPhaseScore = score
            }
        }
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
            var peak: Float = 0
            for sample in start...index + 2 {
                peak = max(peak, onset[sample] * (1 - 0.18 * Float(abs(sample - index))))
            }
            score += peak
            count += 1
        }
        return count > 0 ? score / count : 0
    }

    private func dominantBPM(in sections: [BeatBlock]) -> Double? {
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

    private func makeBeatBlocks(_ estimates: [Estimate]) throws -> [BeatBlock] {
        var blocks: [BeatBlock] = []
        for estimate in estimates {
            try Task.checkCancellation()
            guard let loudest = estimate.frames.map({ frames[$0].level }).max(), loudest > 0.002 else { continue }
            let floor = max(loudest * 0.08, 0.002)
            let observed = pulses(in: estimate.frames, estimate: estimate, following: nil)
            let audible = observed.filter { $0.onset > 0.035 }.count
            let hasLocalEvidence = audible >= 2 && audible * 3 >= observed.count

            for active in activeRanges(in: estimate, floor: floor) {
                let previous = blocks.last
                let linked = previous.flatMap { block -> Pulse? in
                    guard abs(block.bpm / estimate.bpm - 1) <= 0.15,
                          let last = block.pulses.last,
                          Double(active.lowerBound) - last.frame <= 1.45 * estimate.period,
                          !containsExclusion(from: last.frame, to: Double(active.lowerBound)) else { return nil }
                    return last
                }

                let grid = pulses(in: active, estimate: estimate, following: linked)
                guard !grid.isEmpty, hasLocalEvidence || linked != nil else { continue }
                let start = Double(active.lowerBound) * Self.hopDuration
                let end = min(Double(active.upperBound) * Self.hopDuration, duration)
                guard start < end else { continue }
                blocks.append(.init(range: start..<end, bpm: estimate.bpm, pulses: grid))
            }
        }
        return blocks
    }

    private func containsExclusion(from start: Double, to end: Double) -> Bool {
        let lower = max(0, Int(floor(start)))
        let upper = min(frames.count, Int(ceil(end)))
        return lower < upper && frames[lower..<upper].contains(where: \.isExcluded)
    }

    private func activeRanges(in estimate: Estimate, floor: Float) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start: Int?
        var lastActive = 0
        // A missing transient can leave two beat periods between observed attacks.
        let allowedGap = max(65, Int(estimate.period * 2.2))
        let edgePadding = Int(estimate.period)
        var lowerLimit = estimate.frames.lowerBound
        for index in estimate.frames {
            if frames[index].isExcluded {
                if let first = start { ranges.append(first..<min(index, lastActive + 1 + edgePadding)) }
                start = nil
                lowerLimit = index + 1
            } else if frames[index].level >= floor {
                if start == nil {
                    start = max(lowerLimit, index - edgePadding)
                } else if index - lastActive > allowedGap, let first = start {
                    ranges.append(first..<lastActive + 1 + edgePadding)
                    start = max(lowerLimit, index - edgePadding)
                }
                lastActive = index
            }
        }
        if let start {
            ranges.append(start..<min(estimate.frames.upperBound, lastActive + 1 + edgePadding))
        }
        return ranges
    }

    private func pulses(in range: Range<Int>, estimate: Estimate, following previous: Pulse?) -> [Pulse] {
        let period = estimate.period
        let phase = estimate.phase
        let lower = Double(range.lowerBound)
        let upper = min(Double(range.upperBound), duration / Self.hopDuration)
        var next = phase + ceil((lower - phase) / period) * period
        if let previous {
            // Advance exactly one pulse before nudging toward the new window's phase.
            // Bounded correction prevents adjacent windows from inserting or dropping a beat.
            let predicted = previous.frame + period
            let nearest = phase + ((predicted - phase) / period).rounded() * period
            let correction = period * 0.12
            next = predicted + min(max(nearest - predicted, -correction), correction)
            if next < lower, lower - next <= correction { next = lower }
            while next < lower { next += period }
        }

        return stride(from: next, to: upper, by: period).map { pulse in
            let center = Int(pulse.rounded())
            let radius = max(3, Int(period * 0.12))
            let neighborhood = max(range.lowerBound, center - radius)..<min(range.upperBound, center + radius + 1)
            let strongest = neighborhood.max { first, second in
                frames[first].onset < frames[second].onset
            }
            let onset = strongest.map { frames[$0].onset } ?? 0
            let offset = strongest.map { Double($0) - pulse } ?? 0
            // Place audible pulses closer to their transient while retaining the grid for soft beats.
            let time = onset > 0.035 ? pulse + offset * 0.65 : pulse
            let bass = neighborhood.map { frames[$0].bass }.max() ?? 0
            return Pulse(frame: min(max(time, lower), upper.nextDown), onset: onset, bass: bass)
        }
    }

    private func makeSections(_ blocks: [BeatBlock]) throws -> [AudioBeatAnalysis.Section] {
        var sections: [AudioBeatAnalysis.Section] = []
        var first = blocks.startIndex
        while first < blocks.endIndex {
            try Task.checkCancellation()
            var end = first + 1
            while end < blocks.endIndex, let last = blocks[end - 1].pulses.last,
                  let next = blocks[end].pulses.first {
                let gap = (next.frame - last.frame) * Self.hopDuration
                let period = 60 / blocks[end].bpm
                guard (0.5 * period...1.5 * period).contains(gap),
                      abs(blocks[end - 1].bpm / blocks[end].bpm - 1) <= 0.15,
                      !containsExclusion(from: last.frame, to: next.frame) else { break }
                end += 1
            }
            let passage = blocks[first..<end]
            let meter = try estimateMeter(in: passage.flatMap(\.pulses))
            var offset = 0
            for block in passage {
                let beats = block.pulses.enumerated().map { index, pulse in
                    let indexInBar = meter.map {
                        (offset + index + $0.beatsPerBar - $0.downbeat) % $0.beatsPerBar
                    }
                    return AudioBeatAnalysis.Beat(time: pulse.frame * Self.hopDuration, indexInBar: indexInBar)
                }
                sections.append(.init(
                    range: block.range, bpm: block.bpm, beatsPerBar: meter?.beatsPerBar, beats: beats
                ))
                offset += beats.count
            }
            first = end
        }
        return sections
    }

    private func estimateMeter(in pulses: [Pulse]) throws -> Meter? {
        guard pulses.count >= 6 else { return nil }
        // Normalize both accent features locally so a louder passage does not pick the downbeat.
        let accents = pulses.indices.map { index -> Double in
            let neighborhood = pulses[max(0, index - 6)..<min(pulses.count, index + 7)]
            let bass = neighborhood.reduce(0) { $0 + $1.bass } / Float(neighborhood.count)
            let onset = neighborhood.reduce(0) { $0 + $1.onset } / Float(neighborhood.count)
            let lowAccent = min(pulses[index].bass / max(bass, 0.015), 3)
            let attack = min(pulses[index].onset / max(onset, 0.035), 3)
            return Double(0.65 * lowAccent + 0.35 * attack)
        }

        var best: (meter: Meter, score: Double)?
        for length in [2, 3, 4, 5, 6, 7, 9, 12] where accents.count >= length * 3 {
            try Task.checkCancellation()
            let barCount = accents.count / length
            for phase in 0..<length {
                var contrast = 0.0
                var repeated = 0
                for bar in 0..<barCount {
                    let start = bar * length
                    let values = accents[start..<start + length]
                    let downbeat = accents[start + phase]
                    let otherMean = (values.reduce(0, +) - downbeat) / Double(length - 1)
                    contrast += min(max(downbeat - otherMean, -1), 1)
                    if downbeat > otherMean + 0.18 { repeated += 1 }
                }
                let agreement = Double(repeated) / Double(barCount)
                guard agreement >= 0.60 else { continue }
                let score = contrast / Double(barCount) * agreement - 0.025 * Double(length)
                if score >= 0.12, score > (best?.score ?? 0) {
                    best = (Meter(beatsPerBar: length, downbeat: phase), score)
                }
            }
        }
        return best?.meter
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
            section.beats.contains { $0.time == range.upperBound && $0.indexInBar == 0 }
        }
        return .init(range: range, sections: visible, closingBar: closingBar ? range.upperBound : nil)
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
