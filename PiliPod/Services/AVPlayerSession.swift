//
//  AVPlayerSession.swift
//  PiliPod
//

import AVFoundation
import AVKit
import Network
import UIKit

final class AVPlayerSession: NSObject, AVPictureInPictureControllerDelegate {
    enum PlaybackError: LocalizedError {
        case unsupportedVideoCodec(String)
        case unsupportedAudioCodec(String)
        case missingSegmentIndex
        case preparationFailed

        var errorDescription: String? {
            switch self {
            case let .unsupportedVideoCodec(codec): "AVPlayer 不支持当前视频编码（\(codec)）。"
            case let .unsupportedAudioCodec(codec): "AVPlayer 不支持当前音频编码（\(codec)）。"
            case .missingSegmentIndex: "该 DASH 流不含可用的 SegmentBase/SIDX 索引，无法使用 AVPlayer。"
            case .preparationFailed: "AVPlayer 本地 HLS 准备失败，请重试。"
            }
        }
    }

    private let player = AVPlayer()
    private let headers: [String: String]
    private var bridge: LocalDASHHLSBridge?
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    var onPlaybackEnded: (@MainActor () -> Void)?
    private var endObserver: NSObjectProtocol?
    private var prepareTask: Task<Void, Never>?
    private var generation = 0
    private weak var surface: UIView?
    private var layer: AVPlayerLayer?
    private var startupDiagnostics: PlaybackStartupDiagnostics?
    private var firstFrameObservation: NSKeyValueObservation?
    private var pictureInPictureController: AVPictureInPictureController?
    private var pictureInPicturePossibleObservation: NSKeyValueObservation?
    private var pictureInPictureRetryWorkItem: DispatchWorkItem?
    private var isPictureInPictureStartRequested = false
    private var restoresPictureInPictureOnForeground = false
    private var pictureInPictureStartAttempts = 0
    private var onPictureInPictureStarted: (() -> Void)?
    private var onPictureInPictureRestore: (() -> Void)?
    private var onPictureInPictureStopped: (() -> Void)?
    private var playbackSettings: AudioVideoSettings
    private(set) var wantsPlayback = false
    private(set) var failedPlaybackTime: TimeInterval?
    private var pendingSeekTime: TimeInterval?
    private var smartMixHandoff: SmartMixHandoff?
    private var smartMixHandoffTask: Task<Void, Never>?
    private var mixGain: Float = 1
    private var activeSeekID: UUID?
    private var lastAccessLogBytes: Int64 = 0
    private var lastAccessLogSampleUptime: TimeInterval?
    private var accessLogSpeedBytesPerSecond: Double = 0
    private var ambientVideoOutput: AVPlayerItemVideoOutput?
    private var lastAmbientSampleUptime: TimeInterval = 0
    private var isAmbientModeActive = false
    private var isListenVideoModeActive = false
    private var listenVideoAudioEnergyEnabled = false
    private var activeStream: DashStream?
    private var isSwitchingDASHItem = false
    // Bilibili K markers select the first frame through a local playlist.
    // Other HLS layouts retain the program-timeline alignment fallback.
    // Both are independent of the optional rate-based catch-up policy.
    private var isLivePlayback = false
    private var livePlaylistTask: Task<Void, Never>?
    private var livePlaylistBaseURL: URL?
    private var livePlaylistServer: LoopbackHTTPServer?
    private var livePlaylistSnapshot: HLSLivePlaylistSnapshot?
    private var livePlaylistRequestInFlight = false
    private var liveStartAligned = false
    private var isSeekingToLive = false
    private var listenVideoAudioOutput: AVPlayerItemOutput?
    private var listenVideoAudioAnalyzer: AudioEnvelopeAnalyzer?
    private var listenVideoAudioTask: Task<Void, Never>?
    private(set) var playbackRate = 1.0
    private(set) var snapshot = PlayerUIPlaybackSnapshot()
    private(set) var seekRevision = 0
    private(set) var errorMessage: String?
    var onSnapshot: ((PlayerUIPlaybackSnapshot) -> Void)?
    var onAmbientPalette: ((AmbientPalette) -> Void)?
    var onListenVideoBandLevels: ((ListenVideoBandLevels) -> Void)?
    var onListenVideoAudioDiagnostics: ((ListenVideoAudioDiagnostics) -> Void)?

