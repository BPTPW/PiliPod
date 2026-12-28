import Foundation

struct BeatThisPostProcessor {
    struct Result {
        let sections: [AudioBeatAnalysis.Section]
        let primaryBPM: Double?
        let diagnostics: AudioBeatAnalysis.Diagnostics
    }

    private struct Peak {
        let frame: Int
        var downbeat: Float?
    }

    private static let step = BeatThisInference.frameDuration
    private static let rates = 27.0...215.0

    let frames: [BeatThisInference.Frame]
    let duration: TimeInterval
    let excluded: [Range<TimeInterval>]

    func process() throws -> Result {
        var input: [[Peak]] = []
        var decoded: [(peaks: [Peak], end: Int)] = []
        let decoder = CASMBeatDecoder()
        var fallbacks = AudioBeatAnalysis.Diagnostics.CASMFallbacks()
        for range in allowedRanges() {
            try Task.checkCancellation()
            input.append(contentsOf: splitAtLongGaps(detectPeaks(in: range)))

            let output = try decoder.decode(frames[range])
            if output.usedBeatFallback { fallbacks.beatPassages += 1 }
            if output.usedDownbeatFallback { fallbacks.downbeatPassages += 1 }
            let downbeats = Set(output.downbeats)
            let peaks = output.beats.map { localFrame -> Peak in
                let index = range.lowerBound + Int(localFrame.rounded(.toNearestOrEven))
                let downbeat = downbeats.contains(localFrame) ? frames[index].downbeat : nil
                return Peak(frame: index, downbeat: downbeat)
            }
            decoded.append(contentsOf: splitAtLongGaps(peaks).map { ($0, range.upperBound) })
        }

        let sections = decoded.flatMap { makeSections($0.peaks, endingBefore: $0.end) }
        let counts = changedBeatCounts(before: input.flatMap { $0 }, after: decoded.flatMap(\.peaks))
        let rawPeriod = dominantPeriod(in: input)
        return Result(
            sections: sections, primaryBPM: dominantSectionBPM(sections),
            diagnostics: .init(
                rawBPM: rawPeriod.map { 60 / ($0 * Self.step) },
                insertedBeats: counts.added, removedBeats: counts.removed, casmFallbacks: fallbacks
            )
        )
    }

    private func changedBeatCounts(before: [Peak], after: [Peak]) -> (added: Int, removed: Int) {
        var beforeIndex = 0
        var afterIndex = 0
        var matched = 0
        while beforeIndex < before.count, afterIndex < after.count {
            let distance = before[beforeIndex].frame - after[afterIndex].frame
            if abs(distance) <= 3 {
                matched += 1
                beforeIndex += 1
                afterIndex += 1
            } else if distance < 0 {
                beforeIndex += 1
            } else {
                afterIndex += 1
            }
        }
        return (after.count - matched, before.count - matched)
    }

