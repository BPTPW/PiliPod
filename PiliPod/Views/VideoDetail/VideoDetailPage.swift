//
//  VideoDetailPage.swift
//  PiliPod
//
//  Created by co on 2026/5/21.
//

import CoreHaptics
import Observation
import SwiftUI
#if canImport(UIKit)
import MediaPlayer
import UIKit
#endif

private final class TripleChargeHaptics {
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?

    func start() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }

        do {
            stop()
            if engine == nil {
                engine = try CHHapticEngine()
            }
            guard let engine else { return }
            try engine.start()

            let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.12)
            let baseIntensities: [Float] = [0.30, 0.38, 0.46, 0.55, 0.64, 0.73, 0.82]
            let intensities = baseIntensities
            let events = intensities.enumerated().map { index, value in
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: value),
                        sharpness
                    ],
                    relativeTime: TimeInterval(index) * 0.2,
                    duration: 0.2
                )
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makeAdvancedPlayer(with: pattern)
            self.player = player
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            stop()
        }
    }

    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }
}

private struct TripleChargeButtonEffect: ViewModifier {
    let chargeProgress: CGFloat
    let isCharging: Bool
    let isHighlighted: Bool
    let completionScale: CGFloat

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: !isCharging)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate * .pi * 2 * 12
            let horizontalOffset = isCharging ? sin(phase) * 1.4 : 0

            content
                .scaleEffect(isHighlighted ? completionScale : 1 - (chargeProgress * 0.14))
                .offset(x: horizontalOffset)
        }
    }
}

#if canImport(UIKit)
private struct VideoFullscreenOrientationScope: View {
    let orientationMask: UIInterfaceOrientationMask
    let onPortraitRequestFailure: () -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onAppear {
                PiliPodAppDelegate.updateOrientation(to: orientationMask)
            }
            .onChange(of: orientationMask) { _, _ in
                PiliPodAppDelegate.updateOrientation(to: orientationMask)
            }
            .onDisappear {
                PiliPodAppDelegate.updateOrientation(to: .portrait, onFailure: onPortraitRequestFailure)
            }
    }
}
#endif

struct VideoDetailPage: View {
    private static let introBVPattern = try? NSRegularExpression(
        pattern: #"BV[0-9A-Za-z]{10}"#
    )

    enum SponsorBlockDraftActionType: String, CaseIterable, Hashable {
        case skip
        case fill

        var title: String {
            switch self {
            case .skip:
                return "跳过"
            case .fill:
                return "整个视频"
            }
        }
    }

    struct SponsorBlockDraftSegment: Identifiable, Equatable {
        let id = UUID()
        var start: TimeInterval = 0
        var end: TimeInterval = 0
        var category: SponsorBlockCategory = .sponsor
        var actionType: SponsorBlockDraftActionType = .skip
    }

    private struct PlaybackSponsorSegment: Identifiable, Equatable {
        let id: String
        let uuid: String
        let category: SponsorBlockCategory
        let behavior: SponsorBlockSegmentBehavior
        let start: TimeInterval
        let end: TimeInterval

        var displayTitle: String { category.title }
    }

    private enum FullscreenMode {
        case inline
        case portrait
        case manualLandscape
        case rotatedLandscape
    }

    @Observable
    fileprivate final class CurrentPlayback {
        var video: VideoItem
        var model: VideoDetailViewModel
        var isSwitchingPage = false

        init(video: VideoItem, model: VideoDetailViewModel) {
            self.video = video
            self.model = model
        }
    }

    private struct ListenVideoContent<Content: View>: View {
        let playback: CurrentPlayback
        @ViewBuilder let content: (VideoItem, VideoDetailViewModel) -> Content

        var body: some View {
            content(playback.video, playback.model)
        }
    }

    @State private var currentPlayback: CurrentPlayback
    var viewModel: VideoDetailViewModel { currentPlayback.model }
    private var video: VideoItem { currentPlayback.video }
    @State private var playlist: VideoPlaybackPlaylist
    @State private var startPosition: VideoDetailViewModel.StartPosition = .resumeHistory
    @State private var isPlaylistPresented = false
    @State private var playlistIsOnScreen = false
    @State private var pendingFullscreenMode: FullscreenMode?
    @State private var isWaitingForPortraitLayout = false
    @State private var playlistDetent = VideoPlaybackPlaylistDrawer.collapsedDetent
    @State private var isPlaybackPageVisible = false
    @State private var isOtherSheetActive = false
    @State private var isStreamInfoPresented = false
    @State private var isCommentComposerPresented = false
    @State private var playlistLoadID = UUID()
    @State private var videoLoadTask: Task<Void, Never>?
    @State private var smartMixAnalysisTask: Task<Void, Never>?
    @State private var smartMix = SmartMixEngine()
    @State private var smartMixPreparationID: String?
    @State private var preparedMix: PreparedMix?

    private struct PreparedMix {
        let plan: SmartMixPlan
        let next: AudioAnalysisRecord
        let pages: [VideoPageListItem]
        let stream: DashStream
        let target: VideoPlaybackPlaylist.Target
    }
    @State private var pageSwitchTask: Task<Void, Never>?
    @State private var waitingForPlaylist = false
    @State private var isVideoDetailExpanded = false
    @State private var isFavoriteSheetPresented = false
    @State private var favoriteFolders: [FavoriteFolderItem] = []
    @State private var favoriteSelectedIds: Set<Int64> = []
    @State private var favoriteInitiallySelectedIds: Set<Int64> = []
    @State private var favoriteIsLoading = false
    @State private var selectedRelatedVideo: VideoItem?
    @State private var selectedUserSpaceRoute: UserSpaceRoute?
    @State private var danmakuConfig = DanmakuConfigStore.load()
    @State private var isDanmakuEnabled = DanmakuConfigStore.load().isEnabled
    @State private var isDanmakuSettingsPresented = false
    @State private var isListenVideoPresented = false
    @State private var audioAnalysis: AudioAnalysisViewModel?
    @State private var isDanmakuListPresented = false
    @State private var selectedSubtitleID: String?
    @State private var danmakuListBlockLevel = DanmakuConfigStore.load().blockLevel
    @Namespace private var danmakuActionGlass
    @State private var fullscreenMode: FullscreenMode = .inline
    @State private var selectedTab: VideoDetailTab = .intro
    @State private var playerCollapseFraction: CGFloat = 0
    @State private var isDraggingIntroStrip = false
    @State private var toastMessage: String?
    @State private var activeSharePayload: SharePayload?
    @State private var isGeneratingShareImage = false
    @State private var sponsorBlockSettings = SponsorBlockSettingsStore.load()
    @State private var progressBarStyle = AudioVideoSettingsStore.load().videoProgressBarStyle
    @State private var skippedSponsorSegmentIDs: Set<String> = []
    @State private var hiddenManualSponsorSegmentIDs: Set<String> = []
    @State private var manualSkipSegment: PlaybackSponsorSegment?
    @State private var showsSponsorList = false
    @State private var sponsorSegmentVotes: [String: SponsorBlockVoteSelection] = [:]
    @State private var sponsorSegmentCategoryOverrides: [String: SponsorBlockCategory] = [:]
    @State private var showsSponsorSubmitSheet = false
    @State private var sponsorDraftSegments: [SponsorBlockDraftSegment] = []
    @State private var sponsorSubmitErrorText: String?
    @State private var sponsorIsSubmitting = false
    @State private var previewDraftSegmentID: SponsorBlockDraftSegment.ID?
    @State private var showsVideoPageDrawer = false
    @State private var cachedIntroDescriptionText = AttributedString("")
    @State private var shouldResumeAfterBackgroundPause = false
    @State private var backgroundPauseRestoreTime: TimeInterval?
    @State private var offlineCachePrefill: OfflineCacheQueryPrefill?
    @State private var onlineTotal: String?
    @State private var isClosing = false
#if canImport(UIKit)
    @State private var preferredFullscreenOrientation: UIInterfaceOrientation = .landscapeRight
    @StateObject private var audioSessionManager = VideoPlaybackAudioSessionManager()
#endif

    private let initialBVID: String
    let preload: VideoDetailPreload?
    let namespace: Namespace.ID
    let onBack: () -> Void
    private let maxHorizontalSeekOffset: TimeInterval = 50
    private let verticalBrightnessDragSensitivity: Double = 2.5
    // Keep this strip completely free of SwiftUI drag recognizers so UIKit's
    // interactive pop gesture has an uncontested edge-pan area.
    private let nonFullscreenBackSwipeReservedWidth: CGFloat = 32

    private var heroID: String { "videoHero.\(initialBVID)" }
    private var progressSegments: [ProgressSegment] {
        let duration = resolvedVideoDuration
        guard duration > 0, sponsorBlockSettings.isEnabled else { return [] }

        return viewModel.progressSkipSegments.compactMap { segment -> ProgressSegment? in
            guard let category = sponsorCategory(for: segment),
                  let color = progressColorForCategory(category.rawValue)
            else {
                return nil
            }
            guard segment.segment.count >= 2 else { return nil }

            let start = min(max(segment.segment[0], 0), duration)
            let end = min(max(segment.segment[1], start), duration)

            return ProgressSegment(
                start: start / duration,
                end: end / duration,
                color: color,
                opacity: 0.8
            )
        }
    }

    private var fullSegmentBanner: (text: String, color: Color)? {
        guard sponsorBlockSettings.isEnabled else { return nil }
        for segment in viewModel.fullSegments {
            if let category = sponsorCategory(for: segment),
               let banner = fullSegmentBannerInfo(for: category.rawValue)
            {
                return banner
            }
        }
        return nil
    }

    private var fullSegmentBannerCategoryRawValue: String? {
        guard sponsorBlockSettings.isEnabled else { return nil }
        for segment in viewModel.fullSegments {
            if let category = sponsorCategory(for: segment),
               fullSegmentBannerInfo(for: category.rawValue) != nil
            {
                return category.rawValue
            }
        }
        return nil
    }

    private var playableSponsorSegments: [PlaybackSponsorSegment] {
        guard sponsorBlockSettings.isEnabled else { return [] }
        let duration = resolvedVideoDuration
        guard duration > 0 else { return [] }

        return viewModel.progressSkipSegments.compactMap { segment -> PlaybackSponsorSegment? in
            guard let category = sponsorCategory(for: segment) else { return nil }
            let behavior = sponsorBlockSettings.behavior(for: category)
            guard behavior != .disabled else { return nil }
            guard segment.segment.count >= 2 else { return nil }

            let start = min(max(segment.segment[0], 0), duration)
            let end = min(max(segment.segment[1], start), duration)
            guard end > start else { return nil }

            return PlaybackSponsorSegment(
                id: segment.segmentID,
                uuid: segment.segmentID,
                category: category,
                behavior: behavior,
                start: start,
                end: end
            )
        }
    }

    private var allSponsorSegments: [SkipSegment] {
        viewModel.skipSegments.sorted { lhs, rhs in
            let lhsStart = lhs.segment.first ?? 0
            let rhsStart = rhs.segment.first ?? 0
            if lhsStart == rhsStart {
                return lhs.segmentID < rhs.segmentID
            }
            return lhsStart < rhsStart
        }
    }

    private var showsSponsorButton: Bool {
        sponsorBlockSettings.isEnabled
    }

    private var showsSponsorInfoButton: Bool {
        sponsorBlockSettings.isEnabled && !allSponsorSegments.isEmpty
    }

    private var previewDraftSegment: SponsorBlockDraftSegment? {
        guard let previewDraftSegmentID else { return nil }
        return sponsorDraftSegments.first(where: { $0.id == previewDraftSegmentID })
    }

    private var resolvedVideoDuration: TimeInterval {
        if let playerDuration = viewModel.player?.duration, playerDuration > 0 {
            return playerDuration
        }
        if let detailDuration = viewModel.videoDetail?.duration, detailDuration > 0 {
            return TimeInterval(detailDuration)
        }
        if video.duration > 0 {
            return TimeInterval(video.duration)
        }
        return 0
    }

    private var currentVideoPage: VideoPageListItem? {
        if let page = viewModel.videoPages.first(where: { $0.cid == viewModel.cid }) {
            return page
        }
        return viewModel.videoPages.first
    }

    private var hasPlaylist: Bool {
        playlist.isAvailable(bvid: video.bvid, pages: viewModel.videoPages)
    }

    private func adjacentTrack(_ direction: VideoPlaybackPlaylist.Direction) -> VideoPlaybackPlaylist.Target? {
        if !isClosing, smartMix.showsIncoming, let preparedMix {
            return playlist.adjacent(
                direction, bvid: preparedMix.next.bvid, cid: preparedMix.next.cid, pages: preparedMix.pages
            )
        }
        guard !isClosing, !currentPlayback.isSwitchingPage,
              viewModel.dashStream != nil || viewModel.error != nil else { return nil }
        return playlist.adjacent(
            direction, bvid: video.bvid, cid: viewModel.cid,
            pages: viewModel.videoPages.sorted { $0.page < $1.page }
        )
    }

    private var previousTrackAction: (() -> Void)? {
        adjacentTrack(.previous) == nil ? nil : { playAdjacentTrack(.previous) }
    }

    private var nextTrackAction: (() -> Void)? {
        adjacentTrack(.next) == nil ? nil : { playAdjacentTrack(.next) }
    }

    private var isFullscreen: Bool { fullscreenMode != .inline }

    private func expandedPlayerHeight(for size: CGSize) -> CGFloat {
        let aspectRatio = viewModel.player == nil ? nil : viewModel.dashStream?.aspectRatio
        guard let aspectRatio, aspectRatio.isFinite, aspectRatio > 0 else { return size.width * 9 / 16 }
        return min(size.width / aspectRatio, size.width * (4.0 / 3.0))
    }

    init(
        video: VideoItem, preload: VideoDetailPreload? = nil,
        playbackSource: VideoPlaybackPlaylist.Source? = nil,
        namespace: Namespace.ID, onBack: @escaping () -> Void
    ) {
        self.preload = preload
        initialBVID = video.bvid
        _playlist = State(initialValue: VideoPlaybackPlaylist(source: playbackSource))
        self.namespace = namespace
        self.onBack = onBack
        _currentPlayback = State(initialValue: CurrentPlayback(
            video: video,
            model: VideoDetailViewModel(
                bvid: video.bvid,
                cid: video.cid ?? 0,
                title: video.title,
                cover: video.cover,
                initialSeekTime: video.progressSeconds.map(TimeInterval.init)
            )
        ))
    }