    init(headers: [String: String], playbackSettings: AudioVideoSettings) {
        self.headers = headers
        self.playbackSettings = playbackSettings.clamped()
        listenVideoAudioEnergyEnabled = self.playbackSettings.listenVideoAudioEnergyEnabled
        super.init()
        player.automaticallyWaitsToMinimizeStalling = true
        player.audiovisualBackgroundPlaybackPolicy = .automatic
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )
    }

    func attach(to view: UIView) {
        surface = view
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        applyDynamicRangePreference(to: layer)
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        self.layer?.removeFromSuperlayer()
        self.layer = layer
        observeFirstFrame()
    }

    private func observeFirstFrame() {
        firstFrameObservation = nil
        guard isLivePlayback || !isListenVideoModeActive,
              let startup = startupDiagnostics, let layer, let item = player.currentItem
        else { return }
        firstFrameObservation = layer.observe(\.isReadyForDisplay, options: [
            .initial,
            .new,
        ]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in
                guard let self, self.player.currentItem === item, self.layer === layer,
                      item.status == .readyToPlay, layer.isReadyForDisplay else { return }
                startup.recordFirstFrame()
            }
        }
    }

    func layout(in bounds: CGRect) {
        guard let layer, layer.frame != bounds else { return }
        // The host already tracks the drag. Apply its geometry without a second animation.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        CATransaction.commit()
    }

    func startPictureInPicture() {
        requestPictureInPictureStart(restoresOnForeground: true)
    }

    private func requestPictureInPictureStart(restoresOnForeground: Bool) {
        restoresPictureInPictureOnForeground = restoresOnForeground
        isPictureInPictureStartRequested = true
        pictureInPictureStartAttempts = 0
        preparePictureInPictureController()
        attemptPictureInPictureStart()
    }

    func startPictureInPicture(
        onStarted: @escaping () -> Void,
        onRestore: @escaping () -> Void,
        onStopped: @escaping () -> Void
    ) {
        onPictureInPictureStarted = onStarted
        onPictureInPictureRestore = onRestore
        onPictureInPictureStopped = onStopped
        requestPictureInPictureStart(restoresOnForeground: false)
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard restoresPictureInPictureOnForeground,
              let scene = notification.object as? UIWindowScene,
              scene === surface?.window?.windowScene
        else { return }

        // The session can outlive SwiftUI's lifecycle subscriptions. Stop on
        // its own scene's activation as well as from the playback page.
        stopPictureInPicture()
    }

    func stopPictureInPicture() {
        isPictureInPictureStartRequested = false
        pictureInPictureRetryWorkItem?.cancel()
        pictureInPictureRetryWorkItem = nil
        pictureInPictureController?.stopPictureInPicture()
    }

    func applyPlaybackSettings(_ settings: AudioVideoSettings) {
        playbackSettings = settings.clamped()
        let energyEnabled = playbackSettings.listenVideoAudioEnergyEnabled
        if listenVideoAudioEnergyEnabled != energyEnabled {
            listenVideoAudioEnergyEnabled = energyEnabled
            if energyEnabled, let item = player.currentItem {
                attachListenVideoAudioOutput(to: item)
            } else {
                detachListenVideoAudioOutput()
            }
        }
        applyDynamicRangePreference(to: layer)
        if let item = player.currentItem {
            applyBufferPreference(to: item)
        }
        publish()
    }

    var playbackClockPosition: TimeInterval { player.currentTime().seconds }

    func setVolume(_ volume: Float) {
        let gain = min(max(volume, 0), 1)
        guard gain != mixGain else { return }
        mixGain = gain
        player.volume = gain
    }

    @MainActor
    func setListenVideoModeActive(_ active: Bool, resumingStartup: PlaybackStartupDiagnostics?) {
        guard !isLivePlayback, isListenVideoModeActive != active else { return }
        isListenVideoModeActive = active
        configureBackgroundPlayback(allowsPlayback: playbackSettings.allowsBackgroundPlayback)
        if active { stopPictureInPicture() }
        guard let activeStream else { return }
        let position = pendingSeekTime ?? failedPlaybackTime ?? snapshot.currentTime
        prepareDASH(
            stream: activeStream,
            initialSeekTime: position,
            shouldPlay: wantsPlayback,
            switchingMode: true,
            startup: resumingStartup
        )
    }

    func setAmbientModeActive(_ active: Bool) {
        guard isAmbientModeActive != active else { return }
        isAmbientModeActive = active
        if active, !isListenVideoModeActive, let item = player.currentItem {
            attachAmbientVideoOutput(to: item)
        } else {
            detachAmbientVideoOutput()
            lastAmbientSampleUptime = 0
        }
    }

    @MainActor
    func play(
        stream: DashStream,
        initialSeekTime: TimeInterval? = nil,
        startup: PlaybackStartupDiagnostics? = nil,
        handoff: SmartMixHandoff? = nil
    ) {
        prepareDASH(
            stream: stream,
            initialSeekTime: initialSeekTime,
            shouldPlay: true,
            switchingMode: false,
            startup: startup, handoff: handoff
        )
    }

    @MainActor
    private func prepareDASH(
        stream: DashStream,
        initialSeekTime: TimeInterval?,
        shouldPlay: Bool,
        switchingMode: Bool,
        startup: PlaybackStartupDiagnostics?, handoff: SmartMixHandoff? = nil
    ) {
        let audioOnly = isListenVideoModeActive
        startup?.mark("播放器接收链接")
        generation &+= 1
        let requestGeneration = generation
        prepareTask?.cancel()
        prepareTask = nil
        tearDownItem()
        startupDiagnostics = startup
        activeStream = stream
        isSwitchingDASHItem = switchingMode
        pendingSeekTime = switchingMode ? initialSeekTime : nil
        failedPlaybackTime = nil
        wantsPlayback = shouldPlay
        errorMessage = nil
        configureBackgroundPlayback(allowsPlayback: playbackSettings.allowsBackgroundPlayback)

        smartMixHandoff = audioOnly ? handoff : nil
        if let smartMixHandoff {
            setVolume(0)
            isSwitchingDASHItem = true
            install(AVPlayerItem(url: smartMixHandoff.url))
            return
        }

        guard audioOnly || Self.supports(videoCodec: stream.videoCodec) else {
            startup?.failed = true
            fail(PlaybackError.unsupportedVideoCodec(stream.videoCodec))
            return
        }
        guard Self.supports(audioCodec: stream.audioCodec) else {
            startup?.failed = true
            fail(PlaybackError.unsupportedAudioCodec(stream.audioCodec))
            return
        }
        let hasAudioIndex = stream.audioURL.isFileURL ||
            (stream.audioSegmentBase?.initialization != nil && stream.audioSegmentBase?
                .indexRange != nil)
        let hasVideoIndex = stream.videoURL.isFileURL ||
            (stream.videoSegmentBase?.initialization != nil && stream.videoSegmentBase?
                .indexRange != nil)
        guard hasAudioIndex, audioOnly || hasVideoIndex else {
            startup?.failed = true
            fail(PlaybackError.missingSegmentIndex)
            return
        }

        prepareTask = Task { [weak self] in
            guard let self else { return }
            var lastError: Error?
            let candidateCount = audioOnly ? stream.audioURLCandidates.count :
                max(stream.videoURLCandidates.count, stream.audioURLCandidates.count)
            for index in 0 ..< candidateCount {
                guard !Task.isCancelled, requestGeneration == self.generation else { return }
                guard let candidate = stream.fallbackStream(at: index) else { continue }
                do {
                    startup?.mark(index == 0 ? "开始准备 DASH 桥接" : "切换备用播放链接")
                    let bridge = try await LocalDASHHLSBridge.make(
                        stream: candidate,
                        headers: self.headers,
                        audioOnly: audioOnly,
                        initialSeekTime: initialSeekTime,
                        startup: startup
                    )
                    guard !Task.isCancelled,
                          requestGeneration == self.generation else { bridge.stop(); return }
                    self.bridge = bridge
                    let asset = AVURLAsset(url: bridge.playlistURL)
                    let item = AVPlayerItem(asset: asset)
                    self.install(item)
                    startup?.mark("播放项目已安装")
                    self.observeFirstFrame()
                    return
                } catch is CancellationError {
                    return
                } catch {
                    lastError = error
                }
            }
            guard requestGeneration == self.generation else { return }
            startup?.failed = true
            self.fail(lastError ?? PlaybackError.preparationFailed)
        }
        if switchingMode { publish() }
    }

    @MainActor
    func play(liveURL: URL, startup: LiveStartupDiagnostics? = nil) {
        configureBackgroundPlayback(allowsPlayback: playbackSettings.allowsLiveBackgroundPlayback)
        generation &+= 1
        prepareTask?.cancel()
        tearDownItem()
        activeStream = nil
        failedPlaybackTime = nil
        wantsPlayback = true
        errorMessage = nil
        isLivePlayback = true
        startupDiagnostics = startup
        startup?.mark("播放器接收链接")
        livePlaylistBaseURL = liveURL
        let requestGeneration = generation
        prepareTask = Task { [weak self] in
            guard let self else { return }
            var playbackURL = liveURL
            startup?.mark("开始准备首屏播放列表")
            // Prepare the start position before installing the item, so an older
            // segment cannot appear briefly before a corrective seek.
            if let source = try? await LiveHLSPlaylistSource.make(
                url: liveURL,
                headers: self.headers
            ),
                !Task.isCancelled, self.generation == requestGeneration
            {
                do {
                    startup?.mark("播放列表下载及关键帧解析完成")
                    let server = try LoopbackHTTPServer.make(headers: self.headers)
                    server.add(path: "/live.m3u8", route: .playlist { try await source.load() })
                    try await server.start()
                    guard !Task.isCancelled, self.generation == requestGeneration else {
                        server.stop()
                        return
                    }
                    self.livePlaylistServer = server
                    self.liveStartAligned = true
                    startup?.mark("本地播放列表服务就绪")
                    playbackURL = server.baseURL.appendingPathComponent("live.m3u8")
                } catch {
                    startup?.mark("播放列表服务失败，回退原流")
                    // Keep direct HLS playback available if preparation fails.
                }
            }
            guard !Task.isCancelled, self.generation == requestGeneration else { return }
            if self.livePlaylistServer == nil { startup?.mark("使用原始播放列表") }
            let asset = AVURLAsset(
                url: playbackURL,
                options: ["AVURLAssetHTTPHeaderFieldsKey": self.headers]
            )
            let item = AVPlayerItem(asset: asset)
            item.audioTimePitchAlgorithm = .spectral
            self.install(item)
            startup?.mark("播放项目已安装")
            self.observeFirstFrame()
            if self.wantsPlayback { self.player.play() }
            self.startLivePlaylistPolling()
        }
    }

    func resume() {
        wantsPlayback = true
        if player.currentItem?.status == .readyToPlay, pendingSeekTime == nil,
           !isSwitchingDASHItem
        {
            player.playImmediately(atRate: Float(playbackRate))
        }
        publish()
    }

    func pause() {
        wantsPlayback = false
        player.pause()
        if smartMixHandoffTask != nil { finishSmartMixHandoff() }
        publish()
    }

    func stop() {
        failedPlaybackTime = nil
        pendingSeekTime = nil
        activeStream = nil
        wantsPlayback = false; generation &+= 1; prepareTask?.cancel(); tearDownItem(); publish()
    }

    func setRate(_ rate: Double) {
        playbackRate = max(rate, 0.1)
        if wantsPlayback, !isSwitchingDASHItem { player.rate = Float(playbackRate) }
        publish()
    }

    func seek(to time: TimeInterval) {
        seekRevision &+= 1
        let targetTime = max(time, 0)
        if isSwitchingDASHItem || pendingSeekTime != nil || player.currentItem?
            .status != .readyToPlay
        {
            pendingSeekTime = targetTime
            if player.currentItem?.status == .readyToPlay { applyPendingSeekAndPlayback() }
            publish()
            return
        }
        performSeek(to: targetTime)
        publish()
    }

    private func install(_ item: AVPlayerItem) {
        resetAccessLogSpeedTracking()
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        attachListenVideoAudioOutput(to: item)
        player.replaceCurrentItem(with: item)
        if isAmbientModeActive, !isListenVideoModeActive {
            attachAmbientVideoOutput(to: item)
        }
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    if item.status == .failed {
                        if let handoff = self.smartMixHandoff, let stream = self.activeStream {
                            let position = handoff.position()
                            self.finishSmartMixHandoff()
                            self.prepareDASH(
                                stream: stream, initialSeekTime: position, shouldPlay: self.wantsPlayback,
                                switchingMode: true, startup: self.startupDiagnostics
                            )
                            return
                        }
                        self.startupDiagnostics?.failed = true
                        self.fail(item.error ?? PlaybackError.preparationFailed)
                    } else if item.status == .readyToPlay {
                        self.startupDiagnostics?.mark("播放器准备完成")
                        self.observeFirstFrame()
                        self.applyBufferPreference(to: item)
                        self.applyPendingSeekAndPlayback()
                    } else {
                        self.publish()
                    }
                }
            },
            item
                .observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in
                        self?.publish()
                    }
                },
            player
                .observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor in self?.publish() }
                },
        ]
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            self?.publish()
            self?.sampleAmbientPalette(at: time)
            self?.sampleListenVideoAudio(at: time.seconds)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.wantsPlayback = false
                self.publish()
                self.onPlaybackEnded?()
            }
        }
        publish()
    }

    private func performSeek(to time: TimeInterval, completion: (() -> Void)? = nil) {
        resetListenVideoAudioAnalysis()
        let seekID = UUID()
        activeSeekID = seekID
        let target = CMTime(seconds: time, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeSeekID == seekID else { return }
                self.activeSeekID = nil
                completion?()
            }
        }
        publish()
    }

    private func applyPendingSeekAndPlayback() {
        let requestGeneration = generation
        if let handoff = smartMixHandoff {
            startSmartMixHandoff(handoff, generation: requestGeneration)
            return
        }
        let startPlayback = { [weak self] in
            guard let self, self.generation == requestGeneration else { return }
            self.isSwitchingDASHItem = false
            self.pendingSeekTime = nil
            defer { self.publish() }
            guard self.wantsPlayback else { return }
            if self.isLivePlayback {
                self.player.play()
            } else {
                self.player.playImmediately(atRate: Float(self.playbackRate))
            }
        }
        if let pendingSeekTime {
            let duration = player.currentItem?.duration.seconds ?? 0
            let target = duration
                .isFinite && duration > 0 ? min(pendingSeekTime, duration) : pendingSeekTime
            performSeek(to: target, completion: startPlayback)
        } else {
            startPlayback()
        }
    }

    private func startSmartMixHandoff(_ handoff: SmartMixHandoff, generation: Int) {
        guard smartMixHandoffTask == nil else { return }
        let rate = Float(playbackRate)
        smartMixHandoffTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let position = handoff.position()
            let target = CMTime(seconds: position, preferredTimescale: 60_000)
            let sought = await self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, self.generation == generation else { return }

            if sought, self.wantsPlayback, self.player.status == .readyToPlay {
                _ = await self.player.preroll(atRate: rate)
            }
            guard !Task.isCancelled, self.generation == generation else { return }
            guard self.wantsPlayback else {
                self.finishSmartMixHandoff()
                self.publish()
                return
            }

            let clock = CMClockGetHostTimeClock()
            let leadTime = 0.10
            let hostStart = CMTimeAdd(CMClockGetTime(clock), CMTime(seconds: leadTime, preferredTimescale: 60_000))
            let positionAtStart = handoff.position() + leadTime * Double(rate)
            self.player.automaticallyWaitsToMinimizeStalling = false
            self.player.setRate(
                rate, time: CMTime(seconds: positionAtStart, preferredTimescale: 60_000),
                atHostTime: hostStart
            )

            var fadeStarted: CMTime?
            var retried = false
            let timeout = CMTimeAdd(hostStart, CMTime(seconds: 0.65, preferredTimescale: 600))
            while !Task.isCancelled, self.generation == generation {
                let now = CMClockGetTime(clock)
                if now >= hostStart, self.player.timeControlStatus == .playing,
                   self.player.currentTime().seconds >= positionAtStart {
                    if fadeStarted == nil { fadeStarted = now }
                    let elapsed = CMTimeSubtract(now, fadeStarted ?? now).seconds
                    let fraction = Float(min(elapsed / 0.14, 1))
                    self.setVolume(fraction)
                    handoff.fadeOut(1 - fraction)
                    if fraction >= 1 { break }
                } else if now >= timeout, !retried {
                    retried = true
                    // Keep the local track audible while AVPlayer retries.
                    self.player.automaticallyWaitsToMinimizeStalling = true
                    self.player.playImmediately(atRate: rate)
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled, self.generation == generation else { return }
            self.finishSmartMixHandoff()
            self.publish()
        }
    }

    private func finishSmartMixHandoff() {
        guard let handoff = smartMixHandoff else { return }
        smartMixHandoff = nil
        smartMixHandoffTask?.cancel()
        smartMixHandoffTask = nil
        player.cancelPendingPrerolls()
        player.automaticallyWaitsToMinimizeStalling = true
        isSwitchingDASHItem = false
        pendingSeekTime = nil
        setVolume(1)
        handoff.finish()
    }

    private func publish() {
        let item = player.currentItem
        let time = player.currentTime().seconds
        let duration = item?.duration.seconds ?? 0
        let buffered = item?.loadedTimeRanges
            .compactMap { range -> TimeInterval? in
                let r = range.timeRangeValue
                return CMTimeRangeGetEnd(r).seconds
            }
            .max() ?? 0
        let bridgeDiagnostics = bridge?.diagnostics ?? HLSBridgeDiagnostics()
        let loadingSpeed = bridgeDiagnostics.isActive
            ? bridgeDiagnostics.loadingSpeedBytesPerSecond
            : (item.map(updateAccessLogSpeed) ?? 0)
        snapshot = PlayerUIPlaybackSnapshot(
            currentTime: failedPlaybackTime ?? (isSwitchingDASHItem
                ? pendingSeekTime ?? snapshot.currentTime : (time.isFinite ? max(time, 0) : 0)),
            duration: isSwitchingDASHItem && !(duration > 0 && duration.isFinite)
                ? snapshot.duration : (duration.isFinite ? max(duration, 0) : 0),
            bufferedUntil: buffered.isFinite ? max(buffered, 0) : 0,
            isPlaying: wantsPlayback &&
                (isSwitchingDASHItem || player.timeControlStatus != .paused),
            isBuffering: wantsPlayback &&
                (isSwitchingDASHItem || player.timeControlStatus == .waitingToPlayAtSpecifiedRate),
            loadingSpeedBytesPerSecond: loadingSpeed,
            hlsBridgeDiagnostics: bridgeDiagnostics,
            isAudioOnlyHLS: isListenVideoModeActive && bridge != nil
        )
        onSnapshot?(snapshot)
    }

    func liveStreamDiagnostics() -> LiveStreamDiagnostics? {
        guard isLivePlayback, let item = player.currentItem else { return nil }
        var result = LiveStreamDiagnostics()
        result.presentationSize = item.presentationSize
        result.frameRate = item.tracks
            .filter { $0.assetTrack?.mediaType == .video }
            .map { Double($0.currentVideoFrameRate) }
            .max() ?? 0
        if let event = item.accessLog()?.events.last {
            result.indicatedBitrate = max(event.indicatedBitrate, 0)
            result.observedBitrate = max(event.observedBitrate, 0)
            result.averageVideoBitrate = max(event.averageVideoBitrate, 0)
            result.averageAudioBitrate = max(event.averageAudioBitrate, 0)
            result.lastSegmentURI = event.uri ?? ""
            result.droppedVideoFrames = max(event.numberOfDroppedVideoFrames, 0)
            result.stallCount = max(event.numberOfStalls, 0)
        }
        let now = player.currentTime().seconds
        if let end = item.seekableTimeRanges
            .map({ CMTimeRangeGetEnd($0.timeRangeValue).seconds })
            .max(),
            end.isFinite, now.isFinite
        {
            result.seekableAhead = end - now
        }
        if let playlist = livePlaylistSnapshot {
            result.playlistMediaSequence = playlist.mediaSequence
            result.playlistTargetDuration = playlist.targetDuration
            result.playlistSegmentCount = playlist.segmentCount
            result.playlistLastSegmentDuration = playlist.lastSegmentDuration
            if let playbackDate = item.integratedTimeline.currentDate,
               let newest = playlist.liveEdgeStartDate
            {
                result.behindNewestSegmentStart = newest.timeIntervalSince(playbackDate)
            }
        }
        return result
    }

    private func startLivePlaylistPolling() {
        livePlaylistTask?.cancel()
        livePlaylistTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollLivePlaylist()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func pollLivePlaylist() async {
        guard isLivePlayback, let url = livePlaylistBaseURL,
              !livePlaylistRequestInFlight else { return }
        livePlaylistRequestInFlight = true
        defer { livePlaylistRequestInFlight = false }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: 3
        )
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200 ... 299).contains(http.statusCode),
                  let text = String(data: data, encoding: .utf8),
                  let snapshot = HLSLivePlaylistSnapshot.parse(text: text) else { return }
            livePlaylistSnapshot = snapshot
            alignLivePlaybackIfNeeded()
        } catch {
            // AVPlayer continues to manage playback if an auxiliary playlist
            // request fails; the next poll will retry.
        }
    }

    private func alignLivePlaybackIfNeeded() {
        guard isLivePlayback, !liveStartAligned, !isSeekingToLive,
              wantsPlayback, let item = player.currentItem,
              item.status == .readyToPlay,
              let playbackDate = item.integratedTimeline.currentDate,
              let segmentStart = livePlaylistSnapshot?.liveEdgeStartDate else { return }
        let offset = segmentStart.timeIntervalSince(playbackDate)
        guard offset > 0.5 else {
            liveStartAligned = true
            return
        }
        let target = player.currentTime().seconds + offset
        guard target.isFinite else { return }
        isSeekingToLive = true
        let requestGeneration = generation
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero)
        { [weak self] completed in
            Task { @MainActor in
                guard let self, self.generation == requestGeneration else { return }
                self.isSeekingToLive = false
                if completed {
                    self.liveStartAligned = true
                    if self
                        .wantsPlayback
                    {
                        self.player.playImmediately(atRate: Float(self.playbackRate))
                    }
                }
                self.publish()
            }
        }
    }

    private func resetAccessLogSpeedTracking() {
        lastAccessLogBytes = 0
        lastAccessLogSampleUptime = nil
        accessLogSpeedBytesPerSecond = 0
    }

    /// AVPlayer does not expose a direct download-speed property. Its access
    /// log contains cumulative transferred bytes and per-request bitrate data,
    /// which we sample whenever the loading UI snapshot is published.
    private func updateAccessLogSpeed(for item: AVPlayerItem) -> Double {
        guard let events = item.accessLog()?.events, !events.isEmpty else {
            return accessLogSpeedBytesPerSecond
        }

        let now = ProcessInfo.processInfo.systemUptime
        let totalBytes = events.reduce(Int64(0)) { total, event in
            total + max(event.numberOfBytesTransferred, 0)
        }
        let isFirstSample = lastAccessLogSampleUptime == nil

        if isFirstSample {
            lastAccessLogSampleUptime = now
            lastAccessLogBytes = totalBytes
        } else {
            let elapsed = now - (lastAccessLogSampleUptime ?? now)
            let deltaBytes = totalBytes - lastAccessLogBytes
            if elapsed > 0.05, deltaBytes > 0 {
                accessLogSpeedBytesPerSecond = Double(deltaBytes) / elapsed
                lastAccessLogSampleUptime = now
                lastAccessLogBytes = totalBytes
            } else if elapsed > 1.5 {
                accessLogSpeedBytesPerSecond = 0
                lastAccessLogSampleUptime = now
                lastAccessLogBytes = totalBytes
            }
        }

        if isFirstSample, let event = events.last {
            if event.observedBitrate > 0 {
                accessLogSpeedBytesPerSecond = event.observedBitrate / 8.0
            } else if event.transferDuration > 0, event.numberOfBytesTransferred > 0 {
                accessLogSpeedBytesPerSecond = Double(event.numberOfBytesTransferred) / event
                    .transferDuration
            }
        }

        return max(accessLogSpeedBytesPerSecond, 0)
    }

    private func tearDownItem() {
        finishSmartMixHandoff()
        firstFrameObservation = nil
        startupDiagnostics = nil
        livePlaylistTask?.cancel()
        livePlaylistTask = nil
        isLivePlayback = false
        livePlaylistBaseURL = nil
        livePlaylistServer?.stop()
        livePlaylistServer = nil
        livePlaylistSnapshot = nil
        livePlaylistRequestInFlight = false
        liveStartAligned = false
        isSeekingToLive = false
        stopPictureInPicture()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations.removeAll()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        detachAmbientVideoOutput()
        detachListenVideoAudioOutput()
        isSwitchingDASHItem = false
        activeSeekID = nil
        player.replaceCurrentItem(with: nil)
        resetAccessLogSpeedTracking()
        bridge?.stop(); bridge = nil
    }

    private func attachAmbientVideoOutput(to item: AVPlayerItem) {
        guard ambientVideoOutput == nil else { return }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        ambientVideoOutput = output
        lastAmbientSampleUptime = 0
    }

    private func detachAmbientVideoOutput() {
        if let ambientVideoOutput, let currentItem = player.currentItem {
            currentItem.remove(ambientVideoOutput)
        }
        ambientVideoOutput = nil
        lastAmbientSampleUptime = 0
    }

    private func sampleAmbientPalette(at time: CMTime) {
        guard isAmbientModeActive,
              playbackSettings.ambientModeEnabled,
              player.timeControlStatus != .paused,
              ProcessInfo.processInfo.systemUptime - lastAmbientSampleUptime
              >= 1.0 / Double(playbackSettings.ambientSamplingRate.rawValue),
              let ambientVideoOutput,
              ambientVideoOutput.hasNewPixelBuffer(forItemTime: time)
        else { return }

        var displayTime = CMTime.invalid
        guard let pixelBuffer = ambientVideoOutput.copyPixelBuffer(
            forItemTime: time,
            itemTimeForDisplay: &displayTime
        ) else { return }
        lastAmbientSampleUptime = ProcessInfo.processInfo.systemUptime
        guard let palette = AmbientPaletteAnalyzer.palette(from: pixelBuffer),
              playbackSettings.ambientModeEnabled
        else { return }
        onAmbientPalette?(palette)
    }

    private func attachListenVideoAudioOutput(to item: AVPlayerItem) {
        guard #available(iOS 27.0, *),
              isListenVideoModeActive, listenVideoAudioEnergyEnabled, bridge != nil,
              listenVideoAudioOutput == nil,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1,
                  interleaved: false
              )
        else { return }

        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = format.formatDescription
        let output = AVPlayerItemSampleBufferOutput(configuration: configuration)
        item.add(output)
        listenVideoAudioOutput = output
        resetListenVideoAudioAnalysis()
    }

    private func detachListenVideoAudioOutput() {
        if let listenVideoAudioOutput {
            player.currentItem?.remove(listenVideoAudioOutput)
            self.listenVideoAudioOutput = nil
        }
        resetListenVideoAudioAnalysis()
    }

    private func resetListenVideoAudioAnalysis() {
        listenVideoAudioTask?.cancel()
        listenVideoAudioTask = nil
        listenVideoAudioAnalyzer = listenVideoAudioOutput == nil ? nil : AudioEnvelopeAnalyzer()
        onListenVideoBandLevels?(.init())
        onListenVideoAudioDiagnostics?(.init())
    }

    private func sampleListenVideoAudio(at time: TimeInterval) {
        guard #available(iOS 27.0, *),
              mixGain > 0, !isSwitchingDASHItem, activeSeekID == nil,
              player.timeControlStatus == .playing,
              time.isFinite, time >= 0, listenVideoAudioTask == nil,
              let output = listenVideoAudioOutput as? AVPlayerItemSampleBufferOutput,
              let analyzer = listenVideoAudioAnalyzer
        else { return }
        listenVideoAudioTask = Task { @MainActor [weak self] in
            let sample = await analyzer.sample(from: output, at: time)
            guard let self, !Task.isCancelled,
                  self.listenVideoAudioAnalyzer === analyzer else { return }
            self.listenVideoAudioTask = nil
            self.onListenVideoBandLevels?(sample.levels)
            self.onListenVideoAudioDiagnostics?(sample.diagnostics)
        }
    }

    private func preparePictureInPictureController() {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let layer,
              layer.player === player
        else { return }

        guard pictureInPictureController?.playerLayer !== layer else { return }
        pictureInPicturePossibleObservation = nil
        pictureInPictureController = AVPictureInPictureController(playerLayer: layer)
        // PiP is started explicitly by the playback views after checking the
        // corresponding user setting. Prevent iOS from starting it implicitly
        // when the app resigns active, which would bypass those checks.
        pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline = false
        pictureInPictureController?.delegate = self
        pictureInPicturePossibleObservation = pictureInPictureController?.observe(
            \.isPictureInPicturePossible,
            options: [.initial, .new]
        ) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.attemptPictureInPictureStart()
            }
        }
    }

    private func attemptPictureInPictureStart() {
        guard isPictureInPictureStartRequested,
              let pictureInPictureController,
              !pictureInPictureController.isPictureInPictureActive
        else { return }

        // AVKit rejects a player layer whose scene is not foreground-active.
        // This can happen briefly while SwiftUI is presenting or dismissing
        // the detail page, so wait for the layer to be attached to the active
        // application window before asking AVKit to start PiP.
        guard let layer,
              let windowScene = surface?.window?.windowScene,
              windowScene.activationState == .foregroundActive
        else {
            schedulePictureInPictureRetry()
            return
        }

        guard pictureInPictureController.isPictureInPicturePossible else {
            schedulePictureInPictureRetry()
            return
        }

        pictureInPictureRetryWorkItem?.cancel()
        pictureInPictureRetryWorkItem = nil
        pictureInPictureStartAttempts += 1
        pictureInPictureController.startPictureInPicture()
    }

    private func schedulePictureInPictureRetry() {
        guard pictureInPictureStartAttempts < 10,
              pictureInPictureRetryWorkItem == nil
        else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pictureInPictureRetryWorkItem = nil
            self.pictureInPictureStartAttempts += 1
            self.attemptPictureInPictureStart()
        }
        pictureInPictureRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: workItem)
    }

    private func fail(_ error: Error) {
        logPlaybackFailure(error)
        errorMessage = nil
        // An expired DASH request can fail while suspended. Keep the last
        // position and play intent even after AVPlayer releases the item.
        if !isLivePlayback, player.currentItem != nil || isSwitchingDASHItem, let activeStream,
           !activeStream.audioURL.isFileURL
        {
            failedPlaybackTime = pendingSeekTime ?? snapshot.currentTime
        } else {
            wantsPlayback = false
        }
        tearDownItem()
        publish()
    }

    /// Playback diagnostics intentionally exclude URLs and request metadata.
    private func logPlaybackFailure(_ error: Error) {
        let nsError = error as NSError
        ErrorLogService.record(error, context: "AVPlayer 播放失败")
        print("AVPlayer playback failed: domain=\(nsError.domain), code=\(nsError.code)")
    }

    private func applyBufferPreference(to item: AVPlayerItem) {
        let duration = item.duration.seconds
        item.preferredForwardBufferDuration = preferredForwardBufferDuration(
            for: playbackSettings.bufferSize,
            mediaDuration: duration.isFinite && duration > 0 ? duration : nil
        )
    }

    /// This is advisory: AVFoundation may shorten the buffer under memory pressure.
    private func preferredForwardBufferDuration(
        for option: VideoBufferSizeOption,
        mediaDuration: TimeInterval?
    ) -> TimeInterval {
        switch option {
        case .auto:
            return 0
        case .huge:
            return mediaDuration ?? 120
        case .mb1: return 2
        case .mb2: return 5
        case .mb4: return 10
        case .mb8: return 20
        case .mb16: return 30
        case .mb32: return 60
        case .mb64: return 120
        }
    }

    private func applyDynamicRangePreference(to layer: AVPlayerLayer?) {
        layer?.wantsExtendedDynamicRangeContent = playbackSettings.highDynamicRangeEnabled
            && playbackSettings.prefersEDROutput
    }

    private func configureBackgroundPlayback(allowsPlayback: Bool) {
        player.audiovisualBackgroundPlaybackPolicy = (allowsPlayback || isListenVideoModeActive)
            ? .continuesIfPossible
            : .automatic
    }

    func pictureInPictureController(
        _: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        guard isPictureInPictureStartRequested else { return }
        if pictureInPictureStartAttempts < 10 {
            schedulePictureInPictureRetry()
            return
        }
        isPictureInPictureStartRequested = false
        logPlaybackFailure(error)
        errorMessage = nil
        publish()
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        // AVKit may finish starting after a foreground stop request. Stopping
        // during startup alone does not guarantee that PiP stays closed.
        guard isPictureInPictureStartRequested else {
            controller.stopPictureInPicture()
            return
        }
        onPictureInPictureStarted?()
    }

    func pictureInPictureController(
        _: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (
            Bool
        )
            -> Void
    ) {
        onPictureInPictureRestore?()
        completionHandler(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        isPictureInPictureStartRequested = false
        let onStopped = onPictureInPictureStopped
        onPictureInPictureStarted = nil
        onPictureInPictureRestore = nil
        onPictureInPictureStopped = nil
        onStopped?()
    }

    private static func supports(videoCodec: String) -> Bool {
        let value = videoCodec.lowercased()
        return value.contains("avc1") || value.contains("hvc1") || value.contains("hev1") || value
            .contains("dvhe") || value.contains("dvh1")
    }

    private static func supports(audioCodec: String) -> Bool {
        let value = audioCodec.lowercased()
        return value.contains("mp4a") || value.contains("aac") || value.contains("ec-3") || value
            .contains("ac-3")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        prepareTask?.cancel()
        pictureInPicturePossibleObservation = nil
        pictureInPictureRetryWorkItem?.cancel()
        tearDownItem()
        layer?.removeFromSuperlayer()
    }
}

