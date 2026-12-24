import AVFoundation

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
        let energy: Float
        let diagnostics: ListenVideoAudioDiagnostics
    }

    private struct Frame {
        let start: TimeInterval
        let end: TimeInterval
        let energy: Float
    }

    private var frames: [Frame] = []
    private var bass: Float = 0
    private var bassBaseline: Float = 0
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
                bass = 0
                bassBaseline = 0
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
        return Sample(energy: (current?.energy ?? 0) * gain, diagnostics: diagnostics)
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
        let bassCoefficient = Float(1 - exp(-2 * .pi * 150 / sampleRate))
        var windows: [Frame] = []
        for first in stride(from: 0, to: frameCount, by: windowLength) {
            let end = min(first + windowLength, frameCount)
            var power: Float = 0
            var bassPower: Float = 0
            for index in first ..< end {
                let value = sample(index)
                bass += (value - bass) * bassCoefficient
                power += value * value
                bassPower += bass * bass
            }

            let count = Float(end - first)
            let rms = sqrt(power / count)
            let bassRMS = sqrt(bassPower / count)
            let transient = min(max((bassRMS - bassBaseline) * 5, 0), 1)
            let windowDuration = Double(count) / sampleRate
            bassBaseline += (bassRMS - bassBaseline) * Float(1 - exp(-windowDuration / 0.25))
            let level = min(max((20 * log10(max(rms, 0.0001)) + 45) / 35, 0), 1)
            windows.append(Frame(
                start: start + Double(first) * secondsPerFrame,
                end: start + Double(end) * secondsPerFrame,
                energy: min(level * 0.38 + transient * 0.85, 1)
            ))
        }
        return windows
    }
}