    var body: some View {
        observedPlaybackLayout
            .navigationDestination(item: afterPlaylistDismisses($selectedRelatedVideo, hidden: nil)) { relatedVideo in
                if #available(iOS 18.0, *) {
                    VideoDetailPage(
                        video: relatedVideo,
                        namespace: namespace,
                        onBack: { selectedRelatedVideo = nil }
                    )
                    .navigationTransition(
                        .zoom(sourceID: "videoHero.\(relatedVideo.bvid)", in: namespace)
                    )
                } else {
                    VideoDetailPage(
                        video: relatedVideo,
                        namespace: namespace,
                        onBack: { selectedRelatedVideo = nil }
                    )
                }
            }
            .navigationDestination(item: afterPlaylistDismisses($offlineCachePrefill, hidden: nil)) { prefill in
                OfflineCacheView(initialPrefill: prefill)
            }
            .navigationDestination(item: afterPlaylistDismisses($selectedUserSpaceRoute, hidden: nil)) { route in
                UserSpaceView(
                    mid: route.mid,
                    fromViewAid: route.fromViewAid,
                    onBack: { selectedUserSpaceRoute = nil }
                )
            }
    }

    private var playbackLayout: some View {
        let model = viewModel
        return GeometryReader { geo in
            let expandedHeight = expandedPlayerHeight(for: geo.size)
            let collapseRange = max(0, expandedHeight - geo.size.width * 3 / 4)
            let inlineHeight = expandedHeight - playerCollapseFraction * collapseRange
            ZStack {
                VStack(spacing: 0) {
                    // DASH 播放器
                    if let stream = model.dashStream, let
                        player = model.player
                    {
                        VideoDetailPlayerSurfaceView(
                            stream: stream,
                            player: player,
                            startupCover: player.startupDiagnostics === viewModel.initialStartup
                                ? video.cover : nil,
                            playerViewID: model.currentPlayerViewID,
                            containerSize: geo.size,
                            inlineHeight: inlineHeight,
                            safeAreaInsets: geo.safeAreaInsets,
                            nonFullscreenBackSwipeReservedWidth: nonFullscreenBackSwipeReservedWidth,
                            maxHorizontalSeekOffset: maxHorizontalSeekOffset,
                            verticalBrightnessDragSensitivity: verticalBrightnessDragSensitivity,
                            progressSegments: progressSegments,
                            progressBarStyle: progressBarStyle,
                            danmakuElements: model.danmakuElements,
                            danmakuOverlayConfig: fullscreenAwareDanmakuConfig,
                            qualityOptions: model.qualityOptions,
                            selectedQualityCode: model.selectedQualityCode,
                            selectedPlaybackRate: model.selectedPlaybackRate,
                            supportsDolby: stream.supportsDolby,
                            isDolbyEnabled: model.isDolbyEnabled,
                            onToggleDolby: {
                                Task { @MainActor in
                                    await model.toggleDolby()
                                }
                            },
                            subtitleOptions: model.playerInfo?.subtitle?.subtitles ?? [],
                            videoTitle: model.title,
                            showsSponsorButton: showsSponsorButton,
                            showsSponsorInfoButton: showsSponsorInfoButton,
                            videoShotMetadata: model.videoShotMetadata,
                            manualSkipTitle: manualSkipSegment?.displayTitle,
                            previewDraftInfo: previewDraftSegment.map {
                                VideoPlayerPreviewDraftInfo(
                                    start: $0.start,
                                    end: $0.end,
                                    actionType: $0.actionType
                                )
                            },
                            currentVideoDurationFallback: resolvedVideoDuration,
                            onBack: { handleBackAction() },
                            onShowDanmakuSettingsSheet: {
                                isDanmakuSettingsPresented = true
                            },
                            onShowListenVideo: {
                                withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                                    isListenVideoPresented = true
                                }
                            },
                            onShowAudioAnalysis: openAudioAnalysis,
                            onShowSponsorSegments: {
                                showsSponsorList.toggle()
                            },
                            onShowSponsorSubmit: {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                    openSponsorSubmitDrawer()
                                }
                            },
                            onCacheVideo: {
                                offlineCachePrefill = OfflineCacheQueryPrefill(
                                    bvid: viewModel.bvid,
                                    cid: viewModel.cid > 0 ? viewModel.cid : video.cid
                                )
                            },
                            onReloadVideo: {
                                Task { @MainActor in
                                    do {
                                        try await model.reloadCurrentVideoPreservingPlaybackState()
                                        syncSystemMediaControl(reason: "video-reloaded")
                                    } catch {
                                        guard model === viewModel, !(error is CancellationError) else { return }
                                        toastMessage = error.localizedDescription
                                    }
                                }
                            },
                            onStartPictureInPicture: {
                                ManualPictureInPictureCoordinator.shared.start(
                                    player: player,
                                    route: .video(video)
                                )
                            },
                            onSelectQuality: { code in
                                Task { @MainActor in
                                    await model.switchQuality(to: code)
                                }
                            },
                            onSelectPlaybackRate: { rate in
                                model.setPlaybackRate(rate)
                            },
                            onManualSkip: {
                                if let manualSkipSegment {
                                    performManualSponsorSkip(for: manualSkipSegment, player: player)
                                }
                            },
                            onPlaybackStateSync: { reason in
                                syncSystemMediaControl(reason: reason)
                            },
                            onPlaybackTick: { currentTime in
                                handleSponsorSegmentPlayback(currentTime: currentTime, player: player)
                                if player.smartMixEnabled { scheduleSmartMixPreparation() }
                            },
                            onPreloadDanmakuBoundary: { currentTime in
                                #if DEBUG
                                if PreviewSamples.isActive { return }
                                #endif
                                Task {
                                    await model.preloadDanmakuIfNeeded(currentTime: currentTime)
                                }
                            },
                            onPreviewDraftFinished: {
                                previewDraftSegmentID = nil
                            },
                            showsNextTrack: hasPlaylist,
                            onNextTrack: nextTrackAction,
                            onToggleFullscreen: {
                                toggleFullscreenManually()
                            },
                            danmakuConfig: $danmakuConfig,
                            isDanmakuEnabled: $isDanmakuEnabled,
                            selectedSubtitleID: $selectedSubtitleID,
                            isFullscreen: isFullscreen,
                            isPortraitFullscreen: fullscreenMode == .portrait,
                            streamInfoPresented: afterPlaylistDismisses($isStreamInfoPresented, hidden: false),
                            onStreamInfoDismissed: otherSheetDidDismiss
                        )
                        .id(video.bvid)
                    } else {
                        // 加载状态：先展示封面，保证卡片→详情的 Hero 动画有目标视图
                        ZStack {
                            CachedAsyncImage(url: URL(string: video.cover)) { phase in
                                if case .success(let image) = phase {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Rectangle()
                                        .fill(Color(.systemGray5))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .background(Color.black)
                            .matchedGeometryEffect(id: heroID, in: namespace)

                            VStack(spacing: 12) {
                                if model.isLoading {
                                    PlayerLoadingOverlay(
                                        isVisible: true,
                                        speedBytesPerSecond: 0
                                    )
                                } else if model.error != nil {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 32))
                                        .foregroundColor(.white)
                                } else {
                                    PlayerLoadingOverlay(
                                        isVisible: true,
                                        speedBytesPerSecond: 0
                                    )
                                }
                            }
                        }
                        .frame(
                            width: geo.size.width,
                            height: isFullscreen
                                ? geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
                                : inlineHeight,
                            alignment: .center
                        )
                        .clipped()
                        .layoutPriority(1)
                    }

                    if !isFullscreen {
                        let bottomContentHeight = max(
                            0,
                            geo.size.height + geo.safeAreaInsets.bottom - inlineHeight
                        )

                        ZStack(alignment: .bottom) {
                            VStack(spacing: 0) {
                                tabBar
                                tabContent(width: geo.size.width, collapseRange: collapseRange)
                                    .id(video.bvid)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(Color(.systemBackground))

                            if let player = model.player, showsSponsorSubmitSheet {
                                SponsorBlockSubmitDrawer(
                                    segments: $sponsorDraftSegments,
                                    errorText: sponsorSubmitErrorText,
                                    isSubmitting: sponsorIsSubmitting,
                                    currentPlayerTime: player.currentTime,
                                    videoDuration: resolvedVideoDuration,
                                    onClose: {
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                            showsSponsorSubmitSheet = false
                                        }
                                    },
                                    onSubmit: {
                                        submitSponsorDraftSegments()
                                    },
                                    onSetStartToCurrent: { id in
                                        updateSponsorDraftSegment(id: id) { draft in
                                            draft.start = player.currentTime
                                            if draft.end < draft.start {
                                                draft.end = draft.start
                                            }
                                        }
                                    },
                                    onSetEndToCurrent: { id in
                                        updateSponsorDraftSegment(id: id) { draft in
                                            draft.end = player.currentTime
                                            if draft.end < draft.start {
                                                draft.start = draft.end
                                            }
                                        }
                                    },
                                    onSetStartToBoundary: { id in
                                        updateSponsorDraftSegment(id: id) { draft in
                                            draft.start = 0
                                            if draft.end < draft.start {
                                                draft.end = draft.start
                                            }
                                        }
                                    },
                                    onSetEndToBoundary: { id in
                                        updateSponsorDraftSegment(id: id) { draft in
                                            let end = resolvedVideoDuration
                                            draft.end = end
                                            if draft.end < draft.start {
                                                draft.start = draft.end
                                            }
                                        }
                                    },
                                    onPreview: { id in
                                        previewSponsorDraftSegment(id: id, player: player)
                                    },
                                    onDelete: { id in
                                        removeSponsorDraftSegment(id: id)
                                    },
                                    onAddSegment: {
                                        sponsorDraftSegments.append(SponsorBlockDraftSegment())
                                    }
                                )
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                                .zIndex(1)
                            }

                            if showsVideoPageDrawer {
                                VideoPageSelectionDrawer(
                                    pages: viewModel.videoPages,
                                    currentCID: viewModel.cid,
                                    onClose: {
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                            showsVideoPageDrawer = false
                                        }
                                    },
                                    onSelect: { page in
                                        switchVideoPage(to: page)
                                    }
                                )
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                                .zIndex(2)
                            }
                        }
                        .frame(width: geo.size.width, height: bottomContentHeight, alignment: .top)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(Color(.systemBackground))
                        .ignoresSafeArea(edges: .bottom)
                        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: showsSponsorSubmitSheet)
                        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: showsVideoPageDrawer)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isFullscreen ? .center : .top)
                .background {
                    NativeListenVideoSheetPresenter(
                        isPresented: afterPlaylistDismisses($isListenVideoPresented, hidden: false),
                        onDismiss: otherSheetDidDismiss
                    ) {
                        ListenVideoContent(playback: currentPlayback) { video, model in
                            if let player = model.player {
                                ListenVideoPlayerSheet(
                                    player: player,
                                    coverURL: URL(string: model.cover),
                                    title: currentTrackTitle,
                                    artist: model.videoDetail?.owner.name ?? video.uploader,
                                    segments: progressSegments,
                                    onDismiss: { isListenVideoPresented = false },
                                    onTogglePlayPause: { togglePlayback(player: smartMix.displayedPlayer ?? player) },
                                    onSeek: { seekPlayback(to: $0, player: player) },
                                    onPreviousTrack: previousTrackAction,
                                    onNextTrack: nextTrackAction,
                                    trackCID: model.cid,
                                    isSmartMixing: smartMix.isOverlapping,
                                    incomingTrack: smartMix.showsIncoming ? preparedMix?.next : nil,
                                    smartMix: smartMix
                                )
                            }
                        }
                    }
                }
                .sheet(item: $audioAnalysis) { model in
                    AudioAnalysisPage(model: model)
                }
                .sheet(isPresented: afterPlaylistDismisses($isFavoriteSheetPresented, hidden: false), onDismiss: otherSheetDidDismiss) {
                    FavoriteFolderSheet(
                        folders: $favoriteFolders,
                        selectedIds: $favoriteSelectedIds,
                        initiallySelectedIds: $favoriteInitiallySelectedIds,
                        isLoading: $favoriteIsLoading,
                        onDismiss: { isFavoriteSheetPresented = false },
                        onConfirm: {
                            let addIds = favoriteSelectedIds.subtracting(favoriteInitiallySelectedIds)
                            let delIds = favoriteInitiallySelectedIds.subtracting(favoriteSelectedIds)

                            Task {
                                await model.applyFavoriteSelection(
                                    addMediaIds: Array(addIds),
                                    delMediaIds: Array(delIds),
                                    finalSelectedIds: favoriteSelectedIds
                                )
                                isFavoriteSheetPresented = false
                            }
                        },
                        onLoad: {
                            guard !favoriteIsLoading else { return }
                            favoriteIsLoading = true
                            Task {
                                do {
                                    let folders = try await model.fetchFavoriteFoldersForCurrentUser()
                                    await MainActor.run {
                                        favoriteFolders = folders
                                        let preselected = Set(
                                            folders.filter { $0.isSelectedInitially }.map(\.id)
                                        )
                                        favoriteInitiallySelectedIds = preselected
                                        favoriteSelectedIds = preselected
                                        favoriteIsLoading = false
                                    }
                                } catch {
                                    await MainActor.run {
                                        favoriteFolders = []
                                        favoriteInitiallySelectedIds = []
                                        favoriteSelectedIds = []
                                        favoriteIsLoading = false
                                    }
                                }
                            }
                        }
                    )
                    .presentationDetents([.medium, .large])
                }
                .sheet(isPresented: afterPlaylistDismisses($isDanmakuSettingsPresented, hidden: false), onDismiss: otherSheetDidDismiss) {
                    DanmakuSettingsSheet(
                        config: $danmakuConfig,
                        isDanmakuEnabled: $isDanmakuEnabled,
                        onClose: { isDanmakuSettingsPresented = false }
                    )
                    .presentationDetents([.medium, .large])
                }
                .sheet(isPresented: afterPlaylistDismisses($isDanmakuListPresented, hidden: false), onDismiss: otherSheetDidDismiss) {
                    DanmakuListSheet(
                        viewModel: model,
                        videoDuration: resolvedVideoDuration,
                        blockLevel: $danmakuListBlockLevel,
                        onClose: { isDanmakuListPresented = false }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .sheet(isPresented: afterPlaylistDismisses($showsSponsorList, hidden: false), onDismiss: otherSheetDidDismiss) {
                    NavigationStack {
                        SponsorBlockSegmentsSheet(
                            segments: allSponsorSegments,
                            settings: sponsorBlockSettings,
                            categoryOverrides: sponsorSegmentCategoryOverrides,
                            voteSelections: sponsorSegmentVotes,
                            onVote: { segment, vote in
                                submitSponsorVote(for: segment, vote: vote)
                            },
                            onChangeCategory: { segment, category in
                                changeSponsorCategory(for: segment, to: category)
                            },
                            onSkipToSegmentEnd: { segment in
                                if let player = model.player {
                                    skipToSponsorSegmentEnd(segment, player: player)
                                }
                            }
                        )
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .sheet(item: afterPlaylistDismisses($activeSharePayload, hidden: nil), onDismiss: otherSheetDidDismiss) { payload in
                    ActivityShareSheet(activityItems: payload.items)
                }

            }
            .overlay(alignment: .top) {
                if !isFullscreen {
                    Color.black
                        .frame(height: geo.safeAreaInsets.top)
                        .frame(maxWidth: .infinity)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
            }
            .background {
                if isFullscreen {
                    Color.black.ignoresSafeArea()
                } else {
                    Color(.systemBackground).ignoresSafeArea(edges: .bottom)
                }
            }
            .background(NavigationPopGestureEnabler())
            .allowsHitTesting(!isClosing && pendingFullscreenMode == nil)
        }
#if canImport(UIKit)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            restorePlaylistAfterPortraitLayout()
        }
#endif
    }

    private var requestsOtherSheet: Bool {
        isListenVideoPresented || isFavoriteSheetPresented || isDanmakuSettingsPresented
            || isDanmakuListPresented || showsSponsorList || activeSharePayload != nil
            || isStreamInfoPresented || isCommentComposerPresented
    }

    private var shouldShowPlaylist: Bool {
        playlist.title != nil && isPlaybackPageVisible && !isFullscreen && !isClosing
            && pendingFullscreenMode == nil && !isWaitingForPortraitLayout
            && !showsVideoPageDrawer && !showsSponsorSubmitSheet
            && selectedRelatedVideo == nil && selectedUserSpaceRoute == nil && offlineCachePrefill == nil
            && !requestsOtherSheet && !isOtherSheetActive
    }

    private var playbackWithPlaylist: some View {
        playbackLayout
            .sheet(isPresented: $isPlaylistPresented, onDismiss: playlistDidDismiss) {
                if let title = playlist.title {
                    VideoPlaybackPlaylistDrawer(
                        title: title,
                        playlist: playlist,
                        selection: $playlistDetent,
                        currentVideo: { currentPlayback.video },
                        onSelect: { playPlaylistVideo($0, fromEnd: false) },
                        onRetry: { playlistLoadID = UUID() }
                    )
                }
            }
            .onChange(of: requestsOtherSheet) { _, requested in
                if requested { isOtherSheetActive = true }
            }
            .onChange(of: shouldShowPlaylist, initial: true) { _, _ in
                updatePlaylistPresentation()
            }
    }

    private func afterPlaylistDismisses<Value>(_ binding: Binding<Value>, hidden: Value) -> Binding<Value> {
        Binding(
            get: { playlistIsOnScreen ? hidden : binding.wrappedValue },
            set: { binding.wrappedValue = $0 }
        )
    }

    private func updatePlaylistPresentation() {
        if shouldShowPlaylist {
            guard !playlistIsOnScreen else { return }
            playlistIsOnScreen = true
            isPlaylistPresented = true
        } else {
            isPlaylistPresented = false
        }
    }

    private func playlistDidDismiss() {
        playlistIsOnScreen = false
        if isClosing {
            onBack()
        } else if let mode = pendingFullscreenMode {
            pendingFullscreenMode = nil
            setFullscreenMode(mode)
        } else {
            updatePlaylistPresentation()
        }
    }

    private func otherSheetDidDismiss() {
        isOtherSheetActive = false
    }

    private var playbackPreferences: some View {
        playbackWithPlaylist
#if canImport(UIKit)
        .background {
            if isFullscreen {
                VideoFullscreenOrientationScope(
                    orientationMask: fullscreenOrientationMask,
                    onPortraitRequestFailure: { isWaitingForPortraitLayout = false }
                )
            }
        }
#endif
        .onAppear {
            isClosing = false
            isPlaybackPageVisible = true
            ManualPictureInPictureCoordinator.shared.stopIfNeeded()
            danmakuConfig = DanmakuConfigStore.load()
            isDanmakuEnabled = danmakuConfig.isEnabled
            sponsorBlockSettings = SponsorBlockSettingsStore.load()
            cachedIntroDescriptionText = AttributedString("")
            onlineTotal = nil
            skippedSponsorSegmentIDs = []
            hiddenManualSponsorSegmentIDs = []
            manualSkipSegment = nil
            showsSponsorList = false
            sponsorSegmentVotes = [:]
            sponsorSegmentCategoryOverrides = [:]
            showsSponsorSubmitSheet = false
            sponsorDraftSegments = []
            sponsorSubmitErrorText = nil
            sponsorIsSubmitting = false
            previewDraftSegmentID = nil
            isListenVideoPresented = false
            showsVideoPageDrawer = false
            shouldResumeAfterBackgroundPause = false
            backgroundPauseRestoreTime = nil
            ensureSponsorSegmentsLoadedIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .audioVideoSettingsDidChange)) { notification in
            if let settings = notification.object as? AudioVideoSettings {
                progressBarStyle = settings.videoProgressBarStyle
                if !settings.smartMixEnabled { cancelSmartMix() }
            }
        }
        .onChange(of: sponsorBlockSettings) { _, newValue in
            sponsorBlockSettings = newValue.clamped()
            ensureSponsorSegmentsLoadedIfNeeded()
        }
        .onChange(of: danmakuConfig) { _, newValue in
            let clampedConfig = newValue.clamped()
            danmakuConfig = clampedConfig
            var persistedConfig = clampedConfig
            persistedConfig.isEnabled = DanmakuConfigStore.load().isEnabled
            DanmakuConfigStore.save(persistedConfig)
        }
        .onChange(of: isDanmakuEnabled) { _, isEnabled in
            if !isEnabled {
                isDanmakuListPresented = false
            }
        }
        .onChange(of: isListenVideoPresented) { _, isPresented in
            if isPresented {
                viewModel.player?.setListenVideoModeActive(true)
                viewModel.player?.stopPictureInPicture()
            } else if let player = viewModel.player {
                // A page handoff can still be pending, so switch the displayed
                // session directly rather than reading the model's old player.
                transportPlayer(player).setListenVideoModeActive(false)
            } else {
                cancelSmartMix()
            }
            syncSystemMediaControl(reason: isPresented ? "listen-video-opened" : "listen-video-closed")
        }
        .onChange(of: viewModel.cid) { _, _ in
            audioAnalysis = nil
            // A new page can expose a different subtitle set; always begin
            // with subtitles disabled rather than carrying a stale selection.
            selectedSubtitleID = nil
            applyDefaultSubtitleSelectionIfNeeded()
        }
        .onChange(of: viewModel.playerInfo?.subtitle?.subtitles?.map(\.id)) { _, _ in
            applyDefaultSubtitleSelectionIfNeeded()
        }
    }

    private var playbackLifecycle: some View {
        let model = viewModel
        return playbackPreferences
        .task(id: playlistLoadID) {
            await loadPlaylist()
        }
        .task {
            await startPlayback(model)
        }
        .task(id: model.cid) {
            await pollOnlineTotal(for: model)
        }
        .task(id: model.player?.recoveryID) {
            guard let id = model.player?.recoveryID else { return }
            do {
                try await model.recoverPlaybackAfterBackground(id: id)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      model.player?.recoveryID == id else { return }
                toastMessage = error.localizedDescription
            }
        }
        .onChange(of: model.player?.isBuffering) { _, isBuffering in
            if isBuffering == true, smartMix.isActive, !smartMix.showsIncoming { cancelSmartMix() }
        }
        .onDisappear {
            isPlaybackPageVisible = false
            pendingFullscreenMode = nil
            isWaitingForPortraitLayout = false
            waitingForPlaylist = false
            videoLoadTask?.cancel()
            videoLoadTask = nil
            pageSwitchTask?.cancel()
            pageSwitchTask = nil
            cancelSmartMix()
            currentPlayback.isSwitchingPage = false
            if let player = model.player {
                player.onPlaybackEnded = nil
                player.onPlaybackStartedOrFailed = nil
                let isRetainedForPictureInPicture =
                    ManualPictureInPictureCoordinator.shared.isRetaining(player)
                // Capture the final position before AVPlayer releases its item.
                // Child-destination navigation reports before pushing the new page.
                if !isRetainedForPictureInPicture,
                   selectedRelatedVideo == nil,
                   selectedUserSpaceRoute == nil
                {
                    model.stopHistoryReporting(with: player)
                }
                if !isRetainedForPictureInPicture {
                    player.stop()
                }
                player.setListenVideoModeActive(false)
            }
#if canImport(UIKit)
            if let player = model.player,
               !ManualPictureInPictureCoordinator.shared.isRetaining(player)
            {
                audioSessionManager.deactivate()
            }
            setIdleTimerDisabled(false)
#endif
        }
    }

    private var playbackNavigation: some View {
        playbackLifecycle
        .onChange(of: selectedRelatedVideo?.bvid) { oldValue, newValue in
            guard oldValue != nil, newValue == nil else { return }

            Task { @MainActor in
                do {
                    try await viewModel.reloadCurrentVideoPreservingPlaybackState()
                    syncSystemMediaControl(reason: "returned-from-related-video")
                    viewModel.startHistoryReporting()
                } catch {
                    toastMessage = error.localizedDescription
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .manualPictureInPictureDidStart)) { _ in
            // Every nested detail page receives this, so a video opened from
            // recommendations unwinds all the way back to the actual home page.
            requestPageDismissal()
        }
        .onChange(of: selectedUserSpaceRoute?.mid) { oldValue, newValue in
            guard oldValue != nil, newValue == nil else { return }

            Task { @MainActor in
                do {
                    try await viewModel.reloadCurrentVideoPreservingPlaybackState()
                    syncSystemMediaControl(reason: "returned-from-user-space")
                    viewModel.startHistoryReporting()
                } catch {
                    toastMessage = error.localizedDescription
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toast(message: $toastMessage)
        .statusBarHidden(isFullscreen)
    }

    private var observedPlaybackLayout: some View {
        playbackNavigation
#if canImport(UIKit)
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.orientationDidChangeNotification
            )) { _ in
                handleDeviceOrientationChange()
            }
            .onChange(of: viewModel.selectedPlaybackRate) { _, _ in
                cancelSmartMix()
                syncSystemMediaControl(reason: "playback-rate-changed")
            }
            .onChange(of: currentTrackTitle) { _, _ in
                syncSystemMediaControl(reason: "title-changed")
            }
            .onChange(of: smartMix.showsIncoming) { _, _ in
                syncSystemMediaControl(reason: "mix-track-changed")
            }
            .onChange(of: previousTrackAction != nil) { _, _ in
                syncSystemMediaControl(reason: "previous-track-availability-changed")
            }
            .onChange(of: nextTrackAction != nil) { _, _ in
                syncSystemMediaControl(reason: "next-track-availability-changed")
            }
            .onChange(of: viewModel.videoDetail?.owner.name ?? video.uploader) { _, _ in
                syncSystemMediaControl(reason: "artist-changed")
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.willResignActiveNotification
            )) { _ in
                startPictureInPictureForBackgroundIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.didEnterBackgroundNotification
            )) { _ in
                handleDidEnterBackground()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.willEnterForegroundNotification
            )) { _ in
                restoreFullscreenOrientationBeforeActivation()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIScene.didActivateNotification
            )) { _ in
                handleDidBecomeActive()
            }
