import Foundation
import SwiftUI

enum SponsorBlockSegmentBehavior: String, Codable, CaseIterable, Hashable {
    case autoSkip
    case manualSkip
    case showOnly
    case disabled

    var title: String {
        switch self {
        case .autoSkip:
            return "自动跳过"
        case .manualSkip:
            return "手动跳过"
        case .showOnly:
            return "仅显示"
        case .disabled:
            return "禁用"
        }
    }
}

enum SponsorBlockCategory: String, Codable, CaseIterable, Hashable, Identifiable {
    case sponsor
    case selfpromo
    case exclusiveAccess = "exclusive_access"
    case interaction
    case poiHighlight = "poi_highlight"
    case intro
    case outro
    case preview
    case padding
    case filler
    case musicOfftopic = "music_offtopic"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sponsor:
            return "赞助/恰饭"
        case .selfpromo:
            return "无偿/自我推广"
        case .exclusiveAccess:
            return "独家访问/抢先体验"
        case .interaction:
            return "互动提醒"
        case .poiHighlight:
            return "精彩时刻/重点"
        case .intro:
            return "过场/开场动画"
        case .outro:
            return "鸣谢/结束画面"
        case .preview:
            return "回顾/概要"
        case .padding:
            return "填充内容/前黑/后黑"
        case .filler:
            return "离题闲聊/玩笑"
        case .musicOfftopic:
            return "音乐:非音乐部分"
        }
    }

    var color: Color {
        switch self {
        case .sponsor:
            return .green
        case .selfpromo:
            return .yellow
        case .exclusiveAccess:
            return .mint
        case .interaction:
            return .purple
        case .poiHighlight:
            return .pink
        case .intro:
            return .cyan
        case .outro:
            return .indigo
        case .preview:
            return .blue
        case .padding:
            return .black
        case .filler:
            return .purple
        case .musicOfftopic:
            return .orange
        }
    }

    var defaultBehavior: SponsorBlockSegmentBehavior {
        switch self {
        case .sponsor:
            return .autoSkip
        case .selfpromo:
            return .manualSkip
        case .exclusiveAccess:
            return .showOnly
        case .interaction:
            return .showOnly
        case .poiHighlight:
            return .showOnly
        case .intro:
            return .manualSkip
        case .outro:
            return .showOnly
        case .preview:
            return .manualSkip
        case .padding:
            return .autoSkip
        case .filler:
            return .showOnly
        case .musicOfftopic:
            return .manualSkip
        }
    }
}

struct SponsorBlockSettings: Codable, Equatable {
    static let defaultServerBaseURL = "https://www.bsbsb.top"
    static let defaultServerListURL =
        "https://raw.githubusercontent.com/BilibiliSponsorBlock/server_list/main/data/servers.json"

