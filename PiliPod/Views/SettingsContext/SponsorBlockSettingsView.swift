import SwiftUI

struct SponsorBlockSettingsContainerView: View {
    @State private var settings = SponsorBlockSettingsStore.load()

    var body: some View {
        SponsorBlockSettingsView(settings: $settings)
            .onAppear {
                var latest = SponsorBlockSettingsStore.load()
                SponsorBlockSettingsStore.ensureUserIDIfNeeded(for: &latest)
                settings = latest
            }
            .onChange(of: settings) { _, newValue in
                var updated = newValue.clamped()
                SponsorBlockSettingsStore.ensureUserIDIfNeeded(for: &updated)
                settings = updated
                SponsorBlockSettingsStore.save(updated)
            }
    }
}

private struct SponsorBlockSettingsView: View {
    @Binding var settings: SponsorBlockSettings

    @Environment(\.openURL) private var openURL

    private let monitor = SponsorBlockServerMonitor.shared
    @State private var userInfo: SponsorBlockUserInfo?
    @State private var isLoadingUserInfo = false
    @State private var userInfoErrorText: String?
    @State private var isEditingUserID = false
    @State private var draftUserID = ""
    @State private var isImportingServerList = false
    @State private var customServerAddress = ""

    private let footerText =
        "此功能追踪你跳过了哪些片段，让用户知道他们提交的片段帮助了多少人。同时点赞会作为依据，确保垃圾信息不会污染数据库。在你每次跳过片段时，我们都会向服务器发送一条消息。希望大家开启此项设置，以便得到更准确的统计数据。:)"

