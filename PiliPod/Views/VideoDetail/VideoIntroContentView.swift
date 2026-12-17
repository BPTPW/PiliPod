import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

struct IntroTabDisplayModel: Equatable {
    let aid: Int
    let bvid: String
    let ownerMid: Int
    let ownerFace: String
    let ownerName: String
    let ownerFollowerCount: Int?
    let ownerArchiveCount: Int?
    let creators: [VideoOwner]
    let creatorNicknameColors: [Int: String]
    let creatorFollowing: [Int: Bool]
    let pendingCreatorFollows: Set<Int>

    var isOwnerFollowing: Bool { creatorFollowing[ownerMid] == true }

    let fullSegmentBanner: String?
    let fullSegmentBannerCategoryRawValue: String?
    let title: String
    let viewCount: Int
    let danmakuCount: Int
    let pubdate: Int
    let onlineTotal: String?
    let isExpanded: Bool
    let introDescriptionText: AttributedString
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
    let currentPageCID: Int
    let currentPageTitle: String
    let videoPages: [VideoPageListItem]
    let relatedIsLoading: Bool
    let relatedError: String?
    let relatedVideos: [VideoItem]
}

struct IntroTabContentView: View, Equatable {
    let model: IntroTabDisplayModel
    let namespace: Namespace.ID
    let onOpenOwner: (Int, Int?) -> Void
    let onLoadCreatorCard: (Int) async -> Void
    let onToggleFollow: (Int) async -> Bool
    let onToggleExpand: () -> Void
    let onOpenIntroLink: (URL) -> OpenURLAction.Result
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
    let onOpenPageDrawer: () -> Void
    let onSelectPage: (VideoPageListItem) -> Void
    let onStripDragStateChange: (Bool) -> Void
    let onOpenRelatedVideo: (VideoItem) -> Void

    static func == (lhs: IntroTabContentView, rhs: IntroTabContentView) -> Bool {
        lhs.model == rhs.model
    }

    private var hasIntroDescription: Bool {
        !model.introDescriptionText.characters.isEmpty
    }

    private var fullSegmentBannerColor: Color {
        guard let rawValue = model.fullSegmentBannerCategoryRawValue,
              let banner = fullSegmentBannerInfo(for: rawValue)
        else {
            return .mint
        }
        return banner.color
    }

    private var showsVideoPages: Bool {
        model.videoPages.count > 1
    }