private struct DASHByteRange {
    let start: Int64; let end: Int64; var header: String { "bytes=\(start)-\(end)" }
}

private struct DASHSegment {
    let range: DASHByteRange; let duration: Double; let start: Double; let startTicks: UInt64; let timescale: UInt32
}

private enum DASHBridgeError: Error { case invalidRange, invalidIndex, unsupported }

private final class LocalDASHHLSBridge: @unchecked Sendable {
    let playlistURL: URL
    private let server: LoopbackHTTPServer
    private init(server: LoopbackHTTPServer, playlistURL: URL) {
        self.server = server
        self.playlistURL = playlistURL
    }

    func stop() { server.stop() }
    var diagnostics: HLSBridgeDiagnostics { server.diagnostics }

    static func make(
        stream: DashStream,
        headers: [String: String],
        audioOnly: Bool,
        initialSeekTime: TimeInterval?,
        startup: PlaybackStartupDiagnostics? = nil
    ) async throws -> LocalDASHHLSBridge {
        if audioOnly {
            let server = try LoopbackHTTPServer.make(headers: headers)
            let audio: DASHRendition
            if stream.audioURL.isFileURL {
                audio = try .local(
                    data: Data(contentsOf: stream.audioURL, options: .mappedIfSafe),
                    duration: localDuration(url: stream.audioURL)
                )
            } else if let audioBase = stream.audioSegmentBase {
                audio = try await rendition(url: stream.audioURL, base: audioBase, server: server)
            } else {
                throw DASHBridgeError.unsupported
            }
            try Task.checkCancellation()
            let base = server.baseURL
            let audioPlaylistURL = base.appendingPathComponent("audio.m3u8")
            let master = """
            #EXTM3U
            #EXT-X-VERSION:7
            #EXT-X-STREAM-INF:BANDWIDTH=\(max(stream.audioBitrate, 1)),CODECS="\(stream.audioCodec)"
            \(audioPlaylistURL.absoluteString)

            """
            server.add(path: "/master.m3u8", route: .data(Data(master.utf8)))
            audio.prefetch(prefix: "a", into: server, time: initialSeekTime)
            server.add(
                path: "/audio.m3u8",
                route: .data(audio.playlist(
                    base: base,
                    prefix: "a",
                    initialSeekTime: initialSeekTime
                ))
            )
            audio.register(prefix: "a", into: server)
            try await server.start()
            return LocalDASHHLSBridge(
                server: server,
                playlistURL: base.appendingPathComponent("master.m3u8")
            )
        }
        if stream.videoURL.isFileURL && stream.audioURL.isFileURL,
           stream.videoSegmentBase == nil, stream.audioSegmentBase == nil
        {
            let videoData = try Data(contentsOf: stream.videoURL)
            let audioData = try Data(contentsOf: stream.audioURL)
            await startup?.mark("离线音视频读取完成")
            let server = try LoopbackHTTPServer.make(headers: headers)
            let base = server.baseURL
            let video = DASHRendition.local(
                data: videoData,
                duration: localDuration(url: stream.videoURL)
            )
            let audio = DASHRendition.local(
                data: audioData,
                duration: localDuration(url: stream.audioURL)
            )
            server.add(path: "/master.m3u8", route: .data(master(stream: stream, base: base)))
            server.add(
                path: "/video.m3u8",
                route: .data(video.playlist(
                    base: base,
                    prefix: "v",
                    initialSeekTime: initialSeekTime
                ))
            )
            server.add(
                path: "/audio.m3u8",
                route: .data(audio.playlist(
                    base: base,
                    prefix: "a",
                    initialSeekTime: initialSeekTime
                ))
            )
            video.register(prefix: "v", into: server)
            audio.register(prefix: "a", into: server)
            try await server.start()
            await startup?.mark("本地播放列表服务就绪")
            return LocalDASHHLSBridge(
                server: server,
                playlistURL: base.appendingPathComponent("master.m3u8")
            )
        }
        guard let videoBase = stream.videoSegmentBase,
              let audioBase = stream.audioSegmentBase else { throw DASHBridgeError.unsupported }
        let server = try LoopbackHTTPServer.make(headers: headers)
        async let video = rendition(url: stream.videoURL, base: videoBase, server: server)
        async let audio = rendition(url: stream.audioURL, base: audioBase, server: server)
        let (v, a) = try await (video, audio)
        try Task.checkCancellation()
        await startup?.mark("音视频索引下载及解析完成")
        v.prefetch(prefix: "v", into: server, time: initialSeekTime)
        a.prefetch(prefix: "a", into: server, time: initialSeekTime)
        let base = server.baseURL
        server.add(path: "/master.m3u8", route: .data(master(stream: stream, base: base)))
        server.add(
            path: "/video.m3u8",
            route: .data(v.playlist(base: base, prefix: "v", initialSeekTime: initialSeekTime))
        )
        server.add(
            path: "/audio.m3u8",
            route: .data(a.playlist(base: base, prefix: "a", initialSeekTime: initialSeekTime))
        )
        v.register(prefix: "v", into: server)
        a.register(prefix: "a", into: server)
        try Task.checkCancellation()
        try await server.start()
        await startup?.mark("本地播放列表服务就绪")
        return LocalDASHHLSBridge(
            server: server,
            playlistURL: base.appendingPathComponent("master.m3u8")
        )
    }

