import AVFoundation

struct ListenVideoBandLevels: Equatable, Sendable {
    var low: Float = 0
    var mid: Float = 0
    var high: Float = 0
}

struct ListenVideoAudioDiagnostics: Equatable, Sendable {
    var sampleOffset: TimeInterval?
    var secondsAhead: TimeInterval = 0
    var bufferCount = 0
    var sampleRate: Int?
    var channelCount: Int?
}

/// Reads a short window ahead of the HLS playhead and keeps only timestamped energy values.
actor AudioEnvelopeAnalyzer {
    struct Sample: Sendable {
        let levels: ListenVideoBandLevels
        let diagnostics: ListenVideoAudioDiagnostics
    }

    private struct Frame {
        let start: TimeInterval
        let end: TimeInterval
        let levels: ListenVideoBandLevels
    }

    private var frames: [Frame] = []
    private var bandAnalyzer: BandAnalyzer?
    private var diagnostics = ListenVideoAudioDiagnostics()

    @available(iOS 27.0, *)
    func sample(from output: AVPlayerItemSampleBufferOutput, at time: TimeInterval) -> Sample {
        let lookahead = 0.30
        // Bound both the time window and the work per playback tick.
        for _ in 0 ..< 32 {
            guard !Task.isCancelled, (frames.last?.end ?? -.infinity) < time + lookahead,
                  let result = output.nextAvailableSampleBuffer()
            else { break }
            if result.sequenceWasRestarted {
                frames.removeAll(keepingCapacity: true)
                bandAnalyzer = nil
                diagnostics = ListenVideoAudioDiagnostics()
            }

            let buffer = result.sampleBuffer
            let timestamp = buffer.outputPresentationTimeStamp.seconds
            let duration = buffer.outputDuration.seconds
            guard timestamp.isFinite,
                  let analyzed = buffer.withUnsafeSampleBuffer({
                      measure($0, startingAt: timestamp, duration: duration, near: time)
                  })
            else { continue }

            frames.append(contentsOf: analyzed)
            diagnostics.bufferCount += 1
        }

        // Preserve the most recent window even when the decoder briefly has nothing to deliver.
        if let index = frames.lastIndex(where: { $0.start <= time }), index > 0 {
            frames.removeFirst(index)
        }
        let current = frames.first.flatMap { $0.start <= time ? $0 : nil }
        let gap = current.map { max(time - $0.end, 0) } ?? .infinity
        let hold = 0.08
        let fade = 0.24
        let gain = Float(1 - min(max((gap - hold) / fade, 0), 1))
        diagnostics.sampleOffset = current.flatMap { gap < hold + fade ? min($0.end - time, 0) : nil }
        diagnostics.secondsAhead = max((frames.last?.end ?? time) - time, 0)
        let levels = current?.levels ?? ListenVideoBandLevels()
        return Sample(
            levels: ListenVideoBandLevels(low: levels.low * gain, mid: levels.mid * gain, high: levels.high * gain),
            diagnostics: diagnostics
        )
    }

    private func measure(
        _ buffer: CMSampleBuffer,
        startingAt start: TimeInterval,
        duration: TimeInterval,
        near time: TimeInterval
    ) -> [Frame]? {
        let frameCount = buffer.numSamples
        guard frameCount > 0, let description = buffer.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate.isFinite, format.mSampleRate > 0
        else { return nil }

        let mediaDuration = duration.isFinite && duration > 0 ? duration :
            Double(frameCount) / format.mSampleRate
        guard start + mediaDuration >= time - 0.32 else { return nil }

        let windows: [Frame]? = try? buffer.withAudioBufferList(
            flags: .audioBufferListAssure16ByteAlignment
        ) { list, _ in
            // The output requests mono. Respect the returned layout and use the first channel
            // if the renderer supplies a different layout.
            guard let plane = list.first, let data = plane.mData else { return nil }
            let stride = max(Int(plane.mNumberChannels), 1)
            let sampleCount = frameCount * stride
            let byteCount = Int(plane.mDataByteSize)
            let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0

            func analyze(_ sample: (Int) -> Float) -> [Frame] {
                measureWindows(
                    frameCount: frameCount, sampleRate: format.mSampleRate,
                    start: start, mediaDuration: mediaDuration, sample: sample
                )
            }

            switch (isFloat, format.mBitsPerChannel) {
            case (true, 32) where byteCount == sampleCount * MemoryLayout<Float>.stride:
                let values = data.assumingMemoryBound(to: Float.self)
                return analyze { values[$0 * stride] }
            case (true, 64) where byteCount == sampleCount * MemoryLayout<Double>.stride:
                let values = data.assumingMemoryBound(to: Double.self)
                return analyze { Float(values[$0 * stride]) }
            case (false, 16) where byteCount == sampleCount * MemoryLayout<Int16>.stride:
                let values = data.assumingMemoryBound(to: Int16.self)
                return analyze {
                    Float(values[$0 * stride]) / 32_768
                }
            case (false, 32) where byteCount == sampleCount * MemoryLayout<Int32>.stride:
                let values = data.assumingMemoryBound(to: Int32.self)
                return analyze {
                    Float(values[$0 * stride]) / 2_147_483_648
                }
            default:
                return nil
            }
        }
        if windows != nil {
            diagnostics.sampleRate = Int(format.mSampleRate.rounded())
            diagnostics.channelCount = Int(format.mChannelsPerFrame)
        }
        return windows
    }

    private func measureWindows(
        frameCount: Int,
        sampleRate: Double,
        start: TimeInterval,
        mediaDuration: TimeInterval,
        sample: (Int) -> Float
    ) -> [Frame] {
        let windowLength = max(Int(sampleRate * 0.025), 1)
        let secondsPerFrame = mediaDuration / Double(frameCount)
        var analyzer = bandAnalyzer.flatMap { $0.sampleRate == sampleRate ? $0 : nil } ??
            BandAnalyzer(sampleRate: sampleRate)
        var windows: [Frame] = []
        for first in stride(from: 0, to: frameCount, by: windowLength) {
            let end = min(first + windowLength, frameCount)
            windows.append(Frame(
                start: start + Double(first) * secondsPerFrame,
                end: start + Double(end) * secondsPerFrame,
                levels: analyzer.measure(first ..< end, sample: sample)
            ))
        }
        bandAnalyzer = analyzer
        return windows
    }

    private struct BandAnalyzer {
        let sampleRate: Double
        private var bass: Crossover
        private var treble: Crossover
        private var baseline = SIMD3<Float>.zero

        init(sampleRate: Double) {
            self.sampleRate = sampleRate
            bass = Crossover(frequency: 250, sampleRate: sampleRate)
            treble = Crossover(frequency: 2_500, sampleRate: sampleRate)
        }

        mutating func measure(_ range: Range<Int>, sample: (Int) -> Float) -> ListenVideoBandLevels {
            var power = SIMD3<Float>.zero
            for index in range {
                let (low, upper) = bass.split(sample(index))
                let (mid, high) = treble.split(upper)
                let bands = SIMD3(low, mid, high)
                power += bands * bands
            }

            let count = Float(range.count)
            let rms = SIMD3(sqrt(power.x / count), sqrt(power.y / count), sqrt(power.z / count))
            let levels = ListenVideoBandLevels(
                low: response(rms.x, baseline.x, floor: -48),
                mid: response(rms.y, baseline.y, floor: -53),
                high: response(rms.z, baseline.z, floor: -59)
            )
            let duration = Double(range.count) / sampleRate
            baseline += (rms - baseline) * Float(1 - exp(-duration / 0.25))
            return levels
        }

        private func response(_ rms: Float, _ average: Float, floor: Float) -> Float {
            let decibels = 20 * log10(max(rms, 0.0001))
            let level = min(max((decibels - floor) / 38, 0), 1)
            let transient = min(max(log10((rms + 0.003) / (average + 0.003)) * 1.8, 0), 1)
            return min(level * 0.50 + transient * sqrt(level) * 0.62, 1)
        }
    }

    /// Two second-order Butterworth filters share a cutoff but keep separate state.
    private struct Crossover {
        private var lowPass: Filter
        private var highPass: Filter

        init(frequency: Double, sampleRate: Double) {
            let angle = 2 * Double.pi * min(frequency / sampleRate, 0.45)
            let cosine = cos(angle)
            let alpha = sin(angle) / sqrt(2)
            let divisor = 1 + alpha
            let feedback = (Float(-2 * cosine / divisor), Float((1 - alpha) / divisor))
            let low = Float((1 - cosine) / (2 * divisor))
            let high = Float((1 + cosine) / (2 * divisor))
            lowPass = Filter(b0: low, b1: 2 * low, a1: feedback.0, a2: feedback.1)
            highPass = Filter(b0: high, b1: -2 * high, a1: feedback.0, a2: feedback.1)
        }

        mutating func split(_ value: Float) -> (low: Float, high: Float) {
            (lowPass.process(value), highPass.process(value))
        }

        private struct Filter {
            let b0: Float
            let b1: Float
            let a1: Float
            let a2: Float
            private var z1: Float = 0
            private var z2: Float = 0

            init(b0: Float, b1: Float, a1: Float, a2: Float) {
                self.b0 = b0
                self.b1 = b1
                self.a1 = a1
                self.a2 = a2
            }

            mutating func process(_ input: Float) -> Float {
                let output = input * b0 + z1
                z1 = input * b1 + z2 - a1 * output
                z2 = input * b0 - a2 * output
                return output
            }
        }
    }
}