#endif
    }

    private var fullscreenAwareDanmakuConfig: DanmakuEngineConfig {
        var config = danmakuConfig
        config.isEnabled = isDanmakuEnabled
        if isFullscreen {
            config.fontScale = danmakuConfig.fullscreenFontScale
        }
        return config
    }

    fileprivate enum VideoDetailTab: String, CaseIterable {
        case intro = "video.tab.intro"
        case comments = "video.tab.comments"
    }

    private enum IntroLink {
        static let scheme = "pilipod"
        static let userHost = "user"
        static let videoHost = "video"
    }

    private var hasIntroDescription: Bool {
        !cachedIntroDescriptionText.characters.isEmpty
    }

    private func attributedDescriptionSegment(for item: DescV2Item) -> AttributedString {
        switch item.type {
        case 2:
            return attributedMentionSegment(for: item)
        default:
            return attributedTextSegment(item.rawText)
        }
    }

    private func attributedMentionSegment(for item: DescV2Item) -> AttributedString {
        var text = AttributedString("@\(item.rawText) ")
        if item.bizId > 0,
           let url = URL(string: "\(IntroLink.scheme)://\(IntroLink.userHost)/\(item.bizId)")
        {
            text.link = url
        }
        return text
    }

    private func attributedTextSegment(_ text: String) -> AttributedString {
        guard let regex = Self.introBVPattern else {
            return AttributedString(text)
        }

        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else {
            return AttributedString(text)
        }

        var result = AttributedString()
        var currentIndex = text.startIndex

        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if currentIndex < range.lowerBound {
                result += AttributedString(String(text[currentIndex..<range.lowerBound]))
            }

            let bvid = String(text[range])
            var linkedText = AttributedString(bvid)
            if let url = URL(string: "\(IntroLink.scheme)://\(IntroLink.videoHost)/\(bvid)") {
                linkedText.link = url
            }
            result += linkedText
            currentIndex = range.upperBound
        }

        if currentIndex < text.endIndex {
            result += AttributedString(String(text[currentIndex..<text.endIndex]))
        }

        return result
    }

    private func refreshCachedIntroDescription() {
        guard let items = viewModel.videoDetail?.descV2, !items.isEmpty else {
            cachedIntroDescriptionText = AttributedString("")
            return
        }

        var result = AttributedString()
        for item in items {
            result += attributedDescriptionSegment(for: item)
        }
        cachedIntroDescriptionText = result
    }

    private func applyDefaultSubtitleSelectionIfNeeded() {
        guard selectedSubtitleID == nil,
              SubtitleSettingsStore.load().defaultShowSubtitles,
              let subtitles = viewModel.playerInfo?.subtitle?.subtitles,
              let firstNonAI = subtitles.first(where: { !$0.isAIGenerated })
        else { return }
        selectedSubtitleID = firstNonAI.id
    }

    private func handleIntroLink(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == IntroLink.scheme else {
            return .systemAction
        }

        switch url.host {
        case IntroLink.userHost:
            guard let midString = url.pathComponents.dropFirst().first,
                  let mid = Int(midString)
            else {
                return .handled
            }

            viewModel.prepareForNestedNavigation()
            selectedUserSpaceRoute = UserSpaceRoute(
                mid: mid,
                fromViewAid: viewModel.videoDetail?.aid
            )
            return .handled

        case IntroLink.videoHost:
            guard let bvid = url.pathComponents.dropFirst().first, !bvid.isEmpty else {
                return .handled
            }

            viewModel.prepareForNestedNavigation()
            selectedRelatedVideo = VideoItem(
                bvid: bvid,
                cid: nil,
                cover: "",
                title: bvid,
                playCount: "--",
                danmakuCount: "--",
                uploader: "",
                duration: 0,
                progressSeconds: nil,
                publishTimeText: "",
                bottomRcmdReasonText: nil
            )
            return .handled

        default:
            return .handled
        }
    }

    private var tabBar: some View {
        HStack(spacing: 18) {
            ForEach(VideoDetailTab.allCases, id: \.self) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    Text(titleForTab(tab))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selectedTab == tab ? .primary : .secondary)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
            Spacer()

            GlassEffectContainer {
                HStack(spacing: 8) {
                    if isDanmakuEnabled {
                        Button {
                            danmakuListBlockLevel = danmakuConfig.blockLevel
                            isDanmakuListPresented = true
                        } label: {
                            Image(systemName: "list.bullet.indent")
                                .font(.system(size: 16, weight: .medium))
                                .frame(width: 32, height: 32)
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .glassEffectID("VideoDetailDanmakuList", in: danmakuActionGlass)
                        .glassEffectTransition(.matchedGeometry)
                        .buttonStyle(.plain)
                        .accessibilityLabel("弹幕列表")
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }

                    Button {
                        isDanmakuEnabled.toggle()
                    } label: {
                        Image(isDanmakuEnabled ? "DanmakuOn" : "DanmakuOff")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 32)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("VideoDetailDanmakuToggle", in: danmakuActionGlass)
                    .buttonStyle(.plain)
                    .accessibilityLabel("弹幕")
                    .accessibilityValue(isDanmakuEnabled ? "已开启" : "已关闭")
                }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.8), value: isDanmakuEnabled)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(Color(.systemBackground))
    }

    private func titleForTab(_ tab: VideoDetailTab) -> String {
        switch tab {
        case .intro:
            return L10n.string(tab.rawValue)
        case .comments:
            if let reply = viewModel.videoDetail?.stat.reply {
                return "\(L10n.string(tab.rawValue)) (\(reply))"
            }
            return L10n.string(tab.rawValue)
        }
    }

    private func tabContent(width: CGFloat, collapseRange: CGFloat) -> some View {
        TabPager(
            selectedTab: $selectedTab,
            width: width,
            isSwipeEnabled: !isDraggingIntroStrip,
            leadingSwipeExclusionWidth: nonFullscreenBackSwipeReservedWidth,
            introContent: {
                introTabContent
                    .environment(\.videoDetailScrollLayout, scrollLayout(for: .intro, range: collapseRange))
                    .contentMargins(.bottom, playlist.title == nil ? 0 : 64, for: .scrollContent)
            },
            commentsContent: {
                VideoCommentsTabView(
                    aid: viewModel.aid,
                    onOpenUserSpace: { mid in
                        guard mid > 0 else { return }
                        viewModel.prepareForNestedNavigation()
                        selectedUserSpaceRoute = UserSpaceRoute(
                            mid: mid,
                            fromViewAid: viewModel.aid > 0 ? viewModel.aid : nil
                        )
                    },
                    composerPresented: afterPlaylistDismisses($isCommentComposerPresented, hidden: false),
                    onComposerDismissed: otherSheetDidDismiss
                )
                .environment(\.videoDetailScrollLayout, scrollLayout(for: .comments, range: collapseRange))
                .contentMargins(.horizontal, 0, for: .scrollContent)
                .contentMargins(.bottom, playlist.title == nil ? 0 : 64, for: .scrollContent)
                .background(Color(.systemBackground))
            }
        )
    }

    private func scrollLayout(for tab: VideoDetailTab, range: CGFloat) -> VideoDetailScrollLayout {
        VideoDetailScrollLayout(range: range, fraction: $playerCollapseFraction, isActive: selectedTab == tab)
    }

    private var introTabDisplayModel: IntroTabDisplayModel? {
        guard let detail = viewModel.videoDetail else { return nil }

        return IntroTabDisplayModel(
            aid: detail.aid,
            bvid: detail.bvid,
            ownerMid: detail.owner.mid,
            ownerFace: detail.owner.face,
            ownerName: detail.owner.name,
            ownerFollowerCount: viewModel.ownerFollowerCount,
            ownerArchiveCount: viewModel.ownerArchiveCount,
            creators: detail.creators,
            creatorNicknameColors: viewModel.creatorNicknameColors,
            creatorFollowing: viewModel.creatorFollowing,
            pendingCreatorFollows: viewModel.pendingCreatorFollows,
            fullSegmentBanner: fullSegmentBanner?.text,
            fullSegmentBannerCategoryRawValue: fullSegmentBannerCategoryRawValue,
            title: viewModel.title,
            viewCount: detail.stat.view,
            danmakuCount: detail.stat.danmaku,
            pubdate: detail.pubdate,
            onlineTotal: onlineTotal,
            isExpanded: isVideoDetailExpanded,
            introDescriptionText: cachedIntroDescriptionText,
            isLiked: viewModel.isLiked,
            isDisliked: viewModel.isDisliked,
            isCoined: viewModel.isCoined,
            userCoinCount: viewModel.userCoinCount,
            isFavorited: viewModel.isFavorited,
            isWatchLater: viewModel.isWatchLater,
            likeCount: viewModel.likeCount,
            coinCount: viewModel.coinCount,
            favoriteCount: viewModel.favoriteCount,
            shareCount: detail.stat.share,
            isLikeLoading: viewModel.isLikeLoading,
            isDislikeLoading: viewModel.isDislikeLoading,
            isCoinLoading: viewModel.isCoinLoading,
            isFavoriteRequesting: viewModel.isFavoriteRequesting,
            isWatchLaterRequesting: viewModel.isWatchLaterRequesting,
            currentPageCID: currentVideoPage?.cid ?? viewModel.cid,
            currentPageTitle: currentVideoPage?.part ?? viewModel.title,
            videoPages: viewModel.videoPages,
            relatedIsLoading: viewModel.relatedIsLoading,
            relatedError: viewModel.relatedError,
            relatedVideos: Array(viewModel.relatedVideos.prefix(40))
        )
    }

    private var introTabContent: some View {
        Group {
            if let model = introTabDisplayModel {
                IntroTabContentView(
                    model: model,
                    namespace: namespace,
                    onOpenOwner: { mid, aid in
                        viewModel.prepareForNestedNavigation()
                        selectedUserSpaceRoute = UserSpaceRoute(
                            mid: mid,
                            fromViewAid: aid
                        )
                    },
                    onLoadCreatorCard: { mid in
                        #if DEBUG
                        if PreviewSamples.isActive { return }
                        #endif
                        await viewModel.loadCreatorCard(mid: mid)
                    },
                    onToggleFollow: { mid in
                        do {
                            try await viewModel.toggleCreatorFollow(mid: mid)
                            return viewModel.creatorFollowing[mid] == true
                        } catch {
                            toastMessage = error.localizedDescription
                            return false
                        }
                    },
                    onToggleExpand: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isVideoDetailExpanded.toggle()
                        }
                    },
                    onOpenIntroLink: { url in
                        handleIntroLink(url)
                    },
                    onToggleLike: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            viewModel.toggleLike()
                        }
                    },
                    onTripleLike: {
                        await viewModel.tripleLike()
                    },
                    onToggleDislike: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            viewModel.toggleDislike()
                        }
                    },
                    onCoin1: {
                        viewModel.coin(multiply: 1)
                    },
                    onCoin2: {
                        viewModel.coin(multiply: 2)
                    },
                    onToggleFavorite: {
                        isFavoriteSheetPresented = true
                    },
                    onShare: shareShortLink,
                    onShareWithTime: shareTimestampLink,
                    onShareImage: sharePosterImage,
                    onLaterWatch: {
                        viewModel.toggleWatchLater()
                    },
                    onOpenPageDrawer: {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                            showsSponsorSubmitSheet = false
                            showsVideoPageDrawer = true
                        }
                    },
                    onSelectPage: { page in
                        switchVideoPage(to: page)
                    },
                    onStripDragStateChange: { isDragging in
                        isDraggingIntroStrip = isDragging
                    },
                    onOpenRelatedVideo: { item in
                        viewModel.prepareForNestedNavigation()
                        selectedRelatedVideo = item
                    }
                )
                .equatable()
            } else {
                Color(.systemBackground)
            }
        }
    }

    private func handleSponsorSegmentPlayback(currentTime: TimeInterval, player: PlaybackSession) {
        guard !smartMix.isActive else { return }
        if let previewDraftSegment {
            if previewDraftSegment.actionType == .skip,
               currentTime >= previewDraftSegment.start,
               currentTime < previewDraftSegment.end
            {
                previewDraftSegmentID = nil
                player.seek(to: previewDraftSegment.end)
                return
            }

            if currentTime >= previewDraftSegment.end {
                previewDraftSegmentID = nil
            }
        }

        guard sponsorBlockSettings.isEnabled else {
            manualSkipSegment = nil
            return
        }

        let activeSegments = playableSponsorSegments.filter { segment in
            currentTime >= segment.start && currentTime < segment.end
        }

        if let autoSegment = activeSegments.first(where: {
            $0.behavior == .autoSkip && !skippedSponsorSegmentIDs.contains($0.id)
        }) {
            performAutoSponsorSkip(for: autoSegment, player: player)
            return
        }

        if let manualSegment = activeSegments.first(where: {
            $0.behavior == .manualSkip &&
                !skippedSponsorSegmentIDs.contains($0.id) &&
                !hiddenManualSponsorSegmentIDs.contains($0.id)
        }) {
            manualSkipSegment = manualSegment
        } else {
            manualSkipSegment = nil
        }
    }

    private func shareShortLink() {
        activeSharePayload = SharePayload(
            items: ["https://b23.tv/\(video.bvid)"]
        )
    }

    private func shareTimestampLink() {
        let currentTime = max(0, Int((viewModel.player?.currentTime ?? 0).rounded(.down)))
        activeSharePayload = SharePayload(
            items: ["https://www.bilibili.com/video/\(video.bvid)/?&t=\(currentTime)"]
        )
    }

#if canImport(UIKit)
    private func sharePosterImage() {
        guard !isGeneratingShareImage else { return }
        isGeneratingShareImage = true

        Task {
            let shareURL = URL(string: "https://b23.tv/\(video.bvid)")!
            let coverURL = URL(string: video.cover)
            let coverImage: UIImage?
            if let coverURL {
                coverImage = await SharedRemoteImageStore.shared.image(for: coverURL)
            } else {
                coverImage = nil
            }
            let posterImage = await MainActor.run {
                VideoShareCardRenderer.renderImage(
                    coverImage: coverImage,
                    title: video.title,
                    uploaderName: video.uploader,
                    shareURL: shareURL
                )
            }

            await MainActor.run {
                isGeneratingShareImage = false
                guard let posterImage else {
                    toastMessage = "分享图片生成失败"
                    return
                }
                activeSharePayload = SharePayload(items: [posterImage])
            }
        }
    }
