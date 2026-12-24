import Foundation
import Observation

@MainActor
@Observable
final class VideoPlaybackPlaylist {
    struct Source {
        let title: String
        let videos: [VideoItem]
        var nextPage: Int? = nil
        var fetchPage: (@MainActor (Int) async throws -> (videos: [VideoItem], hasMore: Bool))? =
            nil
    }

    struct Route: Hashable {
        let video: VideoItem
        let source: Source

        private let id = UUID()

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    enum Target {
        case page(VideoPageListItem)
        case video(VideoItem, fromEnd: Bool)
    }

    enum Direction {
        case previous
        case next
    }

    private let fetchPage: (@MainActor (Int) async throws -> (videos: [VideoItem], hasMore: Bool))?
    @ObservationIgnored private var knownBVIDs: Set<String> = []
    let title: String?
    private(set) var videos: [VideoItem]
    private(set) var nextPage: Int?
    private(set) var loadError: String?

    init(source: Source?) {
        title = source?.title
        fetchPage = source?.fetchPage
        videos = []
        nextPage = source?.nextPage
        append(source?.videos ?? [])
    }

    func isAvailable(bvid: String, pages: [VideoPageListItem]) -> Bool {
        pages.count > 1 || (videos.count > 1 && videos.contains { $0.bvid == bvid })
    }

    func adjacent(
        _ direction: Direction,
        bvid: String,
        cid: Int,
        pages: [VideoPageListItem]
    ) -> Target? {
        let offset = direction == .next ? 1 : -1
        if let index = pages.firstIndex(where: { $0.cid == cid }),
           pages.indices.contains(index + offset)
        {
            return .page(pages[index + offset])
        }
        if let index = videos.firstIndex(where: { $0.bvid == bvid }),
           videos.indices.contains(index + offset)
        {
            return .video(videos[index + offset], fromEnd: direction == .previous)
        }
        return nil
    }

    func loadRemainingVideos(onUpdate: () -> Void) async {
        guard let fetchPage, nextPage != nil else { return }
        loadError = nil

        do {
            while let page = nextPage {
                try Task.checkCancellation()
                let result = try await fetchPage(page)
                try Task.checkCancellation()
                append(result.videos)
                nextPage = result.hasMore ? page + 1 : nil
                onUpdate()
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            ErrorLogService.record(error, context: "加载收藏夹内容")
            loadError = error.localizedDescription
        }
    }

    private func append(_ newVideos: [VideoItem]) {
        let additions = newVideos.filter { knownBVIDs.insert($0.bvid).inserted }
        videos.append(contentsOf: additions)
    }
}
