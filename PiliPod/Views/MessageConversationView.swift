//
//  MessageConversationView.swift
//  PiliPod
//

import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

struct MessageConversationView: View {
    let session: PrivateMessageSession

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .body) private var composerHeight: CGFloat = 44
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var isNearBottom = true
    @State private var isSending = false
    @State private var sendError: String?
    @State private var messages: [ConversationMessage] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var inputText = ""
    @State private var selectedVideo: VideoItem?
    @State private var selectedUserMID: Int?
    @Namespace private var videoHeroNamespace

    private var currentMID: UInt64 {
        UInt64(LoginSession.shared.cookies?.DedeUserID ?? "") ?? 0
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    messageRow(message, at: index)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 48)
            .padding(.bottom, 10)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($scrollPosition)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(isNearBottom ? .bottom : nil, for: .sizeChanges)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height - geometry.visibleRect.maxY <= 64
        } action: { _, nearBottom in
            isNearBottom = nearBottom
        }
        .onChange(of: messages.last?.id) { previous, _ in
            guard let last = messages.last,
                  previous == nil || isNearBottom || last.sender == currentMID else { return }
            withAnimation(reduceMotion || previous == nil ? nil : .easeOut(duration: 0.2)) {
                scrollPosition.scrollTo(edge: .bottom)
            }
        }
        .overlay { emptyState }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                conversationHeader
            }
        }
        .navigationDestination(item: $selectedUserMID) { mid in
            UserSpaceView(mid: mid)
        }
        .navigationDestination(item: $selectedVideo) { video in
            if #available(iOS 18.0, *) {
                VideoDetailPage(
                    video: video,
                    namespace: videoHeroNamespace,
                    onBack: { selectedVideo = nil }
                )
                .navigationTransition(
                    .zoom(sourceID: "conversationVideo.\(video.bvid)", in: videoHeroNamespace)
                )
            } else {
                VideoDetailPage(
                    video: video,
                    namespace: videoHeroNamespace,
                    onBack: { selectedVideo = nil }
                )
            }
        }
        .task {
            if isLoading { await loadMessages() }
        }
    }

    private var conversationHeader: some View {
        Button {
            guard session.sessionType == 1, session.talkerID <= UInt64(Int.max) else { return }
            selectedUserMID = Int(session.talkerID)
        } label: {
            ZStack(alignment: .top) {
                Text(session.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.top, 52)

                CachedAsyncImage(url: MessagePayload.url(from: session.avatarURL)) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "person.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.secondary.opacity(0.14))
                    }
                }
                .frame(width: 60, height: 60)
                .clipShape(Circle())
            }
            .frame(width: 162, height: 72)
            .offset(y: 14)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(session.sessionType != 1)
    }

    @ViewBuilder
    private var emptyState: some View {
        if isLoading {
            ProgressView("加载消息中…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, messages.isEmpty {
            ContentUnavailableView {
                Label("消息加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { Task { await loadMessages() } }
            }
        } else if messages.isEmpty {
            ContentUnavailableView("暂无消息", systemImage: "bubble.left.and.bubble.right")
        }
    }

    private var outgoingBubbleColor: Color {
        Color.biliPink.mix(with: .black, by: 0.10)
    }

    @ViewBuilder
    private func messageRow(_ message: ConversationMessage, at index: Int) -> some View {
        let isMine = message.sender == currentMID
        let previous = index > 0 ? messages[index - 1] : nil
        let next = index + 1 < messages.count ? messages[index + 1] : nil
        let hasPrevious = previous?.connects(to: message) == true
        let hasNext = next.map { message.connects(to: $0) } ?? false
        let showTime = previous?.hasGap(before: message) == true

        VStack(spacing: 4) {
            if showTime {
                let date = Date(timeIntervalSince1970: TimeInterval(message.timestamp))
                Text(date, format: Calendar.current.isDateInToday(date)
                    ? .dateTime.hour().minute() : .dateTime.year().month().day().hour().minute())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }

            switch message.content {
            case let .card(card):
                MessageCardView(
                    card: card,
                    heroNamespace: videoHeroNamespace,
                    onVideoTap: { selectedVideo = card.videoItem },
                    isMine: isMine,
                    isEmbedded: card.isUserVideoShare
                )
            case let .text(text):
                ChatBubble(
                    message: text,
                    hasPreviousMessage: hasPrevious,
                    hasNextMessage: hasNext,
                    side: isMine ? .right : .left,
                    backgroundColor: isMine ? outgoingBubbleColor :
                        Color(.secondarySystemGroupedBackground),
                    foregroundColor: isMine ? .white : .primary
                )
                .padding(isMine == (layoutDirection == .leftToRight) ? .leading : .trailing, 44)
            }
        }
        .padding(.top, index > 0 && !hasPrevious && !showTime ? 8 : 0)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sendError {
                Text(sendError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("消息", text: $inputText, axis: .vertical)
                    .font(.body)
                    .lineLimit(1 ... 6)
                    .padding(.leading, 14)
                    .padding(.trailing, inputText.isEmpty ? 14 : 0)
                    .padding(.vertical, 10)
                    .frame(minHeight: composerHeight)
                    .onChange(of: inputText) { sendError = nil }

                if !inputText.isEmpty {
                    let size = composerHeight - 8
                    let canSend = !isLoading && errorMessage == nil
                        && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        let submitted = inputText
                        isSending = true
                        Task { await send(submitted) }
                    } label: {
                        Group {
                            if isSending {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.body.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.white)
                        .frame(width: size, height: size)
                        .background(Color.biliPink.mix(with: .black, by: 0.28), in: Circle())
                        .opacity(canSend || isSending ? 1 : 0.45)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSending || !canSend)
                    .accessibilityLabel("发送消息")
                    .padding(.trailing, 4)
                    .padding(.bottom, 4)
                }
            }
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: composerHeight / 2))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func send(_ submitted: String) async {
        sendError = nil
        defer { isSending = false }
        do {
            let sent = try await BiliAPI.shared.sendPrivateMessage(submitted, to: session)
            messages.append(ConversationMessage(sent))
            if inputText == submitted { inputText = "" }
        } catch {
            sendError = error.localizedDescription
        }
    }

    private func loadMessages() async {
        #if DEBUG
            if PreviewSamples.isActive {
                let lines = ["明天一起去拍日出吗？", "好呀！", "我带上相机和三脚架。", "那我们五点在海边见！"]
                messages = lines.enumerated().map { index, text in
                    var message = Bilibili_Im_Type_Msg()
                    message.msgKey = UInt64(index + 1)
                    message.senderUid = (1 ... 2).contains(index) ? currentMID : session.talkerID
                    message.timestamp = 1_780_000_000 + UInt64(index * 30)
                    message.content = text
                    return ConversationMessage(message)
                }
                isLoading = false
                return
            }
        #endif
        guard LoginSession.shared.isLogin else {
            isLoading = false
            errorMessage = "请先登录"
            return
        }

        isLoading = true
        errorMessage = nil
        do {
            messages = try await BiliAPI.shared
                .fetchPrivateMessageMessages(
                    talkerID: session.talkerID,
                    sessionType: session.sessionType
                )
                .filter { !$0.sysCancel && $0.msgStatus != 2 }
                .sorted { lhs, rhs in
                    if lhs.msgSeqno == rhs.msgSeqno { return lhs.timestamp < rhs.timestamp }
                    return lhs.msgSeqno < rhs.msgSeqno
                }
                .map(ConversationMessage.init)
        } catch {
            errorMessage = error.localizedDescription
            ErrorLogService.record(error, context: "加载私信详情")
        }
        isLoading = false
    }
}

private enum MessagePayload {
    static func dictionary(from raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func url(from raw: String) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("http://") {
            value = "https://" + value.dropFirst("http://".count)
        }
        return URL(string: value)
    }

    static func text(from message: Bilibili_Im_Type_Msg) -> String {
        let raw = message.content
        guard let dictionary = dictionary(from: raw) else { return raw }

        if message.msgType.rawValue == 18,
           let nestedContent = dictionary["content"] as? String,
           let nestedData = nestedContent.data(using: .utf8),
           let items = try? JSONSerialization.jsonObject(with: nestedData) as? [[String: Any]]
        {
            let text = items.compactMap { $0["text"] as? String }
                .joined(separator: "\n")
            if !text.isEmpty { return text }
        }

        if let value = dictionary["content"] as? String { return value }
        if let value = dictionary["text"] as? String { return value }
        if let value = dictionary["title"] as? String { return value }
        if message.msgType.rawValue == 2 || message.msgType.rawValue == 6 {
            return "[图片]"
        }
        return raw
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let value as String where !value.isEmpty:
            value
        case let value as NSNumber:
            value.stringValue
        default:
            nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let value as Int:
            value
        case let value as NSNumber:
            value.intValue
        case let value as String:
            Int(value)
        default:
            nil
        }
    }
}

