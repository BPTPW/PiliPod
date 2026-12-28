//
//  VideoDetailViewModel.swift
//  PiliPod
//
//  Created by co on 2026/5/21.
//

import Foundation
import Observation

/// Owned by the navigation entry. Only fetch metadata until the detail page takes over.
final class VideoDetailPreload {
    let video: VideoItem
    let startup: PlaybackStartupDiagnostics
    let result: Task<(OfflineCachePlayableAsset?, VideoDetailData), Error>

    @MainActor
    init(video: VideoItem) {
        self.video = video
        let diagnostics = PlaybackStartupDiagnostics()
        startup = diagnostics
        diagnostics.mark("点击视频卡片")
        result = Task.detached(priority: .userInitiated) {
            try await Self.fetch(bvid: video.bvid, cid: video.cid ?? 0, startup: diagnostics)
        }
    }

    static func fetch(
        bvid: String, cid: Int, startup: PlaybackStartupDiagnostics
    ) async throws -> (OfflineCachePlayableAsset?, VideoDetailData) {
        try Task.checkCancellation()
        let cached = OfflineCacheStorage.loadPlayableAsset(bvid: bvid, cid: cid > 0 ? cid : nil)
        await startup.mark("离线缓存检查完成")
        if let cached { return (cached, cached.detail) }
        try Task.checkCancellation()
        return try (nil, await BiliAPI.shared.fetchVideoDetail(bvid: bvid))
    }

    deinit { result.cancel() }
}

@Observable
class VideoDetailViewModel {
    enum StartPosition {
        case resumeHistory
        case firstPage
        case lastPage
        case selectedPage
    }

    private(set) var initialStartup: PlaybackStartupDiagnostics?
    var videoDetail: VideoDetailData?
    var dashStream: DashStream?
    var player: PlaybackSession?
    var isLoading = false
    var error: String?
    var playerInfo: PlayerWbiV2Data?
    var playUrlData: PlayUrlResponse?
    var qualityOptions: [VideoQualityOption] = []
    var selectedQualityCode: Int?
    var isDolbyEnabled = false
    var selectedPlaybackRate: Double = 1.0
    var videoShotMetadata: VideoShotPreviewMetadata?
    var videoShotIsLoading = false
    var videoPages: [VideoPageListItem] = []
    var videoPagesIsLoading = false
    var isPlayingOfflineCache = false

    var relatedVideos: [VideoItem] = []
    var relatedIsLoading = false
    var relatedError: String?

    var ownerFollowerCount: Int?
    var ownerArchiveCount: Int?
    private(set) var creatorNicknameColors: [Int: String] = [:]
    private(set) var creatorFollowing: [Int: Bool] = [:]
    private(set) var pendingCreatorFollows: Set<Int> = []
    var danmakuSegmentIndex = 1
    var danmakuElements: [Bilibili_Community_Service_Dm_V1_DanmakuElem] = []
    var danmakuIsLoading = false
    var danmakuError: String?
    /// Full, append-only data source for the danmaku list drawer. This is kept
    /// separate from `danmakuElements`, whose bounded cache is optimized for
    /// rendering the playback overlay.
    var danmakuListElements: [Bilibili_Community_Service_Dm_V1_DanmakuElem] = []
    var danmakuListIsLoading = false
    var danmakuListError: String?
    var hasMoreDanmakuListSegments = false
    var skipSegments: [SkipSegment] = []
    var skipSegmentsIsLoading = false
    var skipSegmentsError: String?
    var progressSkipSegments: [SkipSegment] {
        skipSegments.filter { $0.actionType == "skip" }
    }

    var fullSegments: [SkipSegment] {
        skipSegments.filter { $0.actionType == "full" }
    }

    private var loadedDanmakuSegments: Set<Int> = []
    private var loadingDanmakuSegments: Set<Int> = []
    private var danmakuSegments: [Int: [Bilibili_Community_Service_Dm_V1_DanmakuElem]] = [:]
    private var danmakuRenderCenter = 1
    private var danmakuCID: Int = 0
    private var danmakuListCID: Int = 0
    private var nextDanmakuListSegmentIndex = 1
    private var danmakuListSegmentCount = 0
    private var danmakuListLoadTask: Task<Void, Never>?
    private var skipSegmentsCID: Int = 0
    private var videoShotCID: Int = 0

    private enum Reaction { case neutral, like, dislike }

    // 未确认的操作只影响展示，失败时移除即可恢复已确认状态。
    private var confirmedReaction = Reaction.neutral
    private var pendingReaction: Reaction?
    private var confirmedLikeCount = 0
    private var didUpdateReaction = false
    private var reaction: Reaction { pendingReaction ?? confirmedReaction }
    var isLiked: Bool { reaction == .like }
    var isDisliked: Bool { reaction == .dislike }
    var likeCount: Int {
        max(0, confirmedLikeCount + (isLiked ? 1 : 0) - (confirmedReaction == .like ? 1 : 0))
    }

    private var confirmedUserCoins = 0
    private var confirmedCoinCount = 0
    private var pendingCoins = 0
    private var didUpdateCoins = false
    var userCoinCount: Int { confirmedUserCoins + pendingCoins }
    var coinCount: Int { confirmedCoinCount + pendingCoins }
    var isCoined: Bool { userCoinCount > 0 }

    var isFavorited = false
    private(set) var isWatchLater = false
    var favoriteCount = 0

    private var slowReaction: Reaction?
    var isLikeLoading: Bool { slowReaction == .like }
    var isDislikeLoading: Bool { slowReaction == .dislike }
    private(set) var isCoinLoading = false
    var isFavoriteRequesting = false
    private(set) var isWatchLaterRequesting = false
    var isTripleLikeRequesting = false

    let bvid: String
    var aid: Int = 0
    var cid: Int = 0
    var title: String
    let cover: String
    var initialSeekTime: Double?
    private let requestedInitialSeekTime: Double?

    private var historyReportTimer: Timer?
    private var historyReportStartTask: Task<Void, Never>?
    private var videoShotWarmTask: Task<Void, Never>?
    private var lastReportedProgress = 0
    private var playerRebuildToken = UUID()
    private var isRebuildingPlayer = false
    private var isReloadingCurrentVideo = false
    private var pendingNavigationResumeTime: Double?
    private var pendingNavigationShouldResume = true

    var currentPlayerViewID: String {
        playerRebuildToken.uuidString
    }

    init(
        bvid: String,
        cid: Int = 0,
        title: String,
        cover: String,
        initialSeekTime: Double? = nil
    ) {
        self.bvid = bvid
        self.cid = cid
        self.title = title
        self.cover = cover
        requestedInitialSeekTime = initialSeekTime
        player = PlaybackSession()
    }

    // MARK: - Load Video Data

