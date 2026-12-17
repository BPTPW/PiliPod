#if DEBUG
    import SwiftUI

    /// 仅供 Xcode 画布使用。图片由 SharedRemoteImageStore 从资源目录读取。
    enum PreviewSamples {
        nonisolated static let isActive = ProcessInfo.processInfo
            .environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        static let cover = "https://preview.invalid/cover"
        static let avatar = "https://preview.invalid/avatar"
        static let author = "沿途放映室"
        static let titles = [
            "清晨五点的城市，沿着海岸线等一场日出",
            "山间散步｜雨后的声音",
            "用一台相机记录四季变化，从取景到调色的完整过程",
            "夜色下的街道",
            "拍摄手记：如何整理旅途中的素材",
            "周末出发，寻找城市里的绿色角落",
        ]
        static let videos = titles.enumerated().map { index, title in
            VideoItem(
                bvid: "BV1Preview0\(index)", cid: index + 1, cover: cover, title: title,
                playCount: "12.3万", danmakuCount: "863", uploader: author,
                duration: 620 + index * 32, progressSeconds: index.isMultiple(of: 2) ? 125 : nil,
                publishTimeText: "3 小时前", bottomRcmdReasonText: index == 0 ? "热门" : nil
            )
        }

        static let rooms = titles.enumerated().map { index, title in
            LiveCardModel(
                roomId: "\(index + 1)", uid: index + 1, title: title, coverURL: cover,
                onlineCount: "1.2万", anchorName: author, faceURL: avatar,
                areaName: "户外", badgeText: "直播中", link: nil
            )
        }

        static let pages = titles.enumerated().map { index, title in
            VideoPageListItem(
                cid: index + 1,
                page: index + 1,
                part: title,
                duration: 236,
                firstFrame: cover
            )
        }

        static let folders = ["默认收藏夹", "摄影与后期", "旅行灵感", "音乐现场"].enumerated().map { index, title in
            FavoriteFolderItem(
                id: Int64(index + 1), fid: Int64(index + 1), mid: 1, attr: [2, 1, 0, 0][index],
                title: title, favState: 0, mediaCount: 26 + index, cover: index == 3 ? nil : cover
            )
        }

        static let sessions = [author, "风景收集员"].enumerated().map { index, name in
            var session = Bilibili_Im_Type_SessionInfo()
            session.talkerID = UInt64(index + 1)
            session.sessionType = 1
            session.accountInfo.name = name
            session.accountInfo.picURL = avatar
            session.lastMsg.content = "明天一起去拍日出吗？"
            session.lastMsg.timestamp = 1_780_000_000
            session.unreadCount = index == 0 ? 3 : 0
            return PrivateMessageSession(session: session)
        }

        static let dynamics = [true, false].map { hasVideo in
            UserSpaceDynamicItem(
                id: hasVideo ? "1" : "2", type: hasVideo ? "DYNAMIC_TYPE_AV" : "DYNAMIC_TYPE_DRAW",
                author: .init(mid: 1, name: author, nicknameColor: nil, faceURL: avatar,
                              publishTime: "2 小时前", publishTimestamp: nil),
                opusTitle: nil,
                richText: [
                    .init(
                        id: UUID(),
                        kind: .topic,
                        text: "#沿途风景# ",
                        url: nil,
                        emojiURL: nil,
                        rid: nil
                    ),
                    .init(id: UUID(), kind: .text, text: "这次带上相机，和大家分享一路上的风景。",
                          url: nil, emojiURL: nil, rid: nil),
                ],
                images: hasVideo ? [] : (1 ... 3).map { .init(
                    url: "\(cover)/\($0)",
                    width: 640,
                    height: 360
                ) },
                video: hasVideo ? .init(
                    bvid: videos[0].bvid,
                    aid: 1,
                    title: titles[0],
                    coverURL: cover,
                    description: nil,
                    duration: 620,
                    playCount: 12345,
                    danmakuCount: 122,
                    likeCount: 350
                ) : nil,
                live: nil, previewCard: nil,
                statistics: .init(like: 128, reply: 32, forward: 5, likeActive: hasVideo),
                commentTarget: .init(commentID: "1", resourceID: "1", type: 1), original: nil
            )
        }
    }
#endif

#if DEBUG
    extension PreviewSamples {
        static let stream = DashStream(
            videoURL: URL(filePath: "/preview/video"), audioURL: URL(filePath: "/preview/audio"),
            videoURLCandidates: [], audioURLCandidates: [], originalVideoURLs: [],
            originalAudioURLs: [],
            qualityCode: 80, videoCodec: "avc1", audioCodec: "mp4a", width: 1920, height: 1080,
            fps: 30, videoBitrate: 4_000_000, audioBitrate: 192_000, videoSegmentBase: nil,
            audioSegmentBase: nil
        )
        static let detail = VideoDetailData(
            aid: 1, bvid: videos[0].bvid, cid: 1, title: titles[0],
            desc: "从清晨的第一班车出发，记录海边日出的光影变化。", duration: 620,
            owner: .init(title: nil, mid: 1, name: author, face: avatar), staff: nil,
            pages: pages.map { .init(
                cid: $0.cid,
                page: $0.page,
                part: $0.part,
                duration: $0.duration
            ) },
            pic: cover, videos: pages.count, copyright: 1, pubdate: 1_780_000_000, descV2: nil,
            stat: .init(
                view: 123_456,
                danmaku: 863,
                reply: 128,
                favorite: 521,
                coin: 345,
                share: 98,
                like: 2400
            )
        )
        static let danmaku = ["早上好！", "这个镜头好美", "背景音乐很适合这里"].enumerated().map { index, text in
            var element = Bilibili_Community_Service_Dm_V1_DanmakuElem()
            element.id = Int64(index + 1)
            element.mode = index == 2 ? 4 : 5
            element.fontsize = 25
            element.color = index == 1 ? 0xFFCC66 : 0xFFFFFF
            element.content = text
            return element
        }

        static let segments = [
            ProgressSegment(start: 0.1, end: 0.2, color: .green),
            ProgressSegment(start: 0.6, end: 0.66, color: .orange),
        ]
        static let skipSegments = [
            SkipSegment(segment: [32, 65], cid: "1", segmentID: "1", category: "sponsor",
                        actionType: "skip", locked: 0, votes: 12, videoDuration: 620,
                        description: nil),
            SkipSegment(segment: [580, 610], cid: "1", segmentID: "2", category: "outro",
                        actionType: "skip", locked: 0, votes: 8, videoDuration: 620,
                        description: nil),
        ]
    }
#endif