    private static func localDuration(url: URL) -> Double {
        let seconds = AVURLAsset(url: url).duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : 1
    }

    private static func master(stream: DashStream, base: URL) -> Data {
        let codec = "\(stream.videoCodec),\(stream.audioCodec)"
        let text =
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(base.appendingPathComponent("audio.m3u8").absoluteString)\"\n#EXT-X-STREAM-INF:BANDWIDTH=\(stream.videoBitrate + stream.audioBitrate),CODECS=\"\(codec)\",RESOLUTION=\(stream.width)x\(stream.height),AUDIO=\"audio\"\n\(base.appendingPathComponent("video.m3u8").absoluteString)\n"
        return Data(text.utf8)
    }

    private static func rendition(
        url: URL, base: DASHSegmentBase, server: LoopbackHTTPServer
    ) async throws -> DASHRendition {
        guard let initRange = parse(base.initialization),
              let indexRange = parse(base.indexRange) else { throw DASHBridgeError.invalidRange }

        // A typical SegmentBase starts with adjacent initialization and SIDX boxes.
        // Keep the original file offset when parsing the sliced index.
        if initRange.start == 0, indexRange.end < 2 * 1024 * 1024,
           initRange.end == indexRange.start - 1
        {
            let combined = DASHByteRange(start: 0, end: indexRange.end)
            if let bytes = try? await server.fetchIndex(url: url, range: combined, combined: true),
               let segments = try? SIDX.parse(Data(bytes.dropFirst(Int(indexRange.start))),
                                              offset: indexRange.start),
               !segments.isEmpty
            {
                return DASHRendition(
                    url: url, initialization: initRange, segments: segments, localData: nil,
                    duration: 0, initializationData: Data(bytes.prefix(Int(indexRange.start)))
                )
            }
            try Task.checkCancellation()
        }

        let index = try await server.fetchIndex(url: url, range: indexRange)
        let segments = try SIDX.parse(index, offset: indexRange.start)
        guard !segments.isEmpty else { throw DASHBridgeError.invalidIndex }
        return DASHRendition(
            url: url, initialization: initRange, segments: segments, localData: nil, duration: 0
        )
    }

