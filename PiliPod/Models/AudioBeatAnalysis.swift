import Foundation

struct AudioBeatAnalysis: Sendable {
    struct Beat: Sendable {
        let time: TimeInterval
        /// Zero is the estimated first beat of a four-beat bar.
        let indexInBar: Int
    }

    struct Section: Sendable {
        let range: Range<TimeInterval>
        let bpm: Double
        let beats: [Beat]
    }

    struct Region: Sendable {
        let range: Range<TimeInterval>
        let sections: [Section]
    }

    struct Bounds: Equatable, Sendable {
        var headEnd: TimeInterval?
        var tailStart: TimeInterval?
    }

    static let beatsPerBar = 4
    let duration: TimeInterval
    let primaryBPM: Double?
    let fullTrackSections: [Section]
    let head: Region
    let tail: Region

    func tempo(at time: TimeInterval) -> Double? {
        section(at: time)?.bpm ?? fullTrackSections.first { $0.range.contains(time) }?.bpm
    }

    func section(at time: TimeInterval) -> Section? {
        head.sections.first { $0.range.contains(time) } ??
            tail.sections.first { $0.range.contains(time) }
    }
}

struct AudioAnalysisWaveform: Sendable {
    let duration: TimeInterval
    let peaks: [Float]
    static let interval: TimeInterval = 0.05
}