#endif

    private func performAutoSponsorSkip(for segment: PlaybackSponsorSegment, player: PlaybackSession) {
        skippedSponsorSegmentIDs.insert(segment.id)
        hiddenManualSponsorSegmentIDs.insert(segment.id)
        manualSkipSegment = nil
        if sponsorBlockSettings.showsSkipToast {
            toastMessage = "已自动跳过片段"
        }
        player.seek(to: segment.end)
        Task {
            await viewModel.preloadDanmakuIfNeeded(currentTime: segment.end)
            await markSponsorSegmentIfNeeded(segment)
        }
    }

    private func performManualSponsorSkip(for segment: PlaybackSponsorSegment, player: PlaybackSession) {
        skippedSponsorSegmentIDs.insert(segment.id)
        hiddenManualSponsorSegmentIDs.insert(segment.id)
        manualSkipSegment = nil
        player.seek(to: segment.end)
        Task {
            await viewModel.preloadDanmakuIfNeeded(currentTime: segment.end)
            await markSponsorSegmentIfNeeded(segment)
        }
    }

    private func markSponsorSegmentIfNeeded(_ segment: PlaybackSponsorSegment) async {
        guard sponsorBlockSettings.shouldTrackSkipCount else { return }
        await SponsorBlockAPI.markSegmentViewed(uuid: segment.uuid)
    }

    private func sponsorCategory(for segment: SkipSegment) -> SponsorBlockCategory? {
        if let override = sponsorSegmentCategoryOverrides[segment.segmentID] {
            return override
        }
        return SponsorBlockCategory(rawValue: segment.category)
    }

    private func skipToSponsorSegmentEnd(_ segment: SkipSegment, player: PlaybackSession) {
        guard segment.segment.count >= 2 else { return }
        let target = segment.segment[1]
        player.seek(to: target)
        Task {
            await viewModel.preloadDanmakuIfNeeded(currentTime: target)
        }
    }

    private func submitSponsorVote(for segment: SkipSegment, vote: SponsorBlockVoteSelection) {
        guard let userID = sponsorBlockSettings.userID, !userID.isEmpty else { return }
        let current = sponsorSegmentVotes[segment.segmentID] ?? .none
        let targetType: Int
        let nextState: SponsorBlockVoteSelection

        if current == vote {
            targetType = 20
            nextState = .none
        } else {
            targetType = vote == .upvoted ? 1 : 0
            nextState = vote
        }

        sponsorSegmentVotes[segment.segmentID] = nextState

        Task {
            do {
                try await SponsorBlockAPI.voteOnSegment(
                    uuid: segment.segmentID,
                    userID: userID,
                    type: targetType
                )
            } catch {
                await MainActor.run {
                    sponsorSegmentVotes[segment.segmentID] = current
                }
            }
        }
    }

    private func changeSponsorCategory(for segment: SkipSegment, to category: SponsorBlockCategory) {
        guard let userID = sponsorBlockSettings.userID, !userID.isEmpty else { return }
        let previous = sponsorSegmentCategoryOverrides[segment.segmentID] ?? SponsorBlockCategory(rawValue: segment.category)
        sponsorSegmentCategoryOverrides[segment.segmentID] = category

        Task {
            do {
                try await SponsorBlockAPI.changeSegmentCategory(
                    uuid: segment.segmentID,
                    userID: userID,
                    category: category.rawValue
                )
            } catch {
                await MainActor.run {
                    sponsorSegmentCategoryOverrides[segment.segmentID] = previous
                }
            }
        }
    }

    private func ensureSponsorSegmentsLoadedIfNeeded() {
        #if DEBUG
        if PreviewSamples.isActive { return }
        #endif
        guard sponsorBlockSettings.isEnabled else { return }
        guard viewModel.skipSegments.isEmpty else { return }
        guard !viewModel.skipSegmentsIsLoading else { return }

        Task { @MainActor in
            await viewModel.loadSkipSegments()
        }
    }

    private func openSponsorSubmitDrawer() {
        if sponsorDraftSegments.isEmpty {
            sponsorDraftSegments = [SponsorBlockDraftSegment()]
        }
        sponsorSubmitErrorText = nil
        showsVideoPageDrawer = false
        showsSponsorSubmitSheet = true
    }

    private var currentTrackTitle: String {
        if viewModel.videoPages.count > 1, let page = currentVideoPage, !page.part.isEmpty {
            return page.part
        }
        return viewModel.title.isEmpty ? video.title : viewModel.title
    }

    private func playAdjacentTrack(_ direction: VideoPlaybackPlaylist.Direction) {
        guard let target = adjacentTrack(direction) else { return }
        let displayedTarget = smartMix.showsIncoming ? preparedMix?.target : nil
        if displayedTarget != nil { viewModel.player?.pause() }
        cancelSmartMix()
        waitingForPlaylist = false
        if displayedTarget != nil {
            // The original player is still on the previous track. Selecting it
            // again must restart it instead of resuming the nearly finished tail.
            if direction == .previous, let player = viewModel.player {
                seekPlayback(to: 0, player: player)
                resumePlayback(player: player)
                return
            }
            if case .page(let page) = target, case .video(let item, _) = displayedTarget {
                playPlaylistVideo(item, fromEnd: false, selectedCID: page.cid)
                return
            }
        }
        switch target {
        case .page(let page):
            switchVideoPage(to: page, shouldPlay: true)
        case .video(let video, let fromEnd):
            playPlaylistVideo(video, fromEnd: fromEnd)
        }
    }

    private func handlePlaybackEnded(player: PlaybackSession) {
        guard !isClosing, !currentPlayback.isSwitchingPage,
              selectedRelatedVideo == nil, selectedUserSpaceRoute == nil else { return }

        guard !smartMix.isActive else { return }
        if nextTrackAction != nil {
            playAdjacentTrack(.next)
        } else if playlist.nextPage != nil, playlist.loadError == nil {
            waitingForPlaylist = true
        } else {
            pausePlayback(player: player)
        }
#if canImport(UIKit)
        syncSystemMediaControl(reason: "track-ended")
#endif
    }

    private func playPlaylistVideo(
        _ item: VideoItem, fromEnd: Bool, handoff: SmartMixHandoff? = nil, selectedCID: Int? = nil
    ) {
        guard item.bvid != video.bvid, !isClosing, !currentPlayback.isSwitchingPage else { return }
        let incoming = handoff?.adopt()
        let adoptedHandoff = incoming == nil ? nil : handoff
        if incoming == nil { cancelSmartMix() }
        waitingForPlaylist = false
        if let player = viewModel.player {
            player.onPlaybackEnded = nil
            player.onPlaybackStartedOrFailed = nil
            viewModel.stopHistoryReporting(with: player)
            player.stop()
            viewModel.player = nil
        }

        let next = VideoDetailViewModel(
            bvid: item.bvid, cid: adoptedHandoff?.cid ?? selectedCID ?? 0, title: item.title, cover: item.cover
        )
        if let incoming, let adoptedHandoff {
            next.player = incoming
            next.dashStream = adoptedHandoff.stream
            next.videoPages = preparedMix?.pages ?? []
        }
        next.selectedPlaybackRate = viewModel.selectedPlaybackRate
        if isListenVideoPresented {
            next.player?.setListenVideoModeActive(true)
        }
#if canImport(UIKit)
        if UIApplication.shared.applicationState == .background {
            next.player?.didEnterBackground()
        }
        audioSessionManager.activate()
#endif
        let position: VideoDetailViewModel.StartPosition = selectedCID != nil ? .selectedPage :
            (fromEnd ? .lastPage : .firstPage)
        startPosition = position
        currentPlayback.video = item
        currentPlayback.model = next
        cachedIntroDescriptionText = AttributedString("")
        onlineTotal = nil
        selectedTab = .intro
        playerCollapseFraction = 0
        isVideoDetailExpanded = false
        selectedSubtitleID = nil
        showsVideoPageDrawer = false
        showsSponsorList = false
        showsSponsorSubmitSheet = false
        sponsorDraftSegments = []
        sponsorSubmitErrorText = nil
        sponsorSegmentVotes = [:]
        sponsorSegmentCategoryOverrides = [:]
        previewDraftSegmentID = nil
        skippedSponsorSegmentIDs = []
        hiddenManualSponsorSegmentIDs = []
        manualSkipSegment = nil
        shouldResumeAfterBackgroundPause = false
        backgroundPauseRestoreTime = nil
#if canImport(UIKit)
        syncSystemMediaControl(reason: "playlist-video-changed")
#endif
        videoLoadTask?.cancel()
        videoLoadTask = Task { @MainActor in
            await loadCurrentVideo(next, from: position, handoff: adoptedHandoff)
            if !Task.isCancelled, next === viewModel {
                videoLoadTask = nil
            }
        }
    }

    private func loadPlaylist() async {
        await playlist.loadRemainingVideos {
            if waitingForPlaylist, nextTrackAction != nil {
                playAdjacentTrack(.next)
            }
#if canImport(UIKit)
            syncSystemMediaControl(reason: "playlist-page-loaded")
#endif
        }
        guard !Task.isCancelled, waitingForPlaylist else { return }
        waitingForPlaylist = false
#if canImport(UIKit)
        syncSystemMediaControl(reason: "playlist-load-finished")
#endif
    }

    private func startPlayback(_ model: VideoDetailViewModel) async {
        #if DEBUG
        if PreviewSamples.isActive {
            model.videoDetail = PreviewSamples.detail
            model.aid = PreviewSamples.detail.aid
            model.cid = PreviewSamples.detail.cid
            model.videoPages = PreviewSamples.pages
            model.dashStream = PreviewSamples.stream
            model.selectedQualityCode = 80
            model.relatedVideos = Array(PreviewSamples.videos.dropFirst())
            model.danmakuElements = PreviewSamples.danmaku
            model.skipSegments = PreviewSamples.skipSegments
            cachedIntroDescriptionText = AttributedString(PreviewSamples.detail.desc)
            onlineTotal = "136"
            return
        }
        #endif
        await loadCurrentVideo(model, from: startPosition)
    }

    private func pollOnlineTotal(for model: VideoDetailViewModel) async {
#if DEBUG
        if PreviewSamples.isActive { return }
#endif
        // The player endpoint's online_count is not the display value used
        // by the video page. Poll the dedicated endpoint while this page is visible.
        while !Task.isCancelled {
            let currentCID = model.cid
            if currentCID > 0 {
                do {
                    let total = try await BiliAPI.shared.fetchVideoOnlineTotal(
                        bvid: model.bvid,
                        cid: currentCID
                    )
                    if !Task.isCancelled, model.cid == currentCID {
                        onlineTotal = total
                    }
                } catch {
                    // Keep the last successful value when a refresh fails.
                }
            }

            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                break
            }
        }
    }

    private func loadCurrentVideo(
        _ model: VideoDetailViewModel,
        from position: VideoDetailViewModel.StartPosition, handoff: SmartMixHandoff? = nil
    ) async {
        guard !Task.isCancelled, !isClosing, model === viewModel else { return }
#if canImport(UIKit)
        configureAudioSessionHandlers()
#endif
        model.player?.setListenVideoModeActive(isListenVideoPresented)
        configurePlayerCallbacks(for: model)
        await model.loadVideoData(
            preload: position == .resumeHistory ? preload : nil,
            startPosition: position, handoff: handoff
        )
        guard !Task.isCancelled, !isClosing, model === viewModel else { return }
        refreshCachedIntroDescription()
        ensureSponsorSegmentsLoadedIfNeeded()
#if canImport(UIKit)
        audioSessionManager.activate()
        syncSystemMediaControl(reason: "video-loaded")
#endif
        if model.dashStream != nil {
            model.startHistoryReporting()
        } else if position != .resumeHistory, let error = model.error {
            toastMessage = error
        }
    }

    private func switchVideoPage(
        to page: VideoPageListItem, shouldPlay: Bool? = nil, handoff: SmartMixHandoff? = nil
    ) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            showsVideoPageDrawer = false
        }
        guard page.cid != viewModel.cid, !currentPlayback.isSwitchingPage, !isClosing else { return }
        if handoff == nil { cancelSmartMix() }
        let model = viewModel
        waitingForPlaylist = false
        currentPlayback.isSwitchingPage = true
#if canImport(UIKit)
        syncSystemMediaControl(reason: "video-page-changing")
#endif
        pageSwitchTask = Task { @MainActor in
            await model.switchToPage(page, shouldPlay: shouldPlay, handoff: handoff)
            guard !Task.isCancelled, model === viewModel else { return }
            pageSwitchTask = nil
            currentPlayback.isSwitchingPage = false
            if model.cid == page.cid {
                configurePlayerCallbacks(for: model)
                if smartMix.isActive { cancelSmartMix() }
                skippedSponsorSegmentIDs = []
                hiddenManualSponsorSegmentIDs = []
                manualSkipSegment = nil
                previewDraftSegmentID = nil
                refreshCachedIntroDescription()
                model.startHistoryReporting()
            } else if let error = model.error {
                if handoff != nil { cancelSmartMix() }
                toastMessage = error
            }
#if canImport(UIKit)
            syncSystemMediaControl(reason: "video-page-changed")
#endif
        }
    }

    private func configurePlayerCallbacks(for model: VideoDetailViewModel) {
        model.player?.onPlaybackStartedOrFailed = { [weak model] in
            guard let model, model === viewModel, !isClosing else { return }
            syncSystemMediaControl(reason: "player-started-or-failed")
        }
        model.player?.onPlaybackEnded = { [weak model] in
            guard let model, model === viewModel, let player = model.player else { return }
            handlePlaybackEnded(player: player)
        }
    }

    private func updateSponsorDraftSegment(
        id: SponsorBlockDraftSegment.ID,
        mutate: (inout SponsorBlockDraftSegment) -> Void
    ) {
        guard let index = sponsorDraftSegments.firstIndex(where: { $0.id == id }) else { return }
        var draft = sponsorDraftSegments[index]
        mutate(&draft)
        draft.start = max(0, draft.start)
        draft.end = max(0, draft.end)
        sponsorDraftSegments[index] = draft
    }

    private func removeSponsorDraftSegment(id: SponsorBlockDraftSegment.ID) {
        sponsorDraftSegments.removeAll { $0.id == id }
        if sponsorDraftSegments.isEmpty {
            sponsorDraftSegments = [SponsorBlockDraftSegment()]
        }
        if previewDraftSegmentID == id {
            previewDraftSegmentID = nil
        }
    }

    private func previewSponsorDraftSegment(id: SponsorBlockDraftSegment.ID, player: PlaybackSession) {
        guard let draft = sponsorDraftSegments.first(where: { $0.id == id }) else { return }
        previewDraftSegmentID = id
        seekPlayback(to: max(0, draft.start - 3), player: player, shouldPreloadDanmaku: false)
        resumePlayback(player: player)
    }

    private func submitSponsorDraftSegments() {
        guard let userID = sponsorBlockSettings.userID, !userID.isEmpty else {
            sponsorSubmitErrorText = "缺少用户ID"
            return
        }

        let cidValue = viewModel.cid > 0 ? String(viewModel.cid) : String(video.cid ?? 0)
        guard !cidValue.isEmpty, cidValue != "0" else {
            sponsorSubmitErrorText = "缺少CID"
            return
        }

        let duration = max(resolvedVideoDuration, viewModel.player?.duration ?? 0)
        guard duration > 0 else {
            sponsorSubmitErrorText = "视频时长无效"
            return
        }

        let payload = sponsorDraftSegments.map { draft in
            SubmitSkipSegmentRequestItem(
                segment: [min(draft.start, draft.end), max(draft.start, draft.end)],
                category: draft.category.rawValue,
                actionType: draft.actionType.rawValue
            )
        }

        sponsorIsSubmitting = true
        sponsorSubmitErrorText = nil

        Task {
            do {
                _ = try await SponsorBlockAPI.submitSegments(
                    videoID: video.bvid,
                    cid: cidValue,
                    userID: userID,
                    videoDuration: duration,
                    segments: payload
                )
                await MainActor.run {
                    sponsorIsSubmitting = false
                    sponsorDraftSegments = [SponsorBlockDraftSegment()]
                    previewDraftSegmentID = nil
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                        showsSponsorSubmitSheet = false
                    }
                    Task { @MainActor in
                        await viewModel.loadSkipSegments(refreshServerCache: true)
                    }
                }
            } catch {
                await MainActor.run {
                    sponsorIsSubmitting = false
                    sponsorSubmitErrorText = error.localizedDescription
                }
            }
        }
    }

    private func clampSeekTime(_ time: TimeInterval, duration: TimeInterval) -> TimeInterval {
        let safeDuration = max(0, duration)
        return min(max(0, time), safeDuration)
    }