    private static func parse(_ value: String?) -> DASHByteRange? {
        guard let value else { return nil }; let parts = value.split(separator: "-")
        guard parts.count == 2, let start = Int64(parts[0]), let end = Int64(parts[1]), start >= 0,
              end >= start else { return nil }
        return DASHByteRange(start: start, end: end)
    }
}

private struct DASHRendition {
    let url: URL?
    let initialization: DASHByteRange?
    let segments: [DASHSegment]
    let localData: Data?
    let duration: Double
    var initializationData: Data?

    func prefetch(prefix: String, into server: LoopbackHTTPServer, time: TimeInterval?) {
        let target = max(time ?? 0, 0)
        guard let url, let index = segments.firstIndex(where: {
            $0.start <= target && target < $0.start + $0.duration
        }) else { return }
        let range = segments[index].range
        guard range.end - range.start < 8 * 1024 * 1024 else { return }
        server.prefetch(path: "/media/\(prefix)/\(index).m4s", url: url, range: range)
    }

    static func local(data: Data, duration: Double) -> DASHRendition { DASHRendition(
        url: nil,
        initialization: nil,
        segments: [],
        localData: data,
        duration: duration
    ) }
    func playlist(base: URL, prefix: String, initialSeekTime: TimeInterval?) -> Data {
        let startOffset: TimeInterval?
        if let initialSeekTime, initialSeekTime.isFinite, initialSeekTime > 0 {
            let playlistDuration = localData != nil
                ? duration
                : segments.reduce(0) { $0 + $1.duration }
            startOffset = playlistDuration > 0
                ? min(initialSeekTime, max(playlistDuration - 0.05, 0))
                : initialSeekTime
        } else {
            startOffset = nil
        }
        let startTag = startOffset.map {
            "#EXT-X-START:TIME-OFFSET=\(String(format: "%.3f", $0)),PRECISE=YES\n"
        } ?? ""
        if localData != nil {
            return Data("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n\(startTag)#EXT-X-TARGETDURATION:\(max(1, Int(ceil(duration))))\n#EXTINF:\(String(format: "%.6f", duration)),\n\(base.appendingPathComponent("media/\(prefix)/0.m4s").absoluteString)\n#EXT-X-ENDLIST\n"
                .utf8)
        }
        let target = max(1, Int(ceil(segments.map(\.duration).max() ?? 1)))
        let lines = segments.enumerated()
            .map {
                "#EXTINF:\(String(format: "%.6f", $0.element.duration)),\n\(base.appendingPathComponent("media/\(prefix)/\($0.offset).m4s").absoluteString)"
            }
            .joined(separator: "\n")
        return Data("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n\(startTag)#EXT-X-TARGETDURATION:\(target)\n#EXT-X-MAP:URI=\"\(base.appendingPathComponent("media/\(prefix)/init.mp4").absoluteString)\"\n\(lines)\n#EXT-X-ENDLIST\n"
            .utf8)
    }

