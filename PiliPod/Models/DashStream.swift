//
//  DashStream.swift
//  PiliPod
//
//  Created by co on 2026/5/22.
//

import Foundation

// MARK: - DASH 流信息

struct DashStream {
    let videoURL: URL
    let audioURL: URL
    /// Ordered routes used for startup/failure recovery. The first is the
    /// selected route; original playurl URLs remain behind it as fallbacks.
    let videoURLCandidates: [URL]
    let audioURLCandidates: [URL]
    /// API-provided candidates before any user-selected CDN host override.
    let originalVideoURLs: [URL]
    let originalAudioURLs: [URL]
    let qualityCode: Int
    let videoCodec: String
    let audioCodec: String
    let width: Int
    let height: Int
    let fps: Double
    let videoBitrate: Int
    let audioBitrate: Int
    let videoSegmentBase: DASHSegmentBase?
    let audioSegmentBase: DASHSegmentBase?
    let dolbyAudioURL: URL?
    let dolbyAudioURLCandidates: [URL]
    let originalDolbyAudioURLs: [URL]
    let dolbyAudioCodec: String?
    let dolbyAudioBitrate: Int?
    let dolbyAudioSegmentBase: DASHSegmentBase?
    let isDolbyEnabled: Bool

    init(
        videoURL: URL,
        audioURL: URL,
        videoURLCandidates: [URL],
        audioURLCandidates: [URL],
        originalVideoURLs: [URL],
        originalAudioURLs: [URL],
        qualityCode: Int,
        videoCodec: String,
        audioCodec: String,
        width: Int,
        height: Int,
        fps: Double,
        videoBitrate: Int,
        audioBitrate: Int,
        videoSegmentBase: DASHSegmentBase?,
        audioSegmentBase: DASHSegmentBase?,
        dolbyAudioURL: URL? = nil,
        dolbyAudioURLCandidates: [URL] = [],
        originalDolbyAudioURLs: [URL] = [],
        dolbyAudioCodec: String? = nil,
        dolbyAudioBitrate: Int? = nil,
        dolbyAudioSegmentBase: DASHSegmentBase? = nil,
        isDolbyEnabled: Bool = false
    ) {
        self.videoURL = videoURL
        self.audioURL = audioURL
        self.videoURLCandidates = videoURLCandidates
        self.audioURLCandidates = audioURLCandidates
        self.originalVideoURLs = originalVideoURLs
        self.originalAudioURLs = originalAudioURLs
        self.qualityCode = qualityCode
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.width = width
        self.height = height
        self.fps = fps
        self.videoBitrate = videoBitrate
        self.audioBitrate = audioBitrate
        self.videoSegmentBase = videoSegmentBase
        self.audioSegmentBase = audioSegmentBase
        self.dolbyAudioURL = dolbyAudioURL
        self.dolbyAudioURLCandidates = dolbyAudioURLCandidates
        self.originalDolbyAudioURLs = originalDolbyAudioURLs
        self.dolbyAudioCodec = dolbyAudioCodec
        self.dolbyAudioBitrate = dolbyAudioBitrate
        self.dolbyAudioSegmentBase = dolbyAudioSegmentBase
        self.isDolbyEnabled = isDolbyEnabled
    }

    var supportsDolby: Bool { dolbyAudioURL != nil }

    var hasExpiredPlaybackURL: Bool {
        let now = Date().timeIntervalSince1970
        return [videoURL, audioURL].contains { url in
            guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let value = items.first(where: { $0.name == "deadline" })?.value,
                  let deadline = TimeInterval(value), deadline > 0 else { return false }
            return deadline <= now
        }
    }