#if canImport(UIKit)
    private func openAudioAnalysis() {
        guard let stream = viewModel.dashStream, let player = viewModel.player else { return }
        let localAudioURL: URL?
        if stream.audioURL.isFileURL {
            localAudioURL = stream.audioURL
        } else if let record = AudioAnalysisStore.record(bvid: video.bvid, cid: viewModel.cid),
                  let cachedURL = AudioAnalysisStore.audioURL(for: record) {
            localAudioURL = cachedURL
        } else if viewModel.cid > 0,
                  let cachedStream = OfflineCacheStorage.loadPlayableAsset(
                    bvid: viewModel.bvid, cid: viewModel.cid
                  )?.stream,
                  cachedStream.audioCodec == stream.audioCodec,
                  FileManager.default.isReadableFile(atPath: cachedStream.audioURL.path) {
            localAudioURL = cachedStream.audioURL
        } else {
            localAudioURL = nil
        }
        let excluded = viewModel.progressSkipSegments.compactMap { segment -> Range<TimeInterval>? in
            guard sponsorCategory(for: segment)?.rawValue == "music_offtopic", segment.segment.count >= 2 else {
                return nil
            }
            let start = segment.segment[0]
            let end = segment.segment[1]
            guard start.isFinite, end.isFinite, start < end else { return nil }
            return start..<end
        }
        cancelSmartMix()
        player.pause()
        player.stopPictureInPicture()
        syncSystemMediaControl(reason: "audio-analysis-opened")
        audioAnalysis = AudioAnalysisViewModel(
            title: viewModel.title.isEmpty ? video.title : viewModel.title,
            source: localAudioURL,
            audioRequests: localAudioURL == nil ? player.audioCacheRequests(for: stream) : [],
            excluded: excluded, bvid: video.bvid, cid: viewModel.cid,
            artist: viewModel.videoDetail?.owner.name ?? video.uploader, cover: viewModel.cover
        )
    }

    private func scheduleSmartMixPreparation() {
        guard isListenVideoPresented, !smartMix.isActive,
              let player = viewModel.player, player.smartMixEnabled,
              player.duration > 0, (0...60).contains(player.duration - player.currentTime),
              let stream = viewModel.dashStream, viewModel.cid > 0,
              let target = adjacentTrack(.next) else { return }

        let bvid = video.bvid
        let cid = viewModel.cid
        let targetID: String
        switch target {
        case .page(let page): targetID = String(page.cid)
        case .video(let item, _): targetID = item.bvid
        }
        let rate = player.playbackRate
        let preparationID = "\(bvid):\(cid):\(targetID):\(rate)"
        if smartMixPreparationID != preparationID {
            cancelSmartMix()
            smartMixPreparationID = preparationID
            let title = currentTrackTitle
            let artist = viewModel.videoDetail?.owner.name ?? video.uploader
            let cover = viewModel.cover
            let excluded = viewModel.progressSkipSegments.compactMap { segment -> Range<TimeInterval>? in
                guard sponsorCategory(for: segment)?.rawValue == "music_offtopic",
                      segment.segment.count >= 2 else { return nil }
                let start = segment.segment[0]
                let end = segment.segment[1]
                return start.isFinite && end.isFinite && start < end ? start..<end : nil
            }
            smartMixAnalysisTask = Task { @MainActor in
                defer {
                    if smartMixPreparationID == preparationID { smartMixAnalysisTask = nil }
                }
                async let current = try? AudioAnalysisViewModel.prepareRecord(
                    bvid: bvid, cid: cid, title: title, artist: artist, cover: cover,
                    stream: stream, excluded: excluded
                )
                do {
                    let nextBVID: String
                    let nextCID: Int
                    let nextTitle: String
                    let nextArtist: String
                    let nextCover: String
                    let nextPages: [VideoPageListItem]
                    switch target {
                    case .page(let page):
                        nextPages = viewModel.videoPages.sorted { $0.page < $1.page }
                        (nextBVID, nextCID, nextTitle, nextArtist, nextCover) =
                            (bvid, page.cid, page.part.isEmpty ? title : page.part, artist, cover)
                    case .video(let item, _):
                        nextBVID = item.bvid
                        let detail = try await VideoDetailPreload.fetch(
                            bvid: item.bvid, cid: 0, startup: PlaybackStartupDiagnostics()
                        ).1
                        let pages = detail.pages.sorted { $0.page < $1.page }
                        nextPages = pages.map {
                            VideoPageListItem(cid: $0.cid, page: $0.page, part: $0.part, duration: $0.duration, firstFrame: nil)
                        }
                        nextCID = pages.first?.cid ?? detail.cid
                        nextTitle = pages.count > 1 ? (pages.first?.part ?? detail.title) : detail.title
                        nextArtist = detail.owner.name
                        nextCover = item.cover
                    }
                    let nextStream = try await AudioAnalysisViewModel.resolveStream(bvid: nextBVID, cid: nextCID)
                    async let next = AudioAnalysisViewModel.prepareRecord(
                        bvid: nextBVID, cid: nextCID, title: nextTitle, artist: nextArtist,
                        cover: nextCover, stream: nextStream
                    )
                    let records = try await (current, next)
                    guard !Task.isCancelled, smartMixPreparationID == preparationID,
                          let currentRecord = records.0 else { return }
                    let plan = try await smartMix.prepare(
                        outgoing: currentRecord.result, incoming: records.1.result,
                        tailURL: AudioAnalysisStore.audioURL(for: currentRecord),
                        playbackRate: rate, stream: nextStream
                    )
                    guard !Task.isCancelled, smartMixPreparationID == preparationID else { return }
                    preparedMix = .init(plan: plan, next: records.1, pages: nextPages, stream: nextStream, target: target)
                    scheduleSmartMixPreparation()
                    if let coverURL = URL(string: nextCover) {
                        _ = await SharedRemoteImageStore.shared.image(for: coverURL)
                    }
                } catch {
                    // A failure on the next track can still leave the current track cached.
                    _ = await current
                }
            }
            return
        }

        guard let preparedMix, player.isPlaying, !player.isBuffering else { return }
        let delay = (preparedMix.plan.outgoingStart - player.playbackClockPosition) / rate
        // Leave enough lead time for scheduling on the shared audio host clock.
        guard (0.10...0.55).contains(delay) else { return }

        smartMix.start(after: delay, outgoing: player) {
            adoptDisplayedTrack(preparedMix)
        }
    }

    private func adoptDisplayedTrack(_ mix: PreparedMix) {
        guard !currentPlayback.isSwitchingPage else { return }
        let handoff = SmartMixHandoff(
            cid: mix.next.cid, stream: mix.stream, adopt: { smartMix.takeIncoming() }
        )
        switch mix.target {
        case .page(let page):
            switchVideoPage(to: page, shouldPlay: true, handoff: handoff)
        case .video(let item, let fromEnd):
            playPlaylistVideo(item, fromEnd: fromEnd, handoff: handoff)
        }
    }

    private func transportPlayer(_ player: PlaybackSession) -> PlaybackSession {
        guard let incoming = smartMix.displayedPlayer, let preparedMix else {
            cancelSmartMix()
            return player
        }
        if !currentPlayback.isSwitchingPage {
            viewModel.player?.setVolume(0)
            viewModel.player?.pause()
            smartMix.finishOverlap()
            adoptDisplayedTrack(preparedMix)
        }
        return incoming
    }

    private func cancelSmartMix() {
        if smartMix.isActive, currentPlayback.isSwitchingPage {
            pageSwitchTask?.cancel()
            pageSwitchTask = nil
            currentPlayback.isSwitchingPage = false
        }
        smartMixAnalysisTask?.cancel()
        smartMixAnalysisTask = nil
        smartMixPreparationID = nil
        preparedMix = nil
        smartMix.stop()
    }

    private func togglePlayback(player: PlaybackSession) {
        if player.isPlaying {
            pausePlayback(player: player)
        } else {
            resumePlayback(player: player)
        }
    }

    private func pausePlayback(player: PlaybackSession) {
        waitingForPlaylist = false
        transportPlayer(player).pause()
        syncSystemMediaControl(reason: "pause")
    }

    private func resumePlayback(player: PlaybackSession) {
        waitingForPlaylist = false
        (smartMix.displayedPlayer ?? player).resume()
        if smartMix.showsIncoming { syncSystemMediaControl(reason: "mix-resume") }
    }

    private func seekPlayback(
        to time: TimeInterval,
        player: PlaybackSession,
        shouldPreloadDanmaku: Bool = true
    ) {
        transportPlayer(player).seek(to: time)
        syncSystemMediaControl(reason: "seek")

        guard shouldPreloadDanmaku else { return }

        Task {
            await viewModel.preloadDanmakuIfNeeded(currentTime: time)
        }
    }

    private func configureAudioSessionHandlers() {
        audioSessionManager.configureHandlers(
            onPlay: {
                if let audioAnalysis {
                    audioAnalysis.resume()
                    return
                }
                guard let player = viewModel.player else { return }
                resumePlayback(player: player)
            },
            onPause: {
                if let audioAnalysis {
                    audioAnalysis.pause()
                    return
                }
                guard let player = viewModel.player else { return }
                pausePlayback(player: player)
            },
            onSeek: { time in
                if let audioAnalysis {
                    audioAnalysis.seek(to: time)
                    return
                }
                guard let player = viewModel.player else { return }
                let target = clampSeekTime(time, duration: smartMix.displayedPlayer?.duration ?? resolvedVideoDuration)
                seekPlayback(to: target, player: player)
            },
            onPrevious: { playAdjacentTrack(.previous) },
            onNext: { playAdjacentTrack(.next) }
        )
    }

    private func syncSystemMediaControl(reason: String = "manual") {
        let displayed = smartMix.showsIncoming ? preparedMix?.next : nil
        let title = displayed?.title ?? currentTrackTitle
        let artist = displayed?.artist ?? viewModel.videoDetail?.owner.name ?? video.uploader
        let artworkURL = URL(string: displayed?.cover ?? viewModel.cover)
        let player = smartMix.displayedPlayer ?? viewModel.player
        let effectiveSnapshot = player?.uiSnapshot ?? PlayerUIPlaybackSnapshot()
        let duration = effectiveSnapshot.duration > 0 ? effectiveSnapshot.duration : resolvedVideoDuration
        let elapsedTime = player?.currentTime ?? effectiveSnapshot.currentTime
        let isPlaying = player?.isPlaying ?? effectiveSnapshot.isPlaying
        let isPlaybackReadyForNowPlaying =
            !isPlaying ||
            effectiveSnapshot.currentTime > 0 ||
            elapsedTime > 0 ||
            effectiveSnapshot.duration > 0 ||
            (player?.duration ?? 0) > 0

        guard isPlaybackReadyForNowPlaying else {
            return
        }

        audioSessionManager.updateNowPlaying(
            info: .init(
                title: title,
                artist: artist,
                artworkURL: artworkURL,
                duration: duration,
                elapsedTime: elapsedTime,
                playbackRate: viewModel.selectedPlaybackRate,
                isPlaying: isPlaying,
                supportsSeeking: viewModel.dashStream != nil,
                canPlayPrevious: previousTrackAction != nil,
                canPlayNext: nextTrackAction != nil,
                isPreparingTrack: waitingForPlaylist || currentPlayback.isSwitchingPage
                    || (player?.wantsPlayback == true && player?.playbackError == nil)
                    || (startPosition != .resumeHistory && viewModel.dashStream == nil && viewModel.error == nil)
            )
        )
    }

    private func handleDidEnterBackground() {
        viewModel.player?.didEnterBackground()
        if isListenVideoPresented {
            syncSystemMediaControl(reason: "listen-video-background")
            return
        }
        let playbackSettings = AudioVideoSettingsStore.load()
        guard !playbackSettings.allowsBackgroundPlayback,
              !playbackSettings.allowsVideoPictureInPicture,
              let player = viewModel.player
        else { return }

        shouldResumeAfterBackgroundPause = player.wantsPlayback
        backgroundPauseRestoreTime = player.currentTime

        guard shouldResumeAfterBackgroundPause else {
            syncSystemMediaControl(reason: "background-noresume")
            return
        }

        pausePlayback(player: player)
    }

    private func startPictureInPictureForBackgroundIfNeeded() {
        if isListenVideoPresented {
            viewModel.player?.stopPictureInPicture()
            return
        }
        let playbackSettings = AudioVideoSettingsStore.load()
        guard let player = viewModel.player else { return }
        guard playbackSettings.allowsVideoPictureInPicture, player.isPlaying else {
            // Cancel any delayed PiP request left by an earlier lifecycle
            // notification before the setting was switched off.
            player.stopPictureInPicture()
            return
        }
        player.startPictureInPicture()
    }

    private func handleDidBecomeActive() {
        viewModel.player?.didBecomeActive()
        // Return background PiP to the existing inline/fullscreen surface and
        // cancel pending starts without changing the current playback state.
        if let player = viewModel.player,
           !ManualPictureInPictureCoordinator.shared.isRetaining(player)
        {
            player.stopPictureInPicture()
        }

        guard shouldResumeAfterBackgroundPause,
              let player = viewModel.player
        else {
            shouldResumeAfterBackgroundPause = false
            backgroundPauseRestoreTime = nil
            return
        }

        shouldResumeAfterBackgroundPause = false
        let restoreTime = backgroundPauseRestoreTime
        backgroundPauseRestoreTime = nil

        if let restoreTime {
            seekPlayback(to: restoreTime, player: player)
        }
        resumePlayback(player: player)
    }
#endif

    // MARK: - 设置空闲计时器

#if canImport(UIKit)
    private func setIdleTimerDisabled(_ isDisabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = isDisabled
    }
#endif

    // MARK: - 格式化时长

    private func formatDuration(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }

    // MARK: - 格式化计数

    private func formatCount(_ count: Int) -> String {
        count.formatted(
            .number
                .notation(.compactName)
                .precision(.fractionLength(0 ... 1))
        )
    }

    // MARK: - 格式化时间戳

    private func formatTimestamp(_ timestamp: TimeInterval) -> String {
        let date = Date(timeIntervalSince1970: timestamp)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current

        return formatter.string(from: date)
    }

#if canImport(UIKit)
    private func currentInterfaceOrientation() -> UIInterfaceOrientation? {
        PiliPodAppDelegate.activeWindowScene?.effectiveGeometry.interfaceOrientation
    }

    private func updatePreferredFullscreenOrientation(from orientation: UIInterfaceOrientation?) {
        guard let orientation, orientation.isLandscape else { return }
        preferredFullscreenOrientation = orientation == .landscapeLeft ? .landscapeLeft : .landscapeRight
    }

    private func updatePreferredFullscreenOrientation(from orientation: UIDeviceOrientation) {
        switch orientation {
        case .landscapeLeft:
            preferredFullscreenOrientation = .landscapeRight
        case .landscapeRight:
            preferredFullscreenOrientation = .landscapeLeft
        default:
            break
        }
    }

    private var fullscreenOrientationMask: UIInterfaceOrientationMask {
        if fullscreenMode == .portrait { return .portrait }
        return preferredFullscreenOrientation == .landscapeLeft ? .landscapeLeft : .landscapeRight
    }

    private func restoreFullscreenOrientationBeforeActivation() {
        guard isFullscreen else { return }
        PiliPodAppDelegate.updateOrientation(
            to: fullscreenOrientationMask,
            in: PiliPodAppDelegate.activeWindowScene
        )
    }

    private func restorePlaylistAfterPortraitLayout() {
        guard isWaitingForPortraitLayout,
              let scene = PiliPodAppDelegate.activeWindowScene,
              scene.effectiveGeometry.interfaceOrientation.isPortrait else { return }

        let coordinator = scene.keyWindow?.rootViewController?.transitionCoordinator
        let isRotating = coordinator?.animate(alongsideTransition: nil) { _ in
            isWaitingForPortraitLayout = false
        } ?? false
        if !isRotating {
            isWaitingForPortraitLayout = false
        }
    }

#endif

    private func toggleFullscreenManually() {
        guard pendingFullscreenMode == nil else { return }
        let nextMode: FullscreenMode
        if isFullscreen {
            nextMode = .inline
        } else if viewModel.dashStream?.isPortrait == true {
            nextMode = .portrait
        } else {
            nextMode = .manualLandscape
#if canImport(UIKit)
            updatePreferredFullscreenOrientation(from: UIDevice.current.orientation)
            updatePreferredFullscreenOrientation(from: currentInterfaceOrientation())
#endif
        }
        setFullscreenMode(nextMode)
    }

    private func setFullscreenMode(_ mode: FullscreenMode) {
        // The presented sheet can still influence the scene's orientation until dismissal completes.
        if mode != .inline, playlistIsOnScreen {
            pendingFullscreenMode = mode
            return
        }
#if canImport(UIKit)
        if mode == .inline, playlist.title != nil, currentInterfaceOrientation()?.isLandscape == true {
            isWaitingForPortraitLayout = true
        }
#endif
        withAnimation(.easeInOut(duration: 0.2)) {
            fullscreenMode = mode
        }
    }

#if canImport(UIKit)
    private func handleDeviceOrientationChange() {
        guard fullscreenMode != .portrait else { return }
        let deviceOrientation = UIDevice.current.orientation
        if deviceOrientation.isLandscape {
            updatePreferredFullscreenOrientation(from: deviceOrientation)
            if !isFullscreen, pendingFullscreenMode == nil, viewModel.dashStream?.isPortrait == false {
                setFullscreenMode(.rotatedLandscape)
            }
        } else if deviceOrientation.isPortrait {
            if pendingFullscreenMode == .rotatedLandscape {
                pendingFullscreenMode = nil
            } else if fullscreenMode == .rotatedLandscape {
                setFullscreenMode(.inline)
            }
        }
    }
#endif

    private func handleBackAction() {
        if isFullscreen {
            toggleFullscreenManually()
        } else {
            requestPageDismissal()
        }
    }

    private func requestPageDismissal() {
        // A button tap, an edge-pop completion and the PiP notification can
        // arrive in the same transition. Let the hosting NavigationStack own
        // one state change only.
        guard !isClosing else { return }
        isClosing = true
        cancelSmartMix()
        if !playlistIsOnScreen { onBack() }
    }

}

private struct TabPager<IntroContent: View, CommentsContent: View>: View {
    @Binding var selectedTab: VideoDetailPage.VideoDetailTab
    let width: CGFloat
    let isSwipeEnabled: Bool
    let leadingSwipeExclusionWidth: CGFloat
    @ViewBuilder let introContent: () -> IntroContent
    @ViewBuilder let commentsContent: () -> CommentsContent

    @State private var dragTranslation: CGFloat = 0

    private var currentIndex: CGFloat {
        switch selectedTab {
        case .intro:
            return 0
        case .comments:
            return 1
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            introContent()
                .frame(width: width)
                .frame(maxHeight: .infinity, alignment: .top)

            commentsContent()
                .frame(width: width)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .offset(x: -currentIndex * width + dragOffset)
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.interactiveSpring(response: 0.32, dampingFraction: 0.86), value: selectedTab)
        .contentShape(Rectangle())
        // Reject unrelated pans before recognition, rather than ignoring their
        // callbacks after a SwiftUI DragGesture has already claimed the touch.
        .gesture(pagerGesture)
        .clipped()
    }

    private var dragOffset: CGFloat {
        guard isSwipeEnabled else { return 0 }
        return dragTranslation
    }

    private var pagerGesture: VideoDetailTabPanGesture {
        VideoDetailTabPanGesture(
            isEnabled: isSwipeEnabled,
            isIntro: selectedTab == .intro,
            leadingExclusionWidth: leadingSwipeExclusionWidth,
            onChanged: { translation in
                if selectedTab == .intro {
                    dragTranslation = max(-width, min(0, translation))
                } else {
                    dragTranslation = max(0, min(width, translation))
                }
            },
            onEnded: { translation, velocity in
                withAnimation(.interactiveSpring(response: 0.32, dampingFraction: 0.86)) {
                    dragTranslation = 0
                    guard isSwipeEnabled, let translation, width > 0 else { return }

                    let direction: CGFloat = selectedTab == .intro ? -1 : 1
                    let forwardSpeed = max(0, direction * velocity)
                    // Credit up to 10% of a page for momentum at release.
                    let threshold = width * 0.15 - min(width * 0.1, forwardSpeed * 0.06)
                    if direction * translation > threshold {
                        selectedTab = selectedTab == .intro ? .comments : .intro
                    }
                }
            }
        )
    }
}

#if DEBUG
/// Network-free UI test surface using the production pager and navigation setup.
struct VideoDetailGestureTestRoot: View {
    @State private var isPresented = false
    @Namespace private var namespace

    var body: some View {
        NavigationStack {
            Button("Open detail") { isPresented = true }
                .accessibilityIdentifier("gesture.open")
                .matchedTransitionSource(id: "gesture.detail", in: namespace)
                .navigationDestination(isPresented: $isPresented) {
                    VideoDetailGestureTestContent()
                        .navigationTransition(.zoom(sourceID: "gesture.detail", in: namespace))
                }
        }
    }
}

private struct VideoDetailGestureTestContent: View {
    @State private var selectedTab: VideoDetailPage.VideoDetailTab = .intro

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                Color.black.frame(height: 160)
                Text(selectedTab.rawValue)
                    .accessibilityIdentifier(selectedTab == .intro ? "gesture.tab.intro" : "gesture.tab.comments")
                    .frame(height: 44)
                TabPager(
                    selectedTab: $selectedTab,
                    width: geometry.size.width,
                    isSwipeEnabled: true,
                    leadingSwipeExclusionWidth: 32,
                    introContent: {
                        ScrollView {
                            VStack {
                                ForEach(0..<80) { index in
                                    Text("Intro row \(index)")
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .accessibilityIdentifier("gesture.intro.\(index)")
                                }
                            }
                        }
                    },
                    commentsContent: {
                        List(0..<80, id: \.self) { index in
                            Text("Comment row \(index)")
                        }
                        .listStyle(.plain)
                    }
                )
            }
        }
        .background(NavigationPopGestureEnabler())
        .toolbar(.hidden, for: .navigationBar)
    }
}
#endif

#if canImport(UIKit)
struct SystemVolumeController {
    private let volumeView: MPVolumeView
    private let slider: UISlider?

    init() {
        let view = MPVolumeView(frame: .zero)
        view.showsRouteButton = false
        view.isHidden = true
        volumeView = view
        slider = view.subviews.compactMap { $0 as? UISlider }.first
    }

    var currentVolume: Double {
        Double(AVAudioSession.sharedInstance().outputVolume)
    }

    func setVolume(_ value: Double) {
        slider?.setValue(Float(value), animated: false)
        slider?.sendActions(for: .valueChanged)
    }
}
#else
private struct SystemVolumeController {
    var currentVolume: Double { 0.5 }
    func setVolume(_ value: Double) {
        _ = value
    }
}
#endif

private struct UserSpaceRoute: Identifiable, Hashable {
    let mid: Int
    let fromViewAid: Int?

    var id: String {
        "\(mid)-\(fromViewAid ?? 0)"
    }
}

// MARK: - 视频操作

struct VideoActionBar: View {
    let isLiked: Bool
    let isDisliked: Bool
    let isCoined: Bool
    let userCoinCount: Int
    let isFavorited: Bool
    let isWatchLater: Bool

    let likeCount: Int
    let coinCount: Int
    let favoriteCount: Int
    let shareCount: Int

    let isLikeLoading: Bool
    let isDislikeLoading: Bool
    let isCoinLoading: Bool
    let isFavoriteRequesting: Bool
    let isWatchLaterRequesting: Bool

    let onToggleLike: () -> Void
    let onTripleLike: () async -> TripleLikeVisualState
    let onToggleDislike: () -> Void
    let onCoin1: () -> Void
    let onCoin2: () -> Void
    let onToggleFavorite: () -> Void
    let onShare: () -> Void
    let onShareWithTime: () -> Void
    let onShareImage: () -> Void
    let onLaterWatch: () -> Void

    @State private var tripleChargeHaptics = TripleChargeHaptics()
    @State private var triplePressTask: Task<Void, Never>?
    @State private var isTripleTouching = false
    @State private var hasTripleChargeStarted = false
    @State private var isTripleCharging = false
    @State private var activeTriplePressID: UUID?
    @State private var tripleChargeProgress: CGFloat = 0
    @State private var hasTripleCompleted = false
    @State private var isTripleCompletionAnimating = false
    @State private var tripleCompletionScale: CGFloat = 1
    @State private var tripleLikeOverride: Bool?
    @State private var tripleCoinOverride: Bool?
    @State private var tripleFavoriteOverride: Bool?