    var isEnabled = false
    var shouldTrackSkipCount = true
    var showsSkipToast = true
    var showsVideoLabelOnCover = true
    var serverBaseURL = SponsorBlockSettings.defaultServerBaseURL
    var serverListURL = SponsorBlockSettings.defaultServerListURL
    var servers: [SponsorBlockServer] = [SponsorBlockServer(
        url: SponsorBlockSettings.defaultServerBaseURL,
        role: "primary"
    )]
    var primaryServerURL: String?
    var userID: String?
    var behaviors: [String: SponsorBlockSegmentBehavior] = [:]

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case shouldTrackSkipCount
        case showsSkipToast
        case showsVideoLabelOnCover
        case serverBaseURL
        case serverListURL
        case servers
        case primaryServerURL
        case userID
        case behaviors
    }

    func clamped() -> SponsorBlockSettings {
        var copy = self
        var normalized: [String: SponsorBlockSegmentBehavior] = [:]
        for category in SponsorBlockCategory.allCases {
            normalized[category.rawValue] = behaviors[category.rawValue] ?? category.defaultBehavior
        }
        copy.behaviors = normalized
        copy.servers = copy.servers.filter { URL(string: $0.url)?.scheme != nil }
        if let primaryServerURL = copy.primaryServerURL,
           copy.servers.contains(where: { $0.url == primaryServerURL })
        {
            copy.primaryServerURL = primaryServerURL
        } else {
            copy.primaryServerURL = copy.servers
                .first(where: { $0.role == "primary" })?
                .url ?? copy.servers.first?.url
        }
        copy.serverBaseURL = copy.primaryServerURL ?? copy.servers.first?
            .url ?? SponsorBlockSettings.defaultServerBaseURL

        if let userID = copy.userID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !userID.isEmpty
        {
            copy.userID = String(userID.prefix(36))
        } else {
            copy.userID = nil
        }

        return copy
    }

    func behavior(for category: SponsorBlockCategory) -> SponsorBlockSegmentBehavior {
        behaviors[category.rawValue] ?? category.defaultBehavior
    }

    mutating func setBehavior(
        _ behavior: SponsorBlockSegmentBehavior,
        for category: SponsorBlockCategory
    ) {
        behaviors[category.rawValue] = behavior
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        shouldTrackSkipCount = try container.decodeIfPresent(
            Bool.self,
            forKey: .shouldTrackSkipCount
        ) ?? true
        showsSkipToast = try container.decodeIfPresent(Bool.self, forKey: .showsSkipToast) ?? true
        showsVideoLabelOnCover = try container.decodeIfPresent(
            Bool.self,
            forKey: .showsVideoLabelOnCover
        ) ?? true
        serverBaseURL = try container
            .decodeIfPresent(String.self, forKey: .serverBaseURL) ?? SponsorBlockSettings
            .defaultServerBaseURL
        serverListURL = try container
            .decodeIfPresent(String.self, forKey: .serverListURL) ?? SponsorBlockSettings
            .defaultServerListURL
        servers = try container.decodeIfPresent([SponsorBlockServer].self, forKey: .servers)
            ?? [SponsorBlockServer(url: serverBaseURL, role: "primary")]
        primaryServerURL = try container.decodeIfPresent(String.self, forKey: .primaryServerURL)
            ?? servers.first(where: { $0.role == "primary" })?.url
            ?? servers.first?.url
        userID = try container.decodeIfPresent(String.self, forKey: .userID)
        behaviors = try container.decodeIfPresent(
            [String: SponsorBlockSegmentBehavior].self,
            forKey: .behaviors
        ) ?? [:]
    }
}

struct SponsorBlockServer: Codable, Equatable, Identifiable {
    let url: String
    var owner: String?
    var role: String?
    var region: String?
    var mode: String?
    var ipStack: String?
    var name: String?
    var unavailableUntil: Date?
    var isCustom: Bool?
    var lastStatus: SponsorBlockServerStatus?

    var status: SponsorBlockServerStatus {
        lastStatus ?? (isAvailable ? .available(nil) : .unavailable(nil))
    }

    var id: String { url }
    var isAvailable: Bool { unavailableUntil == nil }

    init(
        url: String,
        owner: String? = nil,
        role: String? = nil,
        region: String? = nil,
        mode: String? = nil,
        ipStack: String? = nil,
        name: String? = nil,
        unavailableUntil: Date? = nil,
        isCustom: Bool = false
    ) {
        self.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.owner = owner; self.role = role; self.region = region; self.mode = mode; self
            .ipStack = ipStack; self.name = name; self.unavailableUntil = unavailableUntil; self.isCustom = isCustom
    }
}

struct SponsorBlockServerListPayload: Decodable {
    let servers: [SponsorBlockServer]
    enum CodingKeys: String, CodingKey { case servers, nodes }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let values = try container
            .decodeIfPresent([SponsorBlockServer].self, forKey: .servers)
        {
            servers = values; return
        }
        let nodes = try container.decodeIfPresent([Node].self, forKey: .nodes) ?? []
        servers = nodes.map { SponsorBlockServer(url: $0.url, role: $0.type, name: $0.name) }
    }

    private struct Node: Decodable { let url: String; let name: String?; let type: String? }
}

private func normalizedSponsorBlockBasePath(_ rawPath: String) -> String {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != "/" else { return "/" }

    let components = trimmed
        .split(separator: "/", omittingEmptySubsequences: true)
        .map(String.init)

    guard !components.isEmpty else { return "/" }
    return "/" + components.joined(separator: "/")
}

enum SponsorBlockSettingsStore {
    private static let key = "sponsor_block_settings"

    static func load() -> SponsorBlockSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(SponsorBlockSettings.self, from: data)
        else {
            return SponsorBlockSettings().clamped()
        }