    func applying(dolbyEnabled: Bool) -> DashStream {
        guard dolbyEnabled == isDolbyEnabled else {
            let route = AudioVideoSettingsStore.load().playbackCDNRoute
            let standardCandidates = PlaybackCDNPlanner.candidates(
                primary: originalAudioURLs[0],
                backups: Array(originalAudioURLs.dropFirst()),
                route: route
            )
            let selectedStandardURL = standardCandidates[0]
            return DashStream(
                videoURL: videoURL,
                audioURL: dolbyEnabled ? (dolbyAudioURL ?? selectedStandardURL) :
                    selectedStandardURL,
                videoURLCandidates: videoURLCandidates,
                audioURLCandidates: dolbyEnabled ?
                    (dolbyAudioURLCandidates
                        .isEmpty ? standardCandidates : dolbyAudioURLCandidates) :
                    standardCandidates,
                originalVideoURLs: originalVideoURLs,
                originalAudioURLs: dolbyEnabled ?
                    (originalDolbyAudioURLs.isEmpty ? originalAudioURLs : originalDolbyAudioURLs) :
                    originalAudioURLs,
                qualityCode: qualityCode,
                videoCodec: videoCodec,
                audioCodec: dolbyEnabled ? (dolbyAudioCodec ?? audioCodec) : audioCodec,
                width: width,
                height: height,
                fps: fps,
                videoBitrate: videoBitrate,
                audioBitrate: dolbyEnabled ? (dolbyAudioBitrate ?? audioBitrate) : audioBitrate,
                videoSegmentBase: videoSegmentBase,
                audioSegmentBase: dolbyEnabled ? (dolbyAudioSegmentBase ?? audioSegmentBase) :
                    audioSegmentBase,
                dolbyAudioURL: dolbyAudioURL,
                dolbyAudioURLCandidates: dolbyAudioURLCandidates,
                originalDolbyAudioURLs: originalDolbyAudioURLs,
                dolbyAudioCodec: dolbyAudioCodec,
                dolbyAudioBitrate: dolbyAudioBitrate,
                dolbyAudioSegmentBase: dolbyAudioSegmentBase,
                isDolbyEnabled: dolbyEnabled && supportsDolby
            )
        }
        return self
    }

    var aspectRatio: CGFloat {
        CGFloat(width) / CGFloat(height)
    }

    var isPortrait: Bool {
        width > 0 && width < height
    }

    var formattedFrameRate: String {
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.2f fps", fps)
    }

    func fallbackStream(at index: Int) -> DashStream? {
        guard index >= 0,
              index < max(videoURLCandidates.count, audioURLCandidates.count)
        else { return nil }
        let video = videoURLCandidates[min(index, videoURLCandidates.count - 1)]
        let audio = audioURLCandidates[min(index, audioURLCandidates.count - 1)]
        return DashStream(
            videoURL: video,
            audioURL: audio,
            videoURLCandidates: [video],
            audioURLCandidates: [audio],
            originalVideoURLs: [video],
            originalAudioURLs: [audio],
            qualityCode: qualityCode,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            width: width,
            height: height,
            fps: fps,
            videoBitrate: videoBitrate,
            audioBitrate: audioBitrate,
            videoSegmentBase: videoSegmentBase,
            audioSegmentBase: audioSegmentBase,
            dolbyAudioURL: dolbyAudioURL,
            dolbyAudioURLCandidates: dolbyAudioURLCandidates,
            originalDolbyAudioURLs: originalDolbyAudioURLs,
            dolbyAudioCodec: dolbyAudioCodec,
            dolbyAudioBitrate: dolbyAudioBitrate,
            dolbyAudioSegmentBase: dolbyAudioSegmentBase,
            isDolbyEnabled: isDolbyEnabled
        )
    }