    func loadVideoData(
        preload: VideoDetailPreload? = nil,
        startPosition: StartPosition = .resumeHistory, handoff: SmartMixHandoff? = nil
    ) async {
        guard videoDetail == nil, !isLoading else { return }
        isLoading = true
        let startup = await MainActor.run {
            let diagnostics = preload?.startup ?? PlaybackStartupDiagnostics()
            self.initialStartup = diagnostics
            diagnostics.mark("开始加载视频")
            return diagnostics
        }
        error = nil
        playerInfo = nil
        initialSeekTime = nil
        relatedVideos = []
        relatedIsLoading = false
        relatedError = nil
        if handoff == nil { videoPages = [] }
        videoPagesIsLoading = false
        ownerFollowerCount = nil
        ownerArchiveCount = nil
        creatorNicknameColors = [:]
        creatorFollowing = [:]
        pendingCreatorFollows = []
        danmakuSegmentIndex = 1
        danmakuElements = []
        danmakuIsLoading = false
        danmakuError = nil
        danmakuListElements = []
        danmakuListLoadTask?.cancel()
        danmakuListLoadTask = nil
        danmakuListIsLoading = false
        danmakuListError = nil
        hasMoreDanmakuListSegments = false
        skipSegments = []
        skipSegmentsIsLoading = false
        skipSegmentsError = nil
        loadedDanmakuSegments = []
        loadingDanmakuSegments = []
        danmakuSegments = [:]
        danmakuRenderCenter = 1
        danmakuCID = 0
        danmakuListCID = 0
        nextDanmakuListSegmentIndex = 1
        danmakuListSegmentCount = 0
        skipSegmentsCID = 0
        videoShotCID = 0
        confirmedReaction = .neutral
        confirmedUserCoins = 0
        isFavorited = false
        isWatchLater = false
        confirmedLikeCount = 0
        confirmedCoinCount = 0
        favoriteCount = 0
        lastReportedProgress = 0
        videoShotMetadata = nil
        videoShotIsLoading = false
        isPlayingOfflineCache = false
        videoShotWarmTask?.cancel()
        videoShotWarmTask = nil

        do {
            let preferredCachedAsset: OfflineCachePlayableAsset?
            let detail: VideoDetailData
            if let preload {
                (preferredCachedAsset, detail) = try await preload.result.value
            } else {
                (preferredCachedAsset, detail) = try await VideoDetailPreload.fetch(
                    bvid: bvid, cid: cid, startup: startup
                )
            }
            try Task.checkCancellation()
            await startup.mark("视频详情加载完成")
            await MainActor.run {
                self.videoDetail = detail
                self.aid = detail.aid
                self.loadWatchLaterStatus()
                if self.cid <= 0 {
                    self.cid = detail.cid
                }
                self.title = detail.title
                self.confirmedLikeCount = detail.stat.like
                self.confirmedCoinCount = detail.stat.coin
                self.favoriteCount = detail.stat.favorite
                self.videoPages = detail.pages.map {
                    VideoPageListItem(
                        cid: $0.cid,
                        page: $0.page,
                        part: $0.part,
                        duration: $0.duration,
                        firstFrame: nil
                    )
                }
            }

            Task {
                await loadVideoPages()
            }

            // 获取播放器信息（用于历史记录跳转播放/在线人数等；失败不阻塞播放）
            let currentCID = await MainActor.run { self.cid }
            let orderedPages = detail.pages.sorted { $0.page < $1.page }
            var playbackCid: Int
            switch startPosition {
            case .resumeHistory: playbackCid = currentCID > 0 ? currentCID : detail.cid
            case .firstPage: playbackCid = orderedPages.first?.cid ?? detail.cid
            case .lastPage: playbackCid = orderedPages.last?.cid ?? detail.cid
            case .selectedPage: playbackCid = currentCID
            }
            let canUsePreferredAsset = startPosition == .resumeHistory || preferredCachedAsset?.item
                .cid == playbackCid
            let matchingPreferredAsset = canUsePreferredAsset ? preferredCachedAsset : nil
            var playerHistoryTime: Int?
            var playerHistoryCID: Int?
            if matchingPreferredAsset == nil {
                await startup.mark("开始获取播放器信息")
                do {
                    let playerInfoResponse = try await BiliAPI.shared.fetchPlayerWbiV2(
                        bvid: bvid,
                        cid: startPosition == .resumeHistory ? detail.cid : playbackCid
                    )
                    let playerInfoData = playerInfoResponse.data
                    await MainActor.run {
                        self.playerInfo = playerInfoData
                    }

                    // `last_play_cid` identifies the page that `last_play_time`
                    // belongs to. The initial cid is commonly the first page
                    // (including when opening an item from the history list),
                    // so a valid history cid must take precedence over it.
                    if startPosition == .resumeHistory {
                        if let lastPlayCID = playerInfoData?.lastPlayCid, lastPlayCID > 0 {
                            playbackCid = lastPlayCID
                            playerHistoryCID = lastPlayCID
                        }
                        playerHistoryTime = playerInfoData?.lastPlayTime
                    }
                } catch {
                    await startup.mark("播放器信息获取失败，继续播放")
                    print("获取播放器信息失败: \(error)")
                }
            }

            try Task.checkCancellation()
            await startup.mark("播放进度解析完成")
            let resolvedPlaybackCID = playbackCid
            let resolvedInitialSeekTime: Double?
            if startPosition == .resumeHistory {
                let playbackPage = detail.pages.first { $0.cid == resolvedPlaybackCID }
                let pageDuration = playbackPage?.duration ?? 0
                let duration = Double(pageDuration > 0 ? pageDuration : detail.duration)
                let playerInitialSeekTime = playerHistoryTime.flatMap { time -> Double? in
                    guard time > 0 else { return nil }
                    let rawTime = Double(time)
                    // Bilibili returns both seconds and milliseconds. Treat
                    // values beyond the page's duration as milliseconds.
                    return rawTime <= duration + 1 ? rawTime : rawTime / 1000.0
                }

                // Keep page-specific API progress paired with its cid.
                let historyTime = playerHistoryCID != nil
                    ? playerInitialSeekTime ?? requestedInitialSeekTime
                    : requestedInitialSeekTime ?? playerInitialSeekTime
                if let historyTime, historyTime > 0,
                   duration <= 0 || duration - historyTime >= 10 {
                    resolvedInitialSeekTime = historyTime
                } else {
                    resolvedInitialSeekTime = nil
                }
            } else {
                resolvedInitialSeekTime = nil
            }

            await MainActor.run {
                self.cid = resolvedPlaybackCID
                self.initialSeekTime = resolvedInitialSeekTime
            }

            if SponsorBlockSettingsStore.load().isEnabled {
                let skipSegmentsCID = resolvedPlaybackCID
                Task {
                    await loadSkipSegments(cid: skipSegmentsCID)
                }
            }

            if let cachedAsset = OfflineCacheStorage.loadPlayableAsset(
                bvid: bvid,
                cid: resolvedPlaybackCID
            ) ?? matchingPreferredAsset {
                await MainActor.run {
                    self.danmakuElements = OfflineCacheStorage.loadDanmakuElements(
                        bvid: bvid,
                        cid: cachedAsset.item.cid
                    )
                    self.loadedDanmakuSegments = Set(1 ... max(
                        1,
                        Int(ceil(Double(max(cachedAsset.item.duration, 1)) / 360.0))
                    ))
                }
            } else {
                // 先加载第一包弹幕，供后续渲染层接入
                let firstDanmakuCID = resolvedPlaybackCID
                Task {
                    await loadDanmakuSegment(cid: firstDanmakuCID, segmentIndex: 1)
                }
            }

            let videoShotCID = resolvedPlaybackCID
            Task {
                await loadVideoShotMetadata(cid: videoShotCID)
            }

            // 获取用户对该视频的操作状态（点赞/点踩/投币/收藏）
            Task {
                do {
                    let relation = try await BiliAPI.shared.fetchArchiveRelation(bvid: bvid)
                    await MainActor.run {
                        // 初始关系可能晚于用户操作返回，不能覆盖已提交的更改。
                        if !self.didUpdateReaction {
                            self.confirmedReaction = relation
                                .like ? .like : (relation.dislike ? .dislike : .neutral)
                        }
                        if !self.didUpdateCoins {
                            self.confirmedUserCoins = relation.coin
                        }
                        self.isFavorited = relation.favorite
                    }
                } catch {
                    // 可能未登录/风控等；不影响播放与详情展示
                    print("获取视频关系失败: \(error)")
                }
            }

            // 获取相关推荐（最多 40 条；失败不影响播放）
            Task {
                await loadRelatedVideos()
            }

            if let cachedAsset = OfflineCacheStorage.loadPlayableAsset(
                bvid: bvid,
                cid: playbackCid
            ) ?? matchingPreferredAsset {
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    startup.mark("使用离线缓存播放链接")
                    self.playUrlData = nil
                    self.qualityOptions = [
                        VideoQualityOption(
                            id: cachedAsset.item.qualityCode,
                            code: cachedAsset.item.qualityCode,
                            label: cachedAsset.item.qualityLabel
                        ),
                    ]
                    self.selectedQualityCode = cachedAsset.item.qualityCode
                    self.isDolbyEnabled = false
                    self.dashStream = cachedAsset.stream
                    self.isPlayingOfflineCache = true
                    self.isLoading = false

                    if handoff?.cid == resolvedPlaybackCID {
                        self.dashStream = handoff?.stream
                    } else if let player = self.player {
                        player.play(
                            stream: cachedAsset.stream,
                            initialSeekTime: self.initialSeekTime,
                            startup: startup
                        )
                        player.setPlaybackRate(self.selectedPlaybackRate)
                    }
                }
            } else {
                await startup.mark("开始获取播放链接")
                // 获取播放地址
                let playUrlResponse = try await BiliAPI.shared.fetchPlayUrl(
                    bvid: bvid,
                    cid: resolvedPlaybackCID,
                    startup: startup
                )
                let options = DashStreamSelector.qualityOptions(from: playUrlResponse)
                let availableQualityCodes = options.map(\.code)
                let playbackSettings = AudioVideoSettingsStore.load()
                let preferredQuality = preferredQuality(for: playbackSettings)
                let defaultQuality = DashStreamSelector.resolvePreferredQualityCode(
                    from: availableQualityCodes,
                    preferred: preferredQuality
                )

                // 选择最优 DASH 流（按设置的默认画质和编码优先级）
                guard let quality = defaultQuality,
                      let stream = DashStreamSelector.selectStream(
                          from: playUrlResponse,
                          qualityCode: quality,
                          preferredCodec: playbackSettings.preferredCodec
                      )
                else {
                    throw APIError.noVideoOrAudio
                }

                await startup.mark("DASH 流选择完成")
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    let useDefaultDolby = playbackSettings.defaultDolbyAudioEnabled && stream
                        .supportsDolby
                    self.playUrlData = playUrlResponse
                    self.qualityOptions = options
                    self.selectedQualityCode = quality
                    self.isDolbyEnabled = useDefaultDolby
                    self.dashStream = stream.applying(dolbyEnabled: useDefaultDolby)
                    self.isPlayingOfflineCache = false
                    self.isLoading = false

                    if handoff?.cid == resolvedPlaybackCID {
                        self.dashStream = handoff?.stream
                    } else if let player = self.player {
                        player.play(
                            stream: self.dashStream!,
                            initialSeekTime: self.initialSeekTime,
                            startup: startup
                        )
                        player.setPlaybackRate(self.selectedPlaybackRate)
                    }
                }
            }

