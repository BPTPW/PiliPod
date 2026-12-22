import SwiftUI

struct LiveSuperChatOverlay: View {
    let messages: [LiveSuperChat]
    @Namespace private var expansion
    @Binding var selectedID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        overlay
            .animation(reduceMotion ? nil : .snappy(duration: 0.38), value: selectedID)
            .onChange(of: messages.map(\.id), initial: true) { _, ids in
                if let selectedID, !ids.contains(selectedID) {
                    self.selectedID = nil
                }
            }
    }

    private var overlay: some View {
        ZStack(alignment: .top) {
            if !messages.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(messages) { chat in
                            if selectedID != nil {
                                // Keep the scroll position without leaving any glass behind the card.
                                capsuleContent(chat, placeholder: true)
                                    .hidden()
                                    .transition(.identity)
                            } else {
                                Button {
                                    selectedID = chat.id
                                } label: {
                                    capsule(chat)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: chat.username))
                                .accessibilityValue(Text("\(chat.batteries) 电池"))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(selectedID == nil)
                .accessibilityHidden(selectedID != nil)
            }

            if let selected = messages.first(where: { $0.id == selectedID }) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { selectedID = nil }
                    .accessibilityHidden(true)
                    .zIndex(1)

                detail(selected)
                    .padding(.horizontal, 12)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func capsuleContent(_ chat: LiveSuperChat, placeholder: Bool = false) -> some View {
        HStack(spacing: 7) {
            if placeholder {
                Color.clear.frame(width: 30, height: 30)
                amountLabel(chat)
            } else {
                avatar(chat, size: 30)
                amount(chat)
            }
        }
        .padding(5)
        .padding(.trailing, 7)
    }

    private func capsule(_ chat: LiveSuperChat) -> some View {
        capsuleContent(chat)
            .background {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let remaining = chat.end.timeIntervalSince(context.date)
                    let duration = chat.end.timeIntervalSince(chat.start)
                    Rectangle()
                        .fill(chat.tint.opacity(0.82))
                        .scaleEffect(x: min(1, max(0, remaining / duration)), y: 1, anchor: .leading)
                }
            }
            .clipShape(.capsule)
            .background { glass(chat, expanded: false) }
            .contentShape(.capsule)
    }

    private func glass(_ chat: LiveSuperChat, expanded: Bool) -> some View {
        Color.clear
            .glassEffect(.regular.tint(chat.tint.opacity(expanded ? 0.75 : 0))
                .interactive(),
                         in: .rect(cornerRadius: expanded ? 22 : 20))
            .matchedGeometryEffect(id: "glass-\(chat.id)", in: expansion)
    }

    private func detail(_ chat: LiveSuperChat) -> some View {
        ViewThatFits(in: .vertical) {
            detailContent(chat).fixedSize(horizontal: false, vertical: true)
            ScrollView { detailContent(chat) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { glass(chat, expanded: true) }
        .contentShape(.rect(cornerRadius: 22))
        .onTapGesture { selectedID = nil }
        .accessibilityAction(.escape) { selectedID = nil }
    }

    private func detailContent(_ chat: LiveSuperChat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                avatar(chat, size: 38)
                Text(verbatim: chat.username)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                amount(chat)
            }
            Text(verbatim: chat.message)
                .font(.body)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
        }
        .padding(16)
    }

    private func amount(_ chat: LiveSuperChat) -> some View {
        amountLabel(chat)
            .matchedGeometryEffect(id: "amount-\(chat.id)", in: expansion)
    }

    private func amountLabel(_ chat: LiveSuperChat) -> some View {
        HStack(spacing: 4) {
            Image("BatteryIcon")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 19, height: 19)
            Text(verbatim: String(chat.batteries))
                .font(.subheadline.bold().monospacedDigit())
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(chat.batteries) 电池"))
    }

    private func avatar(_ chat: LiveSuperChat, size: CGFloat) -> some View {
        CachedAsyncImage(url: chat.avatarURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable()
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .matchedGeometryEffect(id: "avatar-\(chat.id)", in: expansion)
        .accessibilityHidden(true)
    }
}

private extension LiveSuperChat {
    var tint: Color {
        switch price {
        case 2000...: Color("SuperChat2000")
        case 1000...: Color("SuperChat1000")
        case 500...: Color("SuperChat500")
        case 100...: Color("SuperChat100")
        case 50...: Color("SuperChat50")
        default: Color("SuperChat30")
        }
    }
}

#if DEBUG
private extension LiveSuperChat {
    static let samples = [30, 50, 100, 500, 1000, 2000].enumerated().map { index, price in
        let now = Date.now
        return LiveSuperChat(
            id: String(index), username: ["山风", "蓝莓汽水", "小满", "海盐", "桃子", "夕阳"][index],
            avatarURL: URL(string: PreviewSamples.avatar),
            message: index.isMultiple(of: 2) ? "今天的直播太精彩了！" :
                "从第一场直播一直看到现在，终于等到这首歌了。下次能不能再唱一遍？",
            price: price, start: now.addingTimeInterval(-Double(index) * 900),
            end: now.addingTimeInterval(9000 - Double(index) * 900)
        )
    }
}

#Preview("六档配色与剩余时间") {
    @Previewable @State var selections = [String?](repeating: nil, count: LiveSuperChat.samples.count)
    VStack(spacing: 16) {
        ForEach(Array(LiveSuperChat.samples.enumerated()), id: \.element.id) { index, chat in
            LiveSuperChatOverlay(messages: [chat], selectedID: $selections[index])
                .zIndex(selections[index] == nil ? 0 : 1)
        }
    }
    .padding(.vertical, 32)
    .background(Image("defaultLiveBg").resizable().scaledToFill().ignoresSafeArea())
    .preferredColorScheme(.dark)
}

#Preview("横向滚动 · 点击展开与收起") {
    @Previewable @State var selection: String?
    LiveSuperChatOverlay(messages: LiveSuperChat.samples, selectedID: $selection)
        .padding(.top, 32)
        .background(Image("defaultLiveBg").resizable().scaledToFill().ignoresSafeArea())
        .preferredColorScheme(.dark)
}

#Preview("展开详情 · 自动演示") {
    @Previewable @State var selection: String? = "1"
    LiveSuperChatOverlay(messages: LiveSuperChat.samples, selectedID: $selection)
        .padding(.top, 32)
        .background(Image("defaultLiveBg").resizable().scaledToFill().ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            while !Task.isCancelled {
                for chat in LiveSuperChat.samples.prefix(3) {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    selection = nil
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    selection = chat.id
                }
            }
        }
}
#endif