        return decoded.clamped()
    }

    static func save(_ settings: SponsorBlockSettings) {
        let clamped = settings.clamped()
        guard let data = try? JSONEncoder().encode(clamped) else { return }
        UserDefaults.standard.set(data, forKey: key)
        Task { @MainActor in SponsorBlockServerMonitor.shared.scheduleRetry() }
    }

    static func ensureUserIDIfNeeded(for settings: inout SponsorBlockSettings) {
        guard settings.isEnabled else { return }
        if settings.userID == nil {
            settings.userID = generateUserID()
        }
        settings = settings.clamped()
        save(settings)
    }

    static func generateUserID() -> String {
        let characters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0 ..< 36).compactMap { _ in characters.randomElement() })
    }
}

struct SponsorBlockUserInfo: Codable {
    let minutesSaved: Double
    let segmentCount: Int
    let viewCount: Int
}

struct SponsorBlockVideoLabel: Codable, Identifiable {
    let cid: String
    let category: String
    let uuid: String
    let locked: Int
    let votes: Int
    let videoDuration: Double

    var id: String { uuid }

    enum CodingKeys: String, CodingKey {
        case cid
        case category
        case uuid = "UUID"
        case locked
        case votes
        case videoDuration
    }
}

struct SubmitSkipSegmentRequestItem {
    let segment: [Double]
    let category: String
    let actionType: String
}

enum SponsorBlockServerStatus: Codable, Equatable, Sendable {
    case checking
    case available(Int?)
    case unavailable(Failure?)

    enum Failure: Codable, Equatable, Sendable {
        case http(Int)
        case network(Int)
        case invalidResponse

        init(_ error: Error) {
            if let urlError = error as? URLError {
                self = .network(urlError.errorCode)
            } else {
                self = .invalidResponse
            }
        }
    }

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

@MainActor
@Observable
final class SponsorBlockServerMonitor {
    static let shared = SponsorBlockServerMonitor()

    private(set) var progress: [String: SponsorBlockServerStatus] = [:]
    private(set) var revision = 0
    private var retryTask: Task<Void, Never>?
    private var retryDate: Date?

    func start() {
        let settings = SponsorBlockSettingsStore.load()
        if settings.isEnabled { check(settings.servers) }
    }

    func scheduleRetry() {
        let settings = SponsorBlockSettingsStore.load()
        let next = settings.isEnabled ? settings.servers
            .filter { progress[$0.url] == nil }
            .compactMap(\.unavailableUntil).min() : nil
        guard next != retryDate else { return }
        retryTask?.cancel()
        retryDate = next
        guard let next else { return }
        retryTask = Task {
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            retryDate = nil
            let latest = SponsorBlockSettingsStore.load()
            guard latest.isEnabled else { return }
            check(latest.servers.filter { ($0.unavailableUntil ?? .distantFuture) <= Date() })
            scheduleRetry()
        }
    }

    func check(_ servers: [SponsorBlockServer]) {
        let pending = servers.filter { progress[$0.url] == nil }
        guard !pending.isEmpty else { return }
        for server in pending { progress[server.url] = .checking }
        Task {
            await withTaskGroup(of: (String, SponsorBlockServerStatus).self) { group in
                for server in pending {
                    group.addTask { (server.url, await SponsorBlockAPI.checkServer(server)) }
                }
                for await (url, status) in group {
                    progress[url] = status
                }
            }

            // Publish routing changes together, merging into the latest list.
            var latest = SponsorBlockSettingsStore.load()
            let retry = Date().addingTimeInterval(15 * 60)
            for server in pending {
                guard let result = progress.removeValue(forKey: server.url),
                      let index = latest.servers.firstIndex(where: { $0.url == server.url }),
                      latest.servers[index].unavailableUntil == server.unavailableUntil
                else { continue }
                latest.servers[index].unavailableUntil = result.isAvailable ? nil : retry
                latest.servers[index].lastStatus = result
            }
            SponsorBlockSettingsStore.save(latest)
            didUpdateStatus()
        }
    }

    func didUpdateStatus() {
        revision += 1
    }
}

enum SponsorBlockAPI {
    private actor VideoLabelCache {
        var results: [String: SponsorBlockVideoLabel?] = [:]
        var tasks: [String: Task<SponsorBlockVideoLabel?, Never>] = [:]

        func cachedValue(for videoID: String) -> SponsorBlockVideoLabel?? {
            if let value = results[videoID] {
                return .some(value)
            }
            return nil
        }

        func task(for videoID: String) -> Task<SponsorBlockVideoLabel?, Never>? {
            tasks[videoID]
        }

        func setTask(_ task: Task<SponsorBlockVideoLabel?, Never>, for videoID: String) {
            tasks[videoID] = task
        }

        func finish(videoID: String, result: SponsorBlockVideoLabel?) {
            results[videoID] = result
            tasks[videoID] = nil
        }
    }

