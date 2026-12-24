import AVFoundation
import Observation

struct SmartMixHandoff {
    let url: URL
    let position: () -> TimeInterval
    let fadeOut: (Float) -> Void
    let finish: () -> Void
}

struct SmartMixPlan {
    let outgoingStart: TimeInterval
    let incomingStart: TimeInterval
    let duration: TimeInterval
    let incomingRate: Double
    let playbackRate: Double

    init?(outgoing: AudioBeatAnalysis, incoming: AudioBeatAnalysis, playbackRate: Double) {
        let tail = outgoing.tail.sections
        let head = incoming.head.sections
        guard let tailFirst = tail.first, let tailLast = tail.last,
              let headFirst = head.first, let headLast = head.last,
              playbackRate.isFinite, playbackRate > 0 else { return nil }

        let tailEnd = tailLast.range.upperBound
        let headEnd = headLast.range.upperBound
        let nominalLength = min(tailEnd - tailFirst.range.lowerBound, headEnd - headFirst.range.lowerBound)
        guard nominalLength.isFinite, nominalLength >= 1 else { return nil }
        let preferredStart = tailEnd - nominalLength

        typealias Anchor = (beat: AudioBeatAnalysis.Beat, section: AudioBeatAnalysis.Section)
        func anchors(_ sections: [AudioBeatAnalysis.Section]) -> [Anchor] {
            sections.flatMap { section in
                section.beats.filter { section.range.contains($0.time) }.map { ($0, section) }
            }
        }
        let tailBeats = anchors(tail)
        let headBeats = anchors(head)
        let tailWindow = max(2.5, 240 / tailLast.bpm)
        let headWindow = max(2.5, 240 / headFirst.bpm)
        let outgoingCandidates = tailBeats.filter { abs($0.beat.time - preferredStart) <= tailWindow }
        let incomingCandidates = headBeats.filter { $0.beat.time - headFirst.range.lowerBound <= headWindow }

        var best: (score: Double, start: Double, head: Double, length: Double, rate: Double)?
        for outgoing in outgoingCandidates {
            for incoming in incomingCandidates {
                let ratio = outgoing.section.bpm / incoming.section.bpm
                guard ratio.isFinite, ratio > 0 else { continue }

                for foldedRatio in [ratio, ratio / 2, ratio * 2] {
                    let rate = min(max(foldedRatio, 0.8), 1.25)
                    // Hold tempo through most of the overlap, then return to the selected rate.
                    let averageRate = 0.875 * rate + 0.125
                    let length = min(tailEnd - outgoing.beat.time, (headEnd - incoming.beat.time) / averageRate)
                    guard length >= 1, length >= nominalLength * 0.6 else { continue }

                    let beatShift = abs(outgoing.beat.time - preferredStart) +
                        (incoming.beat.time - headFirst.range.lowerBound)
                    let tempoError = abs(log(foldedRatio / rate))
                    var score = beatShift + abs(log(rate)) * 8 + tempoError * 30
                    if outgoing.beat.isDownbeat && incoming.beat.isDownbeat {
                        score -= 8
                        if let tailMeter = outgoing.section.beatsPerBar, let headMeter = incoming.section.beatsPerBar {
                            let barRatio = Double(tailMeter) * rate / (Double(headMeter) * ratio)
                            if abs(barRatio - 1) < 0.1 { score -= 4 }
                        }
                    }
                    if let best, score >= best.score { continue }
                    best = (score, outgoing.beat.time, incoming.beat.time, length, rate)
                }
            }
        }

        if let best {
            outgoingStart = best.start
            incomingStart = best.head
            duration = best.length / playbackRate
            incomingRate = best.rate * playbackRate
        } else {
            let ratio = tailLast.bpm / headFirst.bpm
            let rate = [ratio, ratio / 2, ratio * 2]
                .filter { (0.8...1.25).contains($0) }
                .min { abs(log($0)) < abs(log($1)) } ?? 1
            let length = min(nominalLength, (headEnd - headFirst.range.lowerBound) / (0.875 * rate + 0.125))
            guard length >= 1 else { return nil }
            outgoingStart = tailEnd - length
            incomingStart = headFirst.range.lowerBound
            duration = length / playbackRate
            incomingRate = rate * playbackRate
        }
        self.playbackRate = playbackRate
    }
}

/// Transport and effect automation run on a serial queue. The listening sheet
/// observes only phase changes and draws progress against the same host clock.
@MainActor
@Observable
final class SmartMixEngine {
    private(set) var isActive = false
    private(set) var isOverlapping = false
    private(set) var showsIncoming = false

    @ObservationIgnored private var deck: Deck?
    @ObservationIgnored private var startHostTime: UInt64?
    @ObservationIgnored private var plan: SmartMixPlan?
    @ObservationIgnored private var cleanup: (() -> Void)?

    func prepare(plan: SmartMixPlan, url: URL) async throws {
        let deck = Deck()
        try await deck.prepare(plan: plan, url: url)
        guard !Task.isCancelled else {
            deck.stop()
            throw CancellationError()
        }
        self.deck?.stop()
        self.deck = deck
        self.plan = plan
    }

    var incomingTime: TimeInterval {
        guard let startHostTime, let plan else { return 0 }
        let now = mach_absolute_time()
        let elapsed = AVAudioTime.seconds(forHostTime: now - min(now, startHostTime))
        let glideStart = plan.duration * 0.75
        let glideDuration = plan.duration - glideStart
        let glide = min(max((elapsed - glideStart) / glideDuration, 0), 1)
        let rateDifference = plan.playbackRate - plan.incomingRate
        // Integral of smoothstep, used by the progress bar and the handoff seek.
        let integratedGlide = glide * glide * glide * (1 - glide / 2)
        return plan.incomingStart + min(elapsed, plan.duration) * plan.incomingRate +
            glideDuration * rateDifference * integratedGlide +
            max(0, elapsed - plan.duration) * plan.playbackRate
    }

