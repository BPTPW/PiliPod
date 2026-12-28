import SwiftUI
#if canImport(UIKit)
    import MediaPlayer
    import UIKit
#endif

struct VideoPlayerPreviewDraftInfo {
    let start: TimeInterval
    let end: TimeInterval
    let actionType: VideoDetailPage.SponsorBlockDraftActionType
}

struct VideoDetailPlayerSurfaceView: View {
    enum DragInteractionMode {
        case none
        case speedBoost
        case horizontalSeek
        case brightnessAdjust
        case volumeAdjust
    }

    private static let dragThreshold: CGFloat = 18

    let stream: DashStream
    let player: PlaybackSession
    let startupCover: String?
    let playerViewID: String
    let containerSize: CGSize
    let inlineHeight: CGFloat
    let safeAreaInsets: EdgeInsets
    let nonFullscreenBackSwipeReservedWidth: CGFloat
    let maxHorizontalSeekOffset: TimeInterval
    let verticalBrightnessDragSensitivity: Double
    let progressSegments: [ProgressSegment]
    let progressBarStyle: VideoProgressBarStyle
    let danmakuElements: [Bilibili_Community_Service_Dm_V1_DanmakuElem]
    let danmakuOverlayConfig: DanmakuEngineConfig
    let qualityOptions: [VideoQualityOption]
    let selectedQualityCode: Int?
    let selectedPlaybackRate: Double
    let supportsDolby: Bool
    let isDolbyEnabled: Bool
    let onToggleDolby: () -> Void
    let subtitleOptions: [PlayerSubtitleItem]
    let videoTitle: String
    let showsSponsorButton: Bool
    let showsSponsorInfoButton: Bool
    let videoShotMetadata: VideoShotPreviewMetadata?
    let manualSkipTitle: String?
    let previewDraftInfo: VideoPlayerPreviewDraftInfo?
    let currentVideoDurationFallback: TimeInterval
    let onBack: () -> Void
    let onShowDanmakuSettingsSheet: () -> Void
    let onShowListenVideo: () -> Void
    let onShowAudioAnalysis: () -> Void
    let onShowSponsorSegments: () -> Void
    let onShowSponsorSubmit: () -> Void
    let onCacheVideo: () -> Void
    let onReloadVideo: () -> Void
    let onStartPictureInPicture: () -> Void
    let onSelectQuality: (Int) -> Void
    let onSelectPlaybackRate: (Double) -> Void
    let onManualSkip: () -> Void
    let onPlaybackStateSync: (String) -> Void
    let onPlaybackTick: (TimeInterval) -> Void
    let onPreloadDanmakuBoundary: (TimeInterval) -> Void
    let onPreviewDraftFinished: () -> Void
    let showsNextTrack: Bool
    let onNextTrack: (() -> Void)?
    let onToggleFullscreen: () -> Void

    @Binding var danmakuConfig: DanmakuEngineConfig
    @Binding var isDanmakuEnabled: Bool
    @Binding var selectedSubtitleID: String?
    let isFullscreen: Bool
    let isPortraitFullscreen: Bool

    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var isSpeedBoostActive = false
    @State private var speedBoostMultiplier: Double = 2.0
    @GestureState private var isTrackingPlayerTouch = false
    @State private var speedBoostTouch: SpatialEventCollection.Event?
    @State private var touchTriggeredSpeedBoost = false
    @State private var speedBoostTriggerTask: Task<Void, Never>?
    @State private var isHorizontalSeeking = false
    @State private var horizontalSeekBaseTime: TimeInterval = 0
    @State private var horizontalSeekPreviewTime: TimeInterval?
    @State private var progressDragPreviewTime: TimeInterval?
    @State private var isBrightnessAdjusting = false
    @State private var brightnessAdjustBaseValue: Double = 0
    @State private var brightnessPreviewValue: Double = 0
    @State private var isVolumeAdjusting = false
    @State private var volumeAdjustBaseValue: Double = 0
    @State private var volumePreviewValue: Double = 0
    @State private var systemVolumeControl = SystemVolumeController()
    @State private var dragInteractionMode: DragInteractionMode = .none
    @State private var isFullscreenDanmakuPanelVisible = false
    @State private var playerUISnapshot = PlayerUIPlaybackSnapshot()
    @State private var lastDanmakuPrefetchSegment = 0
    @State private var lastNowPlayingSyncedSecond: Int?
    var streamInfoPresented: Binding<Bool>? = nil
    var onStreamInfoDismissed: () -> Void = {}
    @State private var localStreamInfoPresented = false

    private var streamInfoPresentation: Binding<Bool> {
        streamInfoPresented ?? $localStreamInfoPresented
    }

