import Combine
import Foundation

@MainActor
final class WatchLaterViewModel: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    private var hasLoadedOnce = false

    func refreshFromUser() async {
        let task = Task { @MainActor in
            await refresh(force: true)
        }
        await task.value
    }

    func refresh(force: Bool = false) async {
        #if DEBUG
            if PreviewSamples.isActive {
                videos = PreviewSamples.videos
                return
            }
        #endif
        guard force || !hasLoadedOnce, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let data = try await BiliAPI.shared.fetchWatchLaterList()
            videos = (data.list ?? []).map { VideoItem(from: $0) }
            hasLoadedOnce = true
        } catch {
            ErrorLogService.record(error, context: "加载稍后再看")
            videos = []
            errorMessage = error.localizedDescription
        }
    }

    func remove(_ video: VideoItem) async throws {
        let previousVideos = videos
        videos.removeAll { $0.bvid == video.bvid }

        do {
            try await BiliAPI.shared.removeFromWatchLater(bvid: video.bvid)
        } catch {
            ErrorLogService.record(error, context: "移除稍后再看")
            videos = previousVideos
            throw error
        }
    }
}
