import AVFoundation
import Observation

struct SmartMixHandoff {
    let cid: Int
    let stream: DashStream
    let adopt: () -> PlaybackSession?
}

struct SmartMixPlan {
    let outgoingStart: TimeInterval
    let incomingStart: TimeInterval
    let duration: TimeInterval
    let incomingRate: Double
    let playbackRate: Double

    // Complete rate changes while both tracks still cover the transition.
    static let rateGlideStart = 0.40
    static let rateGlideEnd = 0.75

    private static func averageRate(_ rate: Double) -> Double {
        let matchedFraction = (rateGlideStart + rateGlideEnd) / 2
        return rate * matchedFraction + (1 - matchedFraction)
    }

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
                    let length = min(
                        tailEnd - outgoing.beat.time, (headEnd - incoming.beat.time) / Self.averageRate(rate)
                    )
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
            let length = min(nominalLength, (headEnd - headFirst.range.lowerBound) / Self.averageRate(rate))
            guard length >= 1 else { return nil }
            outgoingStart = tailEnd - length
            incomingStart = headFirst.range.lowerBound
            duration = length / playbackRate
            incomingRate = rate * playbackRate
        }
        self.playbackRate = playbackRate
    }
}

/// Keeps the incoming HLS player alive from preroll through playlist adoption.
@MainActor
@Observable
final class SmartMixEngine {
    private(set) var isActive = false
    private(set) var isOverlapping = false
    private(set) var showsIncoming = false

    @ObservationIgnored private var incoming: PlaybackSession?
    @ObservationIgnored private var plan: SmartMixPlan?
    @ObservationIgnored private var automation: Task<Void, Never>?
    @ObservationIgnored private var restoreOutgoing: (() -> Void)?

    func prepare(plan: SmartMixPlan, stream: DashStream) async throws {
        let player = PlaybackSession()
        do {
            try await player.prepareSmartMix(stream: stream, position: plan.incomingStart, rate: plan.incomingRate)
            try Task.checkCancellation()
        } catch {
            player.stop()
            throw error
        }
        incoming?.stop()
        incoming = player
        self.plan = plan
    }

    var incomingTime: TimeInterval { incoming?.playbackClockPosition ?? 0 }
    var incomingLevels: ListenVideoBandLevels { incoming?.listenVideoBandLevels ?? .init() }

    func start(
        after delay: TimeInterval, setOutgoingGain: @escaping (Float) -> Void,
        onOverlapFinished: @escaping () -> Void
    ) {
        guard !isActive, let incoming, let plan else { return }
        let clock = CMClockGetHostTimeClock()
        let start = CMClockGetTime(clock) + CMTime(seconds: delay, preferredTimescale: 60_000)
        isActive = true
        restoreOutgoing = { setOutgoingGain(1) }
        incoming.startSmartMix(at: start)

        automation = Task { @MainActor [weak self, weak incoming] in
            var previousPosition = plan.incomingStart
            var lastAdvance: TimeInterval = 0
            var lastRateUpdate: TimeInterval = -.infinity
            var didRestorePlaybackRate = false
            while !Task.isCancelled, let self, let incoming {
                let elapsed = (CMClockGetTime(clock) - start).seconds
                if elapsed < 0 {
                    try? await Task.sleep(for: .seconds(-elapsed))
                    continue
                }

                // Keep the normal track audible if the preroll underruns.
                guard incoming.wantsPlayback, !incoming.isBuffering, !incoming.hasFailedPlayback else {
                    self.stop()
                    return
                }
                let position = incoming.playbackClockPosition
                if position.isFinite, position > previousPosition {
                    previousPosition = position
                    lastAdvance = elapsed
                } else if elapsed - lastAdvance > 0.2 {
                    self.stop()
                    return
                }
                guard previousPosition > plan.incomingStart else {
                    try? await Task.sleep(for: .milliseconds(16))
                    continue
                }

                let fraction = min(elapsed / plan.duration, 1)
                if !self.isOverlapping { self.isOverlapping = true }
                incoming.setVolume(Float(sin(fraction * .pi / 2)))
                setOutgoingGain(Float(cos(fraction * .pi / 2)))
                if !didRestorePlaybackRate {
                    if fraction >= SmartMixPlan.rateGlideEnd {
                        if incoming.playbackRate != plan.playbackRate {
                            incoming.setPlaybackRate(plan.playbackRate)
                        }
                        didRestorePlaybackRate = true
                    } else if fraction > SmartMixPlan.rateGlideStart, elapsed - lastRateUpdate >= 0.12 {
                        let glide = (fraction - SmartMixPlan.rateGlideStart) /
                            (SmartMixPlan.rateGlideEnd - SmartMixPlan.rateGlideStart)
                        let rate = plan.incomingRate + (plan.playbackRate - plan.incomingRate) *
                            glide * glide * (3 - 2 * glide)
                        if abs(rate - incoming.playbackRate) >= 0.003 {
                            incoming.setPlaybackRate(rate)
                            lastRateUpdate = elapsed
                        }
                    }
                }
                if fraction >= 0.5, !self.showsIncoming { self.showsIncoming = true }
                if fraction >= 1 {
                    setOutgoingGain(0)
                    self.isOverlapping = false
                    onOverlapFinished()
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    func takeIncoming() -> PlaybackSession? {
        guard let incoming, isActive else { return nil }
        clear()
        return incoming
    }

    func stop() {
        incoming?.stop()
        restoreOutgoing?()
        clear()
    }

    private func clear() {
        automation?.cancel()
        automation = nil
        incoming = nil
        plan = nil
        restoreOutgoing = nil
        isOverlapping = false
        showsIncoming = false
        isActive = false
    }
}
