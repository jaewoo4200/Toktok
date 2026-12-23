import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// 앱 결과의 '최근 문서' 등록 (results-nav-17). `ActionRegistry.makeDefault()` 가 한 줄로 부른다. 트리거 없음 (→ 액션 목록에서만).
@MainActor
enum RecentDocumentsActions {
    static func register(in registry: ActionRegistry) {
        registry.register(RecentDocumentsAction())
    }
}

/// → 액션 목록의 '최근 문서 ›' (앱 결과). 들어가면 이 앱으로 열 문서들을 비동기로 가져와 하위 목록으로 보인다 (AsyncItemActionMenu).
///
/// "이 앱이 최근에 연 문서" 를 알려 주는 공개 API 는 없다 (앱·Dock 의 최근 항목 목록은 비공개 파일이라 읽지 않는다). 그래서 근사한다:
/// 지난 30일 안에 사용한(kMDItemLastUsedDate) 문서 중 이 앱이 Info.plist 에서 열 수 있다고 밝힌 종류(`documentTypes(infoPlist:)`)인 것,
/// 최근 사용순 `documentLimit` 개. 같은 종류를 다른 앱으로 연 문서도 섞인다.
/// - 종류가 범용(public.item, public.data …)뿐이거나 없는 앱에는 보이지 않는다 (최근 파일 전부가 나오게 되므로).
/// - 종류는 앱 경로마다 메모리에 한 번만 읽는다 (`canHandle` 은 액션 목록을 만들 때마다 불린다).
/// - 찾기(`recentDocuments`)와 열기(`open`)는 주입한다. 테스트는 가짜를 넘겨 Spotlight 와 앱을 쓰지 않는다.
@MainActor
final class RecentDocumentsAction: AsyncItemActionMenu {
    /// 종류 목록과 개수 한도를 받아 최근 문서 URL 을 최근 사용순으로 돌려준다 (시간 초과·취소로 다 읽지 못했으면 `isIncomplete`)
    typealias RecentDocumentFinder = @Sendable (_ types: [String], _ limit: Int) async -> RecentDocumentsFound
    /// 문서를 그 앱으로 연다
    typealias DocumentOpener = @MainActor (_ document: URL, _ application: URL) async throws -> Void

    static let actionID = "recentDocuments"
    let id = RecentDocumentsAction.actionID
    let title = "최근 문서"
    let symbol = "clock.arrow.circlepath"
    let shortcutHint: String? = "›"
    let emptyChildrenMessage = "최근에 연 문서가 없습니다"
    /// 찾기가 시간 안에 끝나지 않아 하나도 못 받았을 때의 안내 줄 (빈 목록과 구별한다)
    static let incompleteMessage = "최근 문서를 제때 읽지 못했습니다. 다시 시도하세요"

    /// 하위 목록에 보일 최대 문서 수
    nonisolated static let documentLimit = 15
    /// 술어에 넣는 문서 종류의 최대 수 (OR 이 길면 Spotlight 질의가 느려진다)
    nonisolated static let maxContentTypes = 40
    /// 이보다 오래전에 쓴 문서는 '최근' 으로 치지 않는다 (30일)
    nonisolated static let lookbackInterval: TimeInterval = 30 * 24 * 60 * 60
    /// Spotlight 질의 마감 (액션 목록은 그동안 '불러오는 중…')
    nonisolated static let searchTimeout: Duration = .milliseconds(1500)

    private let recentDocuments: RecentDocumentFinder
    private let open: DocumentOpener
    /// 앱 경로 → 열 수 있는 문서 종류 (빈 배열도 담아 다시 읽지 않는다)
    private var documentTypesByAppPath: [String: [String]] = [:]

    init(
        recentDocuments: @escaping RecentDocumentFinder = { types, limit in
            await RecentDocumentsAction.spotlightRecentDocuments(types: types, limit: limit)
        },
        open: @escaping DocumentOpener = { document, application in
            try await RecentDocumentsAction.openDocument(document, withApplicationAt: application)
        }
    ) {
        self.recentDocuments = recentDocuments
        self.open = open
    }

    func canHandle(_ item: SearchItem) -> Bool {
        guard let app = Self.applicationURL(of: item) else { return false }
        return !documentTypes(forApplicationAt: app).isEmpty
    }

    /// 묶음 자체는 실행하지 않는다 (↩·→ 는 하위 목록으로 들어간다)
    func perform(_ item: SearchItem) async throws {
        throw ActionError.failed("\(title): 문서를 고르세요")
    }

    /// 지금도 있는 문서만, 찾기가 돌려준 순서(최근 사용순)대로
    func loadChildActions(for item: SearchItem) async -> [any ItemAction] {
        guard let app = Self.applicationURL(of: item) else { return [] }
        let types = documentTypes(forApplicationAt: app)
        guard !types.isEmpty else { return [] }
        let found = await recentDocuments(types, Self.documentLimit)
        let fileManager = FileManager.default
        let documents = found.urls.filter { $0.isFileURL && fileManager.fileExists(atPath: $0.path) }
        if documents.isEmpty, found.isIncomplete {
            return [ActionListNotice(id: "notice.recentDocuments.incomplete", title: Self.incompleteMessage, symbol: "exclamationmark.arrow.circlepath")]
        }
        let titles = Self.distinctTitles(for: documents)
        return zip(documents, titles).map { document, title in
            OpenRecentDocumentAction(document: document, application: app, title: title, open: open)
        }
    }

