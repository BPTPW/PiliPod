import SwiftUI

struct OtherSettingsView: View {
    @AppStorage(UserLevelStyle.storageKey) private var levelStyle = UserLevelStyle.standard
    @State private var settings = SponsorBlockSettingsStore.load()

    var body: some View {
        Form {
            Section {
                Picker("用户等级样式", selection: $levelStyle) {
                    Text("标准").tag(UserLevelStyle.standard)
                    Text("简约").tag(UserLevelStyle.simple)
                }
            }

            Section {
                Toggle("空降助手", isOn: $settings.isEnabled)
                    .tint(Color("BiliPink"))

                NavigationLink {
                    SponsorBlockSettingsContainerView()
                } label: {
                    HStack {
                        Text("空降助手设置")
                    }
                }
            }
        }
        .navigationTitle("其他设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            settings = SponsorBlockSettingsStore.load()
        }
        .onChange(of: settings) { _, newValue in
            #if DEBUG
                if PreviewSamples.isActive { return }
            #endif
            var updated = newValue.clamped()
            SponsorBlockSettingsStore.ensureUserIDIfNeeded(for: &updated)
            settings = updated
            SponsorBlockSettingsStore.save(updated)
        }
    }
}

#if DEBUG
    #Preview {
        NavigationStack { OtherSettingsView() }
    }
#endif