    private var showDebugPanel: Bool { streamInfoPresentation.wrappedValue }
    @State private var debugPanelRefreshTask: Task<Void, Never>?
    @State private var subtitleLoader = SubtitleTrackLoader()
    @State private var subtitleSettings = SubtitleSettingsStore.load()
    @State private var hasAppliedDefaultSubtitle = false
    @State private var appliedDefaultSubtitleOptionsKey: String?

    private var playerHeight: CGFloat {
        isFullscreen
            ? containerSize.height + safeAreaInsets.top + safeAreaInsets.bottom
            : inlineHeight
    }

    /// GeometryReader is laid out inside the safe area. The playback canvas must
    /// use the complete display in fullscreen, while controls stay inset below.
    private var playerWidth: CGFloat {
        isFullscreen
            ? containerSize.width + safeAreaInsets.leading + safeAreaInsets.trailing
            : containerSize.width
    }

    private var videoRenderSize: CGSize {
        guard isFullscreen else {
            return CGSize(width: playerWidth, height: playerHeight)
        }
        let canvasAspectRatio = playerWidth / max(playerHeight, 1)
        guard stream.aspectRatio > canvasAspectRatio else {
            return CGSize(width: playerHeight * stream.aspectRatio, height: playerHeight)
        }
        return CGSize(width: playerWidth, height: playerWidth / stream.aspectRatio)
    }

    private var topGestureExclusionHeight: CGFloat {
        isFullscreen ? max(18, safeAreaInsets.top + 8) : 14
    }

    private var bottomGestureExclusionHeight: CGFloat {
        isFullscreen ? max(18, safeAreaInsets.bottom + 8) : 14
    }

    private var gestureHitAreaHeight: CGFloat {
        max(0, playerHeight - topGestureExclusionHeight - bottomGestureExclusionHeight)
    }

    var body: some View {
        let controlsHeight = isPortraitFullscreen ? containerSize.height : playerHeight
        ZStack(alignment: .center) {
            playerLayer
                // The portrait canvas is centered on the screen while controls
                // are centered within the safe area.
                .offset(y: isPortraitFullscreen ? (safeAreaInsets.bottom - safeAreaInsets.top) / 2 :
                    0)
            controlsOverlay
                .frame(width: containerSize.width, height: controlsHeight, alignment: .center)
                .overlay(alignment: .topTrailing) {
                    if isPortraitFullscreen {
                        fullscreenDanmakuPanelOverlay
                            .padding(.top, 64)
                    }
                }
        }
        // Controls deliberately use the page's normal layout width. The video
        // canvas is wider in fullscreen so it can render into unsafe areas.
        .frame(width: containerSize.width, height: controlsHeight, alignment: .center)
    }

