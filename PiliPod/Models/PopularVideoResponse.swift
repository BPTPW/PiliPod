import Foundation

struct PopularVideoResponse: Codable {
    let code: Int
    let message: String?
    let ttl: Int?
    let data: PopularVideoData?
}

struct PopularVideoData: Codable {
    let list: [PopularVideo]
    let noMore: Bool

    enum CodingKeys: String, CodingKey {
        case list
        case noMore = "no_more"
    }
}

struct PopularVideo: Codable {
    let bvid: String
    let cid: Int?
    let title: String
    let pic: String
    let duration: Int
    let pubdate: Int?
    let owner: Owner
    let stat: Stat
}

extension VideoItem {
    init(from popularVideo: PopularVideo) {
        bvid = popularVideo.bvid
        cid = popularVideo.cid
        cover = popularVideo.pic.replacingOccurrences(of: "http://", with: "https://")
        title = popularVideo.title
        playCount = Self.formatCount(popularVideo.stat.view)
        danmakuCount = Self.formatCount(popularVideo.stat.danmaku)
        uploader = popularVideo.owner.name
        duration = popularVideo.duration
        progressSeconds = nil
        publishTimeText = Self.formatTimestamp(popularVideo.pubdate)
        bottomRcmdReasonText = nil
    }
}
