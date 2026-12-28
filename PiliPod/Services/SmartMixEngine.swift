import AVFoundation
import Observation

struct SmartMixHandoff {
    let cid: Int
    let stream: DashStream
    let adopt: () -> PlaybackSession?
}

struct SmartMixPlan: Sendable {
    let outgoingStart: TimeInterval
    let incomingStart: TimeInterval
    let duration: TimeInterval
    let playbackRate: Double
    let outgoingTempo: Double

    // Let the dry and processed tails crossfade at identical speed before the tempo changes.
    static let glideStart: TimeInterval = 0.30
    static let glideEnd: TimeInterval = 1.70

    var tailMediaDuration: TimeInterval {
        let glideMidpoint = (Self.glideStart + Self.glideEnd) / 2
        return playbackRate * (duration * outgoingTempo + (1 - outgoingTempo) * glideMidpoint)
    }

    init?(
        outgoing: AudioBeatAnalysis, incoming: AudioBeatAnalysis, playbackRate: Double,
        canStretchTail: Bool
    ) {
        let tail = outgoing.tail.sections
        let head = incoming.head.sections
        guard let tailFirst = tail.first, let tailLast = tail.last,
              let headFirst = head.first, let headLast = head.last,
              playbackRate.isFinite, playbackRate > 0 else { return nil }

        let tailStart = tailFirst.range.lowerBound
        let tailEnd = tailLast.range.upperBound
        let headStart = headFirst.range.lowerBound
        let headEnd = headLast.range.upperBound
        let length = min(tailEnd - tailStart, headEnd - headStart)
        guard length.isFinite, length >= 1 else { return nil }

        // Anchor near equal gain. This also aligns the most audible beats when only
        // the two unmodified streams are available, without accumulating intro drift.
        typealias Anchor = (beat: AudioBeatAnalysis.Beat, section: AudioBeatAnalysis.Section)
        func anchors(_ sections: [AudioBeatAnalysis.Section], near center: Double) -> [Anchor] {
            sections.flatMap { section -> [Anchor] in
                guard section.bpm.isFinite, section.bpm > 0 else { return [] }
                let window = min(5, max(2.5, 240 / section.bpm))
                return section.beats.filter {
                    section.range.contains($0.time) && abs($0.time - center) <= window
                }.map { ($0, section) }
            }
        }
        let tailBeats = anchors(tail, near: tailEnd - length / 2)
        let headBeats = anchors(head, near: headStart + length / 2)
        var best: (score: Double, start: Double, head: Double, length: Double, tempo: Double)?
        for outgoing in tailBeats {
            for incoming in headBeats {
                let ratio = incoming.section.bpm / outgoing.section.bpm
                guard ratio.isFinite, ratio > 0,
                      let folded = [ratio, ratio / 2, ratio * 2].min(by: { abs(log($0)) < abs(log($1)) })
                else { continue }
                let stretch = canStretchTail && length / playbackRate >= 4 && abs(folded - 1) >= 0.003
                let tempo = stretch ? min(max(folded, 0.8), 1.25) : 1

                // Integrate the smoothstep ramp. After the glide the tail has consumed
                // tempo * elapsed + offset media seconds at 1x.
                let offset = (1 - tempo) * playbackRate * (Self.glideStart + Self.glideEnd) / 2
                let before = min(
                    (outgoing.beat.time - tailStart - offset) / tempo,
                    incoming.beat.time - headStart
                )
                guard before >= 0, !stretch || before >= Self.glideEnd * playbackRate else { continue }
                let start = max(tailStart, outgoing.beat.time - before * tempo - offset)
                let head = max(headStart, incoming.beat.time - before)
                let span = min(
                    (tailEnd - start - offset) / tempo,
                    tailEnd - start, headEnd - head
                )
                guard span >= max(1, length * 0.6), before < span else { continue }
                let beatShift = abs(before - span / 2) + (head - headStart)
                var score = beatShift + (length - span) + abs(log(tempo)) * 8 + abs(log(folded / tempo)) * 30
                if outgoing.beat.isDownbeat && incoming.beat.isDownbeat {
                    score -= 8
                    if let tailMeter = outgoing.section.beatsPerBar, let headMeter = incoming.section.beatsPerBar {
                        let barRatio = Double(tailMeter) * ratio / (Double(headMeter) * tempo)
                        if abs(barRatio - 1) < 0.1 { score -= 4 }
                    }
                }
                if let best, score >= best.score { continue }
                best = (score, start, head, span, tempo)
            }
        }

        outgoingStart = best?.start ?? tailEnd - length
        incomingStart = best?.head ?? headStart
        duration = (best?.length ?? length) / playbackRate
        outgoingTempo = best?.tempo ?? 1
        self.playbackRate = playbackRate
    }
}

/// Only the incoming media clock can advance the fade. Host time is used for
/// detecting a stalled clock and smoothing recovery, never to presume playback.
struct SmartMixProgress {
    private let origin: TimeInterval
    private var lastPosition: TimeInterval
    private let span: TimeInterval
    private var lastAdvance: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private(set) var fraction: Double = 0
    private(set) var blend: Double = 0
    private(set) var isStalled = false
    private(set) var timedOut = false

    init(plan: SmartMixPlan, origin: TimeInterval) {
        self.origin = origin
        lastPosition = origin
        span = plan.duration * plan.playbackRate
    }

