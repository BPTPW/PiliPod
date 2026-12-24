import Foundation

struct AudioBeatAnalysis: Sendable, Codable {
    struct Beat: Sendable, Codable {
        let time: TimeInterval
        /// Zero marks an estimated downbeat. Nil indicates an uncertain meter.
        let indexInBar: Int?
        var isModelDownbeat = false

        var isDownbeat: Bool { isModelDownbeat || indexInBar == 0 }
    }

    struct Section: Sendable, Codable {
        let range: Range<TimeInterval>
        let bpm: Double
        let beatsPerBar: Int?
        let beats: [Beat]
    }

    struct Region: Sendable, Codable {
        let range: Range<TimeInterval>
        let sections: [Section]
        var closingBar: TimeInterval? = nil
    }

    struct Diagnostics: Sendable, Codable {
        struct CASMFallbacks: Sendable, Codable {
            var beatPassages = 0
            var downbeatPassages = 0
        }

        let rawBPM: Double?
        let insertedBeats: Int
        let removedBeats: Int
        var casmFallbacks: CASMFallbacks? = nil
    }

    struct Bounds: Equatable, Sendable, Codable {
        var headEnd: TimeInterval?
        var tailStart: TimeInterval?
    }

    let duration: TimeInterval
    let primaryBPM: Double?
    let fullTrackSections: [Section]
    let head: Region
    let tail: Region
    var diagnostics: Diagnostics? = nil

    func timingSection(at time: TimeInterval) -> Section? {
        section(at: time) ?? fullTrackSections.first { $0.range.contains(time) }
    }

    func beatIndex(at time: TimeInterval) -> Int? {
        guard let section = section(at: time), let beatsPerBar = section.beatsPerBar else { return nil }
        if let beat = section.beats.last(where: { $0.time <= time }) {
            return beat.indexInBar
        }
        guard let first = section.beats.first, let index = first.indexInBar,
              first.time - time < 60 / section.bpm else { return nil }
        return (index + beatsPerBar - 1) % beatsPerBar
    }

    func section(at time: TimeInterval) -> Section? {
        head.sections.first { $0.range.contains(time) } ??
            tail.sections.first { $0.range.contains(time) }
    }
}

struct AudioAnalysisWaveform: Sendable, Codable {
    let duration: TimeInterval
    let peaks: [Float]
    static let interval: TimeInterval = 0.05
}
