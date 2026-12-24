import SwiftUI

struct AudioAnalysisLibraryView: View {
    @State private var records: [AudioAnalysisRecord]
    private let usesPreviewRecords: Bool

    init(previewRecords: [AudioAnalysisRecord]? = nil) {
        _records = State(initialValue: previewRecords ?? AudioAnalysisStore.all())
        usesPreviewRecords = previewRecords != nil
    }
    @State private var selectedRecord: AudioAnalysisRecord?

    var body: some View {
        List {
            if records.isEmpty {
                ContentUnavailableView("暂无音乐分析结果", systemImage: "waveform")
            } else {
                ForEach(records) { record in
                    Button { selectedRecord = record } label: {
                        HStack(spacing: 12) {
                            CachedAsyncImage(url: URL(string: record.cover)) { phase in
                                if case let .success(image) = phase { image.resizable().scaledToFill() }
                                else { Color(.systemGray5) }
                            }
                            .frame(width: 92, height: 56)
                            .clipShape(.rect(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.title).lineLimit(2).foregroundStyle(.primary)
                                Text(record.artist.isEmpty ? L10n.string("未知作者") : record.artist)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(formatSegmentTime(record.duration))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    if usesPreviewRecords { records.remove(atOffsets: offsets) }
                    else {
                        for index in offsets { AudioAnalysisStore.remove(records[index]) }
                        refreshRecords()
                    }
                }
            }
        }
        .navigationTitle("音乐分析结果")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedRecord, onDismiss: refreshRecords) { record in
            AudioAnalysisPage(model: AudioAnalysisViewModel(
                title: record.title, source: AudioAnalysisStore.audioURL(for: record),
                excluded: record.excluded ?? [], bvid: record.bvid, cid: record.cid,
                artist: record.artist, cover: record.cover
            ))
        }
        .onAppear(perform: refreshRecords)
    }

    private func refreshRecords() {
        if !usesPreviewRecords { records = AudioAnalysisStore.all() }
    }
}

#if DEBUG
#Preview {
    let model = AudioAnalysisViewModel.preview()
    let records = model.result.map { result in
        [AudioAnalysisRecord(
            id: "preview", bvid: "preview", cid: 1, title: model.title,
            artist: PreviewSamples.videos[0].uploader, cover: PreviewSamples.cover,
            duration: model.duration, waveform: model.waveform, result: result, bounds: model.bounds,
            audioFilename: "", updatedAt: .now
        )]
    } ?? []
    NavigationStack { AudioAnalysisLibraryView(previewRecords: records) }
}
#endif