    /// 줄 제목: 표시 이름. 이름이 겹치는 줄(다른 폴더의 같은 이름, 사본)에만 상위 폴더 이름을 붙인다 ("README.md — toktok")
    nonisolated static func distinctTitles(for documents: [URL]) -> [String] {
        let names = documents.map { FileManager.default.displayName(atPath: $0.path) }
        var counts: [String: Int] = [:]
        for name in names { counts[name, default: 0] += 1 }
        return zip(documents, names).map { document, name in
            guard counts[name, default: 0] > 1 else { return name }
            return name + " — " + document.deletingLastPathComponent().lastPathComponent
        }
    }

    private func documentTypes(forApplicationAt app: URL) -> [String] {
        if let cached = documentTypesByAppPath[app.path] { return cached }
        let types = Self.documentTypes(ofApplicationAt: app)
        documentTypesByAppPath[app.path] = types
        return types
    }

    /// 앱 결과(종류 `.application`, 경로가 `.app`)의 번들 URL
    private static func applicationURL(of item: SearchItem) -> URL? {
        guard item.kind == .application, let url = item.url, FileKind.isApplication(url) else { return nil }
        return url
    }

    // MARK: - 문서 종류 (Info.plist)

    nonisolated static let documentTypesKey = "CFBundleDocumentTypes"
    nonisolated static let contentTypesKey = "LSItemContentTypes"
    nonisolated static let extensionsKey = "CFBundleTypeExtensions"
    nonisolated static let roleKey = "CFBundleTypeRole"
    /// 이 역할의 선언은 종류 정보(아이콘 등)만 밝힐 뿐 그 문서를 열지 못한다
    nonisolated static let nonOpeningRoles: Set<String> = ["None", "QLGenerator"]
    /// 너무 넓어 '이 앱의 문서' 를 가리지 못하는 종류 (소문자). 이것뿐이면 종류 없음으로 친다.
    nonisolated static let genericTypeIdentifiers: Set<String> = [
        "public.item", "public.data", "public.content", "public.directory", "public.folder", "com.apple.package",
    ]

    /// 앱이 열 수 있다고 밝힌 문서 종류(UTType 식별자): CFBundleDocumentTypes 의 LSItemContentTypes 와 CFBundleTypeExtensions(→ UTType).
    /// 범용 종류와 역할이 None·QLGenerator 인 선언은 빼고, 대소문자 구분 없이 처음 나온 순서로 중복을 없앤다.
    nonisolated static func documentTypes(infoPlist: [String: Any]) -> [String] {
        let declarations = infoPlist[documentTypesKey] as? [[String: Any]] ?? []
        let candidates = declarations
            .filter { !nonOpeningRoles.contains($0[roleKey] as? String ?? "") }
            .flatMap { declaration -> [String] in
                let declaredTypes = declaration[contentTypesKey] as? [String] ?? []
                let extensions = declaration[extensionsKey] as? [String] ?? []
                return declaredTypes + extensions.flatMap(Self.contentTypeIdentifiers(forExtension:))
            }
        var seen = Set<String>()
        return candidates.filter { identifier in
            let key = identifier.lowercased()
            return !key.isEmpty && !genericTypeIdentifiers.contains(key) && seen.insert(key).inserted
        }
    }

    /// 확장자 하나의 종류. 보통 파일(public.data 기준)과 패키지(.rtfd 같은 폴더)를 모두 본다: "pages" 는 둘 다 선언돼 있다.
    /// 선언된 종류가 없으면 Spotlight 가 그 확장자 파일에 붙이는 동적 종류(dyn.…, public.data 기준). `*`(모든 파일)는 뺀다.
    nonisolated static func contentTypeIdentifiers(forExtension pathExtension: String) -> [String] {
        let trimmed = pathExtension.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "*" else { return [] }
        let flat = UTType(filenameExtension: trimmed)
        let anyItem = UTType(filenameExtension: trimmed, conformingTo: .item)
        let declared = [flat, anyItem].compactMap { $0 }.filter { !$0.isDynamic }.map(\.identifier)
        if !declared.isEmpty { return declared }
        return flat.map { [$0.identifier] } ?? []
    }

    /// 번들의 Info.plist 를 읽어 문서 종류를 만든다. 읽지 못하면 빈 배열 (그 앱에는 '최근 문서' 를 보이지 않는다).
    nonisolated static func documentTypes(ofApplicationAt app: URL) -> [String] {
        guard let plist = infoPlist(ofApplicationAt: app) else { return [] }
        return documentTypes(infoPlist: plist)
    }