            let (seekTime, activePlayer, resumeRate) = await MainActor.run {
                (self.initialSeekTime, self.player, self.selectedPlaybackRate)
            }

            // 历史记录跳转播放：等待播放器状态开始更新后再恢复，避免 load 后被底层 0 位置覆盖。
            if let seekTo = seekTime, seekTo > 0, let activePlayer {
                await restorePlaybackState(
                    on: activePlayer,
                    time: seekTo,
                    rate: resumeRate,
                    shouldResume: true
                )
            }
        } catch {
            await startup.mark("视频加载失败")
            print("视频加载出现错误: ")
            print(error)
            await MainActor.run {
                self.error = error.localizedDescription
                self.isLoading = false
            }
        }
    }

    @MainActor
    func switchQuality(to code: Int) async {
        guard selectedQualityCode != code,
              let playUrlData,
              let stream = DashStreamSelector.selectStream(
                  from: playUrlData,
                  qualityCode: code,
                  preferredCodec: AudioVideoSettingsStore.load().preferredCodec
              ),
              let player
        else { return }

        let resumeTime = player.currentTime
        let resumeRate = selectedPlaybackRate
        let shouldResume = player.isPlaying

        selectedQualityCode = code
        let resolvedStream = stream.applying(dolbyEnabled: isDolbyEnabled)
        dashStream = resolvedStream
        player.play(stream: resolvedStream)
        player.setPlaybackRate(resumeRate)

        await restorePlaybackState(
            on: player,
            time: resumeTime,
            rate: resumeRate,
            shouldResume: shouldResume
        )
    }

    @MainActor
    func toggleDolby() async {
        guard !isPlayingOfflineCache,
              let currentStream = dashStream,
              currentStream.supportsDolby,
              let player,
              let selectedQualityCode,
              let playUrlData,
              let baseStream = DashStreamSelector.selectStream(
                  from: playUrlData,
                  qualityCode: selectedQualityCode,
                  preferredCodec: AudioVideoSettingsStore.load().preferredCodec
              )
        else { return }

        let nextValue = !isDolbyEnabled
        let resumeTime = player.currentTime
        let resumeRate = selectedPlaybackRate
        let shouldResume = player.isPlaying
        let resolvedStream = baseStream.applying(dolbyEnabled: nextValue)

        isDolbyEnabled = nextValue
        dashStream = resolvedStream
        player.play(stream: resolvedStream)
        player.setPlaybackRate(resumeRate)
        await restorePlaybackState(
            on: player,
            time: resumeTime,
            rate: resumeRate,
            shouldResume: shouldResume
        )
    }

    @MainActor
    func reloadCurrentVideoPreservingPlaybackState() async throws {
        guard !isReloadingCurrentVideo, let currentPlayer = player else { return }

        let targetCID = cid > 0 ? cid : (videoDetail?.cid ?? 0)
        guard targetCID > 0 else {
            throw NSError(
                domain: "VideoDetailViewModel",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "无效的视频分P"]
            )
        }

        let resumeTime = pendingNavigationResumeTime ?? currentPlayer.currentTime
        let resumeRate = selectedPlaybackRate
        let shouldResume = pendingNavigationResumeTime == nil
            ? currentPlayer.isPlaying : pendingNavigationShouldResume
        isReloadingCurrentVideo = true
        defer { isReloadingCurrentVideo = false }
        let (resolvedStream, startup) = try await refreshStream(cid: targetCID) {
            self
                .player === currentPlayer && (self.cid > 0 ? self.cid : self.videoDetail?.cid) ==
                targetCID
        }

        guard player === currentPlayer,
              (cid > 0 ? cid : videoDetail?.cid) == targetCID else { return }
        currentPlayer.play(stream: resolvedStream, startup: startup)
        currentPlayer.setPlaybackRate(resumeRate)

        await restorePlaybackState(
            on: currentPlayer,
            time: resumeTime,
            rate: resumeRate,
            shouldResume: shouldResume
        )
        pendingNavigationResumeTime = nil
    }

    @MainActor
    func recoverPlaybackAfterBackground(id: UUID) async throws {
        guard let player, player.recoveryID == id, !isPlayingOfflineCache,
              let dashStream, pendingNavigationResumeTime == nil else { return }

        let targetCID = cid > 0 ? cid : (videoDetail?.cid ?? 0)
        guard targetCID > 0 else { return }
        let expired = dashStream.hasExpiredPlaybackURL
        while !Task.isCancelled, self.player === player, player.recoveryID == id {
            let position = player.currentTime
            let seekRevision = player.playbackSeekRevision
            if !expired, !player.hasFailedPlayback {
                // Buffered segments can keep playing well after the connection dies.
                try await Task.sleep(for: .seconds(8))
                guard player.playbackSeekRevision == seekRevision,
                      player.currentTime == position || player.hasFailedPlayback else { continue }
            }

            func stillNeedsRecovery() -> Bool {
                !Task.isCancelled && self.player === player && player.recoveryID == id &&
                    (cid > 0 ? cid : videoDetail?.cid) == targetCID &&
                    player.playbackSeekRevision == seekRevision && !isReloadingCurrentVideo &&
                    pendingNavigationResumeTime == nil && !isPlayingOfflineCache &&
                    (expired || player.hasFailedPlayback || player.currentTime == position)
            }

            guard stillNeedsRecovery() else { return }
            let (stream, startup) = try await refreshStream(
                cid: targetCID,
                canApply: stillNeedsRecovery
            )
            let time = player.currentTime
            player.play(stream: stream, initialSeekTime: time, startup: startup)
            player.seek(to: time)
            player.setPlaybackRate(selectedPlaybackRate)
            return
        }
    }

    @MainActor
    private func refreshStream(
        cid targetCID: Int,
        canApply: () -> Bool = { true }
    ) async throws -> (DashStream, PlaybackStartupDiagnostics) {
        let preferredQualityCode = selectedQualityCode
        let playbackSettings = AudioVideoSettingsStore.load()
        let preferredCodec = playbackSettings.preferredCodec

        let startup = PlaybackStartupDiagnostics()
        startup.mark("开始获取播放链接")
        let playUrlResponse = try await BiliAPI.shared.fetchPlayUrl(
            bvid: bvid,
            cid: targetCID,
            startup: startup
        )
        guard canApply() else { throw CancellationError() }
        let options = DashStreamSelector.qualityOptions(from: playUrlResponse)
        let availableQualityCodes = options.map(\.code)
        let fallbackQuality =
            DashStreamSelector.resolvePreferredQualityCode(
                from: availableQualityCodes,
                preferred: preferredQuality(for: playbackSettings)
            ) ?? availableQualityCodes.max()
        let targetQuality = preferredQualityCode.flatMap { code in
            availableQualityCodes.contains(code) ? code : nil
        } ?? fallbackQuality

        guard let resolvedQuality = targetQuality,
              let stream = DashStreamSelector.selectStream(
                  from: playUrlResponse,
                  qualityCode: resolvedQuality,
                  preferredCodec: preferredCodec
              )
        else {
            throw APIError.noVideoOrAudio
        }

        startup.mark("DASH 流选择完成")
        let resolvedStream = stream.applying(dolbyEnabled: isDolbyEnabled)
        playUrlData = playUrlResponse
        qualityOptions = options
        selectedQualityCode = resolvedQuality
        dashStream = resolvedStream
        isPlayingOfflineCache = false
        error = nil
        return (resolvedStream, startup)
    }

    @MainActor
    func prepareForNestedNavigation() {
        guard let currentPlayer = player else { return }

        pendingNavigationResumeTime = max(0, currentPlayer.currentTime)
        pendingNavigationShouldResume = currentPlayer.isPlaying
        stopHistoryReporting(with: currentPlayer)
        currentPlayer.pause()
    }

    @MainActor
    func loadVideoPages() async {
        guard !videoPagesIsLoading else { return }
        videoPagesIsLoading = true
        defer { videoPagesIsLoading = false }

        do {
            let pages = try await BiliAPI.shared.fetchVideoPageList(bvid: bvid)
            if !pages.isEmpty {
                videoPages = pages
            }
        } catch {
            print("获取视频分P列表失败: \(error)")
        }
    }

    @MainActor
    func switchToPage(_ page: VideoPageListItem, shouldPlay: Bool? = nil, handoff: SmartMixHandoff? = nil) async {
        guard page.cid > 0, page.cid != cid, !Task.isCancelled else { return }

        let resumeAfterSwitch = shouldPlay ?? player?.wantsPlayback ?? true
        let playbackSettings = AudioVideoSettingsStore.load()
        let preferredCodec = playbackSettings.preferredCodec

        let startup = PlaybackStartupDiagnostics()
        startup.mark("开始加载视频")
        do {
            if let cachedAsset = OfflineCacheStorage.loadPlayableAsset(bvid: bvid, cid: page.cid) {
                startup.mark("使用离线缓存播放链接")
                finishReportingCurrentPage()
                cid = page.cid
                initialSeekTime = nil
                playUrlData = nil
                qualityOptions = [
                    VideoQualityOption(
                        id: cachedAsset.item.qualityCode,
                        code: cachedAsset.item.qualityCode,
                        label: cachedAsset.item.qualityLabel
                    ),
                ]
                selectedQualityCode = cachedAsset.item.qualityCode
                dashStream = cachedAsset.stream
                videoShotMetadata = nil
                danmakuElements = OfflineCacheStorage.loadDanmakuElements(bvid: bvid, cid: page.cid)
                loadedDanmakuSegments = Set(1 ... max(
                    1,
                    Int(ceil(Double(max(page.duration, 1)) / 360.0))
                ))
                loadingDanmakuSegments = []
                danmakuSegmentIndex = 1
                danmakuCID = page.cid
                resetDanmakuListState()
                skipSegments = []
                skipSegmentsCID = 0
                videoShotCID = 0
                error = nil
                isPlayingOfflineCache = true
                isDolbyEnabled = false

                if adoptSmartMix(handoff, cid: page.cid) {
                    dashStream = handoff?.stream
                } else if let player {
                    player.play(stream: cachedAsset.stream, startup: startup)
                    player.setPlaybackRate(selectedPlaybackRate)
                    if resumeAfterSwitch {
                        player.resume()
                    } else {
                        player.pause()
                    }
                }

                Task {
                    await loadVideoShotMetadata(cid: page.cid)
                }
                if SponsorBlockSettingsStore.load().isEnabled {
                    Task {
                        await loadSkipSegments(cid: page.cid)
                    }
                }
                return
            }

            let stream: DashStream
            if let handoff, handoff.cid == page.cid {
                // The mixed stream is already playing. A metadata request must not
                // delay adoption or undo a pause or seek on the new page.
                stream = handoff.stream
                playerInfo = nil
                playUrlData = nil
                qualityOptions = []
            } else {
                startup.mark("开始获取播放器信息")
                let playerInfoResponse = try? await BiliAPI.shared.fetchPlayerWbiV2(
                    bvid: bvid,
                    cid: page.cid
                )
                startup.mark("播放进度解析完成")
                startup.mark("开始获取播放链接")
                let response = try await BiliAPI.shared.fetchPlayUrl(
                    bvid: bvid,
                    cid: page.cid,
                    startup: startup
                )
                let options = DashStreamSelector.qualityOptions(from: response)
                let availableQualityCodes = options.map(\.code)
                let fallbackQuality = availableQualityCodes.max()
                let targetQuality = selectedQualityCode.flatMap { code in
                    availableQualityCodes.contains(code) ? code : nil
                } ?? fallbackQuality

                guard let resolvedQuality = targetQuality,
                      let selectedStream = DashStreamSelector.selectStream(
                          from: response,
                          qualityCode: resolvedQuality,
                          preferredCodec: preferredCodec
                      )
                else {
                    throw APIError.noVideoOrAudio
                }
                try Task.checkCancellation()
                playerInfo = playerInfoResponse?.data
                playUrlData = response
                qualityOptions = options
                stream = selectedStream.applying(
                    dolbyEnabled: playbackSettings.defaultDolbyAudioEnabled && selectedStream.supportsDolby
                )
            }
            startup.mark("DASH 流选择完成")
            finishReportingCurrentPage()
            cid = page.cid
            initialSeekTime = nil
            selectedQualityCode = stream.qualityCode
            isDolbyEnabled = stream.isDolbyEnabled
            dashStream = stream
            videoShotMetadata = nil
            danmakuElements = []
            loadedDanmakuSegments = []
            loadingDanmakuSegments = []
            danmakuSegments = [:]
            danmakuRenderCenter = 1
            danmakuSegmentIndex = 1
            danmakuCID = 0
            resetDanmakuListState()
            skipSegments = []
            skipSegmentsCID = 0
            videoShotCID = 0
            error = nil
            isPlayingOfflineCache = false

            if adoptSmartMix(handoff, cid: page.cid) {
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player else { return }
                    let info = try? await BiliAPI.shared.fetchPlayerWbiV2(bvid: self.bvid, cid: page.cid)
                    guard self.cid == page.cid, self.player === player else { return }
                    self.playerInfo = info?.data
                    guard let response = try? await BiliAPI.shared.fetchPlayUrl(bvid: self.bvid, cid: page.cid),
                          self.cid == page.cid, self.player === player else { return }
                    self.playUrlData = response
                    self.qualityOptions = DashStreamSelector.qualityOptions(from: response)
                }
            } else if let player {
                player.play(stream: stream, startup: startup)
                player.setPlaybackRate(selectedPlaybackRate)
                if resumeAfterSwitch {
                    player.resume()
                } else {
                    player.pause()
                }
            }

            Task {
                await loadDanmakuSegment(cid: page.cid, segmentIndex: 1)
            }
            Task {
                await loadVideoShotMetadata(cid: page.cid)
            }
            if SponsorBlockSettingsStore.load().isEnabled {
                Task {
                    await loadSkipSegments(cid: page.cid)
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLogService.record(error, context: "加载视频播放信息")
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func adoptSmartMix(_ handoff: SmartMixHandoff?, cid: Int) -> Bool {
        guard let handoff, handoff.cid == cid, let incoming = handoff.adopt() else { return false }
        player?.onPlaybackEnded = nil
        player?.onPlaybackStartedOrFailed = nil
        player?.stop()
        player = incoming
        return true
    }

    private func finishReportingCurrentPage() {
        if let player {
            stopHistoryReporting(with: player)
        }
        lastReportedProgress = 0
    }

    private func preferredQuality(for settings: AudioVideoSettings) -> PreferredVideoQuality {
        if NetworkTypeMonitor.shared.isCellularConnection {
            return settings.cellularDefaultQuality
        }
        return settings.defaultQuality
    }

    @MainActor
    func setPlaybackRate(_ rate: Double) {
        selectedPlaybackRate = rate
        player?.setPlaybackRate(rate)
    }

    @MainActor
    func rebuildPlayerPreservingState() async {
        guard !isRebuildingPlayer else { return }
        isRebuildingPlayer = true
        defer { isRebuildingPlayer = false }

        guard let oldPlayer = player, let stream = dashStream else { return }

        let resumeTime = oldPlayer.currentTime
        let resumeRate = selectedPlaybackRate
        let shouldResume = oldPlayer.isPlaying

        oldPlayer.pause()

        let newPlayer = PlaybackSession()
        player = newPlayer
        playerRebuildToken = UUID()

        newPlayer
            .play(stream: stream.applying(route: AudioVideoSettingsStore.load().playbackCDNRoute))
        newPlayer.setPlaybackRate(resumeRate)

        // Restore after readiness with retries; fixed delay is too flaky on rotation.
        await restorePlaybackState(
            on: newPlayer,
            time: resumeTime,
            rate: resumeRate,
            shouldResume: shouldResume
        )
    }

    @MainActor
    private func restorePlaybackState(
        on player: PlaybackSession,
        time: Double,
        rate: Double,
        shouldResume: Bool
    ) async {
        let targetTime = max(0, time)
        let startup = player.startupDiagnostics

        // Wait for player state to start updating (controller attached / file loaded).
        for _ in 0 ..< 20 {
            guard !Task.isCancelled, self.player === player,
                  player.startupDiagnostics === startup else { return }
            if player.duration > 0 || player.currentTime > 0 {
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        guard !Task.isCancelled, self.player === player,
              player.startupDiagnostics === startup else { return }
        player.seek(to: targetTime)
        player.setPlaybackRate(rate)

        if shouldResume {
            player.resume()
        } else {
            player.pause()
        }

        // One more correction pass to reduce occasional drift after stream rebuild.
        for _ in 0 ..< 6 {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, self.player === player,
                  player.startupDiagnostics === startup else { return }
            if abs(player.currentTime - targetTime) <= 1.0 {
                break
            }
            player.seek(to: targetTime)
        }

        if !shouldResume {
            player.pause()
        }
    }

    @MainActor
    func loadRelatedVideos() async {
        guard !relatedIsLoading else { return }
        relatedIsLoading = true
        relatedError = nil

        do {
            let videos = try await BiliAPI.shared.fetchRelatedVideos(bvid: bvid, limit: 40)
            relatedVideos = videos
        } catch {
            ErrorLogService.record(error, context: "加载相关推荐")
            relatedError = error.localizedDescription
            relatedVideos = []
        }

        relatedIsLoading = false
    }

    @MainActor
    func loadDanmakuSegment(cid: Int? = nil, segmentIndex: Int = 1) async {
        guard !isPlayingOfflineCache else { return }
        let targetCid = cid ?? self.cid
        guard targetCid > 0 else {
            danmakuError = "无效的 cid"
            danmakuElements = []
            return
        }

        if danmakuCID != targetCid {
            danmakuCID = targetCid
            loadedDanmakuSegments = []
            loadingDanmakuSegments = []
            danmakuSegments = [:]
            danmakuRenderCenter = 1
            danmakuElements = []
            danmakuSegmentIndex = 1
        }
        guard !loadedDanmakuSegments.contains(segmentIndex) else { return }
        guard !loadingDanmakuSegments.contains(segmentIndex) else { return }

        danmakuIsLoading = true
        danmakuError = nil
        danmakuSegmentIndex = segmentIndex
        loadingDanmakuSegments.insert(segmentIndex)

        do {
            let reply = try await BiliAPI.shared.fetchDanmakuSegment(
                cid: targetCid,
                segmentIndex: segmentIndex
            )
            guard danmakuCID == targetCid else {
                loadingDanmakuSegments.remove(segmentIndex)
                danmakuIsLoading = !loadingDanmakuSegments.isEmpty
                return
            }
            loadedDanmakuSegments.insert(segmentIndex)
            loadingDanmakuSegments.remove(segmentIndex)
            mergeDanmakuElements(reply.elems, for: segmentIndex)
        } catch {
            // ErrorLogService.record(error, context: "加载视频弹幕")
            loadingDanmakuSegments.remove(segmentIndex)
            danmakuError = error.localizedDescription
        }

        danmakuIsLoading = !loadingDanmakuSegments.isEmpty
    }

    /// Starts the drawer's independent, append-only danmaku list. Segment data
    /// is intentionally fetched on demand so opening the drawer only requests
    /// the first six-minute package.
    @MainActor
    func openDanmakuList(duration: TimeInterval) async {
        let targetCID = cid
        guard targetCID > 0 else {
            danmakuListError = "无效的 cid"
            return
        }

        if isPlayingOfflineCache {
            danmakuListCID = targetCID
            danmakuListElements = OfflineCacheStorage.loadDanmakuElements(
                bvid: bvid,
                cid: targetCID
            )
            .sorted { lhs, rhs in
                lhs.progress == rhs.progress ? lhs.id < rhs.id : lhs.progress < rhs.progress
            }
            danmakuListIsLoading = false
            danmakuListError = nil
            hasMoreDanmakuListSegments = false
            return
        }

        let segmentCount = max(1, Int(ceil(max(duration, 1) / 360.0)))
        if danmakuListCID != targetCID {
            resetDanmakuListState()
            danmakuListCID = targetCID
            danmakuListSegmentCount = segmentCount
            hasMoreDanmakuListSegments = true
        } else {
            danmakuListSegmentCount = max(danmakuListSegmentCount, segmentCount)
        }

        guard danmakuListElements.isEmpty else { return }
        await loadNextDanmakuListSegment()
    }

    @MainActor
    func loadNextDanmakuListSegment() async {
        if let task = danmakuListLoadTask {
            await task.value
            return
        }

        let targetCID = danmakuListCID
        guard targetCID > 0,
              !isPlayingOfflineCache,
              !Task.isCancelled,
              nextDanmakuListSegmentIndex <= danmakuListSegmentCount
        else { return }

        let segmentIndex = nextDanmakuListSegmentIndex
        danmakuListIsLoading = true
        danmakuListError = nil

        let task = Task { @MainActor in
            await self.loadDanmakuListSegment(cid: targetCID, segmentIndex: segmentIndex)
            guard !Task.isCancelled, self.danmakuListCID == targetCID else { return }
            self.danmakuListLoadTask = nil
            self.danmakuListIsLoading = false
        }
        danmakuListLoadTask = task
        await task.value
    }

    @MainActor
    private func loadDanmakuListSegment(cid targetCID: Int, segmentIndex: Int) async {
        do {
            let reply = try await BiliAPI.shared.fetchDanmakuSegment(
                cid: targetCID,
                segmentIndex: segmentIndex
            )
            guard !Task.isCancelled, danmakuListCID == targetCID else { return }

            var itemByID: [Int64: Bilibili_Community_Service_Dm_V1_DanmakuElem] = [:]
            for element in danmakuListElements {
                itemByID[element.id] = element
            }
            for element in reply.elems {
                itemByID[element.id] = element
            }
            danmakuListElements = itemByID.values.sorted { lhs, rhs in
                lhs.progress == rhs.progress ? lhs.id < rhs.id : lhs.progress < rhs.progress
            }
            nextDanmakuListSegmentIndex = segmentIndex + 1
            hasMoreDanmakuListSegments = nextDanmakuListSegmentIndex <= danmakuListSegmentCount
        } catch {
            guard !Task.isCancelled, danmakuListCID == targetCID else { return }
            danmakuListError = error.localizedDescription
        }
    }

    /// Keeps the list contiguous while loading up to the requested playback time.
    @MainActor
    func loadDanmakuList(through time: TimeInterval, duration: TimeInterval) async -> Bool {
        guard time.isFinite, !Task.isCancelled else { return false }
        let targetCID = cid
        let needsInitialLoad = danmakuListCID != targetCID || danmakuListElements.isEmpty
        await openDanmakuList(duration: duration)
        guard !Task.isCancelled, cid == targetCID, danmakuListCID == targetCID else { return false }
        if needsInitialLoad, danmakuListError != nil { return false }
        if isPlayingOfflineCache { return true }

        let targetSegment = Int(min(
            floor(max(time, 0) / 360.0) + 1,
            Double(danmakuListSegmentCount)
        ))
        while nextDanmakuListSegmentIndex <= targetSegment {
            guard !Task.isCancelled, cid == targetCID,
                  danmakuListCID == targetCID else { return false }
            let previousIndex = nextDanmakuListSegmentIndex
            await loadNextDanmakuListSegment()
            guard !Task.isCancelled, cid == targetCID, danmakuListCID == targetCID,
                  danmakuListError == nil,
                  nextDanmakuListSegmentIndex > previousIndex else { return false }
        }
        return true
    }

    func isOwnDanmaku(_ element: Bilibili_Community_Service_Dm_V1_DanmakuElem) -> Bool {
        guard let loginMid = playerInfo?.loginMid, loginMid > 0,
              let midHash = playerInfo?.loginMidHash, !midHash.isEmpty,
              !element.midHash.isEmpty else { return false }
        return element.midHash.caseInsensitiveCompare(midHash) == .orderedSame
    }

    private func resetDanmakuListState() {
        danmakuListLoadTask?.cancel()
        danmakuListLoadTask = nil
        danmakuListElements = []
        danmakuListIsLoading = false
        danmakuListError = nil
        hasMoreDanmakuListSegments = false
        danmakuListCID = 0
        nextDanmakuListSegmentIndex = 1
        danmakuListSegmentCount = 0
    }

    @MainActor
    func loadSkipSegments(
        cid: Int? = nil,
        refreshServerCache: Bool = false
    ) async {
        let targetCid = cid ?? self.cid
        skipSegmentsCID = targetCid
        skipSegmentsIsLoading = true
        skipSegmentsError = nil
        defer {
            if skipSegmentsCID == targetCid {
                skipSegmentsIsLoading = false
            }
        }

        do {
            let segments = try await SponsorBlockAPI.fetchSkipSegments(
                videoID: bvid,
                cid: targetCid > 0 ? targetCid : nil,
                refreshServerCache: refreshServerCache
            )
            guard skipSegmentsCID == targetCid else { return }
            skipSegments = segments
        } catch {
            guard skipSegmentsCID == targetCid else { return }
            skipSegments = []
            skipSegmentsError = error.localizedDescription
        }
    }

    @MainActor
    func preloadDanmakuIfNeeded(currentTime: Double) async {
        guard !isPlayingOfflineCache else { return }
        let targetCid = cid
        guard targetCid > 0 else { return }

        let currentSegment = max(1, Int(currentTime / 360.0) + 1)
        danmakuRenderCenter = currentSegment
        await loadDanmakuSegment(cid: targetCid, segmentIndex: currentSegment)
        await loadDanmakuSegment(cid: targetCid, segmentIndex: currentSegment + 1)
        // The previous segment is needed for a seek just after a 6-minute boundary:
        // those scroll items can still be visible for up to the configured duration.
        if currentSegment > 1 {
            await loadDanmakuSegment(cid: targetCid, segmentIndex: currentSegment - 1)
        }
        updateDanmakuRenderWindow(around: currentSegment)
    }

    @MainActor
    func loadVideoShotMetadata(cid: Int? = nil) async {
        let targetCid = cid ?? self.cid
        guard targetCid > 0 else { return }
        guard !(videoShotCID == targetCid && videoShotMetadata != nil) else { return }

        videoShotCID = targetCid
        videoShotIsLoading = true
        defer {
            if videoShotCID == targetCid {
                videoShotIsLoading = false
            }
        }

        do {
            let metadata = try await BiliAPI.shared.fetchVideoShotPreview(
                bvid: bvid,
                cid: targetCid
            )
            guard videoShotCID == targetCid else { return }
            videoShotMetadata = metadata
            warmVideoShotSpriteSheetsIfNeeded()
        } catch {
            print("加载视频快照预览失败: \(error)")
        }
    }

    private func warmVideoShotSpriteSheetsIfNeeded() {
        guard let spriteSheetURLs = videoShotMetadata?.spriteSheetURLs,
              !spriteSheetURLs.isEmpty
        else {
            return
        }

        videoShotWarmTask?.cancel()
        videoShotWarmTask = Task(priority: .utility) {
            let session = URLSession.shared
            for url in spriteSheetURLs {
                if Task.isCancelled { return }

                let request = URLRequest(
                    url: url,
                    cachePolicy: .returnCacheDataElseLoad,
                    timeoutInterval: 30
                )
                do {
                    _ = try await session.data(for: request)
                } catch {
                    continue
                }
            }
        }
    }

    @MainActor
    private func mergeDanmakuElements(
        _ newItems: [Bilibili_Community_Service_Dm_V1_DanmakuElem],
        for segmentIndex: Int
    ) {
        danmakuSegments[segmentIndex] = newItems
        updateDanmakuRenderWindow(around: danmakuRenderCenter)
    }

    /// Keeps only a small segment cache and exposes a bounded, stable-ID render window.
    private func updateDanmakuRenderWindow(around currentSegment: Int) {
        let window = Set(max(1, currentSegment - 1) ... currentSegment + 2)
        danmakuSegments = danmakuSegments.filter { window.contains($0.key) }
        loadedDanmakuSegments = loadedDanmakuSegments.filter(window.contains)

        var merged: [Bilibili_Community_Service_Dm_V1_DanmakuElem] = []
        for index in window.sorted() {
            merged.append(contentsOf: danmakuSegments[index] ?? [])
        }
        var seen: Set<Int64> = []
        danmakuElements = merged
            .filter { elem in
                if seen.contains(elem.id) { return false }
                seen.insert(elem.id)
                return true
            }
            .sorted { lhs, rhs in
                if lhs.progress == rhs.progress {
                    return lhs.id < rhs.id
                }
                return lhs.progress < rhs.progress
            }
    }

    // MARK: - Actions (UI Only)

    @MainActor
    func toggleLike() {
        toggleReaction(.like)
    }

    @MainActor
    func toggleDislike() {
        toggleReaction(.dislike)
    }

    func toggleFavorite() {
        // 收藏需要弹出收藏夹选择 UI，这里不做 toggle
    }

    @MainActor
    func loadCreatorCard(mid: Int) async {
        guard mid > 0, creatorFollowing[mid] == nil else { return }
        do {
            let stats = try await BiliAPI.shared.fetchUserCardStats(mid: mid)
            guard !Task.isCancelled, creatorFollowing[mid] == nil else { return }
            if let vip = stats.card?.vip, vip.status == 1 {
                creatorNicknameColors[mid] = vip.nicknameColor
            }
            creatorFollowing[mid] = stats.following
            if mid == videoDetail?.owner.mid {
                ownerFollowerCount = stats.follower
                ownerArchiveCount = stats.archiveCount
            }
        } catch {
            // 名片加载失败时仍可查看主页，共创栏保留未知的关注状态。
        }
    }

    @MainActor
    func toggleCreatorFollow(mid: Int) async throws {
        guard mid > 0, pendingCreatorFollows.insert(mid).inserted else { return }
        defer { pendingCreatorFollows.remove(mid) }

        let previous = creatorFollowing[mid]
        let wasFollowing = previous ?? false
        let isOwner = mid == videoDetail?.owner.mid
        let previousFollowerCount = ownerFollowerCount
        creatorFollowing[mid] = !wasFollowing
        if isOwner, let count = previousFollowerCount {
            ownerFollowerCount = max(0, count + (wasFollowing ? -1 : 1))
        }

        do {
            try await BiliAPI.shared.modifyUserRelation(fid: mid, act: wasFollowing ? 2 : 1)
        } catch {
            creatorFollowing[mid] = previous
            if isOwner { ownerFollowerCount = previousFollowerCount }
            throw error
        }
    }

    @MainActor
    private func toggleReaction(_ action: Reaction) {
        guard aid != 0, slowReaction != action, !isTripleLikeRequesting else { return }
        let isSending = pendingReaction != nil
        pendingReaction = reaction == action ? .neutral : action
        guard !isSending else { return }
        Task { await submitReactions() }
    }

    @MainActor
    private func submitReactions() async {
        // 点赞和点踩互斥。请求期间只保留最新选择，上一条完成后再提交。
        defer { pendingReaction = nil }
        while let target = pendingReaction, target != confirmedReaction {
            let cancel = target == .neutral
            let action = cancel ? confirmedReaction : target
            let delay = Task {
                try await Task.sleep(for: .seconds(1))
                slowReaction = action
            }
            defer {
                delay.cancel()
                slowReaction = nil
            }
            do {
                if action == .like {
                    try await BiliAPI.shared.likeVideo(aid: aid, isCancel: cancel)
                } else {
                    try await BiliAPI.shared.dislikeVideo(aid: aid, isCancel: cancel)
                }
                if target == .like {
                    confirmedLikeCount += 1
                } else if confirmedReaction == .like {
                    confirmedLikeCount = max(0, confirmedLikeCount - 1)
                }
                confirmedReaction = target
                didUpdateReaction = true
            } catch {
                self.error = error.localizedDescription
                if pendingReaction == target { return }
            }
        }
    }

    @MainActor
    func coin(multiply: Int) {
        guard aid != 0, !isCoinLoading, !isTripleLikeRequesting,
              (1 ... 2).contains(multiply), userCoinCount + multiply <= 2 else { return }

        let isSending = pendingCoins > 0
        pendingCoins += multiply
        guard !isSending else { return }
        Task { await submitCoins(multiply: multiply) }
    }

    @MainActor
    private func submitCoins(multiply: Int) async {
        var amount = multiply
        while amount > 0 {
            let delay = Task {
                try await Task.sleep(for: .seconds(1))
                isCoinLoading = true
            }
            defer {
                delay.cancel()
                isCoinLoading = false
            }
            do {
                try await BiliAPI.shared.coinVideo(aid: aid, multiply: amount)
                confirmedUserCoins += amount
                confirmedCoinCount += amount
                didUpdateCoins = true
            } catch {
                self.error = error.localizedDescription
            }
            pendingCoins -= amount
            amount = pendingCoins
        }
    }

    @MainActor
    func tripleLike() async -> TripleLikeVisualState {
        let previousState = TripleLikeVisualState(
            isLiked: isLiked,
            isCoined: isCoined,
            isFavorited: isFavorited
        )

        guard !isTripleLikeRequesting, pendingReaction == nil, pendingCoins == 0,
              aid != 0 else { return previousState }

        isTripleLikeRequesting = true
        defer { isTripleLikeRequesting = false }

        do {
            let result = try await BiliAPI.shared.tripleLikeVideo(aid: aid)

            if result.like {
                if !isLiked { confirmedLikeCount += 1 }
                confirmedReaction = .like
                didUpdateReaction = true
            }

            if result.coin {
                let addedCoinCount = min(max(0, 2 - userCoinCount), result.multiply ?? 2)
                confirmedUserCoins += addedCoinCount
                confirmedCoinCount += addedCoinCount
                didUpdateCoins = true
            }

            if result.fav, !isFavorited {
                isFavorited = true
                favoriteCount += 1
            }
        } catch {
            self.error = error.localizedDescription
        }

        return TripleLikeVisualState(
            isLiked: isLiked,
            isCoined: isCoined,
            isFavorited: isFavorited
        )
    }

    @MainActor
    private func loadWatchLaterStatus() {
        guard LoginSession.shared.cookies?.SESSDATA.isEmpty == false else { return }

        isWatchLaterRequesting = true
        Task { @MainActor in
            defer { isWatchLaterRequesting = false }
            do {
                let data = try await BiliAPI.shared.fetchWatchLaterList()
                isWatchLater = data.list?.contains { $0.aid == aid || $0.bvid == bvid } ?? false
            } catch {
                ErrorLogService.record(error, context: "加载稍后再看状态")
            }
        }
    }

    @MainActor
    func toggleWatchLater() {
        guard !isWatchLaterRequesting, aid > 0, !bvid.isEmpty else { return }

        isWatchLaterRequesting = true
        Task { @MainActor in
            defer { isWatchLaterRequesting = false }
            do {
                if isWatchLater {
                    try await BiliAPI.shared.removeFromWatchLater(aid: aid)
                } else {
                    try await BiliAPI.shared.addToWatchLater(bvid: bvid)
                }
                isWatchLater.toggle()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func fetchFavoriteFoldersForCurrentUser() async throws -> [FavoriteFolderItem] {
        guard let uidString = LoginSession.shared.cookies?.DedeUserID,
              let uid = Int64(uidString)
        else {
            throw APIError.responseError(-101)
        }
        guard aid != 0 else { return [] }

        return try await BiliAPI.shared.fetchCreatedFavoriteFolders(
            upMid: uid,
            rid: Int64(aid)
        )
    }

    @MainActor
    func applyFavoriteSelection(
        addMediaIds: [Int64],
        delMediaIds: [Int64],
        finalSelectedIds: Set<Int64>
    ) async {
        guard !isFavoriteRequesting else { return }
        guard aid != 0 else { return }

        isFavoriteRequesting = true
        let wasFavorited = isFavorited
        do {
            try await BiliAPI.shared.dealFavoriteResource(
                rid: Int64(aid),
                addMediaIds: addMediaIds,
                delMediaIds: delMediaIds
            )
            let nowFavorited = !finalSelectedIds.isEmpty
            isFavorited = nowFavorited
            if !wasFavorited, nowFavorited {
                favoriteCount += 1
            } else if wasFavorited, !nowFavorited {
                if favoriteCount > 0 { favoriteCount -= 1 }
            }
        } catch {
            self.error = error.localizedDescription
        }
        isFavoriteRequesting = false
    }

    // MARK: - History Report

    func startHistoryReporting() {
        guard !isPlayingOfflineCache else { return }
        historyReportStartTask?.cancel()
        historyReportTimer?.invalidate()
        historyReportTimer = nil

        historyReportStartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled, let player = self.player else { return }

            self.reportHistoryIfNeeded(with: player)

            self.historyReportTimer = Timer.scheduledTimer(
                withTimeInterval: TimeInterval(AudioVideoSettingsStore.load()
                    .historyReportInterval),
                repeats: true
            ) { [weak self] _ in
                guard let self, let currentPlayer = self.player else { return }
                self.reportHistoryIfNeeded(with: currentPlayer)
            }
        }
    }

    private func reportHistoryIfNeeded(with player: PlaybackSession) {
        guard !isPlayingOfflineCache else { return }
        let currentProgress = Int(player.currentTime)

        // 如果进度有改变，才上报
        if currentProgress != lastReportedProgress {
            lastReportedProgress = currentProgress
            let aid = aid
            let cid = cid
            guard aid > 0, cid > 0 else { return }

            Task {
                try? await BiliAPI.shared.reportHistory(
                    aid: aid,
                    cid: cid,
                    progress: currentProgress
                )
            }
        }
    }

    func stopHistoryReporting(with player: PlaybackSession) {
        historyReportStartTask?.cancel()
        historyReportStartTask = nil
        historyReportTimer?.invalidate()
        historyReportTimer = nil

        guard !isPlayingOfflineCache else { return }

        // 退出时最后上报一次
        let finalProgress = Int(player.currentTime)
        let aid = aid
        let cid = cid
        guard aid > 0, cid > 0 else { return }

        Task {
            try? await BiliAPI.shared.reportHistory(
                aid: aid,
                cid: cid,
                progress: finalProgress
            )
        }
    }

    // MARK: - Cleanup

    deinit {
        historyReportStartTask?.cancel()
        historyReportTimer?.invalidate()
        player?.stop()
    }
}