private struct MessageCardPayload {
    enum Kind { case video, article, other }

    let kind: Kind
    let title: String
    let summary: String
    let coverURL: String
    let bvid: String?
    let duration: Int
    let isUserVideoShare: Bool

    init?(message: Bilibili_Im_Type_Msg) {
        let type = message.msgType.rawValue
        guard type == 7 || type == 11 || type == 12 || type == 14,
              let dictionary = MessagePayload.dictionary(from: message.content)
        else { return nil }

        let source = MessagePayload.int(dictionary["source"])
        isUserVideoShare = type == 7 && source == 5
        if type == 11 || (type == 7 && source == 5) {
            kind = .video
        } else if type == 12 || (type == 7 && source == 6) {
            kind = .article
        } else {
            kind = .other
        }

        title = (dictionary["title"] as? String)
            ?? (dictionary["headline"] as? String)
            ?? (dictionary["desc"] as? String)
            ?? "分享内容"
        summary = (dictionary["summary"] as? String)
            ?? (dictionary["desc"] as? String)
            ?? ""
        coverURL = MessagePayload.string(dictionary["cover"])
            ?? MessagePayload.string(dictionary["thumb"])
            ?? ((dictionary["image_urls"] as? [String])?.first ?? "")
        bvid = kind == .video ? Self.videoID(from: dictionary, type: type) : nil
        duration = MessagePayload.int(dictionary["duration"])
            ?? MessagePayload.int(dictionary["times"])
            ?? 0
    }