    func applying(route: PlaybackCDNRoute) -> DashStream {
        let videoCandidates = PlaybackCDNPlanner.candidates(
            primary: originalVideoURLs[0],
            backups: Array(originalVideoURLs.dropFirst()),
            route: route
        )
        let audioCandidates = PlaybackCDNPlanner.candidates(
            primary: originalAudioURLs[0],
            backups: Array(originalAudioURLs.dropFirst()),
            route: route
        )
        let dolbyCandidates = originalDolbyAudioURLs.isEmpty ? [] : PlaybackCDNPlanner.candidates(
            primary: originalDolbyAudioURLs[0],
            backups: Array(originalDolbyAudioURLs.dropFirst()),
            route: route
        )
        let selectedAudioCandidates = isDolbyEnabled && !dolbyCandidates
            .isEmpty ? dolbyCandidates : audioCandidates
        let selectedAudioURLs = isDolbyEnabled && !originalDolbyAudioURLs
            .isEmpty ? originalDolbyAudioURLs : originalAudioURLs
        let selectedAudioURL = selectedAudioCandidates[0]
        return DashStream(
            videoURL: videoCandidates[0],
            audioURL: selectedAudioURL,
            videoURLCandidates: videoCandidates,
            audioURLCandidates: selectedAudioCandidates,
            originalVideoURLs: originalVideoURLs,
            originalAudioURLs: originalAudioURLs,
            qualityCode: qualityCode,
            videoCodec: videoCodec,
            audioCodec: isDolbyEnabled ? (dolbyAudioCodec ?? audioCodec) : audioCodec,
            width: width,
            height: height,
            fps: fps,
            videoBitrate: videoBitrate,
            audioBitrate: isDolbyEnabled ? (dolbyAudioBitrate ?? audioBitrate) : audioBitrate,
            videoSegmentBase: videoSegmentBase,
            audioSegmentBase: isDolbyEnabled ? (dolbyAudioSegmentBase ?? audioSegmentBase) :
                audioSegmentBase,
            dolbyAudioURL: dolbyCandidates.first,
            dolbyAudioURLCandidates: dolbyCandidates,
            originalDolbyAudioURLs: originalDolbyAudioURLs,
            dolbyAudioCodec: dolbyAudioCodec,
            dolbyAudioBitrate: dolbyAudioBitrate,
            dolbyAudioSegmentBase: dolbyAudioSegmentBase,
            isDolbyEnabled: isDolbyEnabled
        )
    }
}

struct VideoQualityOption: Identifiable, Equatable {
    let id: Int
    let code: Int
    let label: String
}

// MARK: - 流选择器

class DashStreamSelector {
    enum CodecPriority: Int {
        case hevc = 0 // hev1 / hvc1
        case avc = 1 // avc1
        case av1 = 2 // av01
        case unknown = 999
    }

    // MARK: - 获取编码格式优先级

    static func getCodecPriority(_ codecString: String) -> CodecPriority {
        if codecString.contains("hev1") || codecString.contains("hvc1") {
            return .hevc
        } else if codecString.contains("avc1") {
            return .avc
        } else if codecString.contains("av01") {
            return .av1
        }
        return .unknown
    }

    // MARK: - 选择最优视频流（HEVC 优先 + 最高画质）

    static func selectBestVideoStream(from videos: [DASHVideo]) -> DASHVideo? {
        // 按优先级排序
        let sorted = videos.sorted { video1, video2 in
            let priority1 = getCodecPriority(video1.codecs)
            let priority2 = getCodecPriority(video2.codecs)

            if priority1.rawValue != priority2.rawValue {
                return priority1.rawValue < priority2.rawValue
            }

            // 同编码格式下，按码率降序（更高质量）
            return video1.bandwidth > video2.bandwidth
        }

        return sorted.first
    }

    static func qualityLabel(for code: Int) -> String {
        switch code {
        case 6: return "240P"
        case 16: return "360P"
        case 32: return "480P"
        case 64: return "720P"
        case 80: return "1080P"
        case 100: return "智能修复"
        case 112: return "1080P+"
        case 116: return "1080P60"
        case 120: return "4K"
        case 125: return "HDR"
        case 126: return "杜比视界"
        case 127: return "8K超高清"
        case 129: return "HDR真彩"
        default: return "\(code)P"
        }
    }