    private var stripDragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { _ in onStripDragStateChange(true) }
            .onEnded { _ in onStripDragStateChange(false) }
    }

    private func avatar(_ face: String) -> some View {
        CachedAsyncImage(url: URL(string: face)) { phase in
            if case let .success(image) = phase {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                Circle()
                    .fill(Color.gray)
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
    }

    private var creatorStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 24) {
                ForEach(model.creators, id: \.mid) { creator in
                    creatorItem(creator)
                        .task(id: creator.mid) { await onLoadCreatorCard(creator.mid) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .simultaneousGesture(stripDragGesture)
    }

    private func creatorItem(_ creator: VideoOwner) -> some View {
        Button {
            onOpenOwner(creator.mid, model.aid)
        } label: {
            HStack(spacing: 12) {
                avatar(creator.face)
                VStack(alignment: .leading, spacing: 2) {
                    Text(creator.name)
                        .font(.subheadline)
                        .foregroundStyle(Color
                            .vipNickname(model.creatorNicknameColors[creator.mid]))
                    if creator.mid == model.ownerMid {
                        Text("UP主")
                    } else if let role = creator.title {
                        Text(role)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            CreatorFollowBadge(name: creator.name, following: model.creatorFollowing[creator.mid]) {
                await onToggleFollow(creator.mid)
            }
            .offset(x: 21, y: -7)
        }
    }

    private var ownerRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                avatar(model.ownerFace)

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.ownerName)
                        .font(.subheadline)
                        .foregroundStyle(Color
                            .vipNickname(model.creatorNicknameColors[model.ownerMid]))
                    if let follower = model.ownerFollowerCount,
                       let archiveCount = model.ownerArchiveCount
                    {
                        Text("\(VideoItem.formatCount(follower))粉丝  \(archiveCount)视频")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("—粉丝  —视频")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onOpenOwner(model.ownerMid, model.aid)
            }

            HStack {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(model.isOwnerFollowing ? .followedBackground : Color("BiliPink"))
                        .animation(.smooth(duration: 0.1), value: model.isOwnerFollowing)

                    Button {
                        Task { _ = await onToggleFollow(model.ownerMid) }
                    } label: {
                        Text(model.isOwnerFollowing ? "已关注" : "关注")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(model.isOwnerFollowing ? .followedText : .white)
                    }
                    .disabled(model.pendingCreatorFollows.contains(model.ownerMid))
                    .frame(width: 65, height: 25)
                }
                .glassEffect(
                    .regular.interactive(),
                    in: .capsule
                )
                .frame(width: 65, height: 25)
            }
        }
    }

    var body: some View {
        VideoDetailScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.creators.count > 1 {
                    creatorStrip
                } else {
                    ownerRow
                        .task(id: model.ownerMid) { await onLoadCreatorCard(model.ownerMid) }
                }

                if let fullSegmentBanner = model.fullSegmentBanner {
                    Text(fullSegmentBanner)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .glassEffect(
                            .regular.tint(fullSegmentBannerColor),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }

                Text(model.title)
                    .font(.headline)
                    .lineLimit(model.isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .foregroundColor(.primary)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onToggleExpand()
                    }

                // 播放量/弹幕量/投稿时间/在线人数
                HStack(spacing: 10) {
                    Label(VideoItem.formatCount(model.viewCount), systemImage: "play.fill")
                    Label(
                        VideoItem.formatCount(model.danmakuCount),
                        systemImage: "text.bubble.fill"
                    )
                    Text(VideoItem.formatTimestamp(model.pubdate))
                    if let onlineTotal = model.onlineTotal,
                       !onlineTotal.isEmpty,
                       Date().timeIntervalSince1970 >= TimeInterval(model.pubdate)
                    {
                        Label("\(onlineTotal)人在看", systemImage: "person.2.fill")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .onTapGesture {
                    onToggleExpand()
                }

                if model.isExpanded {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(model.bvid)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onLongPressGesture {
                                #if canImport(UIKit)
                                    UIPasteboard.general.string = model.bvid
                                #endif
                            }

                        if hasIntroDescription {
                            Text(model.introDescriptionText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .tint(Color("BiliPink"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .environment(\.openURL, OpenURLAction { url in
                                    onOpenIntroLink(url)
                                })
                        }
                    }
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                VideoActionBar(
                    isLiked: model.isLiked,
                    isDisliked: model.isDisliked,
                    isCoined: model.isCoined,
                    userCoinCount: model.userCoinCount,
                    isFavorited: model.isFavorited,
                    isWatchLater: model.isWatchLater,
                    likeCount: model.likeCount,
                    coinCount: model.coinCount,
                    favoriteCount: model.favoriteCount,
                    shareCount: model.shareCount,
                    isLikeLoading: model.isLikeLoading,
                    isDislikeLoading: model.isDislikeLoading,
                    isCoinLoading: model.isCoinLoading,
                    isFavoriteRequesting: model.isFavoriteRequesting,
                    isWatchLaterRequesting: model.isWatchLaterRequesting,
                    onToggleLike: onToggleLike,
                    onTripleLike: onTripleLike,
                    onToggleDislike: onToggleDislike,
                    onCoin1: onCoin1,
                    onCoin2: onCoin2,
                    onToggleFavorite: onToggleFavorite,
                    onShare: onShare,
                    onShareWithTime: onShareWithTime,
                    onShareImage: onShareImage,
                    onLaterWatch: onLaterWatch
                )
                .padding(.top, 4)

                if showsVideoPages {
                    videoPageSection
                }

                if model.relatedIsLoading
                    || model.relatedError != nil
                    || !model.relatedVideos.isEmpty
                {
                    Divider()

                    if model.relatedIsLoading {
                        LazyVStack(spacing: 12) {
                            ForEach(0 ..< 6, id: \.self) { _ in
                                VideoCardSingleSkeletonView()
                            }
                        }
                        .padding(.top, 8)
                    } else if let error = model.relatedError, model.relatedVideos.isEmpty {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(model.relatedVideos) { item in
                                VideoCardSingleView(
                                    video: item,
                                    namespace: namespace,
                                    onTap: { onOpenRelatedVideo(item) }
                                )
                            }
                        }
                        .padding(.top, 8)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Color(.systemBackground))
    }

    private var videoPageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("视频选集")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(model.currentPageTitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 12)

                Button(action: onOpenPageDrawer) {
                    Text("共\(model.videoPages.count)集")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .glassEffect(
                    .regular.interactive(),
                    in: .capsule
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(model.videoPages) { page in
                        let isCurrent = page.cid == model.currentPageCID
                        Button {
                            onSelectPage(page)
                        } label: {
                            Text(page.part)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isCurrent ? Color("BiliPink") : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(width: 120, height: 36, alignment: .leading)
                                .padding(.horizontal, 14)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            .regular.interactive(),
                            in: .capsule
                        )
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
            .simultaneousGesture(stripDragGesture)
        }
        .padding(.top, 2)
    }
}

private struct CreatorFollowBadge: View {
    let name: String
    let following: Bool?
    let follow: () async -> Bool

    @State private var isSubmitting = false
    @State private var showsCheckmark = false

    var body: some View {
        if following == false || isSubmitting || showsCheckmark {
            Button {
                guard !isSubmitting, !showsCheckmark else { return }
                isSubmitting = true
                Task {
                    let succeeded = await follow()
                    isSubmitting = false
                    guard succeeded else { return }
                    withAnimation(.snappy(duration: 0.25)) {
                        showsCheckmark = true
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                    withAnimation(.easeOut(duration: 0.2)) {
                        showsCheckmark = false
                    }
                }
            } label: {
                Image(systemName: showsCheckmark ? "checkmark" : "plus")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .glassEffect(.regular.tint(Color("BiliPink")).interactive(), in: .circle)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsCheckmark ? Text("已关注") : Text("关注"))
            .accessibilityValue(Text(name))
            .disabled(isSubmitting || showsCheckmark)
            .transition(.scale.combined(with: .opacity))
        }
    }
}

#if DEBUG
#Preview {
    @Previewable @Namespace var namespace
    @Previewable @State var expanded = true
    let detail = PreviewSamples.detail
    IntroTabContentView(
        model: IntroTabDisplayModel(
            aid: detail.aid, bvid: detail.bvid, ownerMid: detail.owner.mid, ownerFace: detail.owner.face,
            ownerName: detail.owner.name, ownerFollowerCount: 123456, ownerArchiveCount: 89,
            creators: detail.creators, creatorNicknameColors: [:], creatorFollowing: [1: true],
            pendingCreatorFollows: [], fullSegmentBanner: nil, fullSegmentBannerCategoryRawValue: nil,
            title: detail.title, viewCount: detail.stat.view, danmakuCount: detail.stat.danmaku,
            pubdate: detail.pubdate, onlineTotal: "136", isExpanded: expanded,
            introDescriptionText: AttributedString(detail.desc),
            isLiked: true, isDisliked: false, isCoined: false, userCoinCount: 0,
            isFavorited: true, isWatchLater: false, likeCount: detail.stat.like, coinCount: detail.stat.coin,
            favoriteCount: detail.stat.favorite, shareCount: detail.stat.share,
            isLikeLoading: false, isDislikeLoading: false, isCoinLoading: false,
            isFavoriteRequesting: false, isWatchLaterRequesting: false,
            currentPageCID: detail.cid, currentPageTitle: detail.title, videoPages: PreviewSamples.pages,
            relatedIsLoading: false, relatedError: nil, relatedVideos: Array(PreviewSamples.videos.dropFirst())
        ),
        namespace: namespace, onOpenOwner: { _, _ in }, onLoadCreatorCard: { _ in },
        onToggleFollow: { _ in true }, onToggleExpand: { expanded.toggle() },
        onOpenIntroLink: { _ in .discarded }, onToggleLike: {},
        onTripleLike: { .init(isLiked: true, isCoined: true, isFavorited: true) },
        onToggleDislike: {}, onCoin1: {}, onCoin2: {}, onToggleFavorite: {},
        onShare: {}, onShareWithTime: {}, onShareImage: {}, onLaterWatch: {},
        onOpenPageDrawer: {}, onSelectPage: { _ in }, onStripDragStateChange: { _ in },
        onOpenRelatedVideo: { _ in }
    )
}
#endif