    private static func videoID(from payload: [String: Any], type: Int) -> String? {
        func resolve(_ raw: String) -> String? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.prefix(2).lowercased() == "bv" {
                let bvid = "BV" + value.dropFirst(2)
                return BiliIdConverter.bv2av(bvid: bvid).isEmpty ? nil : bvid
            }
            let digits = value.prefix(2).lowercased() == "av" ? String(value.dropFirst(2)) : value
            guard let aid = Int64(digits), aid > 0 else { return nil }
            let bvid = BiliIdConverter.av2bv(aid: aid)
            return bvid.isEmpty ? nil : bvid
        }

        // User shares carry the AV number in id, while video notifications use rid.
        for key in ["bvid", "aid", type == 7 ? "id" : "rid"] {
            if let value = MessagePayload.string(payload[key]), let bvid = resolve(value) {
                return bvid
            }
        }

        guard let rawURL = payload["url"] as? String,
              let url = MessagePayload.url(from: rawURL) else { return nil }
        let parts = url.pathComponents
        if url.scheme == "bilibili", url.host == "video", parts.count > 1 {
            return resolve(parts[1])
        }
        if let index = parts.firstIndex(of: "video"), index + 1 < parts.count {
            return resolve(parts[index + 1])
        }
        if url.host == "b23.tv", url.lastPathComponent.lowercased().hasPrefix("bv") {
            return resolve(url.lastPathComponent)
        }
        return nil
    }

    var videoItem: VideoItem? {
        guard let bvid else { return nil }
        return VideoItem(
            bvid: bvid,
            cid: nil,
            cover: coverURL,
            title: title,
            playCount: "--",
            danmakuCount: "--",
            uploader: "",
            duration: duration,
            progressSeconds: nil,
            publishTimeText: "--",
            bottomRcmdReasonText: nil
        )
    }
}