    static func resolvePreferredQualityCode(
        from availableCodes: [Int],
        preferred: PreferredVideoQuality
    ) -> Int? {
        let order = PreferredVideoQuality.allCases.map(\.rawValue)
        let available = Set(availableCodes)

        guard let preferredIndex = order.firstIndex(of: preferred.rawValue) else {
            return availableCodes.max()
        }

        for code in order[preferredIndex...] where available.contains(code) {
            return code
        }

        for code in order[..<preferredIndex].reversed() where available.contains(code) {
            return code
        }

        return availableCodes.max()
    }

    private static func codecPriorityOrder(for preferred: PreferredCodecOption) -> [CodecPriority] {
        switch preferred {
        case .hevc:
            return [.hevc, .avc, .av1, .unknown]
        case .avc:
            return [.avc, .hevc, .av1, .unknown]
        case .av1:
            return [.av1, .hevc, .avc, .unknown]
        }
    }

    static func qualityOptions(from data: PlayUrlResponse) -> [VideoQualityOption] {
        let streamableCodes = Set(data.data.dash.video.map(\.id))
        let codes = data.data.acceptQuality.filter { streamableCodes.contains($0) }
        let fallbackCodes = data.data.acceptQuality.isEmpty
            ? Array(streamableCodes)
            : data.data.acceptQuality
        let resolvedCodes = codes.isEmpty ? fallbackCodes
            .filter { streamableCodes.contains($0) } : codes

        return resolvedCodes.map { code in
            let label = qualityLabel(for: code)
            return VideoQualityOption(id: code, code: code, label: label)
        }
    }

    static func selectVideoStream(
        from videos: [DASHVideo],
        qualityCode: Int,
        preferredCodec: PreferredCodecOption
    ) -> DASHVideo? {
        let filtered = videos.filter { $0.id == qualityCode }
        guard !filtered.isEmpty else { return nil }
        let codecOrder = codecPriorityOrder(for: preferredCodec)
        let sorted = filtered.sorted { video1, video2 in
            let priority1 = getCodecPriority(video1.codecs)
            let priority2 = getCodecPriority(video2.codecs)
            let order1 = codecOrder.firstIndex(of: priority1) ?? Int.max
            let order2 = codecOrder.firstIndex(of: priority2) ?? Int.max
            if order1 != order2 {
                return order1 < order2
            }
            return video1.bandwidth > video2.bandwidth
        }
        return sorted.first
    }

    // MARK: - 选择最优音频流（最高码率）

    static func selectBestAudioStream(from audios: [DASHAudio]) -> DASHAudio? {
        return audios.max { $0.bandwidth < $1.bandwidth }
    }

    // MARK: - 组合最优 DASH 流

    static func selectOptimalStream(from data: PlayUrlResponse) -> DashStream? {
        guard let video = selectBestVideoStream(from: data.data.dash.video),
              let audio = selectBestAudioStream(from: data.data.dash.audio)
        else {
            return nil
        }

        let fps = frameRate(from: video.frameRate)

        return makeStream(
            video: video,
            audio: audio,
            qualityCode: video.id,
            videoCodec: video.codecs,
            audioCodec: audio.codecs,
            width: video.width,
            height: video.height,
            fps: fps,
            videoBitrate: video.bandwidth,
            audioBitrate: audio.bandwidth,
            videoSegmentBase: video.segmentBase,
            audioSegmentBase: audio.segmentBase,
            dolbyAudio: data.data.dash.dolby?.audio?.first
        )
    }

    static func selectStream(
        from data: PlayUrlResponse,
        qualityCode: Int,
        preferredCodec: PreferredCodecOption = .hevc
    ) -> DashStream? {
        guard let video = selectVideoStream(
            from: data.data.dash.video,
            qualityCode: qualityCode,
            preferredCodec: preferredCodec
        ),
            let audio = selectBestAudioStream(from: data.data.dash.audio)
        else {
            return nil
        }

        let fps = frameRate(from: video.frameRate)

        return makeStream(
            video: video,
            audio: audio,
            qualityCode: video.id,
            videoCodec: video.codecs,
            audioCodec: audio.codecs,
            width: video.width,
            height: video.height,
            fps: fps,
            videoBitrate: video.bandwidth,
            audioBitrate: audio.bandwidth,
            videoSegmentBase: video.segmentBase,
            audioSegmentBase: audio.segmentBase,
            dolbyAudio: data.data.dash.dolby?.audio?.first
        )
    }