    mutating func update(elapsed: TimeInterval, position: TimeInterval, buffering: Bool) {
        let interval = max(0, elapsed - lastTick)
        lastTick = elapsed
        if !buffering, position.isFinite, position > lastPosition {
            lastPosition = position
            fraction = min((position - origin) / span, 1)
            lastAdvance = elapsed
        }
        let stalledFor = elapsed - lastAdvance
        isStalled = buffering || stalledFor >= 0.08
        timedOut = stalledFor >= 1.5
        // Cover short underruns with the playing tail, and recover without a gain jump.
        blend = isStalled ? max(0, blend - interval / 0.12) : min(fraction, blend + interval / 0.22)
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
    @ObservationIgnored private var tail: SmartMixTail?
    @ObservationIgnored private var automation: Task<Void, Never>?
    @ObservationIgnored private var restoreOutgoing: (() -> Void)?

    func prepare(
        outgoing: AudioBeatAnalysis, incoming head: AudioBeatAnalysis, tailURL: URL?,
        playbackRate: Double, stream: DashStream
    ) async throws -> SmartMixPlan {
        func makePlan(stretch: Bool) throws -> SmartMixPlan {
            guard let plan = SmartMixPlan(
                outgoing: outgoing, incoming: head, playbackRate: playbackRate, canStretchTail: stretch
            ) else { throw AVPlayerSession.PlaybackError.preparationFailed }
            return plan
        }
        var plan = try makePlan(stretch: tailURL != nil)
        var tail: SmartMixTail?
        if let tailURL, plan.outgoingTempo != 1 {
            let processor = SmartMixTail(plan: plan)
            do {
                try await processor.prepare(url: tailURL, duration: outgoing.duration)
                tail = processor
            } catch {
                try Task.checkCancellation()
                plan = try makePlan(stretch: false)
            }
        }
        let player = PlaybackSession()
        do {
            try await player.prepareSmartMix(stream: stream, plan: plan)
            try Task.checkCancellation()
        } catch {
            player.stop()
            await tail?.stop()
            throw error
        }
        stop()
        incoming = player
        self.plan = plan
        self.tail = tail
        return plan
    }

    var incomingTime: TimeInterval { incoming?.playbackClockPosition ?? 0 }
    var incomingLevels: ListenVideoBandLevels { incoming?.listenVideoBandLevels ?? .init() }
    var displayedPlayer: PlaybackSession? { showsIncoming ? incoming : nil }

    /// A transport command after the midpoint commits the already-playing track.
    /// Keep it available while a page handoff is still fetching metadata.
    func finishOverlap() {
        automation?.cancel()
        automation = nil
        releaseTail()
        incoming?.setVolume(1)
        showsIncoming = true
        isOverlapping = false
    }

    func start(
        after delay: TimeInterval, outgoing: PlaybackSession,
        onOverlapFinished: @escaping () -> Void
    ) {
        guard !isActive, let incoming, let plan, outgoing.wantsPlayback else { return }
        let clock = CMClockGetHostTimeClock()
        let start = CMClockGetTime(clock) + CMTime(seconds: delay, preferredTimescale: 60_000)
        let origin = incoming.playbackClockPosition
        guard origin.isFinite, incoming.startSmartMix(at: start) else { return }
        isActive = true
        restoreOutgoing = { outgoing.setVolume(1) }

        automation = Task { @MainActor [weak self, weak incoming, tail] in
            guard !Task.isCancelled else { return }
            await tail?.start(at: start)
            var progress = SmartMixProgress(plan: plan, origin: origin)
            while !Task.isCancelled, let self, let incoming {
                let elapsed = (CMClockGetTime(clock) - start).seconds
                if elapsed < 0 {
                    try? await Task.sleep(for: .seconds(-elapsed))
                    continue
                }

                progress.update(
                    elapsed: elapsed, position: incoming.playbackClockPosition,
                    buffering: incoming.isBuffering
                )
                let outgoingEnded = !outgoing.wantsPlayback || outgoing.hasFailedPlayback
                guard incoming.wantsPlayback, !incoming.hasFailedPlayback,
                      !progress.timedOut || outgoingEnded else {
                    self.stop()
                    if outgoingEnded { outgoing.onPlaybackEnded?() }
                    return
                }
                if progress.blend >= 1 || outgoingEnded {
                    outgoing.setVolume(0)
                    self.finishOverlap()
                    onOverlapFinished()
                    return
                }

                let angle = progress.blend * .pi / 2
                let outgoingGain = Float(cos(angle))
                let dry = await tail?.update(elapsed: elapsed, gain: outgoingGain) ?? 1
                guard !Task.isCancelled else { return }
                incoming.setVolume(Float(sin(angle)))
                outgoing.setVolume(dry * outgoingGain)
                let overlapping = progress.blend > 0 && !progress.isStalled
                if self.isOverlapping != overlapping { self.isOverlapping = overlapping }
                if progress.fraction >= 0.5, !self.showsIncoming { self.showsIncoming = true }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    func takeIncoming() -> PlaybackSession? {
        guard let incoming, isActive else { return nil }
        incoming.finishSmartMix()
        clear()
        return incoming
    }

    func stop() {
        incoming?.stop()
        restoreOutgoing?()
        clear()
    }

    private func releaseTail() {
        if let tail {
            self.tail = nil
            Task { await tail.stop() }
        }
    }

    private func clear() {
        automation?.cancel()
        automation = nil
        releaseTail()
        incoming = nil
        plan = nil
        restoreOutgoing = nil
        isOverlapping = false
        showsIncoming = false
        isActive = false
    }
}
