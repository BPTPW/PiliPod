import Foundation

struct AudioAnalysisRecord: Codable, Identifiable {
    let id: String
    let bvid: String
    let cid: Int
    var title: String
    var artist: String
    var cover: String
    var duration: TimeInterval
    var waveform: AudioAnalysisWaveform?
    var result: AudioBeatAnalysis
    var bounds: AudioBeatAnalysis.Bounds
    var excluded: [Range<TimeInterval>]? = nil
    var audioFilename: String
    var updatedAt: Date
}

@MainActor
enum AudioAnalysisStore {
    private static let directoryName = "AudioAnalysis"
    private static let indexName = "records.json"

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("PiliPod", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static var indexURL: URL { directory.appendingPathComponent(indexName) }

    static func all() -> [AudioAnalysisRecord] {
        guard let data = try? Data(contentsOf: indexURL),
              let records = try? JSONDecoder().decode([AudioAnalysisRecord].self, from: data)
        else { return [] }
        return records.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func record(bvid: String, cid: Int) -> AudioAnalysisRecord? {
        all().first { $0.bvid == bvid && $0.cid == cid }
    }

    static func audioURL(for record: AudioAnalysisRecord) -> URL? {
        let url = directory.appendingPathComponent(record.audioFilename)
        guard FileManager.default.isReadableFile(atPath: url.path),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            return nil
        }
        return url
    }

    static func save(
        bvid: String, cid: Int, title: String, artist: String, cover: String,
        waveform: AudioAnalysisWaveform?, result: AudioBeatAnalysis,
        bounds: AudioBeatAnalysis.Bounds, excluded: [Range<TimeInterval>], sourceURL: URL
    ) throws {
        let id = "\(bvid)-\(cid)"
        let filename = "\(id).m4a"
        let destination = directory.appendingPathComponent(filename)
        let manager = FileManager.default
        if sourceURL != destination {
            let temporary = directory.appendingPathComponent(UUID().uuidString)
            defer { try? manager.removeItem(at: temporary) }
            try manager.copyItem(at: sourceURL, to: temporary)
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: destination)
            }
        }
        var records = all()
        records.removeAll { $0.id == id }
        records.append(AudioAnalysisRecord(
            id: id, bvid: bvid, cid: cid, title: title, artist: artist, cover: cover,
            duration: result.duration, waveform: waveform, result: result, bounds: bounds,
            excluded: excluded, audioFilename: filename, updatedAt: Date()
        ))
        try JSONEncoder().encode(records).write(to: indexURL, options: .atomic)
    }

    static func remove(_ record: AudioAnalysisRecord) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(record.audioFilename))
        var records = all()
        records.removeAll { $0.id == record.id }
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: indexURL, options: .atomic) }
    }
}
