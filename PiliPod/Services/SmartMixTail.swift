import AVFoundation

/// Processes only the outgoing tail. The incoming HLS player never has to change
/// speed, switch sources or seek when it becomes the playlist player.
actor SmartMixTail {
    private lazy var engine = AVAudioEngine()
    private lazy var source = AVAudioPlayerNode()
    private lazy var pitch = AVAudioUnitTimePitch()
    private lazy var equalizer = AVAudioUnitEQ(numberOfBands: 1)
    private let plan: SmartMixPlan
    private var isScheduled = false

    init(plan: SmartMixPlan) {
        self.plan = plan
    }

    func prepare(url: URL, duration: TimeInterval) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let start = plan.outgoingStart
        // Decode just this passage before playback. Don't replace the playing
        // stream with a stale, truncated, or differently edited analysis file.
        let length = plan.tailMediaDuration
        guard (1...2).contains(format.channelCount), sampleRate > 0,
              abs(Double(file.length) / sampleRate - duration) < 0.2,
              start >= 0, start < duration, length.isFinite, length > 0,
              (length + 1) * sampleRate <= 4_000_000 else {
            throw AudioBeatAnalyzer.Failure.unreadableAudio
        }
        let first = AVAudioFramePosition((start * sampleRate).rounded())
        let count = min(file.length - first, AVAudioFramePosition(ceil((length + 1) * sampleRate)))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { throw AudioBeatAnalyzer.Failure.unreadableAudio }
        file.framePosition = first
        try file.read(into: buffer)
        guard Double(buffer.frameLength) / sampleRate >= length - 0.05 else {
            throw AudioBeatAnalyzer.Failure.unreadableAudio
        }
        try Task.checkCancellation()
        pitch.rate = Float(plan.playbackRate)
        let bass = equalizer.bands[0]
        bass.filterType = .lowShelf
        bass.frequency = 180
        bass.gain = 0
        bass.bypass = false
        engine.attach(source)
        engine.attach(pitch)
        engine.attach(equalizer)
        engine.connect(source, to: pitch, format: format)
        engine.connect(pitch, to: equalizer, format: format)
        engine.connect(equalizer, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0
        source.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { await self?.stop() }
        }
        engine.prepare()
    }

    func start(at hostTime: CMTime) {
        guard !Task.isCancelled else { return }
        do {
            try engine.start()
        } catch {
            return
        }
        let latency = pitch.latency + equalizer.latency
        let renderTime = hostTime - CMTime(seconds: latency, preferredTimescale: 60_000)
        guard engine.isRunning,
              renderTime > CMClockGetTime(CMClockGetHostTimeClock()) else {
            stop()
            return
        }
        source.play(at: AVAudioTime(hostTime: CMClockConvertHostTimeToSystemUnits(renderTime)))
        isScheduled = true
    }

    /// Returns the share of the outgoing gain still carried by its original HLS stream.
    func update(elapsed: TimeInterval, gain: Float) -> Float {
        guard isScheduled, engine.isRunning, source.isPlaying else { return 1 }
        guard let time = source.lastRenderTime,
              let rendered = source.playerTime(forNodeTime: time), rendered.sampleTime > 0 else {
            if elapsed >= 0.2 { stop() }
            return 1
        }
        let glide = (elapsed - SmartMixPlan.glideStart) / (SmartMixPlan.glideEnd - SmartMixPlan.glideStart)
        let rate = Float(plan.playbackRate * (1 + (plan.outgoingTempo - 1) * smoothstep(glide)))
        if abs(pitch.rate - rate) > 0.00001 { pitch.rate = rate }
        equalizer.bands[0].gain = Float(-14 * smoothstep((elapsed / plan.duration - 0.12) / 0.66))
        // Both paths carry the same signal until the glide, so use complementary gains.
        let processed = Float(smoothstep((elapsed - 0.08) / 0.16))
        engine.mainMixerNode.outputVolume = processed * gain
        return 1 - processed
    }

    func stop() {
        isScheduled = false
        source.stop()
        engine.stop()
    }

    private func smoothstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