    func register(prefix: String, into server: LoopbackHTTPServer) {
        if let localData {
            server.add(path: "/media/\(prefix)/0.m4s", route: .local(localData)); return
        }
        guard let url, let initialization else { return }
        let initPath = "/media/\(prefix)/init.mp4"
        if let initializationData {
            server.add(path: initPath, route: .local(initializationData))
        } else {
            server.add(path: initPath, route: .remote(url, initialization, 0))
        }
        for (index, segment) in segments.enumerated() {
            server.add(
                path: "/media/\(prefix)/\(index).m4s",
                route: .remote(url, segment.range, segment.startTicks)
            )
        }
    }
}

private enum SIDX {
    static func parse(_ data: Data, offset: Int64) throws -> [DASHSegment] {
        let b = [UInt8](data); guard b.count >= 32 else { throw DASHBridgeError.invalidIndex }
        var p = 0
        while p + 8 <= b.count,
              String(bytes: b[(p + 4) ..< (p + 8)], encoding: .ascii) !=
              "sidx"
        {
            let size = Int(u32(b, p)); guard size >= 8
            else { throw DASHBridgeError.invalidIndex }; p += size
        }
        guard p + 32 <= b.count else { throw DASHBridgeError.invalidIndex }
        let size = Int64(u32(b, p)); let version = b[p + 8]; var c = p + 12 + 4; let scale = u32(
            b,
            c
        ); c += 4; guard scale > 0 else { throw DASHBridgeError.invalidIndex }
        let earliest: UInt64; let first: Int64
        if version == 0 { earliest = UInt64(u32(b, c)); c += 4; first = Int64(u32(b, c)); c += 4 }
        else { earliest = u64(
            b,
            c
        ); c += 8; first = Int64(u64(b, c)); c += 8 }
        c += 2; let count = Int(u16(b, c)); c += 2; var media = offset + Int64(p) + size +
            first; var ticks = earliest; var out: [DASHSegment] = []
        for _ in 0 ..< count
            where c + 12 <= b.count
        {
            let info = u32(b, c); c += 4; let durationTicks = u32(
                b,
                c
            ); c += 8; let length = Int64(info & 0x7FFF_FFFF); guard length > 0
            else { continue }; if info & 0x8000_0000 == 0 { out.append(DASHSegment(
                range: .init(start: media, end: media + length - 1),
                duration: Double(durationTicks) / Double(scale),
                start: Double(ticks - earliest) / Double(scale),
                startTicks: earliest,
                timescale: scale
            )); ticks += UInt64(durationTicks) }; media += length
        }
        return out
    }

