import Foundation

/// Swift port of the CASM decoder and its frozen 7F parameters (50 Hz).
/// Upstream: zhanh-he/casm-beat-tracking, e2366610089b0cf2033c9d3f8a27a0574ab3ca2a.
struct CASMBeatDecoder {
    struct Output {
        let beats: [Double]
        let downbeats: [Double]
        var usedBeatFallback = false
        var usedDownbeatFallback = false
    }

    private struct Timing {
        let period: Double
        let confidence: Double
    }

    private static let minimumInterval = 10
    private static let maximumInterval = 100
    private static let localWindow = 400
    private static let meters = [2, 3, 4, 5, 6, 7]

    func decode(_ frames: ArraySlice<BeatThisInference.Frame>) throws -> Output {
        let logits = frames.map { Double($0.beat) }
        let downbeatLogits = frames.map { Double($0.downbeat) }
        let probabilities = logits.map { 1 / (1 + exp(-$0)) }
        let candidates = localMaxima(probabilities).filter { probabilities[$0] >= 0.03 }
        guard !candidates.isEmpty else { return .init(beats: [], downbeats: []) }

        let directBeats = directPeaks(logits)
        let timing = try localTiming(probabilities: probabilities, candidates: candidates)
        var beats = try decodeBeats(logits, candidates: candidates, timing: timing)
        let usedBeatFallback = !directBeats.isEmpty &&
            !(0.85...1.8).contains(Double(beats.count) / Double(directBeats.count))
        if usedBeatFallback { beats = directBeats }
        let directDownbeats = snap(directPeaks(downbeatLogits), to: beats)
        let decodedDownbeats = try decodeDownbeats(downbeatLogits, at: beats)
        let usedDownbeatFallback = agreement(directDownbeats, decodedDownbeats) < 0.6
        return .init(
            beats: beats, downbeats: usedDownbeatFallback ? directDownbeats : decodedDownbeats,
            usedBeatFallback: usedBeatFallback, usedDownbeatFallback: usedDownbeatFallback
        )
    }

    private func localMaxima(_ values: [Double]) -> [Int] {
        guard values.count > 1 else { return Array(values.indices) }
        var peaks: [Int] = []
        if values[0] >= values[1] { peaks.append(0) }
        var index = 1
        while index < values.count - 1 {
            if values[index] > values[index - 1] {
                var right = index
                while right < values.count - 1, values[right] == values[right + 1] {
                    right += 1
                }
                if right < values.count - 1, values[right] > values[right + 1] {
                    peaks.append((index + right) / 2)
                }
                index = right
            }
            index += 1
        }
        let last = values.count - 1
        if values[last] >= values[last - 1] { peaks.append(last) }
        return peaks
    }

    private func directPeaks(_ logits: [Double]) -> [Double] {
        var peaks: [Double] = []
        var groupSize = 0
        for index in logits.indices where logits[index] > 0 {
            let window = max(0, index - 3)...min(index + 3, logits.count - 1)
            let value = logits[index]
            guard logits[window].allSatisfy({ $0 <= value }) else { continue }
            if let previous = peaks.last, Double(index) - previous <= 1 {
                groupSize += 1
                peaks[peaks.count - 1] += (Double(index) - previous) / Double(groupSize)
            } else {
                peaks.append(Double(index))
                groupSize = 1
            }
        }
        return peaks
    }

    private func localTiming(probabilities: [Double], candidates: [Int]) throws -> [Timing] {
        let minimum = Self.minimumInterval
        let maximum = min(Self.maximumInterval, probabilities.count - 1)
        guard maximum >= minimum else {
            return candidates.map { _ in Timing(period: Double(minimum), confidence: 0) }
        }

        let squaredPrefix = prefixSum(probabilities.map { $0 * $0 })
        var windows: [(start: Int, end: Int, energy: Double)] = []
        for frame in candidates {
            let start = max(0, frame - Self.localWindow / 2)
            let end = min(probabilities.count, frame + Self.localWindow / 2)
            let energy = (squaredPrefix[end] - squaredPrefix[start]) / Double(Self.localWindow)
            windows.append((start, end, energy))
        }

        // Keep only per-event scores. Prefix sums implement the reference's centered
        // zero-padded box filter without allocating a dense frame-by-tempo matrix.
        let stride = maximum - minimum + 1
        var scores = [Float](repeating: 0, count: windows.count * stride)
        var cross = [Double](repeating: 0, count: probabilities.count + 1)
        for lag in minimum...maximum {
            try Task.checkCancellation()
            cross[lag] = 0
            for index in lag..<probabilities.count {
                cross[index + 1] = cross[index] + probabilities[index] * probabilities[index - lag]
            }
            let bias = pow(Double(minimum) / Double(lag), 0.15)
            for (index, window) in windows.enumerated() {
                let shiftedStart = max(0, window.start - lag)
                let shiftedEnd = max(0, window.end - lag)
                let shiftedEnergy = (squaredPrefix[shiftedEnd] - squaredPrefix[shiftedStart]) / Double(Self.localWindow)
                let numerator = (cross[window.end] - cross[window.start]) / Double(Self.localWindow)
                scores[index * stride + lag - minimum] = Float(numerator * bias / sqrt(window.energy * shiftedEnergy + 1e-8))
            }
        }

        let timing: [Timing] = candidates.indices.map { index in
            let column = scores[index * stride..<(index + 1) * stride]
            let best = column.indices.max(by: { column[$0] < column[$1] }) ?? column.startIndex
            let bestScore = column[best]
            var alternative = -Float.infinity
            for row in column.indices where abs(row - best) > 2 {
                alternative = max(alternative, column[row])
            }
            let confidence = alternative.isFinite
                ? min(1, max(0, (bestScore - alternative) / (abs(bestScore) + 1e-6))) : 1
            return Timing(period: Double(best - column.startIndex + minimum), confidence: Double(confidence))
        }
        guard timing.count >= 5 else { return timing }
        return timing.indices.map { index in
            let neighbors = (-2...2).map { timing[min(max(index + $0, 0), timing.count - 1)] }
            return Timing(
                period: neighbors.map(\.period).sorted()[2],
                confidence: neighbors.map(\.confidence).sorted()[2]
            )
        }
    }

