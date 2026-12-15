//
//  VideoItem.swift
//  PiliPod
//
//  Created by co on 2026/5/21.
//

import Foundation

struct VideoItem: Identifiable, Hashable {
    var id: String { bvid }
    let bvid: String
    let cid: Int?
    let cover: String
    let title: String
    let playCount: String
    let danmakuCount: String
    let uploader: String
    let duration: Int
    let progressSeconds: Int?
    let publishTimeText: String
    let bottomRcmdReasonText: String?

    var durationFormatted: String {
        let h = duration / 3600
        let m = (duration % 3600) / 60
        let s = duration % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }
}

extension VideoItem {
    init(from video: RecommendVideo) {
        bvid = video.bvid

        cid = nil

        cover = video.pic.replacingOccurrences(
            of: "http://",
            with: "https://"
        )

        title = video.title

        playCount = Self.formatCount(video.stat.view)

        danmakuCount = Self.formatCount(video.stat.danmaku)

        uploader = video.owner.name

        duration = video.duration
        progressSeconds = nil

        publishTimeText = Self.formatTimestamp(video.pubdate)
        bottomRcmdReasonText = nil
    }

    init(from video: RelatedVideo) {
        bvid = video.bvid

        cid = nil

        cover = video.pic.replacingOccurrences(
            of: "http://",
            with: "https://"
        )

        title = video.title

        playCount = Self.formatCount(video.stat.view)

        danmakuCount = Self.formatCount(video.stat.danmaku)

        uploader = video.owner.name

        duration = video.duration
        progressSeconds = nil

        publishTimeText = Self.formatTimestamp(video.pubdate)
        bottomRcmdReasonText = nil
    }

    init(from history: HistoryItem) {
        let historyDetail = history.history
        let fallbackAid = history.kid ?? historyDetail?.oid ?? 0
        let resolvedBvid = historyDetail?.bvid?.isEmpty == false
            ? historyDetail?.bvid
            : "av\(fallbackAid)"

        bvid = resolvedBvid ?? "av\(fallbackAid)"
        cid = historyDetail?.cid
        cover = (history.cover ?? "").replacingOccurrences(of: "http://", with: "https://")
        title = history.title ?? history.longTitle ?? history.showTitle ?? ""
        playCount = "--"
        danmakuCount = "--"
        uploader = history.authorName ?? ""
        duration = history.duration ?? max(history.progress ?? 0, 0)
        progressSeconds = history.progress
        publishTimeText = Self.formatHistoryTimestamp(history.viewAt)
        bottomRcmdReasonText = history.badge
    }

    static func formatCount(_ count: Int) -> String {
        count.formatted(
            .number
                .notation(.compactName)
                .precision(.fractionLength(0 ... 1))
        )
    }

    static func formatTimestamp(_ timestamp: Int?) -> String {
        guard let timestamp else {
            return "--"
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current

        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }

    static func formatHistoryTimestamp(_ timestamp: Int?) -> String {
        guard let timestamp else {
            return "--"
        }

        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let calendar = Calendar.current
        let now = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current

        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            formatter.dateFormat = "MM-dd HH:mm"
        } else {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
        }

        return formatter.string(from: date)
    }
}