    var body: some View {
        Form {
            Section("服务器") {
                HStack {
                    Text("服务器状态")
                    Spacer()
                    Text("\(availableServerCount)/\(settings.servers.count) 可用")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("跳过次数统计跟踪", isOn: $settings.shouldTrackSkipCount)
                    .tint(Color("BiliPink"))
            } footer: {
                Text(footerText)
            }

            Section {
                Toggle("跳过提示", isOn: $settings.showsSkipToast)
                    .tint(Color("BiliPink"))
            }

            Section("你的数据") {
                if isLoadingUserInfo {
                    HStack {
                        ProgressView()
                        Text("正在加载")
                            .foregroundStyle(.secondary)
                    }
                } else if let userInfo {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("你提交了 \(userInfo.segmentCount) 片段")
                        Text("为大家节省了 \(formatCount(userInfo.viewCount)) 片段")
                        Text("(\(formatLifeTime(userInfo.minutesSaved)) 的生命)")
                            .foregroundStyle(.secondary)
                    }
                } else if let userInfoErrorText {
                    Text(userInfoErrorText)
                        .foregroundStyle(.secondary)
                } else {
                    Text("暂无数据")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("在视频封面显示视频标记", isOn: $settings.showsVideoLabelOnCover)
                    .tint(Color("BiliPink"))
            }

            Section("片段处理方式") {
                ForEach(SponsorBlockCategory.allCases) { category in
                    SponsorBlockCategoryBehaviorRow(
                        category: category,
                        behavior: behaviorBinding(for: category)
                    )
                }
            }

            Section {
                Button {
                    draftUserID = settings.userID ?? SponsorBlockSettingsStore.generateUserID()
                    isEditingUserID = true
                } label: {
                    HStack {
                        Text("用户ID")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(settings.userID ?? "未生成")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)
            } header: {
                Text("用户")
            } footer: {
                VStack(alignment: .leading) {
                    Text("• 私人ID可以自行设置，要求至少为30个字符长度的纯字符串，首次启动时会生成随机字符串。")
                    Text("• 私人ID应该被保密。如果他人获得了你的私人ID，他就可以冒充你。服务器不会保存任何私人ID，如果你不幸弄丢了私人ID，那就再也没办法找回了。")
                }
            }

            serverSection

            Section {
                Button {
                    guard let url = URL(string: "https://github.com/BilibiliSponsorBlock/plugin")
                    else { return }
                    openURL(url)
                } label: {
                    Text("关于空降助手")
                }
            }
        }
        .navigationTitle("空降助手设置")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: settings.userID) { await refreshUserInfoIfNeeded() }
        .onChange(of: settings.serverBaseURL) { _, _ in
            Task { await refreshUserInfoIfNeeded() }
        }
        .onChange(of: monitor.revision) { _, _ in
            settings = SponsorBlockSettingsStore.load()
        }
        .sheet(isPresented: $isEditingUserID) {
            NavigationStack {
                Form {
                    Section {
                        TextField("用户ID", text: $draftUserID)
                            .textInputAutocapitalization(.never)
                        #if canImport(UIKit)
                            .autocorrectionDisabled()
                        #endif
                    } footer: {
                        Text("请输入至少为30个字符长度的纯字符串。")
                    }
                }
                .navigationTitle("编辑用户ID")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            isEditingUserID = false
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("随机") {
                            draftUserID = SponsorBlockSettingsStore.generateUserID()
                        }
                        Button("保存") {
                            let filtered = draftUserID.filter { character in
                                character.isASCII && (character.isLetter || character.isNumber)
                            }
                            let trimmed = String(filtered.prefix(36))
                            guard !trimmed.isEmpty else { return }
                            settings.userID = trimmed
                            isEditingUserID = false
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isImportingServerList) {
            SponsorBlockServerListDrawer(settings: $settings)
        }
    }

    private var serverSection: some View {
        Section("服务器列表") {
            Button("导入服务器列表") { isImportingServerList = true }
            ForEach(settings.servers) { server in
                SponsorBlockServerRow(
                    server: server,
                    isPrimary: settings.primaryServerURL == server.url,
                    status: monitor.progress[server.url] ?? server.status
                ) {
                    settings.primaryServerURL = server.url
                    settings.serverBaseURL = server.url
                } onDelete: {
                    let wasPrimary = settings.primaryServerURL == server.url
                    settings.servers.removeAll { $0.url == server.url }
                    if wasPrimary {
                        settings.primaryServerURL = settings.servers.first?.url
                        settings.serverBaseURL = settings.primaryServerURL ?? SponsorBlockSettings.defaultServerBaseURL
                    }
                }
            }
            Button("检测所有服务器") { monitor.check(settings.servers) }
                .disabled(settings.servers.isEmpty || !monitor.progress.isEmpty)
            Section("自定义服务器") {
                HStack {
                    TextField("服务器地址", text: $customServerAddress)
                        .textInputAutocapitalization(.never)
                    Button("添加") { addCustomServer() }
                        .disabled(customServerAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func addCustomServer() {
        let address = customServerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedURL = URL(string: address),
              parsedURL.scheme == "http" || parsedURL.scheme == "https"
        else { return }
        let server = SponsorBlockServer(url: address, isCustom: true)
        guard !settings.servers.contains(where: { $0.url == server.url }) else {
            customServerAddress = ""
            return
        }
        settings.servers.append(server)
        customServerAddress = ""
        SponsorBlockSettingsStore.save(settings)
        monitor.check([server])
    }

    private var availableServerCount: Int {
        settings.servers.filter { server in
            guard let status = monitor.progress[server.url] else { return server.isAvailable }
            return status.isAvailable
        }.count
    }

    private func behaviorBinding(for category: SponsorBlockCategory)
        -> Binding<SponsorBlockSegmentBehavior>
    {
        Binding(
            get: { settings.behavior(for: category) },
            set: { settings.setBehavior($0, for: category) }
        )
    }

    @MainActor
    private func refreshUserInfoIfNeeded() async {
        #if DEBUG
            if PreviewSamples.isActive {
                userInfo = .init(minutesSaved: 125.5, segmentCount: 16, viewCount: 3280)
                return
            }
        #endif
        guard let userID = settings.userID, !userID.isEmpty else {
            userInfo = nil
            userInfoErrorText = "暂无用户ID"
            return
        }

        isLoadingUserInfo = true
        userInfoErrorText = nil

        do {
            userInfo = try await SponsorBlockAPI.fetchUserInfo(userID: userID)
        } catch {
            userInfo = nil
            userInfoErrorText = "加载失败"
        }

        isLoadingUserInfo = false
    }

    private func formatCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private func formatLifeTime(_ minutes: Double) -> String {
        let totalMinutes = max(0, Int(minutes.rounded()))
        let hours = totalMinutes / 60
        let remainingMinutes = totalMinutes % 60
        return "\(hours)小时\(remainingMinutes)分钟"
    }
}

private extension SponsorBlockServerStatus {
    var title: Text {
        switch self {
        case let .available(milliseconds):
            if let milliseconds { return Text("\(milliseconds)ms") }
            return Text("可用")
        case let .unavailable(failure):
            switch failure {
            case let .http(code): return Text("HTTP \(code)")
            case let .network(code):
                if code == URLError.timedOut.rawValue { return Text("请求超时") }
                return Text(verbatim: URLError(URLError.Code(rawValue: code)).localizedDescription)
            case .invalidResponse: return Text("服务器响应无效")
            case nil: return Text("不可用")
            }
        case .checking: return Text("检测中")
        }
    }

    var color: Color {
        switch self {
        case .available: return .green
        case .unavailable: return .red
        case .checking: return .secondary
        }
    }
}

private struct SponsorBlockServerRow: View {
    let server: SponsorBlockServer
    let isPrimary: Bool
    let status: SponsorBlockServerStatus
    var isAdded = false
    let onSetPrimary: () -> Void
    let onDelete: () -> Void

    @State private var isRetryPopoverPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(server.url).font(.subheadline).lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    if case .unavailable = status { isRetryPopoverPresented = true }
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(status.color).frame(width: 7, height: 7)
                        status.title
                            .font(.caption)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    .foregroundStyle(status.color)
                    .frame(maxWidth: 160, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $isRetryPopoverPresented) {
                    Text("\(retryMinutes) 分钟后重试")
                        .padding()
                        .presentationCompactAdaptation(.popover)
                }
            }
            ServerTagAndButtonLayout(spacing: 8) {
                tags
                primaryButton
            }
        }
        .swipeActions { Button(role: .destructive, action: onDelete) { Label(
            "删除",
            systemImage: "trash"
        ) } }
        .animation(.easeInOut(duration: 0.25), value: status)
    }

    private var retryMinutes: Int {
        guard let until = server.unavailableUntil else { return 15 }
        return max(1, Int(ceil(until.timeIntervalSinceNow / 60)))
    }

    @ViewBuilder
    private var primaryButton: some View {
        if isPrimary {
            Button("设为主站", action: onSetPrimary)
                .font(.caption)
                .buttonStyle(.glassProminent)
                .tint(Color("BiliPink"))
                .foregroundStyle(.white)
        } else {
            Button("设为主站", action: onSetPrimary)
                .font(.caption)
                .buttonStyle(.glass)
        }
    }

    @ViewBuilder
    private var tags: some View {
        if let role = server.role {
            ServerTag(
                text: role == "primary" ? "主站" : "镜像",
                color: role == "primary" ? Color("BiliPink") : .secondary
            )
        }
        if let region = server.region, !region.isEmpty {
            ServerTag(text: regionDisplay(region), color: .secondary)
        }
        if let mode = server.mode {
            ServerTag(
                text: mode == "read-write" ? "可读写" : mode == "read-only" ? "只读" : "上游优先",
                color: mode == "read-write" ? .green : mode == "read-only" ? .yellow : .blue
            )
        }
        if let owner = server.owner, !owner.isEmpty,
           !owner.localizedCaseInsensitiveContains("cloudflare")
        {
            ServerTag(text: owner, color: .secondary)
        }
        if server.owner?.localizedCaseInsensitiveContains("cloudflare") == true {
            ServerTag(icon: "CloudflareLogo", color: .secondary)
        }
        if isAdded { ServerTag(text: "已添加", color: .green) }
        if server.isCustom == true { ServerTag(text: "自定义", color: .secondary) }
    }
}

private struct ServerTag: View {
    var text: String?
    var icon: String?
    let color: Color

    init(text: String, color: Color) { self.text = text; icon = nil; self.color = color }
    init(icon: String, color: Color) { text = nil; self.icon = icon; self.color = color }

    var body: some View {
        Group {
            if let text { Text(text).lineLimit(1) }
            if let icon { Image(icon).resizable().scaledToFit().frame(height: 13) }
        }
        .font(.caption2)
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .overlay(Capsule().stroke(color, lineWidth: 1))
    }
}

private struct ServerTagAndButtonLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        layout(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) {
        let result = layout(
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
            subviews: subviews
        )
        for (index, position) in result.positions.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                proposal: .unspecified
            )
        }
    }

    private func layout(proposal: ProposedViewSize,
                        subviews: Subviews) -> (size: CGSize, positions: [CGPoint])
    {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        guard let button = subviews.last else { return (.zero, []) }
        let buttonSize = button.sizeThatFits(.unspecified)
        let tagsWidth = max(0, maxWidth - buttonSize.width - spacing)
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews.dropLast() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > tagsWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        let tagsHeight = y + rowHeight
        positions.append(CGPoint(x: maxWidth - buttonSize.width, y: 0))
        return (CGSize(width: maxWidth, height: max(tagsHeight, buttonSize.height)), positions)
    }
}

private struct SponsorBlockServerListDrawer: View {
    @Binding var settings: SponsorBlockSettings
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var servers: [SponsorBlockServer] = []
    @State private var selected: Set<String> = []
    @State private var primaryURL: String?
    @State private var isLoading = false
    @State private var errorText: String?

    init(settings: Binding<SponsorBlockSettings>) {
        _settings = settings
        _address = State(initialValue: settings.wrappedValue.serverListURL)
        _primaryURL = State(initialValue: settings.wrappedValue.primaryServerURL)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Button("官方审查镜像源") { loadPreset("https://bsb.prts.cc/api/mirror/nodes") }
                            .buttonStyle(.glass)
                        Button("NkBe公共镜像源") {
                            loadPreset("https://nkbe.top/bilisponsorblock/servers.v4.json")
                        }
                        .buttonStyle(.glass)
                    }
                    HStack {
                        TextField("列表文件地址", text: $address)
                            .textInputAutocapitalization(.never); Button("读取") { load() }
                            .disabled(isLoading)
                    }
                }
                if let errorText { Text(errorText).foregroundStyle(.red) }
                Section {
                    ForEach(servers) { server in
                        HStack(alignment: .top) {
                            Button { toggle(server) } label: {
                                Image(systemName: selected
                                    .contains(server.id) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selected
                                        .contains(server.id) ? Color("BiliPink") : .secondary)
                            }
                            .buttonStyle(.plain)
                            SponsorBlockServerRow(
                                server: server,
                                isPrimary: primaryURL == server.url,
                                status: .available(nil),
                                isAdded: settings.servers.contains(where: { $0.url == server.url }),
                                onSetPrimary: { selected.insert(server.id); primaryURL = server.url
                                },
                                onDelete: {
                                    servers.removeAll { $0.id == server.id }; selected
                                        .remove(server.id)
                                }
                            )
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("导入服务器列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("导入") { importSelected() }.disabled(selected.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ server: SponsorBlockServer) {
        if selected.contains(server.id) { selected.remove(server.id) }
        else { selected.insert(server.id) }
    }

    private func loadPreset(_ value: String) {
        address = value
        load()
    }

    private func load() {
        isLoading = true; errorText = nil
        Task {
            do {
                let loaded = try await SponsorBlockAPI
                    .fetchServerList(from: address)
                var seen = Set<String>()
                let uniqueLoaded = loaded.filter { seen.insert($0.url).inserted }
                servers = uniqueLoaded; selected = Set(uniqueLoaded
                        .map(\.id)); primaryURL = loaded.first(where: { $0.role == "primary" })?
                    .url ?? uniqueLoaded.first?.url; settings.serverListURL = address
            } catch { errorText = "读取失败" }
            isLoading = false
        }
    }

    private func importSelected() {
        let imported = servers.filter { selected.contains($0.id) }
        guard !imported.isEmpty else { return }
        let existingURLs = Set(settings.servers.map(\.url))
        let additions = imported.filter { !existingURLs.contains($0.url) }
        settings.servers.append(contentsOf: additions)
        if settings.primaryServerURL == nil {
            settings.primaryServerURL = imported
                .contains(where: { $0.url == primaryURL }) ? primaryURL : imported
                .first(where: { $0.role == "primary" })?
                .url ?? imported.first?.url
            settings.serverBaseURL = settings.primaryServerURL ?? SponsorBlockSettings.defaultServerBaseURL
        }
        SponsorBlockSettingsStore.save(settings)
        SponsorBlockServerMonitor.shared.check(settings.servers)
        dismiss()
    }
}

private func regionEmoji(_ code: String) -> String {
    let value = code.uppercased()
    guard value.count == 2, value.allSatisfy({ $0.isASCII && $0.isLetter }) else { return code }
    return value.unicodeScalars.map { String(UnicodeScalar(127_397 + $0.value)!) }.joined()
}

private func regionDisplay(_ code: String) -> String {
    let value = code.uppercased()
    guard value.count == 2, value.allSatisfy({ $0.isASCII && $0.isLetter }) else { return code }
    return "\(regionEmoji(value)) \(code)"
}

private struct SponsorBlockCategoryBehaviorRow: View {
    let category: SponsorBlockCategory
    @Binding var behavior: SponsorBlockSegmentBehavior

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(category.color)
                .frame(width: 18, height: 18)

            Text(category.title)
                .foregroundStyle(.primary)

            Spacer()

            Picker(category.title, selection: $behavior) {
                ForEach(SponsorBlockSegmentBehavior.allCases, id: \.self) { option in
                    Text(option.title)
                        .tag(option)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var settings = SponsorBlockSettings()
        NavigationStack { SponsorBlockSettingsView(settings: $settings) }
    }
#endif