    private static let videoLabelCache = VideoLabelCache()

    private static var baseURLString: String {
        selectedServerURL() ?? SponsorBlockSettingsStore.load().serverBaseURL
    }

    static func selectedServerURL() -> String? {
        orderedServerURLs().first
    }

    private static func orderedServerURLs() -> [String] {
        let settings = SponsorBlockSettingsStore.load()
        let ordered = settings.servers.sorted { lhs, rhs in
            func rank(_ server: SponsorBlockServer) -> Int {
                if server.url == settings.primaryServerURL { return 0 }
                if server.role == "primary" { return 1 }
                return 2
            }
            return rank(lhs) < rank(rhs)
        }
        let available = ordered.filter(\.isAvailable).map(\.url)
        if !available.isEmpty { return available }
        return ordered
            .min { ($0.unavailableUntil ?? .distantPast) < ($1.unavailableUntil ?? .distantPast) }
            .map { [$0.url] } ?? []
    }

    private static func recordRequestStatus(_ status: SponsorBlockServerStatus, for url: String) {
        var settings = SponsorBlockSettingsStore.load()
        guard let index = settings.servers.firstIndex(where: { $0.url == url }),
              !status.isAvailable || !settings.servers[index].isAvailable
        else { return }
        settings.servers[index].unavailableUntil = status.isAvailable ? nil : Date()
            .addingTimeInterval(15 * 60)
        settings.servers[index].lastStatus = status
        SponsorBlockSettingsStore.save(settings)
        Task { @MainActor in SponsorBlockServerMonitor.shared.didUpdateStatus() }
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    static func fetchServerList(from address: String) async throws -> [SponsorBlockServer] {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines))
        else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        let session = URLSession.shared
        var (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 304 {
            if let cached = session.configuration.urlCache?.cachedResponse(for: request),
               let http = cached.response as? HTTPURLResponse,
               (200 ... 299).contains(http.statusCode),
               !cached.data.isEmpty
            {
                (data, response) = (cached.data, cached.response)
            } else {
                // A 304 has no body. Fetch the full list when the cached body is missing.
                request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                (data, response) = try await session.data(for: request)
            }
        }
        guard let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return try JSONDecoder()
            .decode(SponsorBlockServerListPayload.self, from: data)
            .servers
            .filter { URL(string: $0.url)?.scheme != nil }
    }

    static func checkServer(_ server: SponsorBlockServer) async -> SponsorBlockServerStatus {
        guard let url = endpointURL("/api/ready", base: server.url) else {
            return .unavailable(.network(URLError.badURL.rawValue))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 5
        let start = ContinuousClock.now
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable(.invalidResponse)
            }
            guard http.statusCode == 200 else { return .unavailable(.http(http.statusCode)) }
            guard String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "OK"
            else { return .unavailable(.invalidResponse) }
            return .available(elapsedMilliseconds(since: start))
        } catch {
            return .unavailable(.init(error))
        }
    }