    private func prefixSum(_ values: [Double]) -> [Double] {
        var sum = [Double](repeating: 0, count: values.count + 1)
        for index in values.indices { sum[index + 1] = sum[index] + values[index] }
        return sum
    }

    private func decodeBeats(_ logits: [Double], candidates: [Int], timing: [Timing]) throws -> [Double] {
        var scores = candidates.map { min(6, max(-6, logits[$0] / 2)) }
        var previous = [Int](repeating: -1, count: candidates.count)
        var left = 0
        for end in candidates.indices {
            if end.isMultiple(of: 1024) { try Task.checkCancellation() }
            while left < end, candidates[end] - candidates[left] > Self.maximumInterval { left += 1 }
            var bestScore = 0.0
            for start in left..<end {
                let interval = candidates[end] - candidates[start]
                guard interval >= Self.minimumInterval else { break }
                let expected = sqrt(timing[end].period * timing[start].period)
                let confidence = sqrt(timing[end].confidence * timing[start].confidence)
                let sigma = 0.15 + (1 - confidence) * 0.4
                let error = log(Double(interval) / expected) / sigma
                let score = scores[start] - 2 * confidence * error * error
                if score > bestScore {
                    bestScore = score
                    previous[end] = start
                }
            }
            scores[end] += bestScore
        }

        var end = scores.indices.max(by: { scores[$0] < scores[$1] }) ?? 0
        var path: [Double] = []
        while end >= 0 {
            path.append(Double(candidates[end]))
            end = previous[end]
        }
        return path.reversed()
    }

    private func decodeDownbeats(_ logits: [Double], at beats: [Double]) throws -> [Double] {
        guard !beats.isEmpty else { return [] }
        let meters = Self.meters
        let width = meters.count
        let maxMeter = meters[width - 1]
        var scores = [Double](repeating: -.infinity, count: beats.count * width)
        var previousMeter = [Int](repeating: -1, count: scores.count)
        for (beat, frame) in beats.enumerated() {
            if beat.isMultiple(of: 1024) { try Task.checkCancellation() }
            let logit = logits[Int(frame.rounded(.toNearestOrEven))]
            let nodeScore = min(6, max(-6, logit / 4))
            for (meterIndex, meter) in meters.enumerated() {
                let slot = beat * width + meterIndex
                let previousBeat = beat - meter
                if previousBeat < 0 {
                    scores[slot] = nodeScore
                    continue
                }
                let prior = previousBeat * width
                for alternative in meters.indices {
                    let score = scores[prior + alternative] - (alternative == meterIndex ? 0 : 3) + nodeScore
                    if score > scores[slot] {
                        scores[slot] = score
                        previousMeter[slot] = alternative
                    }
                }
            }
        }

        let firstSlot = max(0, beats.count - maxMeter) * width
        guard var slot = (firstSlot..<scores.count).max(by: { scores[$0] < scores[$1] }) else { return [] }
        var path: [Double] = []
        while slot >= 0 {
            let beat = slot / width
            path.append(beats[beat])
            let prior = previousMeter[slot]
            if prior < 0 { break }
            slot = (beat - meters[slot % width]) * width + prior
        }
        return path.reversed()
    }

    private func snap(_ downbeats: [Double], to beats: [Double]) -> [Double] {
        guard !beats.isEmpty else { return [] }
        var result: [Double] = []
        var index = 0
        for downbeat in downbeats {
            while index + 1 < beats.count, abs(beats[index + 1] - downbeat) < abs(beats[index] - downbeat) {
                index += 1
            }
            if result.last != beats[index] { result.append(beats[index]) }
        }
        return result
    }

    private func agreement(_ direct: [Double], _ decoded: [Double]) -> Double {
        let total = direct.count + decoded.count
        guard total > 0 else { return 1 }
        var left = 0
        var right = 0
        var matches = 0
        while left < direct.count, right < decoded.count {
            let difference = direct[left] - decoded[right]
            if abs(difference) <= 3.5 {
                matches += 1
                left += 1
                right += 1
            } else if difference < 0 {
                left += 1
            } else {
                right += 1
            }
        }
        return 2 * Double(matches) / Double(total)
    }
}
