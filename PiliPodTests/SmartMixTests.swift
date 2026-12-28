import Foundation
@testable import PiliPod
import Testing

struct SmartMixTests {
    static func analysis(bpm: Double) -> AudioBeatAnalysis {
        func region(_ range: Range<TimeInterval>) -> AudioBeatAnalysis.Region {
            let beats = (0 ..< 64).compactMap { index -> AudioBeatAnalysis.Beat? in
                let time = range.lowerBound + Double(index) * 60 / bpm
                return range.contains(time) ? .init(time: time, indexInBar: index % 4) : nil
            }
            let section = AudioBeatAnalysis.Section(range: range, bpm: bpm, beatsPerBar: 4, beats: beats)
            return .init(range: range, sections: [section])
        }
        return AudioBeatAnalysis(
            duration: 16, primaryBPM: bpm, fullTrackSections: [],
            head: region(0 ..< 8), tail: region(6 ..< 14)
        )
    }

    @Test(arguments: [66.0, 132.0, 264.0])
    func matchesTempoAndDownbeatsAcrossTheGlide(bpm: Double) throws {
        let outgoing = Self.analysis(bpm: 120)
        let incoming = Self.analysis(bpm: bpm)
        let plan = try #require(SmartMixPlan(
            outgoing: outgoing, incoming: incoming, playbackRate: 1.25, canStretchTail: true
        ))
        #expect(plan.playbackRate == 1.25)
        #expect(abs(plan.outgoingTempo - 1.1) < 0.0001)
        let offset = (1 - plan.outgoingTempo) * plan.playbackRate *
            (SmartMixPlan.glideStart + SmartMixPlan.glideEnd) / 2
        let tailBeats = outgoing.tail.sections[0].beats.filter(\.isDownbeat)
        let hasAlignedBar = incoming.head.sections[0].beats.filter(\.isDownbeat).contains { beat in
            let media = beat.time - plan.incomingStart
            guard media >= plan.playbackRate * SmartMixPlan.glideEnd,
                  media < plan.playbackRate * plan.duration else { return false }
            let position = plan.outgoingStart + media * plan.outgoingTempo + offset
            return tailBeats.contains { abs($0.time - position) < 0.001 }
        }
        #expect(hasAlignedBar)
        #expect(plan.outgoingStart + plan.duration * plan.playbackRate * plan.outgoingTempo + offset <= 14.0001)
        #expect(plan.incomingStart + plan.duration * plan.playbackRate <= 8.0001)
    }

    @Test func noCachedTailUsesSteadyStreams() throws {
        let plan = try #require(SmartMixPlan(
            outgoing: Self.analysis(bpm: 120), incoming: Self.analysis(bpm: 135),
            playbackRate: 1.5, canStretchTail: false
        ))
        #expect(plan.outgoingTempo == 1)
        #expect(plan.playbackRate == 1.5)
        #expect(plan.duration * plan.playbackRate <= 8)
    }

    @Test func repeatedUnderrunsDoNotAdvanceOrEndTheFade() throws {
        let plan = try #require(SmartMixPlan(
            outgoing: Self.analysis(bpm: 120), incoming: Self.analysis(bpm: 120),
            playbackRate: 1.25, canStretchTail: false
        ))
        var progress = SmartMixProgress(plan: plan, origin: 2)
        var clock = 0.0
        var position = 2.0
        for i in 1 ... 320 {
            clock += 0.02
            position += 0.025
            progress.update(elapsed: clock, position: position, buffering: false)
            if [150, 240, 295].contains(i) {
                let before = progress.fraction
                for _ in 0 ..< 16 {
                    clock += 0.02
                    progress.update(elapsed: clock, position: position, buffering: i == 240)
                }
                #expect(progress.fraction == before)
                #expect(progress.blend == 0)
                #expect(progress.isStalled)
                #expect(!progress.timedOut)
            }
        }
        #expect(abs(progress.fraction - 1) < 0.0001)
        #expect(abs(progress.blend - 1) < 0.0001)
    }
}
