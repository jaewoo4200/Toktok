import AppKit
import ToktokCore

/// 브라우저 북마크 (Alfred Web Bookmarks 대응). Safari 와 Chrome 북마크를 메모리에 올려 두고 제목·주소로 찾는다.
///
/// 계약:
/// - 읽는 파일: Safari `~/Library/Safari/Bookmarks.plist` (전체 디스크 접근 권한 필요), Chrome `~/Library/Application Support/Google/Chrome/<프로필>/Bookmarks`.
///   warmUp 에서 처음 읽고, 그 뒤 5분마다 다시 읽는다 (파일 수정 시각이 같으면 건너뛴다). 설정에서 끈 브라우저는 결과에서 뺀다.
///   warmUp 전에 검색이 오면 그때 한 번 읽는다. 북마크가 0개여도 검색이 키 입력마다 다시 읽지는 않는다.
/// - 기본 모드: 제목·호스트에 단어 시작 이상으로 맞는 북마크 (퍼지만 맞는 것은 소음이라 뺀다). kindPriority 30 (앱·폴더 아래).
/// - `bm [검색어]`: 북마크만, 퍼지 매칭 포함, 점수순. 검색어가 없으면 처음 몇 개. Safari 를 읽지 못했으면 권한 안내 줄.
/// - 항목: kind .other, payload["url"] (⌥↩ URL 복사가 따라온다), ↩ 그 북마크의 브라우저에서 열기.
@MainActor
final class BookmarkProvider: KeywordSearchProvider {
    let id = "bookmarks"

    /// 파일 위치. 테스트는 임시 폴더를 넘긴다.
    struct Locations {
        var safariBookmarks: URL
        var chromeRoot: URL

        static var standard: Locations {
            let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library", directoryHint: .isDirectory)
            return Locations(
                safariBookmarks: library.appending(path: "Safari/Bookmarks.plist", directoryHint: .notDirectory),
                chromeRoot: library.appending(path: "Application Support/Google/Chrome", directoryHint: .isDirectory)
            )
        }
    }

    enum SafariStatus: Equatable {
        case notLoaded
        case loaded(Int)
        /// 파일은 있는데 읽을 수 없다 (전체 디스크 접근 권한 없음)
        case noPermission
        case missing
        case invalid
    }

    static let reloadInterval: Duration = .seconds(300)
    /// 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근
    static let fullDiskAccessURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    private let features: FeatureSettings
    private let locations: Locations
    private(set) var bookmarks: [Bookmark] = []
    private(set) var safariStatus: SafariStatus = .notLoaded
    private var entries: [Entry] = []
    private var fileDates: [URL: Date] = [:]
    private var reloadLoop: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    /// 한 번이라도 다 읽었는지. 북마크가 0개여도 참이 되어, 그 뒤로는 검색이 다시 읽기를 부르지 않는다 (5분 주기 reloadLoop 만 읽는다).
    private var hasLoadedOnce = false
    /// 테스트용: 실제로 읽기를 시작한 횟수 (진행 중인 읽기에 합류한 호출은 세지 않는다)
    private(set) var reloadCountForTesting = 0

    private struct Entry {
        var bookmark: Bookmark
        var item: SearchItem
    }

    init(features: FeatureSettings, locations: Locations = .standard) {
        self.features = features
        self.locations = locations
    }

    var keywords: Set<String> {
        isEnabled ? FeatureSettings.keywords(features.bookmarkKeyword) : []
    }

    var respondsOutsideKeywordMode: Bool { true }

    private var isEnabled: Bool { features.safariBookmarksEnabled || features.chromeBookmarksEnabled }