    static func u16(_ b: [UInt8], _ p: Int) -> UInt16 { UInt16(b[p]) << 8 | UInt16(b[p + 1]) }
    static func u32(_ b: [UInt8],
                    _ p: Int) -> UInt32
    { UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(
        b[p + 2]
    ) << 8 |
        UInt32(b[p + 3])
    }

    static func u64(_ b: [UInt8], _ p: Int) -> UInt64 { UInt64(u32(b, p)) << 32 | UInt64(u32(
        b,
        p + 4
    )) }
}

private final class LoopbackHTTPServer: @unchecked Sendable {
    enum Route { case data(Data); case local(Data); case remote(
        URL,
        DASHByteRange,
        UInt64
    ); case playlist(@Sendable () async throws -> Data) }
    let baseURL: URL
    private let listener: NWListener; private let queue =
        DispatchQueue(label: "pilipod.avplayer.hls"); private let headers: [String: String]
    private let metrics: HLSBridgeMetrics
    // One connection pool for the index, startup requests and subsequent media.
    private let mediaPool = MediaRequestPool()
    private let requests = PendingRequests()
    private var routes: [String: Route] = [:]

    private final class PendingRequests: @unchecked Sendable {
        // After the listener starts, access these collections on the server queue.
        var prefetched: [String: Task<Data, Error>] = [:]
        var connections: [ObjectIdentifier: NWConnection] = [:]

        func cancelAll() {
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
            prefetched.values.forEach { $0.cancel() }
            prefetched.removeAll()
        }
    }

    init(headers: [String: String]) throws {
        let port = NWEndpoint.Port(rawValue: UInt16.random(in: 49152 ... 61000))!
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(IPv4Address("127.0.0.1")!),
            port: .any
        )
        listener = try NWListener(using: parameters, on: port)
        baseURL = URL(string: "http://127.0.0.1:\(port.rawValue)")!
        self.headers = headers
        metrics = HLSBridgeMetrics(endpoint: "127.0.0.1", port: Int(port.rawValue))
    }

    static func make(headers: [String: String]) throws -> LoopbackHTTPServer {
        var lastError: Error?
        for _ in 0 ..< 24 {
            do { return try LoopbackHTTPServer(headers: headers) }
            catch { lastError = error }
        }
        throw lastError ?? DASHBridgeError.unsupported
    }

    private func request(url: URL, range: DASHByteRange) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(range.header, forHTTPHeaderField: "Range")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return request
    }

    func fetchIndex(url: URL, range: DASHByteRange, combined: Bool = false) async throws -> Data {
        var request = request(url: url, range: range)
        request.timeoutInterval = 15
        let loader = RemoteRangeLoader(requiredRange: combined ? range : nil) { _ in }
        // Neither track can be installed if index preparation is cancelled.
        return try await withTaskCancellationHandler {
            try await loader.load(request, pool: mediaPool)
        } onCancel: {
            self.mediaPool.stop()
        }
    }

    // Set up before listening. Only the server queue consumes these entries.
    func prefetch(path: String, url: URL, range: DASHByteRange) {
        let request = request(url: url, range: range)
        requests.prefetched[path] = Task(priority: .userInitiated) { [mediaPool, metrics] in
            try await Self.loadMedia(
                request,
                pool: mediaPool,
                metrics: metrics,
                requiredRange: range
            )
        }
    }

    private static func loadMedia(
        _ request: URLRequest, pool: MediaRequestPool, metrics: HLSBridgeMetrics,
        requiredRange: DASHByteRange? = nil
    ) async throws -> Data {
        metrics.beginRequest()
        do {
            let loader = RemoteRangeLoader(requiredRange: requiredRange) {
                metrics.record(bytes: $0)
            }
            let data = try await loader.load(request, pool: pool)
            metrics.finishRequest(success: true)
            return data
        } catch {
            metrics.finishRequest(success: false)
            throw error
        }
    }

    func add(path: String, route: Route) { routes[path] = route }
    var diagnostics: HLSBridgeDiagnostics { metrics.snapshot(isActive: true) }
    func start() async throws {
        if !requests.prefetched.isEmpty {
            // AVPlayer may choose a different segment when restoring a saved position.
            queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.requests.prefetched.removeAll()
            }
        }
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume()
                case let .failed(error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        mediaPool.stop()
        listener.cancel()
        // stop() also runs from deinit. Only the pending work can outlive the server.
        queue.async { [requests] in
            requests.cancelAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard case let .hostPort(host, _) = connection.endpoint,
              host == .ipv4(IPv4Address("127.0.0.1")!) || host == .ipv6(IPv6Address("::1")!)
        else { connection.cancel(); return
        }; let id = ObjectIdentifier(connection); requests.connections[id] = connection; connection
            .start(queue: queue); connection
            .receive(minimumIncompleteLength: 1,
                     maximumLength: 16384)
            { [weak self] data, _, _, _ in
                self?.respond(connection, data ?? Data())
            }
    }

    private func respond(_ c: NWConnection, _ data: Data) {
        guard let line = String(data: data, encoding: .utf8)?.split(separator: "\n").first else {
            return send(c, status: "400 Bad Request", data: Data(), type: "text/plain")
        }
        let pieces = line.split(separator: " ")
        guard pieces.count > 1, let route = routes[String(pieces[1])] else {
            return send(c, status: "404 Not Found", data: Data(), type: "text/plain")
        }
        switch route {
        case let .playlist(load):
            Task {
                do {
                    let payload = try await load()
                    self.queue.async {
                        self.send(
                            c,
                            status: "200 OK",
                            data: payload,
                            type: "application/vnd.apple.mpegurl"
                        )
                    }
                } catch {
                    self.queue.async { self.send(
                        c,
                        status: "502 Bad Gateway",
                        data: Data(),
                        type: "text/plain"
                    ) }
                }
            }
        case let .data(payload):
            send(c, status: "200 OK", data: payload, type: "application/vnd.apple.mpegurl")
        case let .local(payload):
            send(c, status: "200 OK", data: payload, type: "video/iso.segment")
        case let .remote(url, range, timeOffset):
            let pending = requests.prefetched.removeValue(forKey: String(pieces[1]))
            let request = request(url: url, range: range)
            Task {
                do {
                    let payload: Data
                    if let pending, let cached = try? await pending.value {
                        payload = cached
                    } else {
                        payload = try await Self.loadMedia(
                            request, pool: self.mediaPool, metrics: self.metrics
                        )
                    }
                    self.queue.async {
                        self.send(
                            c,
                            status: "200 OK",
                            data: MP4Timeline.normalize(payload, subtracting: timeOffset),
                            type: "video/iso.segment"
                        )
                    }
                } catch {
                    self.queue.async { self.send(
                        c,
                        status: "502 Bad Gateway",
                        data: Data(),
                        type: "text/plain"
                    ) }
                }
            }
        }
    }

    private func send(_ c: NWConnection, status: String, data: Data, type: String) {
        let head =
            "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"; var response =
            Data(head.utf8); response.append(data); c
                .send(content: response, completion: .contentProcessed { [weak self] _ in
                    c.cancel()
                    self?.requests.connections[ObjectIdentifier(c)] = nil
                })
    }

    deinit { stop() }
}