    private static func endpointURL(_ path: String, base: String = baseURLString) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }

        let basePath = normalizedSponsorBlockBasePath(components.path)
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let joinedPath: String
        if trimmedPath.isEmpty {
            joinedPath = basePath
        } else if basePath == "/" {
            joinedPath = "/" + trimmedPath
        } else {
            joinedPath = basePath + "/" + trimmedPath
        }

        components.path = joinedPath
        return components.url
    }

    static func fetchPrimaryVideoLabelIfAvailable(videoID: String) async
        -> SponsorBlockVideoLabel?
    {
        let settings = SponsorBlockSettingsStore.load()
        guard settings.isEnabled, settings.showsVideoLabelOnCover, videoID.hasPrefix("BV"),
              videoID.count > 2 else { return nil }

        if let cached = await videoLabelCache.cachedValue(for: videoID) {
            return cached
        }

        if let existingTask = await videoLabelCache.task(for: videoID) {
            return await existingTask.value
        }

        let task = Task<SponsorBlockVideoLabel?, Never> {
            let result = try? await fetchVideoLabels(videoID: videoID).first
            await videoLabelCache.finish(videoID: videoID, result: result)
            return result
        }

        await videoLabelCache.setTask(task, for: videoID)
        return await task.value
    }

    static func fetchSkipSegments(
        videoID: String,
        cid: Int? = nil,
        refreshServerCache: Bool = false
    ) async throws -> [SkipSegment] {
        var lastError: Error = URLError(.badServerResponse)
        for serverURL in orderedServerURLs() {
            guard let endpoint = endpointURL("/api/skipSegments", base: serverURL),
                  var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
            else { continue }
            var queryItems = [URLQueryItem(name: "videoID", value: videoID)]
            if let cid, cid > 0 { queryItems.append(URLQueryItem(name: "cid", value: String(cid))) }
            components.queryItems = queryItems
            guard let url = components.url else { continue }
            var request = URLRequest(url: url); request.timeoutInterval = 8
            if refreshServerCache { request.setValue("1", forHTTPHeaderField: "x-skip-cache") }
            let start = ContinuousClock.now
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let elapsed = elapsedMilliseconds(since: start)
                guard let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if http.statusCode == 404 {
                    recordRequestStatus(.available(elapsed), for: serverURL)
                    return []
                }
                guard (200 ... 299).contains(http.statusCode) else {
                    lastError = URLError(.badServerResponse)
                    recordRequestStatus(.unavailable(.http(http.statusCode)), for: serverURL)
                    continue
                }
                let segments = try JSONDecoder().decode([SkipSegment].self, from: data)
                recordRequestStatus(.available(elapsed), for: serverURL)
                return segments
            } catch {
                lastError = error
                recordRequestStatus(.unavailable(.init(error)), for: serverURL)
            }
        }
        throw lastError
    }

    static func fetchUserInfo(userID: String) async throws -> SponsorBlockUserInfo {
        guard let endpoint = endpointURL("/api/userInfo"),
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        else {
            throw URLError(.badURL)
        }

        components.queryItems = [
            URLQueryItem(name: "userID", value: userID),
            URLQueryItem(
                name: "values",
                value: "[\"minutesSaved\",\"segmentCount\",\"viewCount\"]"
            ),
        ]

        guard let url = components.url else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200 ... 299).contains(httpResponse.statusCode)
        else {
            throw URLError(.badServerResponse)
        }

        return try JSONDecoder().decode(SponsorBlockUserInfo.self, from: data)
    }

    private static func fetchVideoLabels(videoID: String) async throws -> [SponsorBlockVideoLabel] {
        guard let endpoint = endpointURL("/api/videoLabels"),
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        else {
            throw URLError(.badURL)
        }

        components.queryItems = [
            URLQueryItem(name: "videoID", value: videoID),
        ]

        guard let url = components.url else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 6

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200 ... 299).contains(httpResponse.statusCode)
        else {
            throw URLError(.badServerResponse)
        }

        return try JSONDecoder().decode([SponsorBlockVideoLabel].self, from: data)
    }

    static func markSegmentViewed(uuid: String) async {
        guard let endpoint = endpointURL("/api/viewedVideoSponsorTime"),
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        else {
            return
        }
        components.queryItems = [
            URLQueryItem(name: "UUID", value: uuid),
        ]

        guard let url = components.url else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5

        _ = try? await URLSession.shared.data(for: request)
    }

    static func voteOnSegment(uuid: String, userID: String, type: Int) async throws {
        guard let url = endpointURL("/api/voteOnSponsorTime") else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "UUID": uuid,
            "userID": userID,
            "type": type,
        ])

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200
        else {
            throw URLError(.badServerResponse)
        }
    }

    static func changeSegmentCategory(uuid: String, userID: String, category: String) async throws {
        guard let url = endpointURL("/api/voteOnSponsorTime") else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "UUID": uuid,
            "userID": userID,
            "category": category,
        ])

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200
        else {
            throw URLError(.badServerResponse)
        }
    }

    static func submitSegments(
        videoID: String,
        cid: String,
        userID: String,
        videoDuration: Double,
        segments: [SubmitSkipSegmentRequestItem]
    ) async throws -> [SubmittedSkipSegment] {
        guard let url = endpointURL("/api/skipSegments") else {
            throw URLError(.badURL)
        }

        let payload: [String: Any] = [
            "videoID": videoID,
            "cid": cid,
            "userID": userID,
            "videoDuration": videoDuration,
            "segments": segments.map { item in
                [
                    "segment": item.segment,
                    "category": item.category,
                    "actionType": item.actionType,
                ]
            },
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200
        else {
            throw URLError(.badServerResponse)
        }

        return try JSONDecoder().decode([SubmittedSkipSegment].self, from: data)
    }
}