private struct ConversationMessage: Identifiable {
    enum Content {
        case text(String)
        case card(MessageCardPayload)
    }

    let id: UInt64
    let sender: UInt64
    let timestamp: UInt64
    let content: Content

    init(_ message: Bilibili_Im_Type_Msg) {
        id = message.msgKey
        sender = message.senderUid
        timestamp = message.timestamp
        if let card = MessageCardPayload(message: message) {
            content = .card(card)
        } else {
            content = .text(MessagePayload.text(from: message))
        }
    }

    func hasGap(before next: Self) -> Bool {
        timestamp > 0 && next.timestamp > timestamp && next.timestamp - timestamp > 5 * 60
    }

    func connects(to next: Self) -> Bool {
        guard case .text = content, case .text = next.content else { return false }
        return sender == next.sender && !hasGap(before: next)
    }
}

private struct MessageCardCoverView: View {
    let url: URL?

    #if canImport(UIKit)
        @State private var image: UIImage?
    #endif
    @State private var didFail = false

    var body: some View {
        ZStack {
            #if canImport(UIKit)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if didFail || url == nil {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            #else
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            await loadImage()
        }
    }

    @MainActor
    private func loadImage() async {
        #if canImport(UIKit)
            image = nil
        #endif
        didFail = false

        guard let url else {
            print("[MessageCardCover] invalid URL")
            didFail = true
            return
        }

        #if canImport(UIKit)
            guard let loadedImage = await SharedRemoteImageStore.shared.image(for: url) else {
                print("[MessageCardCover] load failed")
                didFail = true
                return
            }
            image = loadedImage
        #else
            didFail = true
        #endif
    }
}

private struct MessageCardView: View {
    let card: MessageCardPayload
    let heroNamespace: Namespace.ID
    let onVideoTap: () -> Void
    let isMine: Bool
    let isEmbedded: Bool

    var body: some View {
        Button(action: onVideoTap) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    ZStack {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.14))
                        MessageCardCoverView(url: MessagePayload.url(from: card.coverURL))
                    }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    if card.kind == .video, card.duration > 0 {
                        Text(Self.durationText(card.duration))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .glassEffect(.regular, in: Capsule())
                            .padding(8)
                    }
                }

                Text(card.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, card.summary.isEmpty ? 12 : 4)

                if !card.summary.isEmpty {
                    Text(card.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }
            .background(
                isEmbedded
                    ? AnyShapeStyle(isMine ? Color.biliPink : Color(.systemBackground))
                    : AnyShapeStyle(.regularMaterial),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 16)
            .padding(isEmbedded ? 5 : 0)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: isEmbedded ? 292 : .infinity)
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
        .matchedTransitionSource(
            id: "conversationVideo.\(card.bvid ?? card.title)",
            in: heroNamespace
        )
        .disabled(card.videoItem == nil)
        .opacity(card.videoItem == nil ? 0.9 : 1)
    }

    private static func durationText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let remaining = seconds % 60
        return minutes >= 60
            ? String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, remaining)
            : String(format: "%02d:%02d", minutes, remaining)
    }
}

#if DEBUG
    #Preview {
        NavigationStack { MessageConversationView(session: PreviewSamples.sessions[0]) }
    }
#endif