/// Tracks bytes received from the CDN before they are returned over loopback.
/// It deliberately does not measure the much faster AVPlayer-to-localhost hop.
private final class HLSBridgeMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private let endpoint: String
    private let port: Int
    private var activeRequestCount = 0
    private var completedRequestCount = 0
    private var totalBytesTransferred: Int64 = 0
    private var pendingBytesForRate: Int64 = 0
    private var loadingSpeedBytesPerSecond: Double = 0
    private var lastRateSampleUptime: TimeInterval?
    private var lastActivityUptime: TimeInterval?

    init(endpoint: String, port: Int) {
        self.endpoint = endpoint
        self.port = port
    }

    func beginRequest() {
        lock.lock()
        activeRequestCount += 1
        let now = ProcessInfo.processInfo.systemUptime
        lastActivityUptime = now
        if lastRateSampleUptime == nil { lastRateSampleUptime = now }
        lock.unlock()
    }

    func record(bytes: Int) {
        guard bytes > 0 else { return }
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        totalBytesTransferred += Int64(bytes)
        pendingBytesForRate += Int64(bytes)
        if let lastRateSampleUptime, now - lastRateSampleUptime >= 0.05 {
            loadingSpeedBytesPerSecond = Double(pendingBytesForRate) / (now - lastRateSampleUptime)
            pendingBytesForRate = 0
            self.lastRateSampleUptime = now
        }
        lastActivityUptime = now
        lock.unlock()
    }

    func finishRequest(success: Bool) {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        activeRequestCount = max(activeRequestCount - 1, 0)
        if success { completedRequestCount += 1 }
        if let lastRateSampleUptime,
           pendingBytesForRate > 0,
           now > lastRateSampleUptime
        {
            loadingSpeedBytesPerSecond = Double(pendingBytesForRate) / (now - lastRateSampleUptime)
            pendingBytesForRate = 0
            self.lastRateSampleUptime = now
        }
        lastActivityUptime = now
        lock.unlock()
    }

    func snapshot(isActive: Bool) -> HLSBridgeDiagnostics {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        let hasRecentActivity = lastActivityUptime.map { now - $0 < 1.5 } ?? false
        let speed = hasRecentActivity ? loadingSpeedBytesPerSecond : 0
        let snapshot = HLSBridgeDiagnostics(
            isActive: isActive,
            endpoint: endpoint,
            port: port,
            activeRequestCount: activeRequestCount,
            completedRequestCount: completedRequestCount,
            totalBytesTransferred: totalBytesTransferred,
            loadingSpeedBytesPerSecond: speed
        )
        lock.unlock()
        return snapshot
    }
}

/// Serialize task creation with shutdown. A cancelled prefetch can otherwise
/// race a fallback request on a session that has already been invalidated.
private final class MediaRequestPool: @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var stopped = false

    func start(_ request: URLRequest, delegate: URLSessionDataDelegate) throws {
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            let activeSession: URLSession
            if let session {
                activeSession = session
            } else {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                activeSession = URLSession(configuration: configuration)
                session = activeSession
            }
            let task = activeSession.dataTask(with: request)
            task.delegate = delegate
            task.resume()
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            session?.invalidateAndCancel()
            session = nil
        }
    }
}

private final class RemoteRangeLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let onBytesReceived: @Sendable (Int) -> Void
    private var continuation: CheckedContinuation<Data, Error>?
    private var payload = Data()

    private let requiredRange: DASHByteRange?

    init(requiredRange: DASHByteRange? = nil, onBytesReceived: @escaping @Sendable (Int) -> Void) {
        self.requiredRange = requiredRange
        self.onBytesReceived = onBytesReceived
        super.init()
    }

    func load(_ request: URLRequest, pool: MediaRequestPool) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            do {
                try pool.start(request, delegate: self)
            } catch {
                self.continuation = nil
                continuation.resume(throwing: error)
            }
        }
    }

    func urlSession(
        _: URLSession,
        dataTask _: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode)
        else {
            completionHandler(.cancel)
            return
        }
        if let range = requiredRange {
            // Reject a full-file response before downloading its body.
            guard http.statusCode == 206,
                  http.value(forHTTPHeaderField: "Content-Range")?
                  .hasPrefix("bytes \(range.start)-\(range.end)/") == true
            else {
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive data: Data) {
        payload.append(data)
        onBytesReceived(data.count)
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = continuation
        self.continuation = nil
        if let error {
            continuation?.resume(throwing: error)
        } else if let range = requiredRange, payload.count != Int(range.end - range.start + 1) {
            continuation?.resume(throwing: DASHBridgeError.invalidRange)
        } else {
            continuation?.resume(returning: payload)
        }
    }
}

private struct HLSLivePlaylistSnapshot {
    let liveEdgeStartDate: Date?
    let mediaSequence: Int?
    let targetDuration: TimeInterval?
    let segmentCount: Int
    let lastSegmentDuration: TimeInterval?

    static func parse(text: String) -> Self? {
        let formatter = ISO8601DateFormatter()
        var pendingDate: Date?
        var latestStart: Date?
        var mediaSequence: Int?
        var targetDuration: TimeInterval?
        var lastSegmentDuration: TimeInterval?
        var segmentCount = 0
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") {
                pendingDate = formatter
                    .date(from: String(line.dropFirst("#EXT-X-PROGRAM-DATE-TIME:".count)))
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                mediaSequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count))
            } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                targetDuration = TimeInterval(line.dropFirst("#EXT-X-TARGETDURATION:".count))
            } else if line.hasPrefix("#EXTINF:") {
                segmentCount += 1
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first
                lastSegmentDuration = value.flatMap { TimeInterval($0) }
                if let pendingDate { latestStart = pendingDate }
                pendingDate = nil
            }
        }
        guard segmentCount > 0 else { return nil }
        return Self(
            liveEdgeStartDate: latestStart,
            mediaSequence: mediaSequence,
            targetDuration: targetDuration,
            segmentCount: segmentCount,
            lastSegmentDuration: lastSegmentDuration
        )
    }
}

/// Point-in-time facts about the live HLS item, for the stream info sheet.
struct LiveStreamDiagnostics: Equatable {
    var presentationSize: CGSize = .zero
    var frameRate: Double = 0
    var indicatedBitrate: Double = 0
    var observedBitrate: Double = 0
    var averageVideoBitrate: Double = 0
    var averageAudioBitrate: Double = 0
    var lastSegmentURI: String = ""
    var droppedVideoFrames = 0
    var stallCount = 0
    /// Distance from the playhead to the end of the seekable window.
    var seekableAhead: TimeInterval?
    /// Playhead wall-clock vs. start of the newest playlist segment.
    var behindNewestSegmentStart: TimeInterval?
    var playlistMediaSequence: Int?
    var playlistTargetDuration: TimeInterval?
    var playlistSegmentCount = 0
    var playlistLastSegmentDuration: TimeInterval?
}

private enum MP4Timeline {
    static func normalize(_ data: Data, subtracting offset: UInt64) -> Data { guard offset > 0
        else { return data }; var value = data; let byteCount = value.count; value
            .withUnsafeMutableBytes { raw in
                guard let b = raw.bindMemory(to: UInt8.self).baseAddress else { return }; rewrite(
                    b,
                    length: byteCount,
                    offset: 0,
                    subtracting: offset
                )
            }; return value
    }

    private static func rewrite(
        _ b: UnsafeMutablePointer<UInt8>,
        length: Int,
        offset: Int,
        subtracting adjustment: UInt64
    ) {
        var p = offset; while p + 8 <= offset +
            length
        {
            let size = Int(read32(b, p)); guard size >= 8,
                                                p + size <= offset + length
            else { return }; if String(
                bytes: UnsafeBufferPointer(
                    start: b + p + 4,
                    count: 4
                ),
                encoding: .ascii
            ) == "tfdt",
                p + 16 <= offset +
                length
            { let version = b[p + 8]; if version == 1,
                                         p + 20 <= offset +
                                         length
                { write64(
                    b,
                    p + 12,
                    max(read64(b, p + 12), adjustment) - adjustment
                ) } else { write32(
                    b,
                    p + 12,
                    UInt32(max(UInt64(read32(b, p + 12)), adjustment) - adjustment)
                )
                }
            } else if ["moof", "traf"]
                .contains(String(
                    bytes: UnsafeBufferPointer(start: b + p + 4, count: 4),
                    encoding: .ascii
                ) ??
                    "")
            { rewrite(b, length: size - 8, offset: p + 8, subtracting: adjustment)
            }; p +=
                size
        }
    }

    private static func read32(_ b: UnsafeMutablePointer<UInt8>,
                               _ p: Int) -> UInt32
    { UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(
        b[p + 2]
    ) << 8 |
        UInt32(b[p + 3])
    }; private static func read64(
        _ b: UnsafeMutablePointer<UInt8>,
        _ p: Int
    ) -> UInt64 { UInt64(read32(b, p)) << 32 | UInt64(read32(b, p + 4))
    }; private static func write32(
        _ b: UnsafeMutablePointer<UInt8>,
        _ p: Int,
        _ n: UInt32
    ) {
        b[p] = UInt8(truncatingIfNeeded: n >> 24); b[p + 1] =
            UInt8(truncatingIfNeeded: n >> 16); b[p + 2] =
            UInt8(truncatingIfNeeded: n >> 8); b[p + 3] =
            UInt8(truncatingIfNeeded: n)
    }; private static func write64(
        _ b: UnsafeMutablePointer<UInt8>,
        _ p: Int,
        _ n: UInt64
    ) { write32(b, p, UInt32(truncatingIfNeeded: n >> 32)); write32(
        b,
        p + 4,
        UInt32(truncatingIfNeeded: n)
    ) }
}
