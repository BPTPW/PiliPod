import Foundation

final class PlaybackAudioCache: Sendable {
    let url: URL

    private init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    static func download(_ requests: [URLRequest]) async throws -> PlaybackAudioCache {
        var lastError: Error = URLError(.badURL)
        for request in requests {
            try Task.checkCancellation()
            do {
                let (temporaryURL, response) = try await URLSession.shared.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporaryURL) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.value(forHTTPHeaderField: "Content-Range") == nil else {
                    throw URLError(.badServerResponse)
                }
                let size = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 else { throw URLError(.zeroByteResource) }
                let localURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension("m4a")
                try FileManager.default.moveItem(at: temporaryURL, to: localURL)
                return PlaybackAudioCache(url: localURL)
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }
}