    private func allowedRanges() -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for interval in excluded.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard interval.lowerBound.isFinite, interval.upperBound.isFinite else { continue }
            let from = Int((min(max(interval.lowerBound, 0), duration) / Self.step).rounded(.up))
            let to = Int((min(max(interval.upperBound, 0), duration) / Self.step).rounded(.up))
            if start < min(from, frames.count) { ranges.append(start..<min(from, frames.count)) }
            start = max(start, min(to, frames.count))
        }
        if start < frames.count { ranges.append(start..<frames.count) }
        return ranges
    }

    private func detectPeaks(in range: Range<Int>) -> [Peak] {
        let beats = peaks(in: range, score: \.beat)
        let downbeats = peaks(in: range, score: \.downbeat)
        var result: [Peak] = []
        var nextBeat = 0
        var nextDownbeat = 0
        while nextBeat < beats.count || nextDownbeat < downbeats.count {
            let beat = nextBeat < beats.count ? beats[nextBeat] : Int.max
            let downbeat = nextDownbeat < downbeats.count ? downbeats[nextDownbeat] : Int.max
            if downbeat < beat - 4 {
                result.append(.init(frame: downbeat, downbeat: frames[downbeat].downbeat))
                nextDownbeat += 1
                continue
            }
            if beat == Int.max { break }
            var anchor: Float?
            if downbeat <= beat + 4 {
                // Snap to the closest beat when the downbeat is between two peaks.
                if nextBeat + 1 < beats.count, abs(beats[nextBeat + 1] - downbeat) < abs(beat - downbeat) {
                    result.append(.init(frame: beat))
                    nextBeat += 1
                    continue
                }
                anchor = frames[downbeat].downbeat
                nextDownbeat += 1
            }
            result.append(.init(frame: beat, downbeat: anchor))
            nextBeat += 1
        }
        return result
    }

    private func peaks(in range: Range<Int>, score: KeyPath<BeatThisInference.Frame, Float>) -> [Int] {
        range.filter { index in
            let value = frames[index][keyPath: score]
            guard value >= 0 else { return false }
            let neighbors = max(range.lowerBound, index - 3)...min(range.upperBound - 1, index + 3)
            return neighbors.allSatisfy { other in
                let nearby = frames[other][keyPath: score]
                return value > nearby || (value == nearby && index <= other)
            }
        }
    }

    private func splitAtLongGaps(_ peaks: [Peak]) -> [[Peak]] {
        var passages: [[Peak]] = []
        var first = 0
        for index in peaks.indices.dropFirst() where peaks[index].frame - peaks[index - 1].frame > 130 {
            if index - first >= 3 { passages.append(Array(peaks[first..<index])) }
            first = index
        }
        if peaks.count - first >= 3 { passages.append(Array(peaks[first...])) }
        return passages
    }

    private func dominantPeriod(in passages: [[Peak]]) -> Double? {
        var votes = [Double](repeating: 0, count: 216)
        var intervals: [Double] = []
        for passage in passages {
            for (left, right) in zip(passage, passage.dropFirst()) {
                let period = Double(right.frame - left.frame)
                let bpm = 60 / (period * Self.step)
                guard Self.rates.contains(bpm) else { continue }
                intervals.append(period)
                let bin = Int(bpm.rounded())
                for candidate in max(0, bin - 4)...min(215, bin + 4) {
                    votes[candidate] += period * Double(5 - abs(candidate - bin))
                }
            }
        }
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[best] > 0 else { return nil }
        return median(intervals.filter { abs(60 / ($0 * Self.step) - Double(best)) <= 5 })
    }

    private func makeSections(_ peaks: [Peak], endingBefore cutoff: Int) -> [AudioBeatAnalysis.Section] {
        guard peaks.count >= 3 else { return [] }
        let anchors = peaks.indices.filter { peaks[$0].downbeat != nil }
        var boundaries: [Int] = []
        for anchor in anchors {
            if let prior = boundaries.last, anchor - prior == 1 {
                if (peaks[anchor].downbeat ?? 0) > (peaks[prior].downbeat ?? 0) {
                    boundaries[boundaries.count - 1] = anchor
                }
            } else {
                boundaries.append(anchor)
            }
        }

        let bars = zip(boundaries, boundaries.dropFirst()).map { $0..<$1 }
        let beatCounts = bars.map(\.count)
        let downbeats = Set(boundaries)
        var sections: [AudioBeatAnalysis.Section] = []
        var first = 0
        for (index, bar) in bars.enumerated() {
            if first < bar.lowerBound {
                appendUnmetered(first..<bar.lowerBound)
            }
            let count = bar.count
            let previous = index > 0 ? beatCounts[index - 1] : nil
            let next = index + 1 < beatCounts.count ? beatCounts[index + 1] : nil
            let gaps = bar.map { Double(peaks[$0 + 1].frame - peaks[$0].frame) }
            let period = median(gaps)
            let stable = period.map { typical in gaps.allSatisfy { matches($0, typical, tolerance: 0.25) } } ?? false
            // Keep model downbeats even when the bar length itself is ambiguous.
            let plausible = (2...12).contains(count) && stable &&
                (previous == count || next == count || previous != next || previous == nil)
            append(bar, beatsPerBar: plausible ? count : nil)
            first = bar.upperBound
        }
        if first < peaks.count { appendUnmetered(first..<peaks.count) }
        return sections

        func appendUnmetered(_ range: Range<Int>) {
            for first in stride(from: range.lowerBound, to: range.upperBound, by: 8) {
                append(first..<min(first + 8, range.upperBound), beatsPerBar: nil)
            }
        }

        func append(_ range: Range<Int>, beatsPerBar: Int?) {
            let intervals = range.compactMap { index -> Double? in
                guard peaks.indices.contains(index + 1) else { return nil }
                return Double(peaks[index + 1].frame - peaks[index].frame)
            }
            let fallback = range.lowerBound > 0
                ? Double(peaks[range.lowerBound].frame - peaks[range.lowerBound - 1].frame) : 0
            let period = median(intervals) ?? fallback
            guard period > 0 else { return }
            let lower = Double(peaks[range.lowerBound].frame) * Self.step
            let endFrame = range.upperBound < peaks.count
                ? Double(peaks[range.upperBound].frame) : Double(peaks[range.upperBound - 1].frame) + period
            let upper = min(min(endFrame, Double(cutoff)) * Self.step, duration)
            guard lower < upper else { return }
            let beats = range.enumerated().map { offset, index in
                AudioBeatAnalysis.Beat(
                    time: Double(peaks[index].frame) * Self.step,
                    indexInBar: beatsPerBar == nil ? nil : offset,
                    isModelDownbeat: downbeats.contains(index)
                )
            }
            sections.append(.init(range: lower..<upper, bpm: 60 / (period * Self.step), beatsPerBar: beatsPerBar, beats: beats))
        }
    }

    private func matches(_ value: Double, _ expected: Double, tolerance: Double) -> Bool {
        abs(value - expected) <= expected * tolerance
    }

    private func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    private func dominantSectionBPM(_ sections: [AudioBeatAnalysis.Section]) -> Double? {
        var totals: [Int: Double] = [:]
        for section in sections where Self.rates.contains(section.bpm) {
            let bin = Int(section.bpm.rounded())
            let weight = section.range.upperBound - section.range.lowerBound
            for center in bin - 4...bin + 4 {
                totals[center, default: 0] += weight * Double(5 - abs(center - bin))
            }
        }
        guard let center = totals.keys.sorted().max(by: { totals[$0, default: 0] < totals[$1, default: 0] }) else {
            return nil
        }
        var weightedBPM = 0.0
        var duration = 0.0
        for section in sections where abs(section.bpm - Double(center)) <= 5 {
            let length = section.range.upperBound - section.range.lowerBound
            weightedBPM += section.bpm * length
            duration += length
        }
        return duration > 0 ? weightedBPM / duration : nil
    }
}
