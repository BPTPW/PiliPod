import SwiftUI

struct SettingsCategoryRow: View {
    let title: LocalizedStringKey
    let systemImage: String?
    let imageName: String?
    let tint: Color

    init(title: LocalizedStringKey, systemImage: String, tint: Color) {
        self.title = title
        self.systemImage = systemImage
        imageName = nil
        self.tint = tint
    }

    init(title: LocalizedStringKey, imageName: String, tint: Color) {
        self.title = title
        systemImage = nil
        self.imageName = imageName
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.gradient)
                    .frame(width: 28, height: 28)

                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                } else if let imageName {
                    Image(imageName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(.white)
                }
            }
        }
    }
}

struct SettingsPlaceholderView: View {
    let title: String
    let systemImage: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text("敬请期待")
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ChoiceListView<Option: Hashable>: View {
    let title: LocalizedStringKey
    let options: [Option]
    @Binding var selection: Option
    let titleFor: KeyPath<Option, String>

    var body: some View {
        List {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    HStack {
                        Text(option[keyPath: titleFor])
                            .foregroundStyle(.primary)
                        Spacer()
                        if selection == option {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color("BiliPink"))
                        }
                    }
                }
                .tint(.primary)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var selection = RecommendAPIMode.app
        NavigationStack {
            List {
                NavigationLink {
                    ChoiceListView(title: "推荐来源", options: RecommendAPIMode.allCases,
                                   selection: $selection, titleFor: \.title)
                } label: {
                    SettingsCategoryRow(title: "推荐流", systemImage: "play.rectangle", tint: .pink)
                }
            }
        }
    }

    #Preview("占位页") {
        NavigationStack { SettingsPlaceholderView(title: "设置", systemImage: "gear") }
    }
#endif