    private static func makeStream(
        video: DASHVideo,
        audio: DASHAudio,
        qualityCode: Int,
        videoCodec: String,
        audioCodec: String,
        width: Int,
        height: Int,
        fps: Double,
        videoBitrate: Int,
        audioBitrate: Int,
        videoSegmentBase: DASHSegmentBase?,
        audioSegmentBase: DASHSegmentBase?,
        dolbyAudio: DASHAudio?
    ) -> DashStream? {
        guard let videoPrimary = URL(string: video.baseUrl),
              let audioPrimary = URL(string: audio.baseUrl)
        else {
            return nil
        }
        let videoBackups = (video.backupUrl ?? []).compactMap(URL.init(string:))
        let audioBackups = (audio.backupUrl ?? []).compactMap(URL.init(string:))
        let route = AudioVideoSettingsStore.load().playbackCDNRoute
        let videoCandidates = PlaybackCDNPlanner.candidates(
            primary: videoPrimary,
            backups: videoBackups,
            route: route
        )
        let audioCandidates = PlaybackCDNPlanner.candidates(
            primary: audioPrimary,
            backups: audioBackups,
            route: route
        )
        let dolbyPrimary = dolbyAudio.flatMap { URL(string: $0.baseUrl) }
        let dolbyBackups = dolbyAudio?.backupUrl?.compactMap(URL.init(string:)) ?? []
        let dolbyOriginalURLs = dolbyPrimary.map { [$0] + dolbyBackups } ?? []
        let dolbyCandidates = dolbyPrimary.map {
            PlaybackCDNPlanner.candidates(primary: $0, backups: dolbyBackups, route: route)
        } ?? []
        guard let videoURL = videoCandidates.first,
              let audioURL = audioCandidates.first else { return nil }

        PlaybackCDNProbeURLStore.shared
            .update([videoPrimary] + videoBackups + [audioPrimary] + audioBackups)
        if route == .automatic {
            let originalURLs = [videoPrimary] + videoBackups + [audioPrimary] + audioBackups
            Task { @MainActor in
                PlaybackCDNAutoTestCoordinator.shared.scheduleAfterFirstVideoIfNeeded(
                    primaryURL: videoPrimary,
                    playbackURLs: originalURLs,
                    validity: AudioVideoSettingsStore.load().cdnConnectivityTestValidity
                )
            }
        }
        return DashStream(
            videoURL: videoURL,
            audioURL: audioURL,
            videoURLCandidates: videoCandidates,
            audioURLCandidates: audioCandidates,
            originalVideoURLs: [videoPrimary] + videoBackups,
            originalAudioURLs: [audioPrimary] + audioBackups,
            qualityCode: qualityCode,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            width: width,
            height: height,
            fps: fps,
            videoBitrate: videoBitrate,
            audioBitrate: audioBitrate,
            videoSegmentBase: videoSegmentBase,
            audioSegmentBase: audioSegmentBase,
            dolbyAudioURL: dolbyCandidates.first,
            dolbyAudioURLCandidates: dolbyCandidates,
            originalDolbyAudioURLs: dolbyOriginalURLs,
            dolbyAudioCodec: dolbyAudio?.codecs,
            dolbyAudioBitrate: dolbyAudio?.bandwidth,
            dolbyAudioSegmentBase: dolbyAudio?.segmentBase,
            isDolbyEnabled: false
        )
    }

    private static func frameRate(from value: String) -> Double {
        let parts = value.split(separator: "/", maxSplits: 1)
        if parts.count == 2,
           let numerator = Double(parts[0]),
           let denominator = Double(parts[1]),
           denominator > 0
        {
            return numerator / denominator
        }
        return Double(value) ?? 30
    }
}
