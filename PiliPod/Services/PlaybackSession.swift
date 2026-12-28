//
//  PlaybackSession.swift
//  PiliPod
//

import CoreMedia
import Foundation
import Observation
import UIKit

struct PlayerUIPlaybackSnapshot: Equatable {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var bufferedUntil: TimeInterval = 0
    var isPlaying = false
    var isBuffering = false
    var loadingSpeedBytesPerSecond: Double = 0
    var hlsBridgeDiagnostics = HLSBridgeDiagnostics()
    var isAudioOnlyHLS = false
}

struct HLSBridgeDiagnostics: Equatable {
    var isActive = false
    var endpoint = ""
    var port: Int?
    var activeRequestCount = 0
    var completedRequestCount = 0
    var totalBytesTransferred: Int64 = 0
    var loadingSpeedBytesPerSecond: Double = 0
}

@Observable
final class PlaybackSession: NSObject {
    private let settings: AudioVideoSettings
    private let avPlayerSession: AVPlayerSession
    private var settingsObserver: NSObjectProtocol?
    private var lastSnapshotDispatchUptime: TimeInterval = -.infinity
    private var isAmbientModeVisible = false
    @ObservationIgnored var onPlaybackStartedOrFailed: (() -> Void)?

    private var enteredBackground = false
    private var foregroundID: UUID?
    private(set) var wantsPlayback = false
    var recoveryID: UUID? { wantsPlayback ? foregroundID : nil }
    var hasFailedPlayback: Bool { avPlayerSession.failedPlaybackTime != nil }

    func didEnterBackground() {
        foregroundID = nil
        enteredBackground = true
    }

    func didBecomeActive() {
        guard enteredBackground else { return }
        enteredBackground = false
        foregroundID = UUID()
    }

    private(set) var isPlaying = false
    private(set) var playbackRate = 1.0
    private(set) var playbackSeekRevision = 0
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var bufferedUntil: TimeInterval = 0
    private(set) var isBuffering = false
    private(set) var loadingSpeedBytesPerSecond: Double = 0
    private(set) var uiSnapshot = PlayerUIPlaybackSnapshot()
    private(set) var startupDiagnostics: PlaybackStartupDiagnostics?
    private(set) var playbackError: String?
    private(set) var ambientPalette = AmbientPalette.fallback
    private(set) var isAmbientModeEnabled: Bool
    private(set) var ambientGradientDuration: TimeInterval
    private(set) var listenVideoBandLevels = ListenVideoBandLevels()
    private(set) var listenVideoAudioEnergyEnabled: Bool
    private(set) var listenVideoAudioDebugEnabled: Bool
    private(set) var smartMixEnabled: Bool
    private(set) var listenVideoAudioDiagnostics = ListenVideoAudioDiagnostics()

    private let httpHeaders: [String: String]

    private static var playbackHeaders: [String: String] {
        [
            "Cookie": LoginSession.shared.cookieString,
            "User-Agent": "Mozilla/5.0 BiliIOS/1.0",
            "Referer": "https://www.bilibili.com/",
            "Origin": "https://www.bilibili.com",
        ]
    }

    func audioCacheRequests(for stream: DashStream) -> [URLRequest] {
        Self.audioCacheRequests(for: stream, headers: httpHeaders)
    }

    static func audioCacheRequests(for stream: DashStream, headers: [String: String]? = nil) -> [URLRequest] {
        let headers = headers ?? playbackHeaders
        return PlaybackCDNPlanner.deduplicated([stream.audioURL] + stream.audioURLCandidates).compactMap { url in
            guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            return request
        }
    }

