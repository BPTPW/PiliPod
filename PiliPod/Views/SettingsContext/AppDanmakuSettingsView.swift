import SwiftUI

struct AppDanmakuSettingsContainerView: View {
    var liveShield: LiveShieldKeywords?
    @State private var config = DanmakuConfigStore.load()

    var body: some View {
        AppDanmakuSettingsView(config: $config, liveShield: liveShield)
            .onAppear {
                config = DanmakuConfigStore.load()
            }
            .onChange(of: config) { _, newValue in
                config = newValue.clamped()
                DanmakuConfigStore.save(config)
            }
    }
}

private struct AppDanmakuSettingsView: View {
    @Binding var config: DanmakuEngineConfig
    var liveShield: LiveShieldKeywords?

    private let defaultConfig = DanmakuEngineConfig()

    var body: some View {
        Form {
            Section {
                Toggle("显示弹幕", isOn: $config.isEnabled)
                    .tint(Color("BiliPink"))
            }

            Section("屏蔽") {
                if liveShield == nil {
                    settingStepperRow(
                        title: "屏蔽等级",
                        valueText: "\(config.blockLevel)",
                        onReset: { config.blockLevel = defaultConfig.blockLevel }
                    ) {
                        Stepper(value: $config.blockLevel, in: 0 ... 10) {
                            Text("屏蔽等级")
                        }
                        .labelsHidden()
                    }
                }

                Toggle("屏蔽滚动弹幕", isOn: $config.blockScroll)
                    .tint(Color("BiliPink"))
                Toggle("屏蔽顶部弹幕", isOn: $config.blockTop)
                    .tint(Color("BiliPink"))
                Toggle("屏蔽底部弹幕", isOn: $config.blockBottom)
                    .tint(Color("BiliPink"))
                Toggle("屏蔽彩色弹幕", isOn: $config.blockColorful)
                    .tint(Color("BiliPink"))
            }

            Section {
                settingStepperRow(
                    title: "直播弹幕最低评分",
                    valueText: "\(config.liveMinimumScore)",
                    onReset: { config.liveMinimumScore = defaultConfig.liveMinimumScore }
                ) {
                    Stepper(value: $config.liveMinimumScore, in: 0 ... 10) {
                        Text("直播弹幕最低评分")
                    }
                    .labelsHidden()
                }
            } header: {
                Text("直播弹幕过滤")
            } footer: {
                Text("最低评分为 0 时关闭评分过滤。")
            }

            if let liveShield {
                LiveShieldKeywordSection(shield: liveShield)
            }

            Section("显示") {
                percentageSliderRow(
                    title: "显示区域",
                    value: Binding(
                        get: { config.topRegionRatio },
                        set: {
                            config.topRegionRatio = $0
                            config.bottomRegionRatio = $0
                        }
                    ),
                    range: 0.1 ... 1.0,
                    step: 0.1,
                    onReset: {
                        config.topRegionRatio = defaultConfig.topRegionRatio
                        config.bottomRegionRatio = defaultConfig.bottomRegionRatio
                    }
                )

                percentageSliderRow(
                    title: "不透明度",
                    value: $config.opacity,
                    range: 0 ... 1,
                    step: 0.1,
                    onReset: { config.opacity = defaultConfig.opacity }
                )

                percentageSliderRow(
                    title: "字体大小",
                    value: $config.fontScale,
                    range: 0.5 ... 2.5,
                    step: 0.1,
                    onReset: { config.fontScale = defaultConfig.fontScale }
                )

                percentageSliderRow(
                    title: "全屏字体大小",
                    value: $config.fullscreenFontScale,
                    range: 0.5 ... 2.5,
                    step: 0.1,
                    onReset: { config.fullscreenFontScale = defaultConfig.fullscreenFontScale }
                )

                settingSliderRow(
                    title: "字体粗细",
                    valueText: "\(config.fontWeightValue)",
                    onReset: { config.fontWeightValue = defaultConfig.fontWeightValue }
                ) {
                    Slider(
                        value: Binding(
                            get: { Double(config.fontWeightValue) },
                            set: { config.fontWeightValue = Int($0.rounded()) }
                        ),
                        in: 1 ... 9,
                        step: 1
                    )
                    .tint(Color("BiliPink"))
                }

                settingSliderRow(
                    title: "描边粗细",
                    valueText: String(format: "%.1f", config.strokeWidth),
                    onReset: { config.strokeWidth = defaultConfig.strokeWidth }
                ) {
                    Slider(value: $config.strokeWidth, in: 0 ... 2, step: 0.1)
                        .tint(Color("BiliPink"))
                }

                settingSliderRow(
                    title: "弹幕行高",
                    valueText: String(format: "%.1f", config.lineHeightMultiplier),
                    onReset: { config.lineHeightMultiplier = defaultConfig.lineHeightMultiplier }
                ) {
                    Slider(value: $config.lineHeightMultiplier, in: 1 ... 3, step: 0.1)
                        .tint(Color("BiliPink"))
                }
            }

            Section("行为") {
                Toggle("海量弹幕允许重叠", isOn: $config.allowOverlapWhenMassive)
                    .tint(Color("BiliPink"))
                Toggle("全部按滚动弹幕显示", isOn: $config.forceAllScroll)
                    .tint(Color("BiliPink"))

                settingSliderRow(
                    title: "滚动弹幕时长",
                    valueText: "\(Int(config.scrollDuration.rounded())) 秒",
                    onReset: { config.scrollDuration = defaultConfig.scrollDuration }
                ) {
                    Slider(value: $config.scrollDuration, in: 1 ... 30, step: 1)
                        .tint(Color("BiliPink"))
                }

                settingSliderRow(
                    title: "静态弹幕时长",
                    valueText: "\(Int(config.staticDuration.rounded())) 秒",
                    onReset: { config.staticDuration = defaultConfig.staticDuration }
                ) {
                    Slider(value: $config.staticDuration, in: 1 ... 30, step: 1)
                        .tint(Color("BiliPink"))
                }
            }
        }
        .navigationTitle("弹幕")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("恢复默认") {
                    var defaults = defaultConfig
                    if liveShield != nil { defaults.blockLevel = config.blockLevel }
                    config = defaults
                }
            }
        }
    }

    private func percentageSliderRow(
        title: LocalizedStringKey,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        onReset: @escaping () -> Void
    ) -> some View {
        settingSliderRow(
            title: title,
            valueText: "\(Int((value.wrappedValue * 100).rounded()))%",
            onReset: onReset
        ) {
            Slider(value: value, in: range, step: step)
                .tint(Color("BiliPink"))
        }
    }

    private func settingStepperRow(
        title: LocalizedStringKey,
        valueText: String,
        onReset: @escaping () -> Void,
        @ViewBuilder control: () -> some View
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(valueText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            control()

            Button(action: onReset) {
                Image(systemName: "arrow.counterclockwise")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private func settingSliderRow(
        title: LocalizedStringKey,
        valueText: String,
        onReset: @escaping () -> Void,
        @ViewBuilder control: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    Text(valueText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(action: onReset) {
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            control()
        }
        .padding(.vertical, 4)
    }
}

private struct LiveShieldKeywordSection: View {
    let shield: LiveShieldKeywords
    @State private var draft = ""
    @State private var original: String?

    private var keyword: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !keyword.isEmpty && !shield.keywords.contains(keyword) && !shield.isSaving
    }

    var body: some View {
        Section("直播弹幕屏蔽词") {
            if shield.accountID == nil {
                Text("登录后可管理直播弹幕屏蔽词。")
                    .foregroundStyle(.secondary)
            } else if shield.isLoading {
                ProgressView()
            } else if shield.loadFailed {
                Text("暂时无法读取账号屏蔽词。")
                Button("重试") { Task { await shield.refresh() } }
            } else {
                if original == nil {
                    editor
                }
                if shield.isSaving {
                    ProgressView()
                } else if shield.saveFailed {
                    Text("未能完成屏蔽词修改，请核对账号词表。")
                        .foregroundStyle(.secondary)
                }

                ForEach(shield.keywords, id: \.self) { word in
                    if original == word {
                        editor
                    } else {
                        keywordRow(word)
                    }
                }
            }
        }
        .onChange(of: shield.keywords) { _, words in
            if let original, !words.contains(original) { clearDraft() }
        }
    }

    private var editor: some View {
        HStack {
            TextField("直播屏蔽关键词", text: $draft)
                .submitLabel(.done)
                .onSubmit(save)
            if original != nil {
                Button("取消", action: clearDraft)
            }
            Button(action: save) {
                Image(systemName: original == nil ? "plus.circle" : "checkmark.circle")
            }
            .accessibilityLabel(original == nil ? "添加屏蔽关键词" : "保存")
            .disabled(!canSave)
        }
        .buttonStyle(.borderless)
        .disabled(shield.isSaving)
    }

    private func keywordRow(_ word: String) -> some View {
        HStack {
            Text(word)
            Spacer()
            Button {
                original = word
                draft = word
            } label: {
                Image(systemName: "pencil")
            }
            .accessibilityLabel("编辑屏蔽词")
            Button(role: .destructive) {
                Task {
                    _ = await shield.change(from: word, to: nil)
                }
            } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("删除")
        }
        .buttonStyle(.borderless)
        .disabled(shield.isSaving || original != nil)
    }

    private func save() {
        guard canSave else { return }
        let value = keyword
        Task {
            let saved = await shield.change(from: original, to: value)
            if saved || shield.keywords.contains(value) {
                clearDraft()
            }
        }
    }

    private func clearDraft() {
        draft = ""
        original = nil
    }
}

#if DEBUG
    #Preview("直播弹幕设置") {
        @Previewable @State var config = DanmakuEngineConfig(liveMinimumScore: 3)
        NavigationStack { AppDanmakuSettingsView(config: $config, liveShield: .preview()) }
    }

    #Preview {
        @Previewable @State var config = DanmakuEngineConfig()
        NavigationStack { AppDanmakuSettingsView(config: $config) }
    }
#endif