    var body: some View {
        HStack(spacing: 12) {
            VideoTripleLikeButton(
                title: formatCount(likeCount),
                systemImage: "hand.thumbsup.fill",
                isActive: isLiked || tripleLikeOverride == true,
                isDisabled: isLikeLoading,
                isLoading: isLikeLoading,
                chargeProgress: tripleChargeProgress,
                isCharging: isTripleCharging,
                completionScale: tripleCompletionScale,
                isTripleHighlighted: tripleLikeOverride == true,
                onTap: onToggleLike,
                onPressStarted: beginTriplePress,
                onPressEnded: endTriplePress
            )

            VideoActionButton(
                title: L10n.string("video.dislike"),
                systemImage: "hand.thumbsdown.fill",
                isActive: isDisliked,
                isDisabled: isDislikeLoading,
                isLoading: isDislikeLoading,
                onTap: onToggleDislike
            )

            VideoCoinMenuButton(
                title: formatCount(coinCount),
                assetImage: "BiliCoin",
                isActive: isCoined || tripleCoinOverride == true,
                isDisabled: isCoinLoading || userCoinCount >= 2,
                isLoading: isCoinLoading,
                userCoinCount: userCoinCount,
                chargeProgress: tripleChargeProgress,
                isCharging: isTripleCharging,
                completionScale: tripleCompletionScale,
                isTripleHighlighted: tripleCoinOverride == true,
                onCoin1: onCoin1,
                onCoin2: onCoin2
            )

            VideoActionButton(
                title: formatCount(favoriteCount),
                systemImage: "star.fill",
                isActive: isFavorited || tripleFavoriteOverride == true,
                // isDisabled: isFavoriteRequesting,
                isDisabled: false,
                chargeProgress: tripleChargeProgress,
                isCharging: isTripleCharging,
                completionScale: tripleCompletionScale,
                isTripleHighlighted: tripleFavoriteOverride == true,
                onTap: onToggleFavorite
            )

            VideoShareMenuButton(
                title: formatCount(shareCount),
                systemImage: "square.and.arrow.up.fill",
                isDisabled: false,
                onShare: onShare,
                onShareWithTime: onShareWithTime,
                onShareImage: onShareImage
            )

            VideoActionButton(
                title: L10n.string("稍后再看"),
                systemImage: "clock.badge",
                isActive: isWatchLater,
                isDisabled: isWatchLaterRequesting,
                onTap: onLaterWatch
            )
        }
        .frame(maxWidth: .infinity)
        .onDisappear(perform: cancelTriplePress)
    }

    private func beginTriplePress() {
        guard triplePressTask == nil else { return }

        let pressID = UUID()
        activeTriplePressID = pressID
        isTripleTouching = true
        hasTripleCompleted = false
        hasTripleChargeStarted = true
        isTripleCharging = true
        withAnimation(.easeIn(duration: 1.4)) {
            tripleChargeProgress = 1
        }
        tripleChargeHaptics.start()
        triplePressTask = Task { @MainActor in
            // UIKit already recognized a stationary 0.5-second long press.
            guard await waitForTriplePress(milliseconds: 1_400) else { return }
            guard isTripleTouching, activeTriplePressID == pressID else { return }

            tripleChargeHaptics.stop()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            isTripleCompletionAnimating = true
            withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                isTripleCharging = false
                hasTripleCompleted = true
                tripleLikeOverride = true
                tripleCoinOverride = true
                tripleFavoriteOverride = true
                tripleCompletionScale = 1.24
            }
            requestTripleLike()

            // 在弹起的最高点稍作停留，再以更柔和的弹簧回落。
            guard await waitForTriplePress(milliseconds: 420) else { return }
            guard activeTriplePressID == pressID else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.40)) {
                tripleCompletionScale = 1
            }
            // 让低阻尼弹簧的回弹完整播完，再允许下一次按压。
            guard await waitForTriplePress(milliseconds: 900) else { return }
            guard activeTriplePressID == pressID else { return }
            isTripleCompletionAnimating = false
            triplePressTask = nil
            activeTriplePressID = nil
        }
    }

    private func endTriplePress() {
        // 已完成后，松手不应打断顶部停留和后续的回弹动画。
        if isTripleCompletionAnimating {
            isTripleTouching = false
            return
        }

        let shouldRestore = hasTripleChargeStarted && !hasTripleCompleted

        isTripleTouching = false
        activeTriplePressID = nil
        triplePressTask?.cancel()
        triplePressTask = nil
        tripleChargeHaptics.stop()

        if shouldRestore {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                isTripleCharging = false
                tripleChargeProgress = 0
                tripleCompletionScale = 1
            }
        }

        if hasTripleCompleted {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.84)) {
                tripleCompletionScale = 1
            }
        }
    }

    private func cancelTriplePress() {
        isTripleTouching = false
        activeTriplePressID = nil
        triplePressTask?.cancel()
        triplePressTask = nil
        tripleChargeHaptics.stop()
        isTripleCharging = false
        isTripleCompletionAnimating = false
        hasTripleChargeStarted = false
        hasTripleCompleted = false
        tripleChargeProgress = 0
        tripleCompletionScale = 1
    }

    private func requestTripleLike() {
        Task { @MainActor in
            _ = await onTripleLike()
            while isTripleCompletionAnimating {
                guard await waitForTriplePress(milliseconds: 50) else { return }
            }
            tripleChargeProgress = 0
            tripleLikeOverride = nil
            tripleCoinOverride = nil
            tripleFavoriteOverride = nil
        }
    }

    @MainActor
    private func waitForTriplePress(milliseconds: Int) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(milliseconds))
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    // MARK: - 格式化计数（VideoActionBar中的辅助函数）

    private func formatCount(_ count: Int) -> String {
        count.formatted(
            .number
                .notation(.compactName)
                .precision(.fractionLength(0 ... 1))
        )
    }
}

private struct VideoTripleLikeButton: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    let isDisabled: Bool
    let isLoading: Bool
    let chargeProgress: CGFloat
    let isCharging: Bool
    let completionScale: CGFloat
    let isTripleHighlighted: Bool
    let onTap: () -> Void
    let onPressStarted: () -> Void
    let onPressEnded: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(isActive ? Color("BiliPink") : Color("BiliPink").opacity(chargeProgress))

                if isLoading {
                    ProgressView().controlSize(.small).tint(isActive ? .white : .primary)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isActive || chargeProgress > 0.45 ? .white : .primary)
                }
            }
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive(), in: .circle)

            Text(title)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(isActive ? Color("BiliPink") : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .modifier(
            TripleChargeButtonEffect(
                chargeProgress: chargeProgress,
                isCharging: isCharging,
                isHighlighted: isTripleHighlighted,
                completionScale: completionScale
            )
        )
        .onTapGesture {
            guard !isDisabled else { return }
            onTap()
        }
        .gesture(VideoTripleLikePressGesture(
            isEnabled: !isDisabled,
            onStarted: onPressStarted,
            onFinished: onPressEnded
        ))
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1)
    }
}

// 投币按钮

private struct VideoCoinMenuButton: View {
    let title: String
    let assetImage: String
    let isActive: Bool
    let isDisabled: Bool
    let isLoading: Bool
    let userCoinCount: Int
    let chargeProgress: CGFloat
    let isCharging: Bool
    let completionScale: CGFloat
    let isTripleHighlighted: Bool
    let onCoin1: () -> Void
    let onCoin2: () -> Void

    var body: some View {
        Menu {
            Button("投1个") { onCoin1() }
                .disabled(userCoinCount >= 2)
            Button("投2个") { onCoin2() }
                .disabled(userCoinCount >= 1)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            isActive || isTripleHighlighted
                                ? Color("BiliPink")
                                : Color("BiliPink").opacity(chargeProgress)
                        )

                    if isLoading {
                        ProgressView().controlSize(.small).tint(isActive ? .white : .primary)
                    } else {
                        Image(assetImage)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 18, height: 18)
                            .foregroundStyle(isActive || isTripleHighlighted || chargeProgress > 0.45 ? .white : .primary)
                    }
                }
                .frame(width: 44, height: 44)
                .glassEffect(
                    .regular.interactive(),
                    in: .circle
                )

                Text(title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(isActive || isTripleHighlighted ? Color("BiliPink") : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .modifier(
                TripleChargeButtonEffect(
                    chargeProgress: chargeProgress,
                    isCharging: isCharging,
                    isHighlighted: isTripleHighlighted,
                    completionScale: completionScale
                )
            )
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1.0)
    }
}

// 分享按钮

private struct VideoShareMenuButton: View {
    let title: String
    let systemImage: String
    let isDisabled: Bool
    let onShare: () -> Void
    let onShareWithTime: () -> Void
    let onShareImage: () -> Void

    var body: some View {
        Menu {
            Button("分享链接") { onShare() }
            Button("分享链接（带时间）") { onShareWithTime() }
            Button("分享图片") { onShareImage() }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white.opacity(0))

                    Image(systemName: systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .frame(width: 44, height: 44)
                .glassEffect(
                    .regular.interactive(),
                    in: .circle
                )

                Text(title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1.0)
    }
}

private struct VideoActionButton: View {
    let title: String
    let systemImage: String?
    let assetImage: String?
    let isActive: Bool
    let isDisabled: Bool
    let isLoading: Bool
    let chargeProgress: CGFloat
    let isCharging: Bool
    let completionScale: CGFloat
    let isTripleHighlighted: Bool
    let onTap: () -> Void

    init(
        title: String,
        systemImage: String,
        isActive: Bool,
        isDisabled: Bool,
        isLoading: Bool = false,
        chargeProgress: CGFloat = 0,
        isCharging: Bool = false,
        completionScale: CGFloat = 1,
        isTripleHighlighted: Bool = false,
        onTap: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        assetImage = nil
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.isLoading = isLoading
        self.chargeProgress = chargeProgress
        self.isCharging = isCharging
        self.completionScale = completionScale
        self.isTripleHighlighted = isTripleHighlighted
        self.onTap = onTap
    }

    init(
        title: String,
        assetImage: String,
        isActive: Bool,
        isDisabled: Bool,
        isLoading: Bool = false,
        chargeProgress: CGFloat = 0,
        isCharging: Bool = false,
        completionScale: CGFloat = 1,
        isTripleHighlighted: Bool = false,
        onTap: @escaping () -> Void
    ) {
        self.title = title
        systemImage = nil
        self.assetImage = assetImage
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.isLoading = isLoading
        self.chargeProgress = chargeProgress
        self.isCharging = isCharging
        self.completionScale = completionScale
        self.isTripleHighlighted = isTripleHighlighted
        self.onTap = onTap
    }

    // 点赞收藏等按钮
    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            isActive || isTripleHighlighted
                                ? Color("BiliPink")
                                : Color("BiliPink").opacity(chargeProgress)
                        )
                    Group {
                        if isLoading {
                            ProgressView().controlSize(.small).tint(isActive ? .white : .primary)
                        } else if let systemImage {
                            Image(systemName: systemImage)
                                .font(.system(size: 16, weight: .semibold))
                        } else if let assetImage {
                            Image(assetImage)
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 18, height: 18)
                        }
                    }
                    .foregroundStyle(isActive || isTripleHighlighted || chargeProgress > 0.45 ? .white : .primary)
                }
                .frame(width: 44, height: 44)
                .glassEffect(
                    .regular.interactive(),
                    in: .circle
                )

                Text(title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(isActive || isTripleHighlighted ? Color("BiliPink") : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .modifier(
                TripleChargeButtonEffect(
                    chargeProgress: chargeProgress,
                    isCharging: isCharging,
                    isHighlighted: isTripleHighlighted,
                    completionScale: completionScale
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1.0)
    }
}

// MARK: - 收藏夹抽屉

private struct FavoriteFolderSheet: View {
    @Binding var folders: [FavoriteFolderItem]
    @Binding var selectedIds: Set<Int64>
    @Binding var initiallySelectedIds: Set<Int64>
    @Binding var isLoading: Bool

    let onDismiss: () -> Void
    let onConfirm: () -> Void
    let onLoad: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("加载收藏夹中…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if folders.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "folder")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("暂无收藏夹")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(folders) { folder in
                            FavoriteFolderRow(
                                folder: folder,
                                isSelected: selectedIds.contains(folder.id),
                                onToggle: {
                                    if selectedIds.contains(folder.id) {
                                        selectedIds.remove(folder.id)
                                    } else {
                                        selectedIds.insert(folder.id)
                                    }
                                }
                            )
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("选择收藏夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onConfirm) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(selectedIds == initiallySelectedIds)
                }
            }
            .task {
                onLoad()
            }
        }
    }
}

// MARK: - 弹幕列表抽屉

private struct DanmakuListSheet: View {
    @Bindable var viewModel: VideoDetailViewModel
    let videoDuration: TimeInterval
    @Binding var blockLevel: Int
    let onClose: () -> Void

    @State private var jumpRequestID: UUID?
    @State private var scrollTargetID: Int64?
    @State private var scrollRequestID = UUID()

    private var visibleElements: [Bilibili_Community_Service_Dm_V1_DanmakuElem] {
        viewModel.danmakuListElements.filter { $0.weight >= Int32(blockLevel) }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                danmakuList
                    .listStyle(.plain)
                    .navigationTitle("弹幕列表")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("关闭")
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                jumpRequestID = UUID()
                            } label: {
                                if jumpRequestID != nil {
                                    ProgressView()
                                } else {
                                    Label(
                                        "跳转到播放时间",
                                        systemImage: "clock.arrow.trianglehead.clockwise.rotate.90.path.dotted"
                                    )
                                    .labelStyle(.iconOnly)
                                }
                            }
                            .disabled(jumpRequestID != nil || viewModel.player == nil)
                            .accessibilityLabel("跳转到播放时间")
                            .help("跳转到播放时间")
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu {
                                ForEach(0 ... 10, id: \.self) { level in
                                    Button("\(level)级") {
                                        blockLevel = level
                                    }
                                }
                            } label: {
                                Text("\(blockLevel)级")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .task {
                        await viewModel.openDanmakuList(duration: videoDuration)
                    }
                    .task(id: jumpRequestID) {
                        guard let requestID = jumpRequestID else { return }
                        let targetCID = viewModel.cid
                        let playbackTime = viewModel.player?.currentTime ?? 0
                        defer {
                            if jumpRequestID == requestID {
                                jumpRequestID = nil
                            }
                        }

                        guard await viewModel.loadDanmakuList(through: playbackTime, duration: videoDuration),
                              !Task.isCancelled, viewModel.cid == targetCID else { return }
                        guard let target = visibleElements.min(by: {
                            abs(Double($0.progress) / 1_000 - playbackTime)
                                < abs(Double($1.progress) / 1_000 - playbackTime)
                        }) else { return }

                        scrollTargetID = target.id
                        scrollRequestID = UUID()
                    }
                    .onChange(of: scrollRequestID) { _, _ in
                        guard let scrollTargetID else { return }
                        withAnimation {
                            proxy.scrollTo(scrollTargetID, anchor: .center)
                        }
                    }
                    .onChange(of: viewModel.cid) { _, _ in
                        jumpRequestID = nil
                        scrollTargetID = nil
                    }
                    .onDisappear {
                        jumpRequestID = nil
                    }
            }
        }
    }

    private var danmakuList: some View {
        List {
            ForEach(visibleElements, id: \.id) { element in
                DanmakuListRow(element: element, isOwn: viewModel.isOwnDanmaku(element))
                    .id(element.id)
            }

            if let error = viewModel.danmakuListError {
                ContentUnavailableView(
                    "弹幕加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
                .listRowBackground(Color.clear)
            }

            if viewModel.danmakuListIsLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if viewModel.hasMoreDanmakuListSegments {
                Color.clear
                    .frame(height: 1)
                    .listRowSeparator(.hidden)
                    .onAppear {
                        guard viewModel.danmakuListError == nil else { return }
                        Task {
                            await viewModel.loadNextDanmakuListSegment()
                        }
                    }
            } else if visibleElements.isEmpty, viewModel.danmakuListError == nil {
                ContentUnavailableView("暂无弹幕", systemImage: "text.bubble")
                    .listRowBackground(Color.clear)
            }
        }
    }
}

private struct DanmakuListRow: View {
    let element: Bilibili_Community_Service_Dm_V1_DanmakuElem
    let isOwn: Bool

    private var colorHex: String {
        String(format: "#%06X", element.color & 0x00FF_FFFF)
    }

    private var danmakuColor: Color {
        let value = element.color & 0x00FF_FFFF
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(element.content)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if isOwn {
                    Text("我发送的")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Text(colorHex)
                .foregroundStyle(danmakuColor)
                .background {
                    let outline = Text(colorHex).foregroundStyle(.primary)
                    ZStack {
                        outline.offset(x: -0.5, y: -0.5)
                        outline.offset(y: -0.5)
                        outline.offset(x: 0.5, y: -0.5)
                        outline.offset(x: -0.5)
                        outline.offset(x: 0.5)
                        outline.offset(x: -0.5, y: 0.5)
                        outline.offset(y: 0.5)
                        outline.offset(x: 0.5, y: 0.5)
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
                .font(.system(.caption, design: .monospaced, weight: .bold))

            Text(formatSegmentTime(Double(element.progress) / 1_000))
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.primary)

            Text("\(String(format: "%02d", element.weight))级")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - 弹幕设置抽屉

private struct DanmakuSettingsSheet: View {
    @Binding var config: DanmakuEngineConfig
    @Binding var isDanmakuEnabled: Bool
    let onClose: () -> Void

    private let defaultConfig = DanmakuEngineConfig()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Toggle("显示弹幕", isOn: $isDanmakuEnabled)
                        .tint(Color("BiliPink"))

                    sliderSection(
                        title: "屏蔽等级",
                        valueText: "\(config.blockLevel)",
                        onReset: { config.blockLevel = defaultConfig.blockLevel }
                    ) {
                        steppedSlider(
                            value: Binding(
                                get: { Double(config.blockLevel) },
                                set: { config.blockLevel = Int($0) }
                            ),
                            range: 0 ... 10,
                            step: 1
                        )
                    }

                    blockTypeSection

                    otherSection

                    sliderSection(
                        title: "显示区域",
                        valueText: "\(Int((config.topRegionRatio * 100).rounded()))%",
                        onReset: {
                            config.topRegionRatio = defaultConfig.topRegionRatio
                            config.bottomRegionRatio = defaultConfig.bottomRegionRatio
                        }
                    ) {
                        steppedSlider(
                            value: Binding(
                                get: { config.topRegionRatio * 100 },
                                set: {
                                    let ratio = $0 / 100
                                    config.topRegionRatio = ratio
                                    config.bottomRegionRatio = ratio
                                }
                            ),
                            range: 10 ... 100,
                            step: 10
                        )
                    }

                    sliderSection(
                        title: "不透明度",
                        valueText: "\(Int((config.opacity * 100).rounded()))%",
                        onReset: { config.opacity = defaultConfig.opacity }
                    ) {
                        steppedSlider(
                            value: Binding(
                                get: { config.opacity * 100 },
                                set: { config.opacity = $0 / 100 }
                            ),
                            range: 0 ... 100,
                            step: 10
                        )
                    }

                    sliderSection(
                        title: "字体粗细",
                        valueText: "\(config.fontWeightValue)",
                        onReset: { config.fontWeightValue = defaultConfig.fontWeightValue }
                    ) {
                        steppedSlider(
                            value: Binding(
                                get: { Double(config.fontWeightValue) },
                                set: { config.fontWeightValue = Int($0) }
                            ),
                            range: 1 ... 9,
                            step: 1
                        )
                    }

                    sliderSection(
                        title: "描边粗细",
                        valueText: String(format: "%.1f", config.strokeWidth),
                        onReset: { config.strokeWidth = defaultConfig.strokeWidth }
                    ) {
                        steppedSlider(
                            value: $config.strokeWidth,
                            range: 0 ... 2,
                            step: 0.1
                        )
                    }

                    sliderSection(
                        title: "字体大小",
                        valueText: "\(Int((config.fontScale * 100).rounded()))%",
                        onReset: { config.fontScale = defaultConfig.fontScale }
                    ) {
                        steppedSlider(
                            value: Binding(
                                get: { config.fontScale * 100 },
                                set: { config.fontScale = $0 / 100 }
                            ),
                            range: 50 ... 250,
                            step: 10
                        )
                    }

                    sliderSection(
                        title: "全屏字体大小",
                        valueText: "\(Int((config.fullscreenFontScale * 100).rounded()))%",
                        onReset: { config.fullscreenFontScale = defaultConfig.fullscreenFontScale }
                    ) {
                        steppedSlider(
                            value: Binding(
                                get: { config.fullscreenFontScale * 100 },
                                set: { config.fullscreenFontScale = $0 / 100 }
                            ),
                            range: 50 ... 250,
                            step: 10
                        )
                    }

                    sliderSection(
                        title: "滚动弹幕时长",
                        valueText: "\(Int(config.scrollDuration.rounded()))s",
                        onReset: { config.scrollDuration = defaultConfig.scrollDuration }
                    ) {
                        steppedSlider(
                            value: $config.scrollDuration,
                            range: 1 ... 30,
                            step: 1
                        )
                    }

                    sliderSection(
                        title: "静态弹幕时长",
                        valueText: "\(Int(config.staticDuration.rounded()))s",
                        onReset: { config.staticDuration = defaultConfig.staticDuration }
                    ) {
                        steppedSlider(
                            value: $config.staticDuration,
                            range: 1 ... 30,
                            step: 1
                        )
                    }

                    sliderSection(
                        title: "弹幕行高",
                        valueText: String(format: "%.1f", config.lineHeightMultiplier),
                        onReset: { config.lineHeightMultiplier = defaultConfig.lineHeightMultiplier }
                    ) {
                        steppedSlider(
                            value: $config.lineHeightMultiplier,
                            range: 1 ... 3,
                            step: 0.1
                        )
                    }
                }
                .padding(16)
            }
            .navigationTitle("弹幕设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onClose) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }
            }
        }
    }