    private var playerLayer: some View {
        ZStack {
            if isFullscreen && player.isAmbientModeEnabled {
                AmbientBackdropView(
                    palette: player.ambientPalette,
                    animationDuration: player.ambientGradientDuration
                )
            } else {
                Color.black
            }

            AVPlayerSurfaceView(player: player)
                .id(playerViewID)
                // Keep the renderer at the video's fitted size so the fullscreen
                // canvas can expose the ambient background around it.
                .frame(
                    width: videoRenderSize.width,
                    height: videoRenderSize.height,
                    alignment: .center
                )

            ZStack {
                if waitingForFirstFrame, let startupCover {
                    CachedAsyncImage(url: URL(string: startupCover)) { phase in
                        if case let .success(image) = phase {
                            image.resizable().scaledToFill()
                        }
                    }
                    .frame(
                        width: isPortraitFullscreen ? videoRenderSize.width : playerWidth,
                        height: isPortraitFullscreen ? videoRenderSize.height : playerHeight
                    )
                    .clipped()
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: waitingForFirstFrame)
            .allowsHitTesting(false)

            gestureOverlay
            danmakuOverlay
            subtitleOverlay
            loadingOverlay
            fullscreenGradientOverlay
            collapsedProgressOverlay
            if !isPortraitFullscreen {
                fullscreenDanmakuPanelOverlay
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
            topStatusOverlay
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            videoShotPreviewOverlay
            manualSkipOverlay
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            brightnessHudOverlay
            volumeHudOverlay
        }
        .frame(width: playerWidth, height: playerHeight, alignment: .center)
        .ignoresSafeArea(isFullscreen && !isPortraitFullscreen ? .all : [])
        .onAppear {
            playerUISnapshot = player.uiSnapshot
            subtitleSettings = SubtitleSettingsStore.load()
            player.setAmbientModeVisible(isFullscreen)
            showControlsAndAutoHideIfNeeded(forceShow: true)
        }
        .onDisappear {
            player.setAmbientModeVisible(false)
            hideControlsTask?.cancel()
            finishSpeedBoostTouch()
            dragInteractionMode = .none
            stopDebugPanelRefresh()
        }
        .sheet(isPresented: streamInfoPresentation, onDismiss: {
            stopDebugPanelRefresh()
            onStreamInfoDismissed()
        }) {
            DashStreamInfoSheet(
                stream: stream,
                player: player,
                playerSnapshot: playerUISnapshot,
                selectedQualityCode: selectedQualityCode
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .onAppear(perform: startDebugPanelRefresh)
        }
        .onChange(of: player.uiSnapshot) { oldSnapshot, snapshot in
            playerUISnapshot = snapshot
            handleSnapshotChange(oldSnapshot: oldSnapshot, snapshot: snapshot)
        }
        .onChange(of: isFullscreen) { _, fullscreen in
            player.setAmbientModeVisible(fullscreen)
            if !fullscreen {
                isFullscreenDanmakuPanelVisible = false
            }
        }
        .onReceive(NotificationCenter.default
            .publisher(for: .subtitleSettingsDidChange))
        { notification in
            if let value = notification.object as? SubtitleSettings {
                subtitleSettings = value
            }
        }
        .task(id: subtitleTaskID) {
            let optionsKey = subtitleOptions.map(\.id).joined(separator: ",")
            if appliedDefaultSubtitleOptionsKey != optionsKey {
                appliedDefaultSubtitleOptionsKey = optionsKey
                hasAppliedDefaultSubtitle = false
            }
            if !hasAppliedDefaultSubtitle {
                hasAppliedDefaultSubtitle = true
                if selectedSubtitleID == nil,
                   subtitleSettings.defaultShowSubtitles,
                   let firstNonAI = subtitleOptions.first(where: { !$0.isAIGenerated })
                {
                    selectedSubtitleID = firstNonAI.id
                    return
                }
            }
            let track = subtitleOptions.first { $0.id == selectedSubtitleID }
            await subtitleLoader.load(track: track)
        }
        .layoutPriority(1)
    }

    private var currentOverlayTime: TimeInterval {
        activeSeekPreviewTime(duration: playerUISnapshot.duration) ?? playerUISnapshot.currentTime
    }

    private var subtitleTaskID: String {
        "\(selectedSubtitleID ?? "off")|\(subtitleOptions.map(\.id).joined(separator: ","))"
    }

    private var gestureOverlay: some View {
        HStack(spacing: 0) {
            if !isFullscreen {
                // This transparent handle intentionally does not participate
                // in hit testing. UIKit receives edge swipes directly.
                Color.clear
                    .frame(width: nonFullscreenBackSwipeReservedWidth)
                    .allowsHitTesting(false)
            }

            Color.clear
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity)
                .onTapGesture {
                    guard !touchTriggeredSpeedBoost else { return }
                    showControlsAndAutoHideIfNeeded(forceShow: false)
                }
                .highPriorityGesture(
                    TapGesture(count: 2)
                        .onEnded {
                            guard !touchTriggeredSpeedBoost else { return }
                            togglePlayback()
                            showControlsAndAutoHideIfNeeded(forceShow: true)
                        }
                )
                .simultaneousGesture(playerGesture)
                .simultaneousGesture(speedBoostGesture)
                .onChange(of: isTrackingPlayerTouch) { _, tracking in
                    // A system transition can cancel the gesture without onEnded.
                    if !tracking, speedBoostTouch != nil { finishSpeedBoostTouch() }
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: gestureHitAreaHeight)
        .allowsHitTesting(gestureHitAreaHeight > 0)
    }

    private var danmakuOverlay: some View {
        DanmakuOverlayView(
            player: player,
            elements: danmakuElements,
            config: danmakuOverlayConfig,
            isFullscreen: isFullscreen
        )
    }

    private var subtitleOverlay: some View {
        SubtitleOverlayView(
            cues: subtitleLoader.cues,
            currentTime: currentOverlayTime,
            controlsVisible: controlsVisible,
            isFullscreen: isFullscreen,
            settings: subtitleSettings
        )
        .frame(width: videoRenderSize.width, height: videoRenderSize.height, alignment: .bottom)
        .allowsHitTesting(false)
    }

    private var waitingForFirstFrame: Bool {
        guard startupCover != nil, let startup = player.startupDiagnostics else { return false }
        return startup.firstFrameTime == nil && !startup.failed
    }

    private var loadingOverlay: some View {
        PlayerLoadingOverlay(
            isVisible: waitingForFirstFrame || playerUISnapshot.isBuffering,
            speedBytesPerSecond: playerUISnapshot.loadingSpeedBytesPerSecond
        )
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var fullscreenGradientOverlay: some View {
        if isFullscreen && controlsVisible {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.65), Color.black.opacity(0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 60 + safeAreaInsets.top / 2)
                .frame(maxWidth: .infinity, alignment: .top)

                Spacer(minLength: 0)

                LinearGradient(
                    colors: [Color.black.opacity(0), Color.black.opacity(0.68)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 65 + safeAreaInsets.bottom / 2)
                .frame(maxWidth: .infinity, alignment: .bottom)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var collapsedProgressOverlay: some View {
        if !isFullscreen && !controlsVisible {
            ReadOnlyVideoProgressBar(
                currentTime: currentOverlayTime,
                duration: effectiveDuration,
                bufferedUntil: playerUISnapshot.bufferedUntil,
                segments: progressSegments
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
        }
    }

    private var controlsOverlay: some View {
        PlayerControlsOverlay(
            danmakuEnabled: danmakuEnabledBinding,
            videoTitle: videoTitle,
            onShowDanmakuSettings: {
                if isFullscreen {
                    isFullscreenDanmakuPanelVisible.toggle()
                } else {
                    onShowDanmakuSettingsSheet()
                }
            },
            onShowListenVideo: onShowListenVideo,
            onShowAudioAnalysis: onShowAudioAnalysis,
            onShowSponsorSegments: onShowSponsorSegments,
            onShowSponsorSubmit: onShowSponsorSubmit,
            isFullscreen: isFullscreen,
            isPortraitFullscreen: isPortraitFullscreen,
            isPortraitVideo: stream.isPortrait,
            qualityOptions: qualityOptions,
            selectedQualityCode: selectedQualityCode,
            selectedPlaybackRate: selectedPlaybackRate,
            supportsDolby: supportsDolby,
            isDolbyEnabled: isDolbyEnabled,
            onToggleDolby: onToggleDolby,
            subtitleOptions: subtitleOptions,
            selectedSubtitleID: $selectedSubtitleID,
            isVisible: controlsVisible,
            showsSponsorButton: showsSponsorButton,
            showsSponsorInfoButton: showsSponsorInfoButton,
            currentTime: currentOverlayTime,
            duration: effectiveDuration,
            bufferedUntil: playerUISnapshot.bufferedUntil,
            isPlaying: playerUISnapshot.isPlaying,
            segments: progressSegments,
            progressBarStyle: progressBarStyle,
            onBack: onBack,
            onUserInteracted: {
                showControlsAndAutoHideIfNeeded(forceShow: true)
            },
            onTogglePlayPause: {
                togglePlayback()
            },
            showsNextTrack: showsNextTrack,
            onNextTrack: onNextTrack,
            onSeek: { time in
                seekPlayback(to: time)
                showControlsAndAutoHideIfNeeded(forceShow: true)
            },
            onFullscreen: onToggleFullscreen,
            onCacheVideo: onCacheVideo,
            onReloadVideo: onReloadVideo,
            onStartPictureInPicture: onStartPictureInPicture,
            onShowVideoStreamInfo: toggleDebugPanel,
            onSelectQuality: onSelectQuality,
            onSelectPlaybackRate: onSelectPlaybackRate,
            onSeekPreviewChanged: { previewTime in
                progressDragPreviewTime = previewTime
            }
        )
    }

    @ViewBuilder
    private var fullscreenDanmakuPanelOverlay: some View {
        if controlsVisible && isFullscreen && isFullscreenDanmakuPanelVisible {
            DanmakuSettingsPanel(
                config: $danmakuConfig,
                isDanmakuEnabled: $isDanmakuEnabled,
                onClose: {
                    isFullscreenDanmakuPanelVisible = false
                }
            )
            .padding(.trailing, 12)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var topStatusOverlay: some View {
        if let seekPreview = activeSeekPreviewTime(duration: playerUISnapshot.duration) {
            overlayCapsuleText("\(formatMMSS(seekPreview))/\(formatMMSS(effectiveDuration))")
        } else if isSpeedBoostActive {
            overlayCapsuleText(formatSpeedBoostLabel(speedBoostMultiplier))
        }
    }

    @ViewBuilder
    private var videoShotPreviewOverlay: some View {
        if let previewTime = activeSeekPreviewTime(duration: playerUISnapshot.duration) {
            VideoShotPreviewCard(
                frame: videoShotMetadata?.frame(at: previewTime),
                fallbackAspectRatio: stream.aspectRatio
            )
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    @ViewBuilder
    private var manualSkipOverlay: some View {
        if let manualSkipTitle {
            Button(action: onManualSkip) {
                Text("跳过：\(manualSkipTitle)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .tint(.primary)
            .padding(.leading, 16)
            .padding(.bottom, isFullscreen ? 120 : 50)
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var brightnessHudOverlay: some View {
        if isBrightnessAdjusting {
            valueHud(systemName: "sun.max", value: brightnessPreviewValue)
        }
    }

    @ViewBuilder
    private var volumeHudOverlay: some View {
        if isVolumeAdjusting {
            valueHud(
                systemName: "speaker.wave.3",
                value: volumePreviewValue,
                variableValue: volumePreviewValue
            )
        }
    }

    private func overlayCapsuleText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            .padding(.top, 12)
            .transition(.opacity)
    }

    private var playerGesture: some Gesture {
        DragGesture(minimumDistance: Self.dragThreshold)
            .onChanged { value in
                let startX = value.startLocation.x + playerGestureLeadingInset

                if dragInteractionMode == .horizontalSeek {
                    let width = max(1, containerSize.width)
                    let ratio = Double(value.translation.width / width)
                    let delta = ratio * maxHorizontalSeekOffset
                    let target = clampSeekTime(
                        horizontalSeekBaseTime + delta,
                        duration: effectiveDuration
                    )
                    horizontalSeekPreviewTime = target
                    return
                }

                if dragInteractionMode == .brightnessAdjust {
                    let height = max(1, playerHeight)
                    let delta = Double(-value.translation.height / height) *
                        verticalBrightnessDragSensitivity
                    let target = clampUnit(brightnessAdjustBaseValue + delta)
                    brightnessPreviewValue = target
                    setScreenBrightness(target)
                    return
                }

                if dragInteractionMode == .volumeAdjust {
                    let height = max(1, playerHeight)
                    let delta = Double(-value.translation.height / height) *
                        verticalBrightnessDragSensitivity
                    let target = clampUnit(volumeAdjustBaseValue + delta)
                    volumePreviewValue = target
                    setSystemVolume(target)
                    return
                }

                if dragInteractionMode == .speedBoost {
                    return
                }

                let dx = value.translation.width
                let dy = value.translation.height
                let shouldStartHorizontalSeek =
                    !isHorizontalSeeking &&
                    abs(dx) > Self.dragThreshold &&
                    abs(dx) > abs(dy)

                if shouldStartHorizontalSeek {
                    dragInteractionMode = .horizontalSeek
                    isHorizontalSeeking = true
                    horizontalSeekBaseTime = playerUISnapshot.currentTime
                    cancelSpeedBoostPress()
                    endSpeedBoostIfNeeded()
                }

                if isHorizontalSeeking {
                    let width = max(1, containerSize.width)
                    let ratio = Double(dx / width)
                    let delta = ratio * maxHorizontalSeekOffset
                    let target = clampSeekTime(
                        horizontalSeekBaseTime + delta,
                        duration: effectiveDuration
                    )
                    horizontalSeekPreviewTime = target
                    return
                }

                let shouldStartBrightnessAdjust =
                    !isHorizontalSeeking &&
                    !isBrightnessAdjusting &&
                    startX <= containerSize.width * 0.5 &&
                    abs(dy) > Self.dragThreshold &&
                    abs(dy) > abs(dx)

                if shouldStartBrightnessAdjust {
                    dragInteractionMode = .brightnessAdjust
                    isBrightnessAdjusting = true
                    brightnessAdjustBaseValue = currentScreenBrightness()
                    brightnessPreviewValue = brightnessAdjustBaseValue
                    cancelSpeedBoostPress()
                    endSpeedBoostIfNeeded()
                }

                if isBrightnessAdjusting {
                    let height = max(1, playerHeight)
                    let delta = Double(-dy / height) * verticalBrightnessDragSensitivity
                    let target = clampUnit(brightnessAdjustBaseValue + delta)
                    brightnessPreviewValue = target
                    setScreenBrightness(target)
                    return
                }

                let shouldStartVolumeAdjust =
                    !isHorizontalSeeking &&
                    !isBrightnessAdjusting &&
                    !isVolumeAdjusting &&
                    startX > containerSize.width * 0.5 &&
                    abs(dy) > Self.dragThreshold &&
                    abs(dy) > abs(dx)

                if shouldStartVolumeAdjust {
                    dragInteractionMode = .volumeAdjust
                    isVolumeAdjusting = true
                    volumeAdjustBaseValue = currentSystemVolume()
                    volumePreviewValue = volumeAdjustBaseValue
                    cancelSpeedBoostPress()
                    endSpeedBoostIfNeeded()
                }

                if isVolumeAdjusting {
                    let height = max(1, playerHeight)
                    let delta = Double(-dy / height) * verticalBrightnessDragSensitivity
                    let target = clampUnit(volumeAdjustBaseValue + delta)
                    volumePreviewValue = target
                    setSystemVolume(target)
                    return
                }
            }
            .onEnded { _ in
                if dragInteractionMode == .horizontalSeek, isHorizontalSeeking {
                    if let seekTarget = horizontalSeekPreviewTime {
                        seekPlayback(to: seekTarget)
                    }
                    horizontalSeekPreviewTime = nil
                    isHorizontalSeeking = false
                }
                if isBrightnessAdjusting {
                    isBrightnessAdjusting = false
                }
                if isVolumeAdjusting {
                    isVolumeAdjusting = false
                }

                cancelSpeedBoostPress()
                endSpeedBoostIfNeeded()
                dragInteractionMode = .none
            }
    }

    private var playerGestureLeadingInset: CGFloat {
        isFullscreen ? 0 : nonFullscreenBackSwipeReservedWidth
    }

    private var effectiveDuration: TimeInterval {
        if playerUISnapshot.duration > 0 {
            return playerUISnapshot.duration
        }
        return currentVideoDurationFallback
    }

    private var danmakuEnabledBinding: Binding<Bool> {
        Binding(
            get: { isDanmakuEnabled },
            set: { isDanmakuEnabled = $0 }
        )
    }

    private func handleSnapshotChange(
        oldSnapshot: PlayerUIPlaybackSnapshot,
        snapshot: PlayerUIPlaybackSnapshot
    ) {
        #if canImport(UIKit)
            if oldSnapshot.isPlaying != snapshot.isPlaying {
                lastNowPlayingSyncedSecond = Int(snapshot.currentTime.rounded(.down))
                onPlaybackStateSync("player-snapshot-state-changed")
            } else if snapshot.isPlaying {
                let currentSecond = Int(snapshot.currentTime.rounded(.down))
                if lastNowPlayingSyncedSecond != currentSecond {
                    lastNowPlayingSyncedSecond = currentSecond
                    onPlaybackStateSync("player-progress-changed")
                }
            }
            UIApplication.shared.isIdleTimerDisabled = snapshot.isPlaying
        #endif
        if !oldSnapshot.isPlaying && snapshot.isPlaying && controlsVisible {
            refreshControlsAutoHideIfNeeded()
        } else if oldSnapshot.isPlaying && !snapshot.isPlaying {
            hideControlsTask?.cancel()
        }
        handlePreviewDraft(snapshot.currentTime)
        onPlaybackTick(snapshot.currentTime)
        let segment = max(1, Int(snapshot.currentTime / 360.0) + 1)
        guard segment != lastDanmakuPrefetchSegment else { return }
        lastDanmakuPrefetchSegment = segment
        onPreloadDanmakuBoundary(snapshot.currentTime)
    }

    private func handlePreviewDraft(_ currentTime: TimeInterval) {
        guard let previewDraftInfo else { return }
        if previewDraftInfo.actionType == .skip,
           currentTime >= previewDraftInfo.start,
           currentTime < previewDraftInfo.end
        {
            player.seek(to: previewDraftInfo.end)
            onPreviewDraftFinished()
            return
        }

        if currentTime >= previewDraftInfo.end {
            onPreviewDraftFinished()
        }
    }

    private func showControlsAndAutoHideIfNeeded(forceShow: Bool) {
        guard !showDebugPanel else {
            controlsVisible = true
            hideControlsTask?.cancel()
            return
        }

        if forceShow {
            controlsVisible = true
        } else {
            controlsVisible.toggle()
        }

        refreshControlsAutoHideIfNeeded()
    }

    private func refreshControlsAutoHideIfNeeded() {
        hideControlsTask?.cancel()
        guard controlsVisible, playerUISnapshot.isPlaying else { return }

        hideControlsTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 3_000_000_000)
            } catch {
                return
            }
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.22)) {
                controlsVisible = false
            }
        }
    }

    // Observe only touches that hit the same SwiftUI surface as taps and drags.
    // Use the first event's timestamp so edge gesture arbitration cannot add
    // another full hold interval once the event reaches the player.
    private var speedBoostGesture: some Gesture {
        SpatialEventGesture()
            .updating($isTrackingPlayerTouch) { _, tracking, _ in tracking = true }
            .onChanged { events in
                if let start = speedBoostTouch {
                    guard let event = events[start.id], event.phase == .active else {
                        finishSpeedBoostTouch()
                        return
                    }
                    let dx = event.location.x - start.location.x
                    let dy = event.location.y - start.location.y
                    if !isSpeedBoostActive, max(abs(dx), abs(dy)) > Self.dragThreshold {
                        cancelSpeedBoostPress()
                    }
                    return
                }

                guard let event = events.first(where: { $0.phase == .active }) else { return }
                // A tap can resolve after lift. Only a new touch may clear the
                // previous hold's suppression, even if boost ended immediately.
                touchTriggeredSpeedBoost = false
                speedBoostTouch = event
                startSpeedBoostPress(at: event.timestamp)
            }
            .onEnded { _ in finishSpeedBoostTouch() }
    }

    private func startSpeedBoostPress(at timestamp: TimeInterval) {
        speedBoostTriggerTask?.cancel()
        speedBoostTriggerTask = Task { @MainActor in
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - timestamp)
            do {
                try await Task.sleep(for: .seconds(max(0, 0.2 - elapsed)))
            } catch {
                return
            }
            guard !Task.isCancelled, speedBoostTouch != nil else { return }
            beginSpeedBoostIfNeeded()
        }
    }

    private func cancelSpeedBoostPress() {
        speedBoostTriggerTask?.cancel()
        speedBoostTriggerTask = nil
    }

    private func finishSpeedBoostTouch() {
        speedBoostTouch = nil
        cancelSpeedBoostPress()
        endSpeedBoostIfNeeded()
        if dragInteractionMode == .speedBoost {
            dragInteractionMode = .none
        }
    }

    private func beginSpeedBoostIfNeeded() {
        guard !isSpeedBoostActive else { return }
        guard dragInteractionMode == .none else { return }
        dragInteractionMode = .speedBoost
        isSpeedBoostActive = true
        touchTriggeredSpeedBoost = true
        hideControlsTask?.cancel()
        controlsVisible = false
        player.setPlaybackRate(speedBoostMultiplier)
        #if canImport(UIKit)
            let generator = UIImpactFeedbackGenerator(style: .rigid)
            generator.prepare()
            generator.impactOccurred()
        #endif
    }

    private func endSpeedBoostIfNeeded() {
        guard isSpeedBoostActive else { return }
        isSpeedBoostActive = false
        player.setPlaybackRate(1.0)
    }

    private func togglePlayback() {
        if player.isPlaying {
            player.pause()
        } else {
            player.resume()
        }
        playerUISnapshot = player.uiSnapshot
    }

    private func seekPlayback(to time: TimeInterval) {
        player.seek(to: time)
        playerUISnapshot = player.uiSnapshot
        onPlaybackStateSync("seek")
    }

    private func toggleDebugPanel() {
        streamInfoPresentation.wrappedValue = true
    }

    private func startDebugPanelRefresh() {
        debugPanelRefreshTask?.cancel()
        player.refreshDebugSnapshot()
        playerUISnapshot = player.uiSnapshot
        debugPanelRefreshTask = Task { @MainActor in
            while !Task.isCancelled, showDebugPanel {
                do {
                    try await Task.sleep(nanoseconds: 100_000_000)
                } catch {
                    return
                }
                player.refreshDebugSnapshot()
                playerUISnapshot = player.uiSnapshot
            }
        }
    }

    private func stopDebugPanelRefresh() {
        debugPanelRefreshTask?.cancel()
        debugPanelRefreshTask = nil
    }

    private func activeSeekPreviewTime(duration: TimeInterval) -> TimeInterval? {
        if let horizontalSeekPreviewTime {
            return clampSeekTime(horizontalSeekPreviewTime, duration: duration)
        }
        if let progressDragPreviewTime {
            return clampSeekTime(progressDragPreviewTime, duration: duration)
        }
        return nil
    }

    private func clampSeekTime(_ time: TimeInterval, duration: TimeInterval) -> TimeInterval {
        let safeDuration = max(0, duration)
        return min(max(0, time), safeDuration)
    }

    private func formatSpeedBoostLabel(_ rate: Double) -> String {
        if rate.rounded() == rate {
            return "\(Int(rate))x倍速中"
        }
        return String(format: "%.1fx倍速中", rate)
    }

    private func formatMMSS(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let s = Int(seconds.rounded(.down))
        let m = s / 60
        let r = s % 60
        return String(format: "%02d:%02d", m, r)
    }

    private func clampUnit(_ value: Double) -> Double {
        min(max(0, value), 1)
    }

    #if canImport(UIKit)
        private func currentScreenBrightness() -> Double {
            Double(UIScreen.main.brightness)
        }

        private func setScreenBrightness(_ value: Double) {
            UIScreen.main.brightness = CGFloat(clampUnit(value))
        }
    #else
        private func currentScreenBrightness() -> Double { 0.5 }
        private func setScreenBrightness(_ value: Double) { _ = value }
    #endif

    private func currentSystemVolume() -> Double {
        clampUnit(systemVolumeControl.currentVolume)
    }

    private func setSystemVolume(_ value: Double) {
        systemVolumeControl.setVolume(clampUnit(value))
    }

    private func valueHud(
        systemName: String,
        value: Double,
        variableValue: Double? = nil
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: systemName, variableValue: variableValue)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
            GeometryReader { valueGeo in
                let barWidth = max(1, valueGeo.size.width)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.24))
                        .frame(height: 4)
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.95))
                        .frame(width: barWidth * clampUnit(value), height: 4)
                }
                .padding(.top, 2)
            }
            .frame(width: 100, height: 10)
        }
        .frame(height: 24, alignment: .center)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(.black.opacity(0.2)))
        .glassEffect(.clear, in: .capsule)
        .transition(.opacity)
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var fullscreen = false
        VideoDetailPlayerSurfacePreview(stream: PreviewSamples.stream, isFullscreen: $fullscreen)
    }

