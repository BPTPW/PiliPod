//
//  VideoCommentsTabView.swift
//  PiliPod
//
//  Created by Codex on 2026/5/28.
//

import SwiftUI

struct VideoCommentsTabView: View {
    let oid: Int64
    let commentType: Int
    let onOpenUserSpace: (Int) -> Void
    let allowsPosting: Bool
    let isEmbedded: Bool

    private let composerPresented: Binding<Bool>?
    private let onComposerDismissed: () -> Void

    init(
        aid: Int,
        onOpenUserSpace: @escaping (Int) -> Void,
        composerPresented: Binding<Bool>? = nil,
        onComposerDismissed: @escaping () -> Void = {}
    ) {
        self.init(
            oid: Int64(aid),
            commentType: 1,
            onOpenUserSpace: onOpenUserSpace,
            allowsPosting: true,
            isEmbedded: false,
            composerPresented: composerPresented,
            onComposerDismissed: onComposerDismissed
        )
    }

    init(
        oid: Int64,
        commentType: Int,
        onOpenUserSpace: @escaping (Int) -> Void,
        allowsPosting: Bool = true,
        isEmbedded: Bool = false,
        composerPresented: Binding<Bool>? = nil,
        onComposerDismissed: @escaping () -> Void = {}
    ) {
        self.oid = oid
        self.commentType = commentType
        self.onOpenUserSpace = onOpenUserSpace
        self.allowsPosting = allowsPosting
        self.isEmbedded = isEmbedded
        self.composerPresented = composerPresented
        self.onComposerDismissed = onComposerDismissed
    }

    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorText: String?
    @State private var comments: [CommentItem] = []
    @State private var hasLoaded = false
    @State private var nextCursor: Int64 = 0
    @State private var hasMore = true
    @State private var detailRootComment: CommentItem?
    @State private var detailReplies: [CommentItem] = []
    @State private var detailIsLoading = false
    @State private var detailErrorText: String?
    @State private var detailNextCursor: Int64 = 0
    @State private var detailHasMore = true
    @State private var detailIsLoadingMore = false
    @State private var localComposerPresented = false
    private var composerPresentation: Binding<Bool> {
        composerPresented ?? $localComposerPresented
    }
    @State private var composerDetent: PresentationDetent = .fraction(0.5)
    @State private var composerContext: ComposerContext = .mainComment

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let root = detailRootComment {
                detailListView(root: root)
            } else if isEmbedded {
                mainContent
            } else {
                VideoDetailScrollView { mainContent }
            }

