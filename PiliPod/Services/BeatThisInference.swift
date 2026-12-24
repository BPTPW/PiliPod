import CoreML

/// Fixed-size Core ML export of Beat This! small0, including its log-mel frontend.
final class BeatThisInference {
    struct Frame: Sendable {
        let beat: Float
        let downbeat: Float
    }

    enum Failure: Error {
        case missingModel
        case invalidOutput
    }

    static let sampleRate = 22_050
    static let hop = 441
    static let frameDuration = Double(hop) / Double(sampleRate)

    private static let framesPerWindow = 1500
    private static let border = 6
    private static let strideFrames = framesPerWindow - 2 * border
    private static let samplesPerWindow = (framesPerWindow - 1) * hop

    private let model: MLModel
    private let input: MLMultiArray
    private let features: MLDictionaryFeatureProvider

    private var pending = [Float](repeating: 0, count: border * hop)
    private(set) var decodedSamples = 0
    private(set) var frames: [Frame] = []

    init() throws {
        guard let url = Bundle.main.url(forResource: "BeatThis", withExtension: "mlmodelc") else {
            throw Failure.missingModel
        }
        model = try MLModel(contentsOf: url, configuration: MLModelConfiguration())
        input = try MLMultiArray(shape: [NSNumber(value: Self.samplesPerWindow)], dataType: .float32)
        features = try MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: input)])
    }

    func append(_ samples: [Float], at start: Int) throws {
        // AVAssetReader can return priming samples or discontinuous presentation times.
        // Keep its timeline by dropping overlaps and supplying silence for gaps.
        while decodedSamples < start {
            let gap = min(start - decodedSamples, Self.samplesPerWindow - pending.count)
            pending.append(contentsOf: repeatElement(0, count: gap))
            decodedSamples += gap
            try drain()
        }
        let skip = max(decodedSamples - start, 0)
        guard skip < samples.count else { return }
        var offset = skip
        while offset < samples.count {
            let count = min(samples.count - offset, Self.samplesPerWindow - pending.count)
            pending.append(contentsOf: samples[offset..<offset + count])
            offset += count
            decodedSamples += count
            try drain()
        }
    }

    func finish(duration: TimeInterval) throws {
        // Do not invent detections beyond the last decoded sample or the asset duration.
        let validFrames = min(
            (decodedSamples + Self.hop - 1) / Self.hop,
            Int(ceil(duration / Self.frameDuration))
        )
        while frames.count < validFrames {
            pending.append(contentsOf: repeatElement(0, count: Self.samplesPerWindow - pending.count))
            try predict(keeping: min(Self.strideFrames, validFrames - frames.count))
        }
        if frames.count > validFrames { frames.removeLast(frames.count - validFrames) }
    }

    private func drain() throws {
        if pending.count == Self.samplesPerWindow {
            try predict(keeping: Self.strideFrames)
        }
    }

    private func predict(keeping count: Int) throws {
        try Task.checkCancellation()
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { destination, _ in
            pending.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                destination.baseAddress?.update(from: base, count: source.count)
            }
        }
        let prediction = try model.prediction(from: features)
        guard let beat = prediction.featureValue(for: "beat")?.multiArrayValue,
              let downbeat = prediction.featureValue(for: "downbeat")?.multiArrayValue,
              beat.count == Self.framesPerWindow, downbeat.count == Self.framesPerWindow else {
            throw Failure.invalidOutput
        }
        for index in Self.border..<Self.border + count {
            let beatLogit = beat[index].floatValue
            let downbeatLogit = downbeat[index].floatValue
            guard beatLogit.isFinite, downbeatLogit.isFinite else { throw Failure.invalidOutput }
            frames.append(.init(beat: beatLogit, downbeat: downbeatLogit))
        }
        pending.removeFirst(Self.strideFrames * Self.hop)
    }
}
