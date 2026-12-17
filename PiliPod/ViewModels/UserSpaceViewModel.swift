import Combine
import Foundation

@MainActor
final class UserSpaceViewModel: ObservableObject {
    @Published var data: UserSpaceData?
    @Published private(set) var nicknameColor: String?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var isFollowRequesting = false
    @Published var archiveVideos: [VideoItem] = []
    @Published var archiveIsLoading = false
    @Published var archiveErrorMessage: String?
    @Published var archiveHasMore = true
    @Published private(set) var archiveOrder: BiliAPI.SpaceArchiveOrder = .pubdate
    @Published var dynamicItems: [UserSpaceDynamicItem] = []
    @Published var dynamicIsLoading = false
    @Published var dynamicErrorMessage: String?
    @Published var dynamicHasMore = true

    private var archiveNextAid: Int?
    private var archiveMid: Int?
    private var loadedMid: Int?
    private var dynamicMid: Int?
    private var dynamicOffset: String?

    func load(mid: Int, fromViewAid: Int?) async {
        #if DEBUG
            if PreviewSamples.isActive {
                let card = UserSpaceCard(
                    levelInfo: .init(currentLevel: 6), vip: .init(vipStatus: 1), mid: String(mid),
                    name: PreviewSamples.author, face: PreviewSamples.avatar, fans: 123_456,
                    attention: 56, sign: "记录日常与旅途", likes: .init(likeNum: 987_654),
                    relation: nil, spaceTag: nil
                )
                data = .init(
                    defaultTab: nil,
                    card: card,
                    images: .init(imgURL: PreviewSamples.cover),
                    live: nil
                )
                archiveVideos = PreviewSamples.videos
                archiveHasMore = false
                dynamicItems = PreviewSamples.dynamics
                dynamicHasMore = false
                return
            }
        #endif
        guard !isLoading else { return }
        if loadedMid == mid, data != nil {
            return
        }
        archiveMid = mid
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            nicknameColor = nil
            data = try await BiliAPI.shared.fetchUserSpace(mid: mid, fromViewAid: fromViewAid)
            async let colorLoad: Void = loadNicknameColor(mid: mid)
            await refreshArchive()
            await refreshDynamics()
            await colorLoad
            loadedMid = mid
        } catch {
            ErrorLogService.record(error, context: "加载用户空间")
            data = nil
            errorMessage = error.localizedDescription
        }
    }

    private func loadNicknameColor(mid: Int) async {
        guard data?.card?.vip?.vipStatus == 1 else { return }
        let stats = try? await BiliAPI.shared.fetchUserCardStats(mid: mid)
        guard !Task.isCancelled, let vip = stats?.card?.vip, vip.status == 1 else { return }
        nicknameColor = vip.nicknameColor
    }

    func refreshDynamics() async {
        guard let mid = archiveMid else { return }
        dynamicMid = mid
        dynamicIsLoading = true
        dynamicErrorMessage = nil
        dynamicHasMore = true
        dynamicOffset = nil
        defer { dynamicIsLoading = false }
        do {
            let page = try await BiliAPI.shared.fetchUserSpaceDynamics(mid: mid)
            dynamicItems = page.items
            dynamicOffset = page.nextOffset
            dynamicHasMore = page.hasMore && page.nextOffset != nil && !page.items.isEmpty
        } catch {
            ErrorLogService.record(error, context: "加载用户动态")
            dynamicItems = []
            dynamicErrorMessage = error.localizedDescription
            dynamicHasMore = false
        }
    }

    func loadMoreDynamicsIfNeeded(current item: UserSpaceDynamicItem) async {
        guard item.id == dynamicItems.last?.id else { return }
        await loadMoreDynamics()
    }

    func loadMoreDynamics() async {
        guard let mid = dynamicMid, !dynamicIsLoading, dynamicHasMore,
              let offset = dynamicOffset else { return }
        dynamicIsLoading = true
        defer { dynamicIsLoading = false }
        do {
            let page = try await BiliAPI.shared.fetchUserSpaceDynamics(mid: mid, offset: offset)
            let existing = Set(dynamicItems.map(\.id))
            dynamicItems.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            dynamicOffset = page.nextOffset
            dynamicHasMore = page.hasMore && page.nextOffset != nil && !page.items.isEmpty
        } catch {
            ErrorLogService.record(error, context: "加载更多用户动态")
            dynamicErrorMessage = error.localizedDescription
            dynamicHasMore = false
        }
    }

    func refreshArchive() async {
        guard let mid = archiveMid else { return }

        archiveIsLoading = true
        archiveErrorMessage = nil
        archiveHasMore = true
        archiveNextAid = nil
        defer { archiveIsLoading = false }

        do {
            let page = try await BiliAPI.shared.fetchSpaceArchiveCursor(
                mid: mid,
                aid: nil,
                order: archiveOrder,
                ps: 20,
                qn: 80
            )
            let items = page.item ?? []
            archiveVideos = items.map { VideoItem(from: $0) }
            archiveNextAid = items.last?.resolvedAid
            archiveHasMore = (page.hasNext ?? false) && archiveNextAid != nil && !items.isEmpty
        } catch {
            ErrorLogService.record(error, context: "加载用户投稿")
            archiveVideos = []
            archiveErrorMessage = error.localizedDescription
            archiveHasMore = false
        }
    }

    func setArchiveOrder(_ order: BiliAPI.SpaceArchiveOrder) async {
        guard archiveOrder != order else { return }
        archiveOrder = order
        archiveVideos = []
        await refreshArchive()
    }

    func loadMoreArchiveIfNeeded(current item: VideoItem) async {
        guard item.id == archiveVideos.last?.id else { return }
        await loadMoreArchive()
    }

    func loadMoreArchive() async {
        guard let mid = archiveMid else { return }
        print(archiveHasMore)
        guard !archiveIsLoading, archiveHasMore, let aid = archiveNextAid else { return }

        archiveIsLoading = true
        defer { archiveIsLoading = false }

        do {
            let page = try await BiliAPI.shared.fetchSpaceArchiveCursor(
                mid: mid,
                aid: aid,
                order: archiveOrder,
                ps: 20,
                qn: 80
            )
            let items = page.item ?? []
            let more = items.map { VideoItem(from: $0) }
            archiveVideos.append(contentsOf: more)
            archiveNextAid = items.last?.resolvedAid
            archiveHasMore = (page.hasNext ?? false) && archiveNextAid != nil && !items.isEmpty
        } catch {
            ErrorLogService.record(error, context: "加载更多用户投稿")
            archiveErrorMessage = error.localizedDescription
            archiveHasMore = false
        }
    }

    var coverURL: URL? {
        guard let raw = data?.images?.imgURL, let url = URL(string: raw) else { return nil }
        return url
    }

    var avatarURL: URL? {
        guard let raw = data?.card?.face, let url = URL(string: raw) else { return nil }
        return url
    }

    var level: Int? { data?.card?.levelInfo?.currentLevel }
    var displayName: String { data?.card?.name ?? "用户名称" }
    var signature: String {
        data?.card?.sign?.isEmpty == false ? data?.card?.sign ?? "" : "这个人很神秘，什么都没有写。"
    }

    var uidText: String { data?.card?.mid ?? "-" }

    var ipLocationText: String {
        let raw = data?.card?.spaceTag?.first(where: { $0.type == "location" })?.title ?? ""
        return IPLocation.displayName(raw)
    }

    var fansText: String { formatCount(data?.card?.fans) }
    var attentionText: String { formatCount(data?.card?.attention) }
    var likesText: String { formatCount(data?.card?.likes?.likeNum) }

    var isFollowed: Bool { (data?.card?.relation?.isFollow ?? 0) == 1 }
    var isLiveNow: Bool { data?.live?.liveStatus == 1 }
    var liveRoomID: String? {
        guard isLiveNow, let roomID = data?.live?.roomID, roomID > 0 else { return nil }
        return String(roomID)
    }

    var liveRoomModel: LiveCardModel? {
        guard let roomId = liveRoomID else { return nil }
        return LiveCardModel(
            roomId: roomId,
            uid: Int(data?.card?.mid ?? ""),
            title: displayName,
            coverURL: "",
            onlineCount: "",
            anchorName: displayName,
            faceURL: data?.card?.face ?? "",
            areaName: "",
            badgeText: "直播中",
            link: nil
        )
    }

    func toggleFollow() async throws {
        guard !isFollowRequesting else { return }
        guard let midText = data?.card?.mid, let fid = Int(midText), fid > 0 else { return }

        isFollowRequesting = true
        let wasFollowed = isFollowed
        let previousFans = data?.card?.fans

        if wasFollowed {
            data?.card?.relation?.isFollow = 0
            if let fans = data?.card?.fans {
                data?.card?.fans = max(0, fans - 1)
            }
        } else {
            data?.card?.relation?.isFollow = 1
            if let fans = data?.card?.fans {
                data?.card?.fans = fans + 1
            }
        }

        do {
            let act = wasFollowed ? 2 : 1
            try await BiliAPI.shared.modifyUserRelation(fid: fid, act: act)
        } catch {
            ErrorLogService.record(error, context: "关注用户")
            data?.card?.relation?.isFollow = wasFollowed ? 1 : 0
            data?.card?.fans = previousFans
            isFollowRequesting = false
            throw error
        }

        isFollowRequesting = false
    }

    private func formatCount(_ value: Int?) -> String {
        guard let value else { return "-" }
        return value.formatted(
            .number
                .notation(.compactName)
                .precision(.fractionLength(0 ... 1))
        )
    }
}

private extension VideoItem {
    init(from archive: SpaceArchiveItem) {
        let bvid = archive.bvid ?? ""
        self.bvid = bvid.isEmpty ? "av\(archive.aid ?? 0)" : bvid
        cid = archive.firstCid
        cover = (archive.cover ?? "").replacingOccurrences(of: "http://", with: "https://")
        title = archive.title ?? ""
        playCount = Self.formatCount(archive.play ?? 0)
        danmakuCount = Self.formatCount(archive.danmaku ?? 0)
        uploader = ""
        duration = archive.duration ?? 0
        progressSeconds = nil
        publishTimeText = archive.publishTimeText ?? "--"
        bottomRcmdReasonText = nil
    }
}