    func start(
        after delay: TimeInterval, setOutgoingGain: @escaping (Float) -> Void,
        onOverlapFinished: @escaping () -> Void
    ) {
        guard !isActive, let deck, let plan else { return }
        let hostTime = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: max(0, delay))
        startHostTime = hostTime
        isActive = true
        cleanup = { setOutgoingGain(1) }

        deck.start(plan: plan, at: hostTime) { [weak self, weak deck] event in
            DispatchQueue.main.async {
                guard let self, let deck, self.deck === deck, self.isActive else { return }
                switch event {
                case .gain(let gain):
                    if !self.isOverlapping { self.isOverlapping = true }
                    setOutgoingGain(gain)
                case .midpoint:
                    self.showsIncoming = true
                case .finished:
                    self.isOverlapping = false
                    setOutgoingGain(0)
                    onOverlapFinished()
                case .interrupted:
                    self.stop()
                }
            }
        }
    }

    func setIncomingGain(_ gain: Float) {
        deck?.setGain(gain)
    }

    func stop() {
        deck?.stop()
        deck = nil
        plan = nil
        startHostTime = nil
        isActive = false
        isOverlapping = false
        showsIncoming = false
        cleanup?()
        cleanup = nil
    }

    private final class Deck: @unchecked Sendable {
        enum Event: Sendable {
            case gain(Float), midpoint, finished, interrupted
        }

        private let queue = DispatchQueue(label: "PiliPod.SmartMixAudio", qos: .userInitiated)
        private var engine: AVAudioEngine?
        private var node: AVAudioPlayerNode?
        private var pitch: AVAudioUnitTimePitch?
        private var equalizer: AVAudioUnitEQ?
        private var file: AVAudioFile?
        private var timer: DispatchSourceTimer?

        func prepare(plan: SmartMixPlan, url: URL) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    do {
                        let file = try AVAudioFile(forReading: url)
                        let format = file.processingFormat
                        let start = AVAudioFramePosition(plan.incomingStart * format.sampleRate)
                        guard (1...2).contains(format.channelCount), format.sampleRate > 0,
                              start >= 0, start < file.length else {
                            throw AudioBeatAnalyzer.Failure.unreadableAudio
                        }

                        let engine = AVAudioEngine()
                        let node = AVAudioPlayerNode()
                        let pitch = AVAudioUnitTimePitch()
                        let eq = AVAudioUnitEQ(numberOfBands: 1)
                        let band = eq.bands[0]
                        band.filterType = .lowShelf
                        band.frequency = 180
                        band.gain = -14
                        band.bypass = false
                        pitch.rate = Float(plan.incomingRate)
                        engine.attach(node)
                        engine.attach(pitch)
                        engine.attach(eq)
                        engine.connect(node, to: pitch, format: format)
                        engine.connect(pitch, to: eq, format: format)
                        engine.connect(eq, to: engine.mainMixerNode, format: format)
                        engine.mainMixerNode.outputVolume = 0
                        node.scheduleSegment(
                            file, startingFrame: start,
                            frameCount: AVAudioFrameCount(clamping: file.length - start), at: nil
                        )
                        engine.prepare()
                        self.file = file
                        self.engine = engine
                        self.node = node
                        self.pitch = pitch
                        self.equalizer = eq
                        try engine.start()
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        func start(plan: SmartMixPlan, at hostTime: UInt64, publish: @escaping @Sendable (Event) -> Void) {
            queue.async {
                guard let engine = self.engine, engine.isRunning, let node = self.node else {
                    publish(.interrupted)
                    return
                }
                node.play(at: AVAudioTime(hostTime: hostTime))
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                var passedMidpoint = false
                var finished = false
                timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    guard let engine = self.engine, engine.isRunning else {
                        self.timer?.cancel()
                        self.timer = nil
                        publish(.interrupted)
                        return
                    }
                    let now = mach_absolute_time()
                    guard now >= hostTime else { return }
                    let elapsed = AVAudioTime.seconds(forHostTime: now - hostTime)
                    let fraction = min(elapsed / plan.duration, 1)
                    if !finished {
                        let eased = fraction * fraction * (3 - 2 * fraction)
                        engine.mainMixerNode.outputVolume = Float(sin(fraction * .pi / 2))
                        self.equalizer?.bands[0].gain = Float(-14 * (1 - eased))
                        let glide = max(0, fraction * 4 - 3)
                        let blend = glide * glide * (3 - 2 * glide)
                        if glide > 0 {
                            self.pitch?.rate = Float(plan.incomingRate + (plan.playbackRate - plan.incomingRate) * blend)
                        }
                        if fraction >= 1 {
                            finished = true
                            publish(.finished)
                        } else {
                            publish(.gain(Float(cos(fraction * .pi / 2))))
                        }
                    }
                    if fraction >= 0.5, !passedMidpoint {
                        passedMidpoint = true
                        publish(.midpoint)
                    }
                }
                self.timer = timer
                timer.resume()
            }
        }

        func setGain(_ gain: Float) {
            queue.async { self.engine?.mainMixerNode.outputVolume = gain }
        }

        func stop() {
            queue.async {
                self.timer?.cancel()
                self.timer = nil
                self.node?.stop()
                self.engine?.stop()
                self.engine = nil
                self.node = nil
                self.pitch = nil
                self.equalizer = nil
                self.file = nil
            }
        }
    }
}