    /// Contents/Info.plist 를 직접 읽는다 (Bundle 은 경로마다 인스턴스를 계속 들고 있다). 그 배치가 아니면(감싼 iOS 앱 등) Bundle 에 맡긴다.
    nonisolated static func infoPlist(ofApplicationAt app: URL) -> [String: Any]? {
        let plistURL = app.appending(path: "Contents/Info.plist", directoryHint: .notDirectory)
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return plist
        }
        return Bundle(url: app)?.infoDictionary
    }

    // MARK: - 기본 찾기·열기

    /// 지난 사용 시각이 `cutoff` 이후이고 종류 트리(kMDItemContentTypeTree)에 `types` 중 하나가 든 항목. 종류가 없으면 nil.
    /// 하위 술어가 하나뿐인 복합 술어는 NSMetadataQuery 를 끝내므로 SpotlightProvider 의 allOf/anyOf 로 묶는다.
    nonisolated static func recentDocumentsPredicate(types: [String], usedSince cutoff: Date) -> NSPredicate? {
        guard !types.isEmpty else { return nil }
        // 확장자를 수백 개 선언한 앱(편집기)도 질의가 무거워지지 않게 앞쪽 종류만 묻는다
        let types = Array(types.prefix(maxContentTypes))
        return SpotlightProvider.allOf([
            NSPredicate(format: "%K >= %@", NSMetadataItemLastUsedDateKey, cutoff as NSDate),
            SpotlightProvider.anyOf(types.map { NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, $0) }),
        ])
    }

    /// 기본 찾기: Spotlight 질의 한 번 (MetadataSearch 가 최근 사용순으로 정렬한다). 홈 폴더 범위, ~/Library 와 빌드·패키지 캐시 폴더 안은 뺀다.
    nonisolated static func spotlightRecentDocuments(types: [String], limit: Int) async -> RecentDocumentsFound {
        let cutoff = Date().addingTimeInterval(-lookbackInterval)
        guard limit > 0, let predicate = recentDocumentsPredicate(types: types, usedSince: cutoff) else { return [] }
        FolderAccess.requestStandardFoldersOnce()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let search = MetadataSearch(
            predicate: predicate,
            scopes: [NSMetadataQueryUserHomeScope],
            limit: limit,
            // ~/Library 는 빼되 iCloud Drive·CloudStorage(Pages·Numbers 문서가 흔히 있는 곳)는 넣는다
            filter: ResultPathFilter(
                libraryPrefix: home + "/Library/",
                allowedLibraryPrefixes: [home + "/Library/Mobile Documents/", home + "/Library/CloudStorage/"],
                includeHome: true,
                extraScopes: []
            ),
            nameFilter: nil,
            deadline: ContinuousClock.now + searchTimeout,
            transform: { values in
                SearchItem(id: "file:" + values.path, title: values.displayName ?? values.path, kind: .document, path: values.path)
            }
        )
        let outcome = await search.run()
        DebugLog.log("    recentDocuments types=\(types.count) \(outcome.report.summary)")
        return RecentDocumentsFound(urls: outcome.items.compactMap(\.url), isIncomplete: outcome.report.timedOut || outcome.report.cancelled)
    }

    /// 기본 열기: 기본 앱이 아니어도 이 앱으로 열고 앞으로 가져온다
    static func openDocument(_ document: URL, withApplicationAt application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([document], withApplicationAt: application, configuration: configuration)
    }
}

/// 최근 문서 찾기의 결과. 배열 글자로도 만들 수 있다 (`[url1, url2]` = 다 읽음).
struct RecentDocumentsFound: Sendable, Equatable, ExpressibleByArrayLiteral {
    var urls: [URL]
    /// 시간 초과·취소로 다 읽지 못했다
    var isIncomplete = false

    init(urls: [URL], isIncomplete: Bool = false) {
        self.urls = urls
        self.isIncomplete = isIncomplete
    }

    init(arrayLiteral elements: URL...) {
        self.init(urls: elements)
    }
}

/// '최근 문서' 의 한 줄: 그 문서를 목록을 연 앱으로 연다. 마우스를 올리면 전체 경로 (`ActionHelpText`).
@MainActor
final class OpenRecentDocumentAction: ItemAction, ActionHelpText {
    let id: String
    let title: String
    let symbol = "doc"
    let shortcutHint: String? = nil
    let document: URL
    let application: URL
    private let open: RecentDocumentsAction.DocumentOpener

    init(document: URL, application: URL, title: String? = nil, open: @escaping RecentDocumentsAction.DocumentOpener) {
        id = "recentDocument:" + document.path
        self.title = title ?? FileManager.default.displayName(atPath: document.path)
        self.document = document
        self.application = application
        self.open = open
    }

    var helpText: String? { document.path }

    /// 목록을 만든 그 앱 항목만
    func canHandle(_ item: SearchItem) -> Bool {
        item.url?.standardizedFileURL == application.standardizedFileURL
    }

    /// 목록을 띄운 뒤 지워졌으면 열지 않고 알린다
    func perform(_ item: SearchItem) async throws {
        guard FileManager.default.fileExists(atPath: document.path) else {
            throw ActionError.failed("문서가 없습니다: \(document.path)")
        }
        try await open(document, application)
    }
}