            if allowsPosting { Button {
                composerContext = defaultComposerContext
                composerDetent = .fraction(0.5)
                composerPresentation.wrappedValue = true
            } label: {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .padding(10)
                    .glassEffect(
                        .regular.interactive(),
                        in: Circle()
                    )
            }
            .tint(.primary)
            .padding(.trailing, 24)
            .padding(.bottom, 24)
            }
        }
        .sheet(isPresented: Binding(
            get: { allowsPosting && composerPresentation.wrappedValue },
            set: { composerPresentation.wrappedValue = $0 }
        ), onDismiss: onComposerDismissed) {
            CommentComposerSheet(
                aid: Int(oid),
                titleText: composerContext.titleText,
                placeholderText: composerContext.placeholderText,
                rootRpid: composerContext.rootRpid,
                parentRpid: composerContext.parentRpid,
                onDismiss: { composerPresentation.wrappedValue = false },
                onEmotePanelVisibilityChanged: { shown in
                    composerDetent = shown ? .fraction(0.78) : .fraction(0.5)
                },
                onPosted: {
                    Task { @MainActor in
                        await refreshCommentsAfterPosting()
                    }
                }
            )
            .presentationDetents([.fraction(0.5), .fraction(0.78)], selection: $composerDetent)
            .presentationDragIndicator(.visible)
        }
        .task(id: oid) {
            guard oid > 0 else { return }
            hasLoaded = false
            hasMore = true
            nextCursor = 0
            comments = []
            resetDetailMode()
            await loadComments()
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text("评论加载中…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 24)
        } else if let errorText {
            VStack(alignment: .leading, spacing: 8) {
                Text("评论加载失败")
                    .font(.subheadline.weight(.semibold))
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
        } else if comments.isEmpty {
            Text("暂无评论")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
        } else {
            LazyVStack(spacing: 0) { mainCommentRows }
        }
    }

    @ViewBuilder
    private var mainCommentRows: some View {
        ForEach(comments) { item in
            CommentCardView(
                comment: item,
                onTapAvatar: onOpenUserSpace,
                onTapReplyUser: onOpenUserSpace,
                onTapComment: { tapped in
                    Task { @MainActor in await openDetailMode(with: tapped) }
                },
                onTapLike: { tapped in
                    Task { @MainActor in await toggleLike(for: tapped) }
                },
                onTapDislike: { tapped in
                    Task { @MainActor in await toggleDislike(for: tapped) }
                }
            )
            .padding(.horizontal, 16)
            .overlay(alignment: .bottom) {
                if !isEmbedded { Divider().padding(.leading, 16) }
            }
        }
        if hasMore {
            HStack(spacing: 8) {
                if isLoadingMore { ProgressView() }
                Text(isLoadingMore ? "加载更多评论中…" : "上拉加载更多")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 12)
            .onAppear { Task { @MainActor in await loadMoreCommentsIfNeeded() } }
        }
    }

    private var defaultComposerContext: ComposerContext {
        if let root = detailRootComment {
            return .replyToRoot(root)
        }
        return .mainComment
    }

    @ViewBuilder
    private func detailListView(root: CommentItem) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    resetDetailMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("返回")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if detailIsLoading {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("正在加载全部回复…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 20)
            } else if let detailErrorText {
                VStack(alignment: .leading, spacing: 8) {
                    Text("回复加载失败")
                        .font(.subheadline.weight(.semibold))
                    Text(detailErrorText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
            } else {
                let rootOnly = CommentItem(
                    avatarURL: root.avatarURL,
                    mid: root.mid,
                    rpid: root.rpid,
                    username: root.username,
                    nicknameColor: root.nicknameColor,
                    level: root.level,
                    timeText: root.timeText,
                    ipLocation: root.ipLocation,
                    content: root.content,
                    emotes: root.emotes,
                    pictures: root.pictures,
                    likeCount: root.likeCount,
                    dislikeCount: root.dislikeCount,
                    isLiked: root.isLiked,
                    isDisliked: root.isDisliked,
                    isUpLikedByAuthor: root.isUpLikedByAuthor,
                    replies: [],
                    replyCount: 0
                )

                detailScrollContainer {
                    CommentCardView(
                        comment: rootOnly,
                        onTapAvatar: onOpenUserSpace,
                        onTapReplyUser: onOpenUserSpace,
                        onTapLike: { tapped in
                            Task { @MainActor in
                                await toggleLike(for: tapped)
                            }
                        },
                        onTapDislike: { tapped in
                            Task { @MainActor in
                                await toggleDislike(for: tapped)
                            }
                        }
                    )
                    .listRowInsets(.horizontal, 16)

                    Text("相关评论")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                        .listRowSeparator(.hidden)

                    ForEach(detailReplies) { reply in
                        CommentCardView(
                            comment: reply,
                            onTapAvatar: onOpenUserSpace,
                            onTapReplyUser: onOpenUserSpace,
                            onTapComment: { tapped in
                                composerContext = .replyToChild(root: root, reply: tapped)
                                composerDetent = .fraction(0.5)
                                composerPresentation.wrappedValue = true
                            },
                            onTapLike: { tapped in
                                Task { @MainActor in
                                    await toggleLike(for: tapped)
                                }
                            },
                            onTapDislike: { tapped in
                                Task { @MainActor in
                                    await toggleDislike(for: tapped)
                                }
                            }
                        )
                    }
                    .listRowInsets(.horizontal, 16)

                    if detailHasMore {
                        HStack(spacing: 8) {
                            if detailIsLoadingMore {
                                ProgressView()
                            }
                            Text(detailIsLoadingMore ? "加载更多回复中…" : "上拉加载更多回复")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                        .listRowSeparator(.hidden)
                        .onAppear {
                            Task { @MainActor in
                                await loadMoreDetailRepliesIfNeeded()
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func detailScrollContainer<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        let content = rows()
        if isEmbedded {
            List { content }
                .listStyle(.plain)
        } else {
            VideoDetailScrollView {
                LazyVStack(spacing: 0) { content }
                    .padding(.horizontal, 16)
            }
        }
    }

    @MainActor
    private func loadComments() async {
        #if DEBUG
            if PreviewSamples.isActive {
                comments = PreviewSamples.comments
                hasMore = false
                hasLoaded = true
                return
            }
        #endif
        isLoading = true
        errorText = nil
        defer { isLoading = false }

        do {
            let reply = try await BiliAPI.shared.fetchVideoCommentMainList(
                oid: oid,
                type: commentType
            )
            comments = reply.replies.map { toCommentItem($0) }
            nextCursor = reply.cursor.next
            hasMore = !reply.cursor.isEnd && !reply.replies.isEmpty
            hasLoaded = true
        } catch {
            ErrorLogService.record(error, context: "加载评论")
            errorText = error.localizedDescription
            print("[Comments] load failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func loadMoreCommentsIfNeeded() async {
        guard hasLoaded, hasMore, !isLoadingMore, oid > 0 else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let reply = try await BiliAPI.shared.fetchVideoCommentMainList(
                oid: oid,
                type: commentType,
                next: nextCursor
            )
            let appended = reply.replies.map { toCommentItem($0) }
            comments.append(contentsOf: appended)
            nextCursor = reply.cursor.next
            hasMore = !reply.cursor.isEnd && !reply.replies.isEmpty
        } catch {
            ErrorLogService.record(error, context: "加载更多评论")
            print("[Comments] load more failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func openDetailMode(with comment: CommentItem) async {
        #if DEBUG
            if PreviewSamples.isActive {
                detailRootComment = comment
                detailReplies = PreviewSamples.comments.filter { $0.rpid != comment.rpid }
                detailHasMore = false
                return
            }
        #endif
        guard comment.rpid > 0 else { return }
        detailRootComment = comment
        detailReplies = []
        detailErrorText = nil
        detailNextCursor = 0
        detailHasMore = true
        detailIsLoading = true
        defer { detailIsLoading = false }

        do {
            let response = try await BiliAPI.shared.fetchVideoCommentDetailList(
                oid: oid,
                type: commentType,
                rootRpid: Int64(comment.rpid),
                next: 0
            )
            detailRootComment = toCommentItem(response.root)
            detailReplies = response.root.replies.map { toCommentItem($0) }
            detailNextCursor = response.cursor.next
            detailHasMore = !response.cursor.isEnd && !response.root.replies.isEmpty
        } catch {
            ErrorLogService.record(error, context: "加载评论详情")
            detailErrorText = error.localizedDescription
        }
    }

    @MainActor
    private func loadMoreDetailRepliesIfNeeded() async {
        guard let root = detailRootComment,
              root.rpid > 0,
              detailHasMore,
              !detailIsLoadingMore,
              oid > 0 else { return }
        detailIsLoadingMore = true
        defer { detailIsLoadingMore = false }

        do {
            let response = try await BiliAPI.shared.fetchVideoCommentDetailList(
                oid: oid,
                type: commentType,
                rootRpid: Int64(root.rpid),
                next: detailNextCursor
            )
            let appended = response.root.replies.map { toCommentItem($0) }
            detailReplies.append(contentsOf: appended)
            detailNextCursor = response.cursor.next
            detailHasMore = !response.cursor.isEnd && !response.root.replies.isEmpty
        } catch {
            return
        }
    }

    @MainActor
    private func resetDetailMode() {
        detailRootComment = nil
        detailReplies = []
        detailErrorText = nil
        detailNextCursor = 0
        detailHasMore = true
        detailIsLoadingMore = false
        detailIsLoading = false
    }

    @MainActor
    private func refreshCommentsAfterPosting() async {
        try? await Task.sleep(for: .milliseconds(450))

        if let root = detailRootComment {
            let currentRootRpid = root.rpid
            hasLoaded = false
            hasMore = true
            nextCursor = 0
            comments = []
            await loadComments()

            if let refreshedRoot = comments.first(where: { $0.rpid == currentRootRpid }) {
                await openDetailMode(with: refreshedRoot)
            } else {
                await openDetailMode(with: root)
            }
        } else {
            hasLoaded = false
            hasMore = true
            nextCursor = 0
            comments = []
            await loadComments()
        }
    }

    private func toCommentItem(_ reply: Bilibili_Main_Community_Reply_V1_ReplyInfo) -> CommentItem {
        let childReplies = reply.replies.prefix(2).map { child in
            CommentReplyItem(
                mid: child.mid > 0 ? Int(child.mid) : nil,
                username: child.member.name.isEmpty ? "匿名用户" : child.member.name,
                content: child.content.message,
                emotes: child.content.emote.mapValues { emote in
                    CommentEmote(
                        text: emote.text,
                        url: normalizedHTTPSURLString(emote.gifURL.isEmpty ? emote.url : emote
                            .gifURL)
                    )
                }
            )
        }

        let level: Int?
        if reply.memberV2.hasBasic {
            level = Int(exactly: reply.memberV2.basic.level)
        } else {
            level = reply.hasMember ? Int(exactly: reply.member.level) : nil
        }

        let vip = reply.memberV2.vip
        let nicknameColor: String?
        if reply.memberV2.hasVip, !vip.nicknameColor.isEmpty {
            nicknameColor = vip.status == 1 ? vip.nicknameColor : nil
        } else {
            nicknameColor = reply.member.vipStatus == 1 ? reply.member.vipNicknameColor : nil
        }

        return CommentItem(
            avatarURL: reply.member.face
                .isEmpty ? nil : normalizedHTTPSURLString(reply.member.face),
            mid: Int(reply.mid),
            rpid: Int(reply.id),
            username: reply.member.name.isEmpty ? "匿名用户" : reply.member.name,
            nicknameColor: nicknameColor,
            level: level,
            timeText: formatTimestamp(reply.ctime),
            ipLocation: IPLocation.displayName(reply.replyControl.location),
            content: reply.content.message,
            emotes: reply.content.emote.mapValues { emote in
                CommentEmote(
                    text: emote.text,
                    url: normalizedHTTPSURLString(emote.gifURL.isEmpty ? emote.url : emote.gifURL)
                )
            },
            pictures: reply.content.pictures.map { picture in
                CommentPicture(
                    url: normalizedHTTPSURLString(picture.imgSrc),
                    width: picture.imgWidth,
                    height: picture.imgHeight
                )
            },
            likeCount: Int(reply.like),
            dislikeCount: 0,
            isLiked: reply.replyControl.action == 1,
            isDisliked: reply.replyControl.action == 2,
            isUpLikedByAuthor: reply.replyControl.upLike,
            replies: Array(childReplies),
            replyCount: Int(reply.count)
        )
    }

    @MainActor
    private func toggleLike(for comment: CommentItem) async {
        guard comment.rpid > 0 else { return }
        let willLike = !comment.isLiked
        do {
            try await BiliAPI.shared.likeComment(
                oid: Int(oid),
                rpid: comment.rpid,
                isCancel: !willLike,
                type: commentType
            )
            applyCommentState(
                rpid: comment.rpid,
                mutate: { item in
                    if willLike {
                        item.isLiked = true
                        item.likeCount += 1
                        if item.isDisliked {
                            item.isDisliked = false
                            item.dislikeCount = max(0, item.dislikeCount - 1)
                        }
                    } else {
                        item.isLiked = false
                        item.likeCount = max(0, item.likeCount - 1)
                    }
                }
            )
        } catch {
            ErrorLogService.record(error, context: "点赞评论")
            print("[Comments] like failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func toggleDislike(for comment: CommentItem) async {
        guard comment.rpid > 0 else { return }
        let willDislike = !comment.isDisliked
        do {
            try await BiliAPI.shared.hateComment(
                oid: Int(oid),
                rpid: comment.rpid,
                isCancel: !willDislike,
                type: commentType
            )
            applyCommentState(
                rpid: comment.rpid,
                mutate: { item in
                    if willDislike {
                        item.isDisliked = true
                        item.dislikeCount += 1
                        if item.isLiked {
                            item.isLiked = false
                            item.likeCount = max(0, item.likeCount - 1)
                        }
                    } else {
                        item.isDisliked = false
                        item.dislikeCount = max(0, item.dislikeCount - 1)
                    }
                }
            )
        } catch {
            ErrorLogService.record(error, context: "点踩评论")
            print("[Comments] dislike failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func applyCommentState(rpid: Int, mutate: (inout CommentItem) -> Void) {
        if let i = comments.firstIndex(where: { $0.rpid == rpid }) {
            mutate(&comments[i])
        }
        if let i = detailReplies.firstIndex(where: { $0.rpid == rpid }) {
            mutate(&detailReplies[i])
        }
        if detailRootComment?.rpid == rpid, var root = detailRootComment {
            mutate(&root)
            detailRootComment = root
        }
    }

    private func formatTimestamp(_ timestamp: Int64) -> String {
        guard timestamp > 0 else { return "--" }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current
        return formatter.string(from: date)
    }

    private func normalizedHTTPSURLString(_ raw: String) -> String {
        raw.replacingOccurrences(of: "http://", with: "https://")
    }
}

private enum ComposerContext {
    case mainComment
    case replyToRoot(CommentItem)
    case replyToChild(root: CommentItem, reply: CommentItem)

    var titleText: String {
        switch self {
        case .mainComment:
            return "发送评论"
        case let .replyToRoot(root):
            return "回复 @\(root.username)"
        case let .replyToChild(_, reply):
            return "回复 @\(reply.username)"
        }
    }

    var placeholderText: String {
        switch self {
        case .mainComment:
            return "说点什么吧…"
        case let .replyToRoot(root):
            return "回复 @\(root.username)"
        case let .replyToChild(_, reply):
            return "回复 @\(reply.username)"
        }
    }

    var rootRpid: Int? {
        switch self {
        case .mainComment:
            return nil
        case let .replyToRoot(root):
            return root.rpid
        case let .replyToChild(root, _):
            return root.rpid
        }
    }

    var parentRpid: Int? {
        switch self {
        case .mainComment:
            return nil
        case let .replyToRoot(root):
            return root.rpid
        case let .replyToChild(_, reply):
            return reply.rpid
        }
    }
}

#if DEBUG
    #Preview {
        VideoCommentsTabView(aid: 1, onOpenUserSpace: { _ in })
    }
#endif