    #Preview("竖屏全屏") {
        @Previewable @State var fullscreen = true
        VideoDetailPlayerSurfacePreview(
            stream: VideoDetailPlayerSurfacePreview.portraitStream,
            isFullscreen: $fullscreen
        )
    }

    private struct VideoDetailPlayerSurfacePreview: View {
        static let portraitStream = DashStream(
            videoURL: PreviewSamples.stream.videoURL, audioURL: PreviewSamples.stream.audioURL,
            videoURLCandidates: [], audioURLCandidates: [], originalVideoURLs: [],
            originalAudioURLs: [], qualityCode: 80, videoCodec: "avc1", audioCodec: "mp4a",
            width: 1080, height: 1920, fps: 30, videoBitrate: 4_000_000, audioBitrate: 192_000,
            videoSegmentBase: nil, audioSegmentBase: nil
        )

        let stream: DashStream
        @Binding var isFullscreen: Bool
        @State private var config = DanmakuEngineConfig()
        @State private var enabled = true
        @State private var player = PlaybackSession()

        var body: some View {
            GeometryReader { proxy in
                VideoDetailPlayerSurfaceView(
                    stream: stream, player: player, startupCover: PreviewSamples.cover,
                    playerViewID: "preview", containerSize: proxy.size,
                    inlineHeight: min(
                        proxy.size.width / stream.aspectRatio,
                        proxy.size.width * 4 / 3
                    ),
                    safeAreaInsets: proxy.safeAreaInsets, nonFullscreenBackSwipeReservedWidth: 20,
                    maxHorizontalSeekOffset: 90, verticalBrightnessDragSensitivity: 1.25,
                    progressSegments: PreviewSamples.segments, progressBarStyle: .system,
                    danmakuElements: PreviewSamples.danmaku, danmakuOverlayConfig: config,
                    qualityOptions: [.init(id: 80, code: 80, label: "1080P")],
                    selectedQualityCode: 80,
                    selectedPlaybackRate: 1, supportsDolby: true, isDolbyEnabled: false,
                    onToggleDolby: {},
                    subtitleOptions: [], videoTitle: PreviewSamples.titles[0],
                    showsSponsorButton: true, showsSponsorInfoButton: true, videoShotMetadata: nil,
                    manualSkipTitle: nil, previewDraftInfo: nil, currentVideoDurationFallback: 620,
                    onBack: { isFullscreen = false }, onShowDanmakuSettingsSheet: {},
                    onShowListenVideo: {}, onShowAudioAnalysis: {},
                    onShowSponsorSegments: {}, onShowSponsorSubmit: {}, onCacheVideo: {},
                    onReloadVideo: {},
                    onStartPictureInPicture: {}, onSelectQuality: { _ in },
                    onSelectPlaybackRate: { _ in },
                    onManualSkip: {}, onPlaybackStateSync: { _ in }, onPlaybackTick: { _ in },
                    onPreloadDanmakuBoundary: { _ in }, onPreviewDraftFinished: {},
                    showsNextTrack: true,
                    onNextTrack: {},
                    onToggleFullscreen: { isFullscreen.toggle() }, danmakuConfig: $config,
                    isDanmakuEnabled: $enabled, selectedSubtitleID: .constant(nil),
                    isFullscreen: isFullscreen,
                    isPortraitFullscreen: isFullscreen && stream.isPortrait
                )
            }
            .statusBarHidden(isFullscreen)
        }
    }
#endif