    private var blockTypeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow(
                "按类型屏蔽",
                valueText: "",
                onReset: {
                    config.blockScroll = defaultConfig.blockScroll
                    config.blockTop = defaultConfig.blockTop
                    config.blockBottom = defaultConfig.blockBottom
                    config.blockColorful = defaultConfig.blockColorful
                }
            )
            HStack(spacing: 8) {
                toggleChip("滚动", isOn: $config.blockScroll)
                toggleChip("顶部", isOn: $config.blockTop)
                toggleChip("底部", isOn: $config.blockBottom)
                toggleChip("彩色", isOn: $config.blockColorful)
            }
        }
    }

    private var otherSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow(
                "其他",
                valueText: "",
                onReset: {
                    config.allowOverlapWhenMassive = defaultConfig.allowOverlapWhenMassive
                    config.forceAllScroll = defaultConfig.forceAllScroll
                }
            )
            HStack(spacing: 8) {
                toggleChip("海量弹幕", isOn: $config.allowOverlapWhenMassive)
                toggleChip("全部滚动", isOn: $config.forceAllScroll)
                Spacer(minLength: 0)
            }
        }
    }

    private func sliderSection(
        title: String,
        valueText: String,
        onReset: @escaping () -> Void,
        @ViewBuilder control: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow(title, valueText: valueText, onReset: onReset)
            control()
        }
    }

    private func titleRow(_ title: String, valueText: String, onReset: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text(valueText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onReset) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
    }

    private func steppedSlider(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        Slider(value: value, in: range, step: step)
            .tint(Color("BiliPink"))
    }

    private func toggleChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(isOn.wrappedValue ? Color("BiliPink") : Color(.systemGray5))
                )
        }
        .buttonStyle(.plain)
    }
}

struct DanmakuSettingsPanel: View {
    @Binding var config: DanmakuEngineConfig
    @Binding var isDanmakuEnabled: Bool
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("弹幕设置")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .foregroundStyle(.white)
                }
            }

            Toggle("显示弹幕", isOn: $isDanmakuEnabled)
                .tint(Color("BiliPink"))
            Toggle("屏蔽滚动", isOn: $config.blockScroll)
                .tint(Color("BiliPink"))
            Toggle("屏蔽顶部", isOn: $config.blockTop)
                .tint(Color("BiliPink"))
            Toggle("屏蔽底部", isOn: $config.blockBottom)
                .tint(Color("BiliPink"))
            Toggle("屏蔽彩色", isOn: $config.blockColorful)
                .tint(Color("BiliPink"))
        }
        .foregroundStyle(.white)
        .font(.system(size: 14, weight: .medium))
        .padding(14)
        .frame(width: 260)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.62))
        )
    }
}

private struct FavoriteFolderRow: View {
    let folder: FavoriteFolderItem
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: folder.isPrivate ? "folder.fill.badge.person.crop" : "folder.fill")
                    .foregroundStyle(.primary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)

                    Text("\(folder.mediaCount)个内容 \(folder.isPrivate ? L10n.string("permission.private") : L10n.string("permission.public"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color("BiliPink") : .secondary)
                    .imageScale(.large)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 独立的视频菜单组件，避免跟随视频时间的高频刷新

private struct PlaybackRateMenuView: View, Equatable {
    let selectedRate: Double
    let onUserInteracted: () -> Void
    let onSelect: (Double) -> Void

    static func == (lhs: PlaybackRateMenuView, rhs: PlaybackRateMenuView) -> Bool {
        lhs.selectedRate == rhs.selectedRate
    }

    var body: some View {
        Picker(selection: playbackRateSelection) {
            let rates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
            ForEach(rates, id: \.self) { rate in
                Text(playbackRateText(rate))
                    .tag(rate)
            }
        } label: {
            Text(playbackRateMenuLabel)
                .foregroundStyle(.white)
                .font(.system(size: 12, weight: .semibold))
                .padding(8)
        }
        .pickerStyle(.menu)
        .tint(.white)
    }

    private var playbackRateMenuLabel: String {
        selectedRate == 1.0 ? "倍速" : playbackRateText(selectedRate)
    }

    private var playbackRateSelection: Binding<Double> {
        Binding(
            get: { selectedRate },
            set: { newRate in
                onUserInteracted()
                onSelect(newRate)
            }
        )
    }

    private func playbackRateText(_ rate: Double) -> String {
        if rate.rounded() == rate {
            return "\(Int(rate))x"
        }
        return String(format: "%.2gx", rate)
    }
}

private struct QualityMenuView: View, Equatable {
    let options: [VideoQualityOption]
    let selectedCode: Int?
    let onUserInteracted: () -> Void
    let onSelect: (Int) -> Void

    static func == (lhs: QualityMenuView, rhs: QualityMenuView) -> Bool {
        lhs.selectedCode == rhs.selectedCode && lhs.options.count == rhs.options.count
    }

    var body: some View {
        Picker(selection: qualitySelection) {
            ForEach(options) { option in
                Text(option.label)
                    .tag(Optional(option.code))
            }
        } label: {
            Text(currentQualityLabel)
                .foregroundStyle(.white)
                .font(.system(size: 12, weight: .semibold))
                .padding(8)
        }
        .pickerStyle(.menu)
        .tint(.white)
    }

    private var currentQualityLabel: String {
        if let selectedCode = selectedCode,
           let selected = options.first(where: { $0.code == selectedCode })
        {
            return selected.label
        }
        return "清晰度"
    }

    private var qualitySelection: Binding<Int?> {
        Binding(
            get: { selectedCode },
            set: { newCode in
                guard let newCode else { return }
                onUserInteracted()
                onSelect(newCode)
            }
        )
    }
}

// MARK: - 独立的更多菜单，避免跟随播放进度高频重建导致系统 Menu 失效

private struct MoreActionsMenuView: View, Equatable {
    let onUserInteracted: () -> Void
    let onCacheVideo: () -> Void
    let onReloadVideo: () -> Void
    let onStartPictureInPicture: () -> Void
    let onShowVideoStreamInfo: () -> Void
    let onShowAudioAnalysis: () -> Void

    static func == (lhs: MoreActionsMenuView, rhs: MoreActionsMenuView) -> Bool {
        true
    }

    var body: some View {
        // 保持菜单结构静态，避免父视图因 currentTime 高频更新时重建系统 Menu。
        Menu {
            Button {
                onUserInteracted()
                onStartPictureInPicture()
            } label: {
                Image(systemName: "pip.enter")
                Text("小窗播放")
            }

            Button {
                onUserInteracted()
                onCacheVideo()
            } label: {
                Image(systemName:"square.and.arrow.down")
                Text("缓存视频")
            }

            Button {
                onUserInteracted()
                onReloadVideo()
            } label: {
                Image(systemName:"arrow.clockwise")
                Text("重载视频")
            }

            Button {
                onUserInteracted()
                onShowAudioAnalysis()
            } label: {
                Label("音频分析", systemImage: "waveform")
            }

            Button {
                onUserInteracted()
                onShowVideoStreamInfo()
            } label: {
                Image(systemName:"info.circle")
                Text("视频流信息")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
        }
        .background(Circle().fill(Color(.black.opacity(0.2))))
        .glassEffect(
            .clear.interactive(),
            in: .circle
        )
    }
}

// MARK: - 视频加载中覆盖

struct PlayerLoadingOverlay: View {
    let isVisible: Bool
    let speedBytesPerSecond: Double

    var body: some View {
        if isVisible {
            VStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.primary)
                    .controlSize(.regular)

                Text(formattedSpeed)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    private var formattedSpeed: String {
        let speed = max(speedBytesPerSecond, 0)
        let kilobytes = speed / 1024.0
        guard kilobytes >= 1024 else {
            return "\(format(kilobytes)) KB/s"
        }
        return "\(format(kilobytes / 1024.0)) MB/s"
    }

    private func format(_ value: Double) -> String {
        if value >= 100 {
            return String(format: "%.0f", value)
        }
        if value >= 10 {
            return String(format: "%.1f", value)
        }
        return String(format: "%.2f", value)
    }
}

struct PlayerControlsOverlay: View {
    @Binding var danmakuEnabled: Bool

    let videoTitle: String
    let onShowDanmakuSettings: () -> Void
    let onShowListenVideo: () -> Void
    let onShowAudioAnalysis: () -> Void
    let onShowSponsorSegments: () -> Void
    let onShowSponsorSubmit: () -> Void
    let isFullscreen: Bool
    let isPortraitFullscreen: Bool
    let isPortraitVideo: Bool
    let qualityOptions: [VideoQualityOption]
    let selectedQualityCode: Int?
    let selectedPlaybackRate: Double
    let supportsDolby: Bool
    let isDolbyEnabled: Bool
    let onToggleDolby: () -> Void
    let subtitleOptions: [PlayerSubtitleItem]
    @Binding var selectedSubtitleID: String?
    let isVisible: Bool
    let showsSponsorButton: Bool
    let showsSponsorInfoButton: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
    let bufferedUntil: TimeInterval
    let isPlaying: Bool
    let segments: [ProgressSegment]
    let progressBarStyle: VideoProgressBarStyle
    let onBack: () -> Void
    let onUserInteracted: () -> Void
    let onTogglePlayPause: () -> Void
    let showsNextTrack: Bool
    let onNextTrack: (() -> Void)?
    let onSeek: (TimeInterval) -> Void
    let onFullscreen: () -> Void
    let onCacheVideo: () -> Void
    let onReloadVideo: () -> Void
    let onStartPictureInPicture: () -> Void
    let onShowVideoStreamInfo: () -> Void
    let onSelectQuality: (Int) -> Void
    let onSelectPlaybackRate: (Double) -> Void
    let onSeekPreviewChanged: (TimeInterval?) -> Void

    var body: some View {
        ZStack {
            if isVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    bottomBar
                }
                .transition(.opacity)
                .animation(.easeOut(duration: 0.18), value: isVisible)
            }
        }
        .allowsHitTesting(isVisible)
    }

    private var topBar: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 12) {
                // 左上角返回
                Button(action: {
                    onUserInteracted()
                    onBack()
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                }
                .background(Circle().fill(Color(.black.opacity(0.2))))
                .glassEffect(
                    .clear.interactive(),
                    in: .circle
                )

                // 视频标题
                if isFullscreen {
                    Text(videoTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: isPortraitFullscreen ? nil : 350, height: 32, alignment: .leading)
                }

                Spacer()

                if !isFullscreen {
                    // 空降助手-标记片段 按钮
                    if showsSponsorButton {
                        Button(action: {
                            onUserInteracted()
                            onShowSponsorSubmit()
                        }) {
                            Image("SponsorBlockerStart")
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 16, height: 16)
                                .foregroundColor(.white)
                                .frame(width: 32, height: 32)
                        }
                        .background(Circle().fill(Color(.black.opacity(0.2))))
                        .glassEffect(
                            .clear.interactive(),
                            in: .circle
                        )
                    }
                }
                // 空降助手-列表 按钮
                if showsSponsorButton && showsSponsorInfoButton {
                    Button(action: {
                        onUserInteracted()
                        onShowSponsorSegments()
                    }) {
                        Image("SponsorBlockerInfo")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                            .foregroundColor(.white)
                            .frame(width: 32, height: 32)
                    }
                    .background(Circle().fill(Color(.black.opacity(0.2))))
                    .glassEffect(
                        .clear.interactive(),
                        in: .circle
                    )
                }

                if !isFullscreen {
                    Button(action: {
                        onUserInteracted()
                        onShowListenVideo()
                    }) {
                        Image(systemName: "headphones")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 32, height: 32)
                    }
                    .background(Circle().fill(Color(.black.opacity(0.2))))
                    .glassEffect(
                        .clear.interactive(),
                        in: .circle
                    )

                    // 右上角弹幕设置按钮
                    Button(action: {
                        onUserInteracted()
                        onShowDanmakuSettings()
                    }) {
                        Image("DanmakuSetting")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                            .foregroundColor(.white)
                            .frame(width: 32, height: 32)
                    }
                    .background(Circle().fill(Color(.black.opacity(0.2))))
                    .glassEffect(
                        .clear.interactive(),
                        in: .circle
                    )
                }

                if isPortraitFullscreen {
                    fullscreenDanmakuButtons
                }

                MoreActionsMenuView(
                    onUserInteracted: onUserInteracted,
                    onCacheVideo: onCacheVideo,
                    onReloadVideo: onReloadVideo,
                    onStartPictureInPicture: onStartPictureInPicture,
                    onShowVideoStreamInfo: onShowVideoStreamInfo,
                    onShowAudioAnalysis: onShowAudioAnalysis
                )
                .equatable()
            }
            .padding(12)
            if isFullscreen && !isPortraitFullscreen {
                LandscapeSystemStatusView()
                    .frame(maxWidth: .infinity)
                    .padding(2)
            }
        }
    }

    private var bottomBar: some View {
        Group {
            if isFullscreen {
                fullscreenBottomBar
            } else {
                regularBottomBar
            }
        }
    }

    private var regularBottomBar: some View {
        HStack(spacing: 10) {
            Button(action: {
                onUserInteracted()
                onTogglePlayPause()
            }) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
            }
            .background(Circle().fill(Color(.black.opacity(0.2))))
            .glassEffect(
                .clear.interactive(),
                in: .circle
            )

            VideoProgressBar(
                currentTime: currentTime,
                duration: duration,
                bufferedUntil: bufferedUntil,
                segments: segments,
                style: progressBarStyle,
                onSeek: { t in onSeek(t) },
                onUserInteracted: onUserInteracted,
                onSeekPreviewChanged: onSeekPreviewChanged
            )

            Text("\(formatMMSS(currentTime))/\(formatMMSS(duration))")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color(.black.opacity(0.2))))
                .glassEffect(
                    .clear,
                    in: .capsule
                )

            Button(action: {
                onUserInteracted()
                onFullscreen()
            }) {
                Image(systemName: isPortraitVideo ? "arrow.up.and.down" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
            }
            .background(Circle().fill(Color(.black.opacity(0.2))))
            .glassEffect(
                .clear.interactive(),
                in: .circle
            )
            .accessibilityLabel("全屏")
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var fullscreenBottomBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(formatMMSS(currentTime))/\(formatMMSS(duration))")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(.black.opacity(0.2))))
                    .glassEffect(
                        .clear,
                        in: .capsule
                    )
                Spacer()
            }
            .padding(.horizontal, 12)

            VideoProgressBar(
                currentTime: currentTime,
                duration: duration,
                bufferedUntil: bufferedUntil,
                segments: segments,
                style: progressBarStyle,
                onSeek: { t in onSeek(t) },
                onUserInteracted: onUserInteracted,
                onSeekPreviewChanged: onSeekPreviewChanged
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)

            HStack {
                HStack(spacing: 10) {
                    // 播放/暂停按钮
                    actionCircleButton(systemName: isPlaying ? "pause.fill" : "play.fill") {
                        onUserInteracted()
                        onTogglePlayPause()
                    }
                    if !isPortraitFullscreen {
                        if showsNextTrack {
                            actionCircleButton(systemName: "forward.end") {
                                onUserInteracted()
                                onNextTrack?()
                            }
                            .disabled(onNextTrack == nil)
                            .opacity(onNextTrack == nil ? 0.45 : 1)
                            .accessibilityLabel("下一个")
                        }
                        fullscreenDanmakuButtons
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    if supportsDolby {
                        DolbyToggleButton(
                            isEnabled: isDolbyEnabled,
                            onUserInteracted: onUserInteracted,
                            onToggle: onToggleDolby
                        )
                    }
                    if !subtitleOptions.isEmpty {
                        SubtitleMenuView(
                            options: subtitleOptions,
                            selectedID: $selectedSubtitleID,
                            onUserInteracted: onUserInteracted
                        )
                    }

                    // 倍速目录
                    PlaybackRateMenuView(
                        selectedRate: selectedPlaybackRate,
                        onUserInteracted: onUserInteracted,
                        onSelect: onSelectPlaybackRate
                    )
                    .equatable()

                    // 画质目录
                    QualityMenuView(
                        options: qualityOptions,
                        selectedCode: selectedQualityCode,
                        onUserInteracted: onUserInteracted,
                        onSelect: onSelectQuality
                    )
                    .equatable()
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var fullscreenDanmakuButtons: some View {
        actionCircleButton(imageName: "DanmakuSetting") {
            onUserInteracted()
            onShowDanmakuSettings()
        }
        .accessibilityLabel("弹幕设置")

        actionCircleButton(imageName: danmakuEnabled ? "DanmakuOn" : "DanmakuOff") {
            onUserInteracted()
            danmakuEnabled.toggle()
        }
        .accessibilityLabel("显示弹幕")
        .accessibilityAddTraits(danmakuEnabled ? .isSelected : [])
    }

    private func actionCircleButton(
        systemName: String? = nil,
        imageName: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                } else if let imageName {
                    Image(imageName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundColor(.white)
                }
            }
            .frame(width: 32, height: 32)
        }
        .background(Circle().fill(Color(.black.opacity(0.2))))
        .glassEffect(
            .clear.interactive(),
            in: .circle
        )
    }

    // MARK: - 格式化时间（分钟:秒）

    private func formatMMSS(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let s = Int(seconds.rounded(.down))
        let m = s / 60
        let r = s % 60
        return String(format: "%02d:%02d", m, r)
    }
}

private struct SubtitleMenuView: View {
    let options: [PlayerSubtitleItem]
    @Binding var selectedID: String?
    let onUserInteracted: () -> Void