    override init() {
        httpHeaders = Self.playbackHeaders
        settings = AudioVideoSettingsStore.load()
        isAmbientModeEnabled = settings.ambientModeEnabled
        ambientGradientDuration = settings.ambientGradientSpeed.duration
        listenVideoAudioEnergyEnabled = settings.listenVideoAudioEnergyEnabled
        listenVideoAudioDebugEnabled = settings.listenVideoAudioDebugEnabled
        smartMixEnabled = settings.smartMixEnabled
        avPlayerSession = AVPlayerSession(headers: httpHeaders, playbackSettings: settings)
        super.init()

        avPlayerSession.onSnapshot = { [weak self] snapshot in
            guard let self else { return }
            let started = !self.isPlaying && snapshot.isPlaying
            let playbackError = self.avPlayerSession.errorMessage
            let failed = playbackError != nil && playbackError != self.playbackError
            let stateChanged = failed || self.wantsPlayback != self.avPlayerSession.wantsPlayback ||
                snapshot.isPlaying != self.isPlaying ||
                snapshot.isBuffering != self.isBuffering
            let now = ProcessInfo.processInfo.systemUptime
            guard stateChanged || now - self.lastSnapshotDispatchUptime >= 0.10 else { return }
            self.lastSnapshotDispatchUptime = now
            self.wantsPlayback = self.avPlayerSession.wantsPlayback
            self.currentTime = snapshot.currentTime
            self.duration = snapshot.duration
            self.bufferedUntil = snapshot.bufferedUntil
            self.isPlaying = snapshot.isPlaying
            self.isBuffering = snapshot.isBuffering
            self.loadingSpeedBytesPerSecond = snapshot.loadingSpeedBytesPerSecond
            self.uiSnapshot = snapshot
            self.playbackError = playbackError
            if started || failed {
                self.onPlaybackStartedOrFailed?()
            }
        }
        avPlayerSession.onAmbientPalette = { [weak self] palette in
            guard let self, self.isAmbientModeEnabled else { return }
            if palette.differsVisibly(from: self.ambientPalette) {
                self.ambientPalette = palette
            }
        }
        avPlayerSession
            .onListenVideoBandLevels = { [weak self] levels in
                guard let self, self.listenVideoBandLevels != levels else { return }
                self.listenVideoBandLevels = levels
            }
        avPlayerSession.onListenVideoAudioDiagnostics = { [weak self] diagnostics in
            guard let self, self.listenVideoAudioDebugEnabled,
                  self.listenVideoAudioDiagnostics != diagnostics else { return }
            self.listenVideoAudioDiagnostics = diagnostics
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .audioVideoSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let settings = notification.object as? AudioVideoSettings else { return }
            self.isAmbientModeEnabled = settings.ambientModeEnabled
            self.ambientGradientDuration = settings.ambientGradientSpeed.duration
            self.listenVideoAudioEnergyEnabled = settings.listenVideoAudioEnergyEnabled
            self.listenVideoAudioDebugEnabled = settings.listenVideoAudioDebugEnabled
            self.smartMixEnabled = settings.smartMixEnabled
            if !settings.ambientModeEnabled { self.ambientPalette = .fallback }
            self.avPlayerSession.applyPlaybackSettings(settings)
            self.avPlayerSession
                .setAmbientModeActive(settings.ambientModeEnabled && self.isAmbientModeVisible)
        }
    }

    func attachAVPlayer(to view: UIView) { avPlayerSession.attach(to: view) }
    func layoutAVPlayer(in bounds: CGRect) { avPlayerSession.layout(in: bounds) }

    func setAmbientModeVisible(_ visible: Bool) {
        isAmbientModeVisible = visible
        avPlayerSession.setAmbientModeActive(isAmbientModeEnabled && visible)
        if !visible { ambientPalette = .fallback }
    }

    var onPlaybackEnded: (@MainActor () -> Void)? {
        get { avPlayerSession.onPlaybackEnded }
        set { avPlayerSession.onPlaybackEnded = newValue }
    }

    func startPictureInPicture() { avPlayerSession.startPictureInPicture() }

    func startPictureInPicture(
        onStarted: @escaping () -> Void,
        onRestore: @escaping () -> Void,
        onStopped: @escaping () -> Void
    ) {
        avPlayerSession.startPictureInPicture(
            onStarted: onStarted,
            onRestore: onRestore,
            onStopped: onStopped
        )
    }

    func stopPictureInPicture() { avPlayerSession.stopPictureInPicture() }
    @MainActor
    func setListenVideoModeActive(_ active: Bool) {
        // Keep pending first-frame tracking when switching back to video.
        let pendingStartup = startupDiagnostics.flatMap { startup in
            startup.firstFrameTime == nil && !startup.failed ? startup : nil
        }
        avPlayerSession.setListenVideoModeActive(
            active,
            resumingStartup: active ? nil : pendingStartup
        )
    }

    var playbackClockPosition: TimeInterval { avPlayerSession.playbackClockPosition }

    func setVolume(_ volume: Float) { avPlayerSession.setVolume(volume) }

    @MainActor
    func prepareSmartMix(stream: DashStream, plan: SmartMixPlan) async throws {
        setListenVideoModeActive(true)
        playbackRate = plan.playbackRate
        try await avPlayerSession.prepareSmartMix(stream: stream, plan: plan)
    }

    func startSmartMix(at hostTime: CMTime) -> Bool {
        avPlayerSession.startSmartMix(at: hostTime)
    }

    func finishSmartMix() {
        avPlayerSession.finishSmartMix()
    }

    @MainActor
    func play(
        stream: DashStream,
        initialSeekTime: TimeInterval? = nil,
        startup: PlaybackStartupDiagnostics? = nil
    ) {
        foregroundID = nil
        let diagnostics = startup ?? PlaybackStartupDiagnostics()
        startupDiagnostics = diagnostics
        avPlayerSession.play(
            stream: stream, initialSeekTime: initialSeekTime, startup: diagnostics
        )
    }

    @MainActor
    func play(videoURL: URL, startup: LiveStartupDiagnostics? = nil) { avPlayerSession.play(
        liveURL: videoURL,
        startup: startup
    ) }
    func liveStreamDiagnostics() -> LiveStreamDiagnostics? { avPlayerSession
        .liveStreamDiagnostics()
    }

    func resume() { avPlayerSession.resume() }
    func pause() { avPlayerSession.pause() }

    func setPlaybackRate(_ rate: Double) {
        playbackRate = max(rate, 0.1)
        avPlayerSession.setRate(playbackRate)
    }

    func stop() {
        foregroundID = nil
        enteredBackground = false
        avPlayerSession.stop()
    }

    func seek(to time: TimeInterval) {
        playbackSeekRevision &+= 1
        avPlayerSession.seek(to: time)
    }

    func refreshDebugSnapshot() {
        uiSnapshot = avPlayerSession.snapshot
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }
}
