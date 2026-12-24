import SwiftUI

struct VideoPlaybackPlaylistDrawer: View {
    static let collapsedDetent = PresentationDetent.height(68)

    let title: String
    let playlist: VideoPlaybackPlaylist
    @Binding var selection: PresentationDetent
    let currentVideo: () -> VideoItem
    let onSelect: (VideoItem) -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button {
                selection = isCollapsed ? .medium : Self.collapsedDetent
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.rectangle")
                    Text(title)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: isCollapsed ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 20)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 16)
            .accessibilityHint(isCollapsed ? Text("展开") : Text("收起"))

            if !isCollapsed {
                DrawerList(
                    videos: playlist.videos,
                    current: currentVideo(),
                    loadError: playlist.loadError,
                    isLoading: playlist.nextPage != nil,
                    onSelect: onSelect,
                    onRetry: onRetry
                )
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([Self.collapsedDetent, .medium], selection: $selection)
        .presentationBackgroundInteraction(.enabled(upThrough: Self.collapsedDetent))
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }

    private var isCollapsed: Bool { selection == Self.collapsedDetent }
}

private struct DrawerList: View {
    let videos: [VideoItem]
    let current: VideoItem
    let loadError: String?
    let isLoading: Bool
    let onSelect: (VideoItem) -> Void
    let onRetry: () -> Void

    @State private var scrollPosition = ScrollPosition(idType: String.self)

    var body: some View {
        let includesCurrent = videos.contains { $0.bvid == current.bvid }
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(includesCurrent ? videos : videos + [current]) { video in
                    videoRow(video, isCurrent: video.bvid == current.bvid)
                }

                if let loadError {
                    VStack(spacing: 8) {
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("重试", action: onRetry)
                    }
                    .padding(8)
                } else if isLoading {
                    ProgressView()
                        .padding(8)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .scrollPosition($scrollPosition)
        .onChange(of: current.bvid, initial: true) { _, bvid in
            scrollPosition.scrollTo(id: bvid, anchor: .center)
        }
        .onChange(of: includesCurrent) { _, included in
            if included {
                scrollPosition.scrollTo(id: current.bvid, anchor: .center)
            }
        }
    }

    private func videoRow(_ video: VideoItem, isCurrent: Bool) -> some View {
        Button {
            onSelect(video)
        } label: {
            HStack(spacing: 12) {
                CachedAsyncImage(url: URL(string: video.cover)) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color(.systemGray5)
                    }
                }
                .frame(width: 88, height: 50)
                .clipShape(.rect(cornerRadius: 7))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Text(video.uploader)
                            .lineLimit(1)
                        Text(video.durationFormatted)
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
                if isCurrent {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(8)
            .background(
                isCurrent ? Color.accentColor.opacity(0.12) : .clear,
                in: .rect(cornerRadius: 10)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var isPresented = true
        @Previewable @State var selection = VideoPlaybackPlaylistDrawer.collapsedDetent
        @Previewable @State var current = PreviewSamples.videos[1]
        @Previewable @State var playlist = VideoPlaybackPlaylist(
            source: .init(title: L10n.string("稍后再看"), videos: PreviewSamples.videos)
        )
        Button("播放列表") { isPresented = true }
            .sheet(isPresented: $isPresented) {
                VideoPlaybackPlaylistDrawer(
                    title: L10n.string("稍后再看"),
                    playlist: playlist,
                    selection: $selection,
                    currentVideo: { current },
                    onSelect: { current = $0 },
                    onRetry: {}
                )
            }
    }
#endif