    var body: some View {
        Picker(selection: $selectedID) {
            Text("关闭")
                .tag(Optional<String>.none)
            ForEach(options) { option in
                Text(option.displayName)
                    .tag(Optional(option.id))
            }
        } label: {
            Text(currentTitle)
                .foregroundStyle(.white)
                .font(.system(size: 12, weight: .semibold))
                .padding(8)
        }
        .pickerStyle(.menu)
        .tint(.white)
        .onChange(of: selectedID) { _, _ in
            onUserInteracted()
        }
    }

    private var currentTitle: String {
        guard let selectedID,
              let selection = options.first(where: { $0.id == selectedID })
        else { return "字幕" }
        return selection.displayName
    }
}

// MARK: - 杜比全景声开关

private struct DolbyToggleButton: View {
    let isEnabled: Bool
    let onUserInteracted: () -> Void
    let onToggle: () -> Void

    var body: some View {
        Button {
            onUserInteracted()
            onToggle()
        } label: {
            Image("Dolby")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 58, height: 20)
                .foregroundStyle(isEnabled ? Color("BiliPink") : .white)
                .frame(width: 58, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("杜比全景声")
        .accessibilityValue(isEnabled ? "已开启" : "已关闭")
    }
}

// MARK: - 视频进度条 (Segment-Friendly)

private func progressColorForCategory(_ category: String) -> Color? {
    switch category {
    case "sponsor":
        return .green
    case "selfpromo":
        return .yellow
    case "interaction":
        return .purple
    case "poi_highlight":
        return .pink
    case "intro":
        return .cyan
    case "outro":
        return .indigo
    case "preview":
        return .blue
    case "padding":
        return .black
    case "filler":
        return .purple
    case "music_offtopic":
        return .orange
    default:
        return nil
    }
}

func fullSegmentBannerInfo(for category: String) -> (text: String, color: Color)? {
    switch category {
    case "exclusive_access":
        return ("独家访问/抢先体验", .mint)
    case "sponsor":
        return ("赞助/恰饭", .green)
    case "selfpromo":
        return ("无偿/自我推广", .yellow)
    case "interaction":
        return ("互动提醒", .purple)
    case "poi_highlight":
        return ("精彩时刻", .pink)
    case "intro":
        return ("开场动画", .cyan)
    case "outro":
        return ("结束画面", .indigo)
    case "preview":
        return ("回顾/概要", .blue)
    case "padding":
        return ("填充内容", .black)
    case "filler":
        return ("闲聊/玩笑", .purple)
    case "music_offtopic":
        return ("非音乐部分", .orange)
    default:
        return nil
    }
}

func formatSegmentTime(_ seconds: TimeInterval) -> String {
    let safeSeconds = max(0, Int(seconds.rounded(.down)))
    let hours = safeSeconds / 3600
    let minutes = (safeSeconds % 3600) / 60
    let remainingSeconds = safeSeconds % 60

    if hours > 0 {
        return String(format: "%02d:%02d:%02d", hours, minutes, remainingSeconds)
    }

    return String(format: "%02d:%02d", minutes, remainingSeconds)
}

struct ProgressSegment: Identifiable, Equatable {
    let id = UUID()
    /// 0...1
    let start: Double
    /// 0...1, must be >= start
    let end: Double
    let color: Color
    let opacity: Double

    init(start: Double, end: Double, color: Color, opacity: Double = 0.45) {
        self.start = start
        self.end = end
        self.color = color
        self.opacity = opacity
    }
}

private struct VideoProgressBar: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let bufferedUntil: TimeInterval
    let segments: [ProgressSegment]
    let style: VideoProgressBarStyle
    let onSeek: (TimeInterval) -> Void
    let onUserInteracted: () -> Void
    let onSeekPreviewChanged: (TimeInterval?) -> Void

    @State private var isDragging = false
    @State private var dragProgress: Double? = nil
    @State private var dragStartProgress: Double?

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            VideoProgressTrack(
                width: w,
                height: style == .system ? (isDragging ? 12 : 7) : 4,
                playedProgress: dragProgress ?? normalizedProgress(currentTime, duration: duration),
                bufferedProgress: normalizedProgress(bufferedUntil, duration: duration),
                segments: segments,
                playedColor: Color.white.opacity(isDragging ? 0.95 : 0.68),
                showsKnob: style == .classic,
                bufferedOpacity: style == .system ? (isDragging ? 0.5 : 0.34) : 0.5,
                style: style,
                knobOpacity: isDragging ? 1 : 0.9
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onUserInteracted()
                        if !isDragging {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                                isDragging = true
                            }
                        }
                        let baseProgress = dragStartProgress
                            ?? dragProgress
                            ?? normalizedProgress(currentTime, duration: duration)
                        if dragStartProgress == nil { dragStartProgress = baseProgress }
                        let p = min(max(baseProgress + value.translation.width / w, 0), 1)
                        dragProgress = p
                        if duration > 0 {
                            onSeekPreviewChanged(duration * p)
                        } else {
                            onSeekPreviewChanged(nil)
                        }
                    }
                    .onEnded { value in
                        onUserInteracted()
                        let baseProgress = dragStartProgress
                            ?? dragProgress
                            ?? normalizedProgress(currentTime, duration: duration)
                        let p = min(max(baseProgress + value.translation.width / w, 0), 1)
                        dragProgress = nil
                        dragStartProgress = nil
                        onSeekPreviewChanged(nil)
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            isDragging = false
                        }
                        guard duration > 0 else { return }
                        onSeek(duration * p)
                    }
            )
        }
        .frame(height: 22)
        .padding(.vertical, style == .system ? 4 : 6)
        .frame(maxWidth: .infinity)
    }
}

struct ReadOnlyVideoProgressBar: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let bufferedUntil: TimeInterval
    let segments: [ProgressSegment]

    var body: some View {
        GeometryReader { geo in
            VideoProgressTrack(
                width: max(1, geo.size.width),
                height: 2,
                playedProgress: normalizedProgress(currentTime, duration: duration),
                bufferedProgress: normalizedProgress(bufferedUntil, duration: duration),
                segments: segments,
                playedColor: Color("BiliPink"),
                showsKnob: false
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 2)
    }
}

struct VideoShotPreviewCard: View {
    let frame: VideoShotFrame?
    let fallbackAspectRatio: Double

    private var cardAspectRatio: CGFloat {
        if let frame, frame.tileHeight > 0 {
            return CGFloat(frame.tileWidth) / CGFloat(frame.tileHeight)
        }
        let safeRatio = fallbackAspectRatio > 0 ? fallbackAspectRatio : (16.0 / 9.0)
        return CGFloat(safeRatio)
    }

    var body: some View {
        Group {
            if let frame {
                VideoShotSpriteTileView(frame: frame)
            } else {
                ZStack {
                    Rectangle()
                        .fill(Color.white.opacity(0.1))
                    ProgressView()
                        .tint(.white)
                }
            }
        }
        .frame(width: 160, height: 160 / cardAspectRatio)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.96), lineWidth: 2)
        }
        .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 8)
        .allowsHitTesting(false)
    }
}

private struct VideoShotSpriteTileView: View {
    let frame: VideoShotFrame

#if canImport(UIKit)
    @State private var image: UIImage?
#endif
    @State private var isLoading = false

    var body: some View {
        GeometryReader { geo in
            let tileWidth = max(1, CGFloat(frame.tileWidth))
            let tileHeight = max(1, CGFloat(frame.tileHeight))
            let totalWidth = tileWidth * CGFloat(max(1, frame.columns))
            let totalHeight = tileHeight * CGFloat(max(1, frame.rows))
            let scaleX = geo.size.width / tileWidth
            let scaleY = geo.size.height / tileHeight

            ZStack {
#if canImport(UIKit)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: totalWidth * scaleX, height: totalHeight * scaleY)
                        .offset(
                            x: -CGFloat(frame.column) * tileWidth * scaleX,
                            y: -CGFloat(frame.row) * tileHeight * scaleY
                        )
                } else if isLoading {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .overlay {
                            ProgressView()
                                .tint(.white)
                        }
                } else {
                    Rectangle()
                        .fill(Color.white.opacity(0.1))
                        .overlay {
                            Image(systemName: "photo")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                        }
                }
#else
                Rectangle()
                    .fill(Color.white.opacity(0.1))
#endif
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
#if canImport(UIKit)
        .task(id: frame.sheetURL.absoluteString) {
            await loadSpriteSheetIfNeeded()
        }
#endif
    }

#if canImport(UIKit)
    @MainActor
    private func loadSpriteSheetIfNeeded() async {
        // The view is reused when seeking into another sprite sheet.
        // Always load the current URL, even if the previous sheet is still loading.
        image = nil
        isLoading = true
        let loadedImage = await VideoShotSpriteLoader.shared.loadImage(from: frame.sheetURL)
        // A URL change cancels the old task; it must not overwrite the new sheet.
        guard !Task.isCancelled else { return }
        image = loadedImage
        isLoading = false
    }
#endif
}

#if canImport(UIKit)
private actor VideoShotSpriteLoader {
    static let shared = VideoShotSpriteLoader()

    private let cache = NSCache<NSURL, UIImage>()

    func loadImage(from url: URL) async -> UIImage? {
        let normalizedURL = Self.httpsURL(for: url)
        let nsURL = normalizedURL as NSURL
        if let cached = cache.object(forKey: nsURL) {
            return cached
        }

        var request = URLRequest(
            url: normalizedURL,
            cachePolicy: .returnCacheDataElseLoad,
            timeoutInterval: 30
        )
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )

        let cookie = LoginSession.shared.cookieString
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              (200 ... 299).contains(httpResponse.statusCode),
              let image = UIImage(data: data)
        else {
            return nil
        }

        cache.setObject(image, forKey: nsURL)
        return image
    }

    private static func httpsURL(for url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.caseInsensitiveCompare("http") == .orderedSame
        else {
            return url
        }
        components.scheme = "https"
        return components.url ?? url
    }
}
#endif

struct VideoProgressTrack: View {
    let width: CGFloat
    let height: CGFloat
    let playedProgress: Double
    let bufferedProgress: Double
    let segments: [ProgressSegment]
    let playedColor: Color
    let showsKnob: Bool
    var bufferedOpacity: Double = 0.5
    var style: VideoProgressBarStyle = .classic
    var knobOpacity: Double = 1
    var minimumSegmentWidth: CGFloat? = nil

    var body: some View {
        let clampedPlayedProgress = min(max(playedProgress, 0), 1)
        let clampedBufferedProgress = min(max(bufferedProgress, 0), 1)
        let knobSize: CGFloat = style == .system ? (height >= 7 ? 14 : 12) : 10
        let trackOpacity = style == .system ? 0.28 : 0.2

        ZStack(alignment: .leading) {
            Capsule(style: .continuous)
                .fill(Color.white.opacity(trackOpacity))
                .frame(height: height)

            Rectangle()
                .fill(Color.white.opacity(bufferedOpacity))
                .frame(width: width * clampedBufferedProgress, height: height)
            
            ForEach(segments) { seg in
                if seg.end > clampedPlayedProgress{
                    let s = min(max(seg.start, 0), 1)
                    let e = min(max(seg.end, 0), 1)
                    let segWidth = max(width * (e - s), minimumSegmentWidth ?? height)
                    if e >= s {
                        Rectangle()
                            .fill(seg.color.opacity(seg.opacity))
                            .frame(width: segWidth, height: height)
                            .offset(x: width * s)
                    }
                }
            }

            Rectangle()
                .fill(playedColor)
                .frame(width: width * clampedPlayedProgress, height: height)

            ForEach(segments) { seg in
                if seg.end <= clampedPlayedProgress{
                    let s = min(max(seg.start, 0), 1)
                    let e = min(max(seg.end, 0), 1)
                    let segWidth = max(width * (e - s), minimumSegmentWidth ?? height)
                    if e >= s {
                        Rectangle()
                            .fill(seg.color.opacity(seg.opacity))
                            .frame(width: segWidth, height: height)
                            .offset(x: width * s)
                    }
                }
            }

            if showsKnob {
                if style == .system && knobOpacity > 0.95 {
                    Circle()
                        .fill(Color.white.opacity(0.16))
                        .frame(width: knobSize + 12, height: knobSize + 12)
                        .offset(x: width * clampedPlayedProgress - (knobSize + 12) / 2)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: .black.opacity(0.35), radius: 6, x: 0, y: 2)
                    .offset(x: width * clampedPlayedProgress - knobSize / 2)
                    .opacity(knobOpacity)
            }
        }
        .clipShape(Capsule(style: .continuous))
    }
}

func normalizedProgress(_ value: TimeInterval, duration: TimeInterval) -> Double {
    guard duration > 0 else { return 0 }
    return min(max(value / duration, 0), 1)
}

// MARK: - DASH 流详情抽屉

struct DashStreamInfoSheet: View {
    let stream: DashStream
    let player: PlaybackSession?
    let playerSnapshot: PlayerUIPlaybackSnapshot
    let selectedQualityCode: Int?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("视频参数").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
                            InfoRow(
                                "画质",
                                qualityDescription(
                                    selectedQualityCode ?? stream.qualityCode
                                )
                            )
                            InfoRow("分辨率", "\(stream.width)×\(stream.height)")
                            InfoRow("宽高比", String(format: "%.2f:1", stream.aspectRatio))
                            InfoRow("帧率", stream.formattedFrameRate)
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Text("编码信息").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
                            InfoRow("视频编码", stream.videoCodec)
                            InfoRow("音频编码", stream.audioCodec)
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Text("码率").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
                            InfoRow("视频码率", formatBitrate(stream.videoBitrate))
                            InfoRow("音频码率", formatBitrate(stream.audioBitrate))
                        }

                        Divider()

                        if let startup = player?.startupDiagnostics {
                            startupSection(startup)
                            Divider()
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("缓冲状态").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
                            InfoRow("缓冲速度", formatBytesPerSecond(playerSnapshot.loadingSpeedBytesPerSecond))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Text("流地址").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
                            URIRow("视频", stream.videoURL.absoluteString)
                            URIRow("音频", stream.audioURL.absoluteString)
                        }

                        if player != nil {
                            Divider()

                            VStack(alignment: .leading, spacing: 8) {
                                Text("播放器状态").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
                                InfoRow("播放状态", playerSnapshot.isPlaying ? "播放中" : "已暂停")
                                InfoRow("当前时间", formatTime(playerSnapshot.currentTime))
                                InfoRow("总时长", formatTime(playerSnapshot.duration))
                            }

                            Divider()

                            bridgeInfo(playerSnapshot.hlsBridgeDiagnostics)

                        }
                    }
                }
            }
            .padding(16)
            .navigationTitle("视频流信息")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func startupSection(_ startup: PlaybackStartupDiagnostics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("首屏加载时间线")
                .font(.subheadline).fontWeight(.semibold).foregroundStyle(.secondary)
            HStack {
                Text("首帧总耗时")
                Spacer()
                Text(startup.firstFrameTime.map(milliseconds) ?? String(localized: "等待首帧"))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(startup.events) { event in
                HStack(alignment: .top, spacing: 8) {
                    Text(String(localized: String.LocalizationValue(event.label)))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(verbatim: "\(milliseconds(event.elapsed))  (+\(milliseconds(event.duration)))")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .font(.caption)
            }
        }
    }

    private func milliseconds(_ value: TimeInterval) -> String {
        String(format: "%.0f ms", value * 1000)
    }

    // MARK: - 格式化比特率

    private func formatBitrate(_ bitrate: Int) -> String {
        let kbps = Double(bitrate) / 1000
        return String(format: "%.2f Kbps", kbps)
    }

    private func formatBytesPerSecond(_ speed: Double) -> String {
        let kilobytes = max(speed, 0) / 1024
        if kilobytes < 1024 { return String(format: "%.2f KB/s", kilobytes) }
        return String(format: "%.2f MB/s", kilobytes / 1024)
    }

    @ViewBuilder
    private func bridgeInfo(_ diagnostics: HLSBridgeDiagnostics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("HLS Bridge").font(.subheadline).fontWeight(.semibold).foregroundColor(.secondary)
            InfoRow("状态", diagnostics.isActive ? "运行中" : "未启动")
            InfoRow("本地地址", diagnostics.endpoint.isEmpty ? "—" : diagnostics.endpoint)
            InfoRow("端口", diagnostics.port.map(String.init) ?? "—")
            InfoRow("活动请求", "\(diagnostics.activeRequestCount)")
            InfoRow("已完成分片请求", "\(diagnostics.completedRequestCount)")
            InfoRow("远端已接收", ByteCountFormatter.string(fromByteCount: diagnostics.totalBytesTransferred, countStyle: .binary))
        }
    }

    private func qualityDescription(_ code: Int) -> String {
        "\(DashStreamSelector.qualityLabel(for: code)) (\(code))"
    }

    // MARK: - 格式化时间

    private func formatTime(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }


}

struct InfoRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack {
            Text(label)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.primary)
        }
    }
}

struct URIRow: View {
    let label: String
    let url: String

    init(_ label: String, _ url: String) {
        self.label = label
        self.url = url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(url)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(.primary)
                .textSelection(.enabled)
        }
    }
}

private struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

#if canImport(UIKit)
private struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

#if DEBUG
#Preview("视频详情") {
    @Previewable @Namespace var namespace
    VideoDetailPage(video: PreviewSamples.videos[0], namespace: namespace, onBack: {})
}

#Preview("弹幕设置") {
    @Previewable @State var config = DanmakuEngineConfig()
    @Previewable @State var enabled = true
    DanmakuSettingsSheet(config: $config, isDanmakuEnabled: $enabled, onClose: {})
}
#endif

#if DEBUG
#Preview("弹幕和收藏夹列表项") {
    List {
        ForEach(PreviewSamples.danmaku, id: \.id) { DanmakuListRow(element: $0, isOwn: $0.id == 1) }
        ForEach(PreviewSamples.folders) { FavoriteFolderRow(folder: $0, isSelected: $0.id == 1, onToggle: {}) }
    }
}

#Preview("播放信息") {
    DashStreamInfoSheet(stream: PreviewSamples.stream, player: nil,
                        playerSnapshot: PlayerUIPlaybackSnapshot(), selectedQualityCode: 80)
}
#endif

#if DEBUG
#Preview("加载和进度") {
    Color.black.aspectRatio(16 / 9, contentMode: .fit)
        .overlay { PlayerLoadingOverlay(isVisible: true, speedBytesPerSecond: 1_230_000) }
        .overlay(alignment: .bottom) {
            ReadOnlyVideoProgressBar(currentTime: 140, duration: 620, bufferedUntil: 280, segments: PreviewSamples.segments)
        }
}

#Preview("选择收藏夹") {
    @Previewable @State var selection: Set<Int64> = [1]
    FavoriteFolderSheet(
        folders: .constant(PreviewSamples.folders), selectedIds: $selection,
        initiallySelectedIds: .constant([1]), isLoading: .constant(false),
        onDismiss: {}, onConfirm: {}, onLoad: {}
    )
}
#endif

#if DEBUG
#Preview("全屏弹幕设置") {
    @Previewable @State var config = DanmakuEngineConfig()
    @Previewable @State var enabled = true
    DanmakuSettingsPanel(config: $config, isDanmakuEnabled: $enabled, onClose: {})
        .padding()
        .background(.black)
}
#endif