    func warmUp() async {
        await reload()
        guard reloadLoop == nil else { return }
        reloadLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.reloadInterval)
                guard !Task.isCancelled else { return }
                await self?.reload()
            }
        }
    }

    func minimumQueryLength(for mode: QueryMode) -> Int {
        if case .keyword = mode { return 0 }
        return 2
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard isEnabled else { return [] }
        // warmUp 전에 검색이 먼저 오면 한 번만 읽는다. entries 가 비었다는 것으로 판단하면 북마크 0개 사용자에게 키 입력마다 다시 읽게 된다.
        if !hasLoadedOnce, loadTask == nil { await reload() }
        switch query.mode {
        case .keyword(let keyword) where keywords.contains(keyword):
            var items = query.text.isEmpty
                ? enabledEntries.prefix(limit).map(\.item)
                : matches(for: query.text, strongOnly: false, limit: limit)
            if features.safariBookmarksEnabled, safariStatus == .noPermission {
                items.insert(Self.permissionItem, at: 0)
            }
            if items.isEmpty {
                items.append(SystemCommandProvider.hintItem(id: "bookmarks:none", title: "맞는 북마크가 없습니다", subtitle: "제목이나 주소 일부를 적으세요", symbol: "bookmark"))
            }
            return items
        case .default:
            return matches(for: query.text, strongOnly: true, limit: limit)
        default:
            return []
        }
    }

    // MARK: - 매칭

    private var enabledEntries: [Entry] {
        entries.filter { entry in
            switch entry.bookmark.source {
            case .safari: return features.safariBookmarksEnabled
            case .chrome: return features.chromeBookmarksEnabled
            }
        }
    }

    private func matches(for text: String, strongOnly: Bool, limit: Int) -> [SearchItem] {
        let variants = QueryVariants.expand(text).all
        var hits: [(item: SearchItem, score: Double)] = []
        for (index, entry) in enabledEntries.enumerated() {
            if index & 255 == 0, Task.isCancelled { return [] }
            var best: MatchResult?
            for variant in variants {
                if let match = FuzzyMatcher.bestMatch(variant, keys: entry.item.matchKeys), best == nil || match.score > best!.score { best = match }
            }
            guard let best, !strongOnly || best.kind >= .wordStart else { continue }
            hits.append((entry.item, best.score))
        }
        hits.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.count < rhs.item.title.count
        }
        return hits.prefix(limit).map(\.item)
    }

    // MARK: - 읽기

    /// 바뀐 파일만 다시 읽어 색인을 새로 만든다. 파일 읽기와 해석은 백그라운드에서.
    /// 첫 읽기는 수정 시각과 상관없이 끝까지 읽는다. 그 뒤로는 파일이 하나도 없어도(시각 목록이 비어도) 시각이 바뀔 때만 읽는다.
    func reload() async {
        if let loadTask { return await loadTask.value }
        reloadCountForTesting += 1
        let locations = self.locations
        let knownDates = fileDates
        let force = !hasLoadedOnce
        let task = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Self.read(locations, knownDates: knownDates, force: force) }.value
            guard let self else { return }
            self.apply(result)
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private struct ReadResult: Sendable {
        var changed: Bool
        var bookmarks: [Bookmark]
        var safariStatus: SafariStatus
        var dates: [URL: Date]
    }

    nonisolated private static func read(_ locations: Locations, knownDates: [URL: Date], force: Bool) -> ReadResult {
        let fileManager = FileManager.default
        var dates: [URL: Date] = [:]
        let chromeFiles = chromeBookmarkFiles(in: locations.chromeRoot)
        for url in [locations.safariBookmarks] + chromeFiles.map(\.url) {
            if let date = (try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date { dates[url] = date }
        }
        guard force || dates != knownDates else {
            return ReadResult(changed: false, bookmarks: [], safariStatus: .notLoaded, dates: dates)
        }

        var bookmarks: [Bookmark] = []
        var status = SafariStatus.missing
        if fileManager.fileExists(atPath: locations.safariBookmarks.path) {
            do {
                let data = try Data(contentsOf: locations.safariBookmarks)
                let safari = try BookmarkParser.parseSafari(data)
                bookmarks += safari
                status = .loaded(safari.count)
            } catch let error as CocoaError where error.code == .fileReadNoPermission {
                status = .noPermission
            } catch is BookmarkParseError {
                status = .invalid
            } catch {
                // TCC 가 막으면 EPERM 이 NSPOSIXErrorDomain 으로 올 때도 있다
                status = .noPermission
            }
        }
        for file in chromeFiles {
            guard let data = try? Data(contentsOf: file.url),
                  let chrome = try? BookmarkParser.parseChrome(data, profile: file.profile) else { continue }
            bookmarks += chrome
        }
        return ReadResult(changed: true, bookmarks: BookmarkParser.deduplicated(bookmarks), safariStatus: status, dates: dates)
    }

    /// Chrome 프로필 폴더(Default, Profile 1 …)의 Bookmarks 파일들
    nonisolated private static func chromeBookmarkFiles(in root: URL) -> [(url: URL, profile: String)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.sorted().compactMap { name in
            guard name == "Default" || name.hasPrefix("Profile ") else { return nil }
            let url = root.appending(path: name, directoryHint: .isDirectory).appending(path: "Bookmarks", directoryHint: .notDirectory)
            return FileManager.default.fileExists(atPath: url.path) ? (url, name) : nil
        }
    }

    private func apply(_ result: ReadResult) {
        hasLoadedOnce = true
        guard result.changed else { return }
        fileDates = result.dates
        safariStatus = result.safariStatus
        bookmarks = result.bookmarks
        let browserPaths = Dictionary(uniqueKeysWithValues: BookmarkSource.allCases.map { ($0, Self.browserAppPath(for: $0)) })
        entries = result.bookmarks.map { Entry(bookmark: $0, item: Self.item(for: $0, browserPath: browserPaths[$0.source] ?? nil)) }
        DebugLog.log("bookmarks loaded: \(result.bookmarks.count) (safari \(result.safariStatus))")
    }

    // MARK: - 항목

    static func bundleIdentifier(for source: BookmarkSource) -> String {
        switch source {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        }
    }

    static func browserAppPath(for source: BookmarkSource) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier(for: source))?.path
    }

    static func item(for bookmark: Bookmark, browserPath: String?) -> SearchItem {
        let host = bookmark.host
        var keys = [bookmark.title]
        if let host { keys.append(host) }
        keys += QueryVariants.hangulAuxiliaryKeys(for: bookmark.title)
        let place = ([bookmark.source.displayName] + bookmark.folders).joined(separator: " › ")
        return SearchItem(
            id: "bookmark:\(bookmark.source.rawValue):\(bookmark.profile ?? ""):\(bookmark.url)",
            title: bookmark.title,
            subtitle: "\(host ?? bookmark.url) · \(place)",
            kind: .other,
            matchKeys: keys,
            icon: browserPath.map(IconHint.fileAtPath) ?? .systemSymbol("bookmark"),
            payload: [
                WebSearchPayload.url: bookmark.url,
                BookmarkPayload.browser: bundleIdentifier(for: bookmark.source),
                ActionRegistry.defaultActionPayloadKey: OpenBookmarkAction.actionID,
            ],
            kindPriority: 30
        )
    }

    /// Safari 북마크 파일을 열 수 있는지. 파일이 없으면 nil (Safari 를 쓰지 않음), 권한이 없으면 false.
    static func isSafariReadable(locations: Locations = .standard) -> Bool? {
        let path = locations.safariBookmarks.path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        try? handle.close()
        return true
    }

    static var permissionItem: SearchItem {
        SearchItem(
            id: "bookmarks:safari-permission",
            title: "Safari 북마크를 읽으려면 전체 디스크 접근 권한이 필요합니다",
            subtitle: "↩ 시스템 설정 열기 → 전체 디스크 접근에서 톡톡을 켜세요 (Chrome 북마크는 지금도 찾습니다)",
            kind: .other,
            icon: .systemSymbol("lock.shield"),
            payload: [WebSearchPayload.url: fullDiskAccessURL],
            kindPriority: 30
        )
    }
}

/// 북마크 항목의 payload 키
enum BookmarkPayload {
    /// 열 브라우저의 번들 ID
    static let browser = "bookmark.browser"
}
