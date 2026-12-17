//
//  VideoCardView.swift
//  PiliPod
//
//  Created by co on 2026/5/21.
//

import SwiftUI

struct VideoCardView: View {
    let video: VideoItem
    let namespace: Namespace.ID
    let thumbnailWidth: CGFloat
    let onTap: () -> Void

    @State private var sponsorLabel: SponsorBlockVideoLabel?
    @State private var isAddingToWatchLater = false
    @State private var watchLaterMessage: String?

    private var heroID: String { "videoHero.\(video.bvid)" }
    private let cornerRadius: CGFloat = 18
    private var thumbnailHeight: CGFloat { thumbnailWidth * 10 / 16 }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                // 封面（用于卡片→详情页的 Hero 动画）
                ZStack(alignment: .bottomTrailing) {
                    CachedAsyncImage(url: URL(string: video.cover)) { phase in
                        if case let .success(image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                        } else {
                            Rectangle()
                                .fill(Color(.systemGray5))
                        }
                    }
                    .frame(width: thumbnailWidth, height: thumbnailHeight)
                    .clipped()

                    Text(video.durationFormatted)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .glassEffect(
                            .regular,
                            in: .capsule
                        )
                        .padding(6)
                }
                .overlay(alignment: .topLeading) {
                    if let sponsorLabel,
                       let tint = sponsorBlockTintColor(for: sponsorLabel.category)
                    {
                        Image("SponsorBlockerStart")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 14, height: 14)
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .glassEffect(
                                .regular.tint(tint),
                                in: .circle
                            )
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .heroTransitionSource(id: heroID, in: namespace)

                VStack(alignment: .leading, spacing: 8) {
                    // 标题
                    Text(video.title)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(2 ... 2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.primary)

                    // 播放量 + 弹幕
                    HStack(spacing: 10) {
                        Label(video.playCount, systemImage: "play.fill")
                        Label(video.danmakuCount, systemImage: "text.bubble.fill")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    HStack(alignment: .center, spacing: 5) {
                        // 推荐理由 （有返回时显示）
                        if let reason = video.bottomRcmdReasonText, !reason.isEmpty {
                            Text(reason)
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 3)
                                .padding(.vertical, 2)
                                .glassEffect(
                                    .regular.tint(Color("BiliPink")),
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                        }

                        // UP主
                        Text(video.uploader)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    }
                }
                .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    }
            )
            // iOS26-ish：更柔和的环境阴影 + 更集中的投影
            .shadow(color: .black.opacity(0.10), radius: 18, y: 10)
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
            .frame(width: thumbnailWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                addToWatchLater()
            } label: {
                Label("稍后再看", systemImage: "clock.badge")
            }
            .disabled(isAddingToWatchLater)
        }
        .toast(message: $watchLaterMessage)
        .task(id: video.bvid) {
            #if DEBUG
                if PreviewSamples.isActive {
                    sponsorLabel = video.cid == 1 ? SponsorBlockVideoLabel(
                        cid: "1", category: "sponsor", uuid: "preview", locked: 0, votes: 12,
                        videoDuration: 620
                    ) : nil
                    return
                }
            #endif
            sponsorLabel = await SponsorBlockAPI
                .fetchPrimaryVideoLabelIfAvailable(videoID: video.bvid)
        }
    }

    private func addToWatchLater() {
        guard !isAddingToWatchLater else { return }

        isAddingToWatchLater = true
        Task {
            defer { isAddingToWatchLater = false }
            do {
                try await BiliAPI.shared.addToWatchLater(bvid: video.bvid)
                watchLaterMessage = "已添加到稍后再看。"
            } catch {
                watchLaterMessage = error.localizedDescription
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func heroTransitionSource(id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            matchedGeometryEffect(id: id, in: namespace)
        }
    }
}

private func sponsorBlockTintColor(for category: String) -> Color? {
    SponsorBlockCategory(rawValue: category)?.color
}

#if DEBUG
    #Preview {
        @Previewable @Namespace var namespace
        HStack(alignment: .top) {
            ForEach(PreviewSamples.videos.prefix(2)) { video in
                VideoCardView(video: video, namespace: namespace, thumbnailWidth: 160, onTap: {})
            }
        }
    }
#endif
