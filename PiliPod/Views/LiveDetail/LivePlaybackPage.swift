//
//  LivePlaybackPage.swift
//  PiliPod
//
//  Created by Codex on 2026/6/8.
//

import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct LivePlaybackPage: View {
    private enum FullscreenTrigger {
        case none
        case manual
        case rotation
    }

    private struct UserSpaceRoute: Hashable, Identifiable {
        let mid: Int
        var id: Int { mid }
    }

    let room: LiveCardModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var loginSession = LoginSession.shared
    @State private var viewModel: LivePlaybackViewModel
    @State private var player = PlaybackSession()
    @State private var playerUISnapshot = PlayerUIPlaybackSnapshot()
    @State private var shouldResumeAfterBackgroundPause = false
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var isFullscreen = false
    @State private var selectedUserSpaceRoute: UserSpaceRoute?
    @State private var fullscreenTrigger: FullscreenTrigger = .none
    @State private var mediaControlSyncTask: Task<Void, Never>?
    @State private var latencySync = LiveLatencySyncController()
    @State private var isProgressSyncEnabled = AudioVideoSettingsStore.load().liveProgressSyncEnabled
    @State private var showStreamInfo = false
    @State private var liveStreamDiagnostics: LiveStreamDiagnostics?
    @State private var streamInfoRefreshTask: Task<Void, Never>?
    @State private var danmakuConfig = DanmakuConfigStore.load()
    @State private var isDanmakuEnabled = DanmakuConfigStore.load().isEnabled
    @State private var danmakuVisibleSince: TimeInterval = 0
    @State private var showDanmakuSettings = false
    @State private var selectedSuperChatID: String?
    @State private var shield = LiveShieldKeywords()
#if canImport(UIKit)
    @State private var preferredFullscreenOrientation: UIInterfaceOrientation = .landscapeRight
    @StateObject private var audioSessionManager = VideoPlaybackAudioSessionManager()
#endif

    init(room: LiveCardModel) {
        self.room = room
        _viewModel = State(initialValue: LivePlaybackViewModel(room: room))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if !isFullscreen {
                    liveBackground
                } else {
                    Color.black
                        .ignoresSafeArea()
                }

                VStack(spacing: 0) {
                    if !isFullscreen {
                        headerBar(topInset: geo.safeAreaInsets.top)
                    }

                    playerSection(geo: geo)

                    if !isFullscreen {
                        detailSection
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isFullscreen ? .center : .top)
            }
            .ignoresSafeArea(edges: isFullscreen ? .all : .top)
            .background(Color.black)
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .background(NavigationPopGestureEnabler())
        .navigationDestination(item: $selectedUserSpaceRoute) { route in
            UserSpaceView(mid: route.mid)
        }
        .onAppear {
            isProgressSyncEnabled = AudioVideoSettingsStore.load().liveProgressSyncEnabled
            ManualPictureInPictureCoordinator.shared.stopIfNeeded()
#if canImport(UIKit)
            setIdleTimerDisabled(playerUISnapshot.isPlaying)
#endif
        }
        .task {
            #if DEBUG
            if PreviewSamples.isActive {
                viewModel.streamURL = PreviewSamples.stream.videoURL
                viewModel.messages = [
                    .init(username: "风景收集员", content: "刚好赶上日出！", sentAt: nil),
                    .init(username: "晨光", content: "今天的天气真好，远处的山也看得很清楚。", sentAt: nil),
                ]
                viewModel.addPreviewDanmaku()
                return
            }
            #endif
#if canImport(UIKit)
            configureAudioSessionHandlers()
            startMediaControlSyncLoopIfNeeded()
#endif
            await viewModel.loadPlaybackIfNeeded()
#if canImport(UIKit)
            audioSessionManager.activate()
            syncSystemMediaControl()
            if viewModel.streamURL != nil {
                Task { await syncSystemMediaControlWhenPlaybackStarts() }
            }
#endif
        }
        .task(id: activeAccountID) {
            await shield.load(accountID: activeAccountID, roomID: Int(room.roomId))
        }
        .onDisappear {
            hideControlsTask?.cancel()
            mediaControlSyncTask?.cancel()
            mediaControlSyncTask = nil
            stopStreamInfoRefresh()
            resetLatencySync()
            let isRetainedForPictureInPicture = ManualPictureInPictureCoordinator.shared.isRetaining(player)
            if !isRetainedForPictureInPicture {
                player.stop()
            }
#if canImport(UIKit)
            if !isRetainedForPictureInPicture {
                audioSessionManager.deactivate()
            }
            updateDeviceOrientationForFullscreen(isFullscreen: false)
            setIdleTimerDisabled(false)
#endif
            if !isRetainedForPictureInPicture {
                viewModel.teardown()
            }
        }
#if canImport(UIKit)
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
        .onReceive(NotificationCenter.default.publisher(
            for: UIDevice.orientationDidChangeNotification
        )) { _ in
            handleDeviceOrientationChange()
        }
#endif
        .onChange(of: viewModel.streamURL) { _, newValue in
            #if DEBUG
            if PreviewSamples.isActive { return }
            #endif
            danmakuVisibleSince = ProcessInfo.processInfo.systemUptime
            resetLatencySync()
#if canImport(UIKit)
            guard newValue != nil else { return }
            Task { await syncSystemMediaControlWhenPlaybackStarts() }
#endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .manualPictureInPictureDidStart)) { _ in
            dismiss()
        }
        .onChange(of: viewModel.displayTitle) { _, _ in
#if canImport(UIKit)
            syncSystemMediaControl()
#endif
        }
        .onChange(of: viewModel.anchorName) { _, _ in
#if canImport(UIKit)
            syncSystemMediaControl()
#endif
        }
        .sheet(isPresented: $showStreamInfo, onDismiss: stopStreamInfoRefresh) {
            LiveStreamInfoSheet(
                streamURL: viewModel.streamURL,
                qualityLabel: currentQualityLabel,
                playerSnapshot: playerUISnapshot,
                playbackRate: player.playbackRate,
                streamDiagnostics: liveStreamDiagnostics,
                startup: viewModel.startupDiagnostics,
                latencySync: latencySync
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDanmakuSettings, onDismiss: reloadDanmakuSettings) {
            NavigationStack {
                AppDanmakuSettingsContainerView(liveShield: shield)
                    .id(activeAccountID)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showDanmakuSettings = false }
                        }
                    }
            }
        }
        .statusBarHidden(isFullscreen)
    }

    @ViewBuilder
    private func playerSection(geo: GeometryProxy) -> some View {
        let fullscreenWidth = geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing
        let fullscreenHeight = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
        let playerWidth = isFullscreen ? fullscreenWidth : geo.size.width
        let playerHeight = isFullscreen
            ? fullscreenHeight
            : min(
                geo.size.width / max(viewModel.aspectRatio, 0.01),
                geo.size.width * (4.0 / 3.0)
            )
        let containerHeight = isFullscreen ? geo.size.height : playerHeight

        ZStack {
            LivePlayerView(
                roomId: room.roomId,
                startup: viewModel.startupDiagnostics,
                streamURL: viewModel.streamURL,
                statusText: viewModel.playerStatusText,
                player: player,
                isFullscreen: isFullscreen,
                aspectRatio: viewModel.aspectRatio,
                safeAreaInsets: geo.safeAreaInsets,
                danmakuKeywords: shield.keywords,
                danmakuEntries: viewModel.overlayEntries.filter {
                    $0.receivedAt >= danmakuVisibleSince && !shield.blocks($0.message.content)
                },
                danmakuConfig: isDanmakuEnabled && canDisplayDanmaku && hasLoadedShield
                    ? danmakuConfig : nil
            )
            .frame(width: playerWidth, height: playerHeight, alignment: .center)
            .ignoresSafeArea(isFullscreen ? .all : [])

            PlayerLoadingOverlay(
                isVisible: (viewModel.streamURL == nil && viewModel.isLoading) || playerUISnapshot.isBuffering,
                speedBytesPerSecond: playerUISnapshot.loadingSpeedBytesPerSecond
            )
            .allowsHitTesting(false)

            if controlsVisible {
                ZStack {
                    liveControlsBackdrop(geo: geo)
                    liveControlsOverlay(geo: geo)
                }
                .transition(.opacity)
            }
        }
        .frame(width: geo.size.width, height: containerHeight, alignment: .center)
        .background(Color.black)
        .contentShape(Rectangle())
        .onTapGesture {
            showControlsAndAutoHideIfNeeded()
        }
        .highPriorityGesture(
            TapGesture(count: 2)
                .onEnded {
                    togglePlayback()
                    showControlsAndAutoHideIfNeeded(forceShow: true)
                }
        )
        .onAppear {
            playerUISnapshot = player.uiSnapshot
        }
        .onChange(of: player.uiSnapshot) { oldSnapshot, snapshot in
            playerUISnapshot = snapshot
            if !oldSnapshot.isPlaying && snapshot.isPlaying {
                danmakuVisibleSince = ProcessInfo.processInfo.systemUptime
            }
            updateLatencySync(with: snapshot)
            if !oldSnapshot.isPlaying && snapshot.isPlaying && controlsVisible {
                refreshControlsAutoHideIfNeeded()
            } else if oldSnapshot.isPlaying && !snapshot.isPlaying {
                hideControlsTask?.cancel()
                controlsVisible = true
            }
#if canImport(UIKit)
            if oldSnapshot.isPlaying != snapshot.isPlaying {
                syncSystemMediaControl()
            }
            setIdleTimerDisabled(snapshot.isPlaying)
#endif
        }
        .layoutPriority(1)
    }

    private var detailSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 16) {
                Text(viewModel.displayTitle)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)

                HStack(spacing: 8) {
                    if !viewModel.displayOnlineCount.isEmpty {
                        Label(viewModel.displayOnlineCount, systemImage: "eye.fill")
                    }

                    if let likes = viewModel.likeCount {
                        Label(VideoItem.formatCount(likes), systemImage: "hand.thumbsup.fill")
                            .accessibilityLabel(Text("点赞数 \(likes)"))
                    }

                    Text("房间号 \(room.roomId)")
                }
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.78))
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)

            LiveDanmakuListView(messages: hasLoadedShield ? viewModel.messages.filter {
                !shield.blocks($0.content)
            } : [])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if hasLoadedShield {
                        LiveSuperChatOverlay(messages: viewModel.superChats.filter {
                            !shield.blocks($0.message)
                        }, selectedID: $selectedSuperChatID)
                    }
                }
        }
        .padding(.bottom, 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var activeAccountID: String? {
        #if DEBUG
        if PreviewSamples.isActive { return nil }
        #endif
        guard loginSession.isLogin else { return nil }
        return loginSession.cookies?.DedeUserID
    }

    private var hasLoadedShield: Bool {
        shield.accountID == activeAccountID && !shield.isLoading
    }

    private var canDisplayDanmaku: Bool {
        #if DEBUG
        if PreviewSamples.isActive { return true }
        #endif
        return playerUISnapshot.isPlaying
    }

    private func reloadDanmakuSettings() {
        let settings = DanmakuConfigStore.load()
        if settings.isEnabled != danmakuConfig.isEnabled {
            danmakuVisibleSince = ProcessInfo.processInfo.systemUptime
            isDanmakuEnabled = settings.isEnabled
        }
        danmakuConfig = settings
    }

    private var liveBackground: some View {
        Group {
            if let backgroundURL = viewModel.backgroundURL {
                CachedAsyncImage(url: backgroundURL) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image("defaultLiveBg")
                            .resizable()
                            .scaledToFill()
                    }
                }
            } else {
                Image("defaultLiveBg")
                    .resizable()
                    .scaledToFill()
            }
        }
        .overlay(Color.black.opacity(0.46))
        .ignoresSafeArea()
    }

    private func headerBar(topInset: CGFloat) -> some View {
        HStack(spacing: 12) {
            Button {
                handleBackAction()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
            }
            .background(Circle().fill(Color(.black.opacity(0.2))))
            .glassEffect(.clear.interactive(), in: .circle)

            Button {
                guard let anchorMid = viewModel.anchorMid else { return }
                selectedUserSpaceRoute = UserSpaceRoute(mid: anchorMid)
            } label: {
                HStack(spacing: 12) {
                    CachedAsyncImage(url: viewModel.faceURL) { phase in
                        if case .success(let image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                        } else {
                            Circle()
                                .fill(Color.white.opacity(0.14))
                                .overlay {
                                    Image(systemName: "person.fill")
                                        .foregroundStyle(.white.opacity(0.7))
                                }
                        }
                    }
                    .frame(width: 34, height: 34)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.anchorName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)

                        if !viewModel.areaMetadataText.isEmpty {
                            Text(viewModel.areaMetadataText)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.78))
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.anchorMid == nil)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, max(topInset, 10))
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func liveControlsOverlay(geo: GeometryProxy) -> some View {
        let horizontalLeadingPadding = isFullscreen ? geo.safeAreaInsets.leading + 12 : 12
        let horizontalTrailingPadding = isFullscreen ? geo.safeAreaInsets.trailing + 12 : 12

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                HStack(spacing: 12) {
                    if isFullscreen {
                        Button {
                            showControlsAndAutoHideIfNeeded(forceShow: true)
                            handleBackAction()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                        }
                        .background(Circle().fill(Color(.black.opacity(0.2))))
                        .glassEffect(.clear.interactive(), in: .circle)
                    }

                    Spacer(minLength: 0)

                    LiveMoreActionsMenu(
                        onStartPictureInPicture: {
                            ManualPictureInPictureCoordinator.shared.start(
                                player: player,
                                route: .live(room)
                            )
                        },
                        onShowStreamInfo: showStreamInfoSheet
                    )
                }
                .padding(.top, isFullscreen ? max(geo.safeAreaInsets.top, 12) : 12)
                .padding(.leading, horizontalLeadingPadding)
                .padding(.trailing, horizontalTrailingPadding)

                if isFullscreen {
                    LandscapeSystemStatusView()
                        .frame(maxWidth: .infinity)
                        .padding(2)
                }
            }

            Spacer(minLength: 0)

            // 底部bar
            HStack(spacing: 10) {
                controlCircleButton(systemName: playerUISnapshot.isPlaying ? "pause.fill" : "play.fill") {
                    togglePlayback()
                    showControlsAndAutoHideIfNeeded(forceShow: true)
                }

                controlCircleButton(systemName: "arrow.clockwise") {
                    Task { await refreshPlayback() }
                    showControlsAndAutoHideIfNeeded(forceShow: true)
                }

                controlCircleButton(imageName: isDanmakuEnabled ? "DanmakuOn" : "DanmakuOff") {
                    danmakuVisibleSince = ProcessInfo.processInfo.systemUptime
                    isDanmakuEnabled.toggle()
                    showControlsAndAutoHideIfNeeded(forceShow: true)
                }
                .accessibilityLabel("弹幕")
                .accessibilityValue(isDanmakuEnabled ? "已开启" : "已关闭")

                if isDanmakuEnabled {
                    controlCircleButton(imageName: "DanmakuSetting") {
                        showDanmakuSettings = true
                        showControlsAndAutoHideIfNeeded(forceShow: true)
                    }
                    .accessibilityLabel("弹幕设置")
                }

                Spacer(minLength: 0)

                LiveQualityMenuView(
                    options: viewModel.qualityOptions,
                    selectedCode: viewModel.selectedQualityCode,
                    onUserInteracted: {
                        showControlsAndAutoHideIfNeeded(forceShow: true)
                    },
                    onSelect: { qn in
                        Task { await selectQuality(qn) }
                    }
                )

                if !isFullscreen {
                    controlCircleButton(systemName: "arrow.up.left.and.arrow.down.right") {
                        toggleFullscreenManually()
                        showControlsAndAutoHideIfNeeded(forceShow: true)
                    }
                }
            }
            .padding(.leading, horizontalLeadingPadding)
            .padding(.trailing, horizontalTrailingPadding)
            .padding(.bottom, isFullscreen ? max(geo.safeAreaInsets.bottom, 10) : 10)
        }
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
    }

    @ViewBuilder
    private func liveControlsBackdrop(geo: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [Color.black.opacity(0.65), Color.black.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 60 + geo.safeAreaInsets.top / 2)
            .frame(maxWidth: .infinity, alignment: .top)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [Color.black.opacity(0), Color.black.opacity(0.68)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 65 + geo.safeAreaInsets.bottom / 2)
            .frame(maxWidth: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }

    private var currentQualityLabel: String {
        viewModel.qualityOptions
            .first { $0.code == viewModel.selectedQualityCode }?
            .label ?? ""
    }

    /// Catches playback up to the live edge by briefly raising the rate; see
    /// `LiveLatencySyncController` for the policy.
    private func updateLatencySync(with snapshot: PlayerUIPlaybackSnapshot) {
        guard isProgressSyncEnabled, viewModel.streamURL != nil else { return }
        let rate = latencySync.update(
            currentTime: snapshot.currentTime,
            bufferedUntil: snapshot.bufferedUntil,
            isPlaying: snapshot.isPlaying,
            isBuffering: snapshot.isBuffering,
            now: ProcessInfo.processInfo.systemUptime
        )
        if let rate {
            player.setPlaybackRate(rate)
        }
    }

    private func resetLatencySync() {
        latencySync.reset()
        if player.playbackRate != 1.0 {
            player.setPlaybackRate(1.0)
        }
    }

    private func showStreamInfoSheet() {
        showStreamInfo = true
        streamInfoRefreshTask?.cancel()
        streamInfoRefreshTask = Task { @MainActor in
            while !Task.isCancelled, showStreamInfo {
                liveStreamDiagnostics = player.liveStreamDiagnostics()
                playerUISnapshot = player.uiSnapshot
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func stopStreamInfoRefresh() {
        streamInfoRefreshTask?.cancel()
        streamInfoRefreshTask = nil
    }

    private func selectQuality(_ qn: Int) async {
        print("selectQuality:\(qn)")
        await viewModel.selectQuality(qn)
        playerUISnapshot = player.uiSnapshot
#if canImport(UIKit)
        syncSystemMediaControl()
#endif
        refreshControlsAutoHideIfNeeded()
    }

    private func controlCircleButton(systemName: String, action: @escaping () -> Void) -> some View {
        controlCircleButton(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
        }
    }

    private func controlCircleButton(imageName: String, action: @escaping () -> Void) -> some View {
        controlCircleButton(action: action) {
            Image(imageName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
        }
    }

    private func controlCircleButton(
        action: @escaping () -> Void, @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action) {
            label()
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
        }
        .background(Circle().fill(Color(.black.opacity(0.2))))
        .glassEffect(.clear.interactive(), in: .circle)
    }
    
    private func showControlsAndAutoHideIfNeeded(forceShow: Bool = false) {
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

    private func refreshPlayback() async {
        await viewModel.refreshPlayback()
        playerUISnapshot = player.uiSnapshot
#if canImport(UIKit)
        syncSystemMediaControl()
#endif
        refreshControlsAutoHideIfNeeded()
    }

    private func togglePlayback() {
        if player.isPlaying {
            pausePlayback()
        } else {
            resumePlayback()
        }
    }

    private func handleBackAction() {
        if isFullscreen {
            withAnimation(.easeInOut(duration: 0.2)) {
                isFullscreen = false
                fullscreenTrigger = .none
                controlsVisible = true
            }
#if canImport(UIKit)
            updateDeviceOrientationForFullscreen(isFullscreen: false)
#endif
            refreshControlsAutoHideIfNeeded()
        } else {
            dismiss()
        }
    }

#if canImport(UIKit)
    private func configureAudioSessionHandlers() {
        audioSessionManager.configureHandlers(
            onPlay: {
                resumePlayback()
            },
            onPause: {
                pausePlayback()
            },
            onSeek: { _ in }
        )
    }

    private func syncSystemMediaControl() {
        audioSessionManager.updateNowPlaying(
            info: .init(
                title: viewModel.displayTitle,
                artist: viewModel.anchorName,
                artworkURL: viewModel.coverURL,
                duration: 0,
                elapsedTime: 0,
                playbackRate: 1,
                isPlaying: player.isPlaying,
                isLiveStream: true,
                supportsSeeking: false
            )
        )
    }

    private func syncSystemMediaControlWhenPlaybackStarts() async {
        for _ in 0..<20 {
            let snapshot = player.uiSnapshot
            if snapshot.isPlaying {
                playerUISnapshot = snapshot
                syncSystemMediaControl()
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func startMediaControlSyncLoopIfNeeded() {
        guard mediaControlSyncTask == nil else { return }

        mediaControlSyncTask = Task { @MainActor in
            while !Task.isCancelled {
                syncSystemMediaControl()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func pausePlayback() {
        resetLatencySync()
        player.pause()
        playerUISnapshot = player.uiSnapshot
        controlsVisible = true
        hideControlsTask?.cancel()
        syncSystemMediaControl()
    }

    private func resumePlayback() {
        player.resume()
        playerUISnapshot = player.uiSnapshot
        syncSystemMediaControl()
        refreshControlsAutoHideIfNeeded()
    }

    private func handleDidEnterBackground() {
        let playbackSettings = AudioVideoSettingsStore.load()
        guard !playbackSettings.allowsLiveBackgroundPlayback,
              !playbackSettings.allowsLivePictureInPicture
        else { return }

        shouldResumeAfterBackgroundPause = player.isPlaying
        guard shouldResumeAfterBackgroundPause else {
            syncSystemMediaControl()
            return
        }

        pausePlayback()
    }

    private func startPictureInPictureForBackgroundIfNeeded() {
        let playbackSettings = AudioVideoSettingsStore.load()
        guard playbackSettings.allowsLivePictureInPicture, player.isPlaying else {
            // Cancel any delayed PiP request left by an earlier lifecycle
            // notification before the setting was switched off.
            player.stopPictureInPicture()
            return
        }
        player.startPictureInPicture()
    }

    private func handleDidBecomeActive() {
        // Return background PiP to the existing inline/fullscreen surface and
        // cancel pending starts without changing the current playback state.
        if !ManualPictureInPictureCoordinator.shared.isRetaining(player) {
            player.stopPictureInPicture()
        }

        guard shouldResumeAfterBackgroundPause else {
            return
        }
        shouldResumeAfterBackgroundPause = false
        resumePlayback()
    }

    private func updateDeviceOrientationForFullscreen(isFullscreen: Bool) {
        updateDeviceOrientationForFullscreen(
            isFullscreen: isFullscreen,
            orientation: preferredFullscreenOrientation
        )
    }

    private func updateDeviceOrientationForFullscreen(
        isFullscreen: Bool,
        orientation: UIInterfaceOrientation
    ) {
        let targetOrientationMask: UIInterfaceOrientationMask
        if isFullscreen {
            targetOrientationMask = orientation == .landscapeLeft ? .landscapeLeft : .landscapeRight
        } else {
            targetOrientationMask = .portrait
        }
        PiliPodAppDelegate.updateOrientation(to: targetOrientationMask)
    }

    private func currentInterfaceOrientation() -> UIInterfaceOrientation? {
        PiliPodAppDelegate.activeWindowScene?.effectiveGeometry.interfaceOrientation
    }

    private func setIdleTimerDisabled(_ isDisabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = isDisabled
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

    private func restoreFullscreenOrientationBeforeActivation() {
        guard isFullscreen else { return }
        updateDeviceOrientationForFullscreen(
            isFullscreen: true,
            orientation: preferredFullscreenOrientation
        )
    }

    private func toggleFullscreenManually() {
        let willEnterFullscreen = !isFullscreen
        if willEnterFullscreen {
            updatePreferredFullscreenOrientation(from: UIDevice.current.orientation)
            updatePreferredFullscreenOrientation(from: currentInterfaceOrientation())
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            isFullscreen = willEnterFullscreen
            fullscreenTrigger = willEnterFullscreen ? .manual : .none
            controlsVisible = true
        }
        updateDeviceOrientationForFullscreen(isFullscreen: willEnterFullscreen)
        refreshControlsAutoHideIfNeeded()
    }

    private func handleDeviceOrientationChange() {
        let deviceOrientation = UIDevice.current.orientation
        if deviceOrientation.isLandscape {
            updatePreferredFullscreenOrientation(from: deviceOrientation)
            if !isFullscreen {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isFullscreen = true
                    fullscreenTrigger = .rotation
                    controlsVisible = true
                }
                updateDeviceOrientationForFullscreen(isFullscreen: true)
                refreshControlsAutoHideIfNeeded()
            }
        } else if deviceOrientation.isPortrait, isFullscreen, fullscreenTrigger == .rotation {
            withAnimation(.easeInOut(duration: 0.2)) {
                isFullscreen = false
                fullscreenTrigger = .none
                controlsVisible = true
            }
            updateDeviceOrientationForFullscreen(isFullscreen: false)
            refreshControlsAutoHideIfNeeded()
        }
    }

#else
    private func pausePlayback() {
        resetLatencySync()
        player.pause()
        playerUISnapshot = player.uiSnapshot
        controlsVisible = true
        hideControlsTask?.cancel()
    }

    private func resumePlayback() {
        player.resume()
        playerUISnapshot = player.uiSnapshot
        refreshControlsAutoHideIfNeeded()
    }
#endif
}

@Observable
@MainActor
private final class LivePlaybackViewModel {
    private static let maxDanmakuMessages = 100
    private static let danmakuFlushIntervalNanoseconds: UInt64 = 250_000_000

    let room: LiveCardModel

    private var watchedText: String?
    private(set) var likeCount: Int?
    private(set) var superChats: [LiveSuperChat] = []
    private var expiryTask: Task<Void, Never>?
    var roomInfo: LiveRoomInfo?
    var startupDiagnostics = LiveStartupDiagnostics()
    var streamURL: URL?
    var aspectRatio: CGFloat = 16.0 / 9.0
    var messages: [LiveDanmakuMessage] = []
    private(set) var overlayEntries: [LiveDanmakuOverlayEntry] = []
    var qualityOptions: [VideoQualityOption] = []
    var isLoading = false
    private var currentQn: Int
    private var hasLoaded = false
    private let danmakuService = LiveDanmakuService()
    private var pendingEntries: [LiveDanmakuOverlayEntry] = []
    private var nextOverlayID: Int64 = 0
    private var danmakuFlushTask: Task<Void, Never>?

    init(room: LiveCardModel) {
        self.room = room
        currentQn = Self.preferredInitialLiveQualityCode()
        danmakuService.onMessage = { [weak self] message in
            self?.enqueueDanmakuMessage(message)
        }
        danmakuService.onRoomEvent = { [weak self] event in
            self?.handleRoomEvent(event)
        }
    }

    private func handleRoomEvent(_ event: LiveRoomEvent) {
        switch event {
        case let .watched(text):
            watchedText = text
        case let .likes(count):
            likeCount = count
        case let .superChat(chat):
            guard !superChats.contains(where: { $0.id == chat.id }) else { return }
            superChats.append(chat)
            scheduleExpiry()
        case let .deleteSuperChats(ids):
            superChats.removeAll { ids.contains($0.id) }
            scheduleExpiry()
        }
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let next = superChats.map(\.end).min() else { return }
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(min(3600, max(0, next.timeIntervalSinceNow))))
            } catch {
                return
            }
            self?.superChats.removeAll { $0.end <= .now }
            self?.scheduleExpiry()
        }
    }

    var playerStatusText: String {
        if isLoading {
            return "正在获取直播流..."
        }
        return "room id: \(room.roomId)"
    }

    var displayTitle: String {
        let title = roomInfo?.title ?? room.title
        return title.isEmpty ? "直播间" : title
    }

    var displayOnlineCount: String {
        watchedText ?? roomInfo?.onlineCount ?? room.onlineCount
    }

    var anchorName: String {
        let name = roomInfo?.anchorName ?? room.anchorName
        return name.isEmpty ? "主播" : name
    }

    var areaName: String {
        roomInfo?.areaName ?? room.areaName
    }

    var areaMetadataText: String {
        let segments = [areaName, liveDurationText].filter { !$0.isEmpty }
        return segments.joined(separator: "   ")
    }

    private var liveDurationText: String {
        guard let liveStartTime = roomInfo?.liveStartTime else { return "" }
        let elapsedSeconds = max(Int(Date().timeIntervalSince1970) - liveStartTime, 0)
        return "开播 \(Self.formatLiveDuration(elapsedSeconds))"
    }

    var faceURL: URL? {
        URL(string: roomInfo?.faceURL ?? room.faceURL)
    }

    var backgroundURL: URL? {
        guard let value = roomInfo?.backgroundURL, !value.isEmpty else { return nil }
        return URL(string: value)
    }

    var coverURL: URL? {
        if let value = roomInfo?.coverURL, !value.isEmpty {
            return URL(string: value)
        }
        return URL(string: room.coverURL)
    }

    var anchorMid: Int? {
        let resolved = roomInfo?.uid ?? room.uid
        guard let resolved, resolved > 0 else { return nil }
        return resolved
    }

    var selectedQualityCode: Int? {
        currentQn
    }

    func loadPlaybackIfNeeded() async {
        guard !hasLoaded else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.loadRoomInfo() }
            group.addTask { await self.loadPlayback() }
            group.addTask { await self.loadDanmakuIfNeeded() }
        }
        hasLoaded = true
    }

    func refreshPlayback() async {
        await loadPlayback(force: true)
    }

    func selectQuality(_ qn: Int) async {
        guard currentQn != qn else { return }
        currentQn = qn
        await loadPlayback(force: true)
    }

    func teardown() {
        danmakuFlushTask?.cancel()
        danmakuFlushTask = nil
        pendingEntries.removeAll()
        overlayEntries.removeAll()
        expiryTask?.cancel()
        superChats.removeAll()
        danmakuService.close()
    }

    private func loadPlayback(force: Bool = false) async {
        guard !isLoading else { return }
        if force {
            streamURL = nil
        }
        isLoading = true
        let startup = LiveStartupDiagnostics()
        startupDiagnostics = startup
        startup.mark("开始获取播放链接")
        defer { isLoading = false }

        do {
            let requestedQn = force ? currentQn : Self.preferredInitialLiveQualityCode()
            let playback = try await BiliAPI.shared.fetchLivePlaybackInfo(
                roomID: room.roomId,
                qn: requestedQn,
                startup: startup
            )
            aspectRatio = playback.aspectRatio
            qualityOptions = playback.qualityOptions
            currentQn = Self.resolveInitialLiveQualityCode(
                requestedQn: requestedQn,
                availableOptions: playback.qualityOptions,
                currentQn: playback.currentQn,
                isUserSelected: force
            )

            var selectedURL = playback.streamURL
            if !force, currentQn != playback.currentQn {
                let resolvedPlayback = try await BiliAPI.shared.fetchLivePlaybackInfo(
                    roomID: room.roomId,
                    qn: currentQn,
                    startup: startup
                )
                selectedURL = resolvedPlayback.streamURL
                aspectRatio = resolvedPlayback.aspectRatio
                qualityOptions = resolvedPlayback.qualityOptions
            }
            startup.mark("播放链接就绪")
            streamURL = selectedURL
        } catch {
            let nsError = error as NSError
            startup.mark("获取播放链接失败")
            print("Live playback stream request failed: domain=\(nsError.domain), code=\(nsError.code)")
        }
    }

    private static func preferredInitialLiveQualityCode() -> Int {
        let settings = AudioVideoSettingsStore.load()
        if NetworkTypeMonitor.shared.isCellularConnection {
            return settings.cellularLiveDefaultQuality.rawValue
        }
        return settings.liveDefaultQuality.rawValue
    }

    private static func resolveInitialLiveQualityCode(
        requestedQn: Int,
        availableOptions: [VideoQualityOption],
        currentQn: Int,
        isUserSelected: Bool
    ) -> Int {
        if isUserSelected {
            return currentQn
        }

        let availableCodes = availableOptions.map(\.code).sorted()
        if let bestMatch = availableCodes.last(where: { $0 <= requestedQn }) {
            return bestMatch
        }
        if let minimumCode = availableCodes.first {
            return minimumCode
        }
        return currentQn
    }

    private static func formatLiveDuration(_ totalSeconds: Int) -> String {
        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60

        if days > 0 {
            return String(format: "%d天 %02d:%02d:%02d", days, hours, minutes, seconds)
        }
        if totalSeconds >= 3_600 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func loadRoomInfo() async {
        do {
            roomInfo = try await BiliAPI.shared.fetchLiveRoomInfo(roomID: room.roomId)
        } catch {
            print("fetchLiveRoomInfo failed: \(error.localizedDescription)")
        }
    }

    private func loadDanmakuIfNeeded() async {
        guard let roomID = Int(room.roomId) else { return }
        do {
            messages = Self.trimDanmakuMessages(
                try await BiliAPI.shared.fetchLiveDanmakuHistory(roomID: roomID)
            )
        } catch {
            print("fetchLiveDanmakuHistory failed: \(error.localizedDescription)")
        }
        guard !Task.isCancelled else { return }
        await danmakuService.connect(roomID: roomID)
    }

    private func enqueueDanmakuMessage(_ message: LiveDanmakuMessage) {
        pendingEntries.append(makeOverlayEntry(message))
        guard danmakuFlushTask == nil else { return }

        danmakuFlushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.danmakuFlushIntervalNanoseconds)
                guard !Task.isCancelled else { return }
                flushPendingDanmakuMessages()
                if pendingEntries.isEmpty {
                    danmakuFlushTask = nil
                    return
                }
            }
        }
    }

    private func flushPendingDanmakuMessages() {
        guard !pendingEntries.isEmpty else { return }
        let incoming = pendingEntries.suffix(Self.maxDanmakuMessages)
        pendingEntries.removeAll(keepingCapacity: true)

        let overflowCount = max(0, messages.count + incoming.count - Self.maxDanmakuMessages)
        if overflowCount > 0 {
            messages.removeFirst(overflowCount)
        }

        messages.append(contentsOf: incoming.map(\.message))
        overlayEntries = Array((overlayEntries + incoming).suffix(Self.maxDanmakuMessages))
    }

    private func makeOverlayEntry(_ message: LiveDanmakuMessage) -> LiveDanmakuOverlayEntry {
        nextOverlayID += 1
        return LiveDanmakuOverlayEntry(
            id: nextOverlayID, receivedAt: ProcessInfo.processInfo.systemUptime, message: message
        )
    }

    #if DEBUG
    func addPreviewDanmaku() {
        let samples: [LiveDanmakuMessage] = [
            .init(username: "晨光", content: "刚好赶上日出！", sentAt: nil, playerMode: 5, color: 0xFFCC66),
            .init(username: "观众", content: "晚上好 [热]", sentAt: nil, emoticons: [
                .init(placeholder: "[热]", url: URL(string: PreviewSamples.cover), width: 20, height: 20)
            ])
        ]
        overlayEntries = samples.map { makeOverlayEntry($0) }
    }
    #endif

    private static func trimDanmakuMessages(_ messages: [LiveDanmakuMessage]) -> [LiveDanmakuMessage] {
        guard messages.count > maxDanmakuMessages else { return messages }
        return Array(messages.suffix(maxDanmakuMessages))
    }
}

private struct LiveQualityMenuView: View, Equatable {
    let options: [VideoQualityOption]
    let selectedCode: Int?
    let onUserInteracted: () -> Void
    let onSelect: (Int) -> Void

    static func == (lhs: LiveQualityMenuView, rhs: LiveQualityMenuView) -> Bool {
        lhs.selectedCode == rhs.selectedCode && lhs.options == rhs.options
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
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
        .pickerStyle(.menu)
        .tint(.white)
        .disabled(options.isEmpty)
    }

    private var currentQualityLabel: String {
        if let selectedCode,
           let selected = options.first(where: { $0.code == selectedCode })
        {
            return selected.label
        }
        return "画质"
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

private struct LiveDanmakuListView: View {
    let messages: [LiveDanmakuMessage]

    @State private var autoScrollEnabled = true
    @State private var isAtBottom = true
    private let bottomAnchorID = "live-danmaku-bottom"

    var body: some View {
        GeometryReader { container in
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(messages) { message in
                                LiveDanmakuRow(message: message)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            GeometryReader { geo in
                                Color.clear
                                    .preference(
                                        key: LiveDanmakuBottomPreferenceKey.self,
                                        value: geo.frame(in: .named("liveDanmakuScroll")).maxY - container.size.height
                                    )
                            }
                            .frame(height: 1)
                            .id(bottomAnchorID)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                    }
                    .coordinateSpace(name: "liveDanmakuScroll")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onScrollPhaseChange { _, newPhase, _ in
                        guard newPhase == .interacting, autoScrollEnabled else { return }
                        autoScrollEnabled = false
                    }
                    .onPreferenceChange(LiveDanmakuBottomPreferenceKey.self) { bottomY in
                        let threshold: CGFloat = 24
                        let newIsAtBottom = bottomY <= threshold
                        isAtBottom = newIsAtBottom
                    }
                    .onChange(of: messages.last?.id) { _, newValue in
                        guard newValue != nil else { return }
                        guard autoScrollEnabled else { return }

                        Task { @MainActor in
                            await Task.yield()
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                            }
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                    }

                    if !autoScrollEnabled {
                        Button {
                            autoScrollEnabled = true
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 38, height: 38)
                        }
                        .tint(.primary)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .padding(.bottom, 30)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LiveDanmakuRow: View {
    let message: LiveDanmakuMessage

    var body: some View {
        LiveDanmakuWrappedContent(
            username: message.username,
            segments: message.segments
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct LiveDanmakuWrappedContent: View {
    private let fontSize: CGFloat = 15
    let username: String
    let segments: [LiveDanmakuSegment]

    var body: some View {
        LiveDanmakuFlowLayout(horizontalSpacing: 0, verticalSpacing: 2) {
            Text("\(username): ")
                .font(.system(size: fontSize))
                .foregroundStyle(.teal)

            if segments.isEmpty {
                Text("")
                    .font(.system(size: fontSize))
                    .foregroundStyle(.white)
            } else {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let text):
                        Text(text)
                            .font(.system(size: fontSize))
                            .foregroundStyle(.white)
                    case .emoticon(let emoticon):
                        LiveDanmakuEmoticonView(emoticon: emoticon, fontSize: fontSize)
                    }
                }
            }
        }
    }
}

private struct LiveDanmakuEmoticonView: View {
    let emoticon: LiveDanmakuEmoticon
    let fontSize: CGFloat

    var body: some View {
        let scale = min(1, fontSize * 1.5 / max(emoticon.height, 1))
        CachedAsyncImage(url: emoticon.url) { phase in
            if case .success(let image) = phase {
                image
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFit()
            } else {
                Text(emoticon.placeholder)
                    .font(.system(size: fontSize))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
        .frame(width: emoticon.width * scale, height: emoticon.height * scale)
        .offset(y: 2)
    }
}

private struct LiveDanmakuFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    init(horizontalSpacing: CGFloat = 0, verticalSpacing: CGFloat = 0) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let arrangement = arrange(proposal: proposal, subviews: subviews)
        return arrangement.size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let arrangement = arrange(proposal: proposal, subviews: subviews)
        for item in arrangement.items {
            let origin = CGPoint(
                x: bounds.minX + item.frame.minX,
                y: bounds.minY + item.frame.minY
            )
            subviews[item.index].place(
                at: origin,
                proposal: ProposedViewSize(item.frame.size)
            )
        }
    }

    private func arrange(
        proposal: ProposedViewSize,
        subviews: Subviews
    ) -> (size: CGSize, items: [LiveDanmakuFlowItem]) {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var items: [LiveDanmakuFlowItem] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let itemWidth = size.width
            let itemHeight = size.height
            let nextX = currentX == 0 ? itemWidth : currentX + horizontalSpacing + itemWidth

            if currentX > 0, nextX > maxWidth {
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }

            let itemOriginX = currentX == 0 ? 0 : currentX + horizontalSpacing
            let frame = CGRect(x: itemOriginX, y: currentY, width: itemWidth, height: itemHeight)
            items.append(LiveDanmakuFlowItem(index: index, frame: frame))

            currentX = frame.maxX
            lineHeight = max(lineHeight, itemHeight)
            usedWidth = max(usedWidth, frame.maxX)
        }

        let totalHeight = items.isEmpty ? 0 : currentY + lineHeight
        return (CGSize(width: usedWidth, height: totalHeight), items)
    }
}

private struct LiveMoreActionsMenu: View {
    let onStartPictureInPicture: () -> Void
    let onShowStreamInfo: () -> Void

    var body: some View {
        Menu {
            Button(action: onStartPictureInPicture) {
                Label("小窗播放", systemImage: "pip.enter")
            }

            Button(action: onShowStreamInfo) {
                Label("直播流信息", systemImage: "info.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
        }
        .background(Circle().fill(Color(.black.opacity(0.2))))
        .glassEffect(.clear.interactive(), in: .circle)
    }
}

private struct LiveDanmakuFlowItem {
    let index: Int
    let frame: CGRect
}

private struct LiveDanmakuBottomPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

#if DEBUG
#Preview {
    LivePlaybackPage(
        room: LiveCardModel(
            roomId: "226000",
            uid: 123456,
            title: "实时直播间标题示例",
            coverURL: PreviewSamples.cover,
            onlineCount: "1.2万人气",
            anchorName: "主播昵称",
            faceURL: PreviewSamples.avatar,
            areaName: "手游 · 王者荣耀",
            badgeText: "已关注",
            link: nil
        )
    )
}
#endif
