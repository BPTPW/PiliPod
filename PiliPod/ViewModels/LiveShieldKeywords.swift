import Foundation
import Observation

@MainActor
@Observable
final class LiveShieldKeywords {
    private(set) var accountID: String?
    private(set) var keywords: [String] = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var loadFailed = false
    private(set) var saveFailed = false
    private var roomID: Int?
    private var revision = 0

    func blocks(_ content: String) -> Bool {
        keywords.contains {
            content.range(of: $0, options: [.caseInsensitive, .widthInsensitive]) != nil
        }
    }

    func load(accountID: String?, roomID: Int?) async {
        if accountID == self.accountID, isSaving { return }
        revision += 1
        if accountID != self.accountID {
            keywords = []
            isSaving = false
            saveFailed = false
        }
        self.accountID = accountID
        self.roomID = roomID
        isLoading = false
        loadFailed = false
        guard accountID != nil else { return }
        await refresh()
    }

    func refresh() async {
        guard let roomID, let accountID else {
            loadFailed = true
            return
        }
        revision += 1
        let request = revision
        isLoading = true
        defer {
            if request == revision { isLoading = false }
        }
        do {
            let result = try await BiliAPI.shared.fetchLiveAccountShieldKeywords(roomID: roomID)
            guard revision == request,
                  accountID == LoginSession.shared.cookies?.DedeUserID else { return }
            keywords = Set(result.filter { !$0.isEmpty }).sorted()
            loadFailed = false
        } catch {
            guard revision == request else { return }
            loadFailed = true
        }
    }

    func change(from original: String?, to replacement: String?) async -> Bool {
        guard let accountID, !isLoading, !isSaving, !loadFailed, original != replacement,
              replacement.map({ !$0.isEmpty && !keywords.contains($0) }) ?? true,
              original.map(keywords.contains) ?? true else { return false }
        isSaving = true
        saveFailed = false
        defer {
            if self.accountID == accountID { isSaving = false }
        }
        do {
            // The account API has no rename operation. Keep the original until
            // the server accepts its replacement.
            if let replacement {
                try await BiliAPI.shared.setLiveShieldKeyword(
                    replacement,
                    blocked: true,
                    accountID: accountID
                )
                guard self.accountID == accountID else { return false }
                keywords.append(replacement)
                keywords.sort()
            }
            if let original {
                try await BiliAPI.shared.setLiveShieldKeyword(
                    original,
                    blocked: false,
                    accountID: accountID
                )
                guard self.accountID == accountID else { return false }
                keywords.removeAll { $0 == original }
            }
            return true
        } catch {
            guard self.accountID == accountID else { return false }
            saveFailed = true
            await refresh()
            return false
        }
    }

    #if DEBUG
        static func preview() -> LiveShieldKeywords {
            let model = LiveShieldKeywords()
            model.accountID = "preview"
            model.keywords = ["剧透", "广告"]
            return model
        }
    #endif
}
