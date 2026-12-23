import Foundation
import ToktokCore

/// 탐색 목록 항목의 payload 키
enum FileBrowserPayload {
    /// "1" 이면 탐색 목록의 보통 폴더(패키지 아님): ↩ 가 열지 않고 안으로 들어간다 (자동완성 문자열로 검색창을 바꾼다)
    static let folder = "browseFolder"
}

/// 파일 시스템 탐색 (SPEC F-04, Alfred 의 File Navigation): 입력이 `/`(루트)나 `~`(홈)로 시작하면 그 폴더의 내용을 목록으로 보인다.
///
/// 계약:
/// - `.default` 모드의 경로 탐색 질의(`SearchPolicy.isPathBrowseQuery`)에는 그 폴더 목록. 이때 SearchCoordinator 는 이 프로바이더만 부르고
///   (`PathBrowseProvider`) 돌려준 순서를 그대로 쓴다.
/// - 그 밖의 `.default` 질의에서는 검색어가 `previous` 의 접두(4글자 이상, "prev")일 때만 '마지막 탐색 폴더로 돌아가기' 명령 줄 하나
///   (등록 키워드가 아니라 보통 결과라 "previous version.docx" 같은 검색을 막지 않는다. ↩·⇥ 는 그 폴더 입력을 채운다). 기록이 없으면 없다.
/// - 폴더 부분은 `PathQuery.folderPath` (`~` 는 `settings.homeDirectory`), 마지막 조각은 이름 접두(와일드카드 `*` 가능)로 거른다.
///   숨김(이름이 `.` 으로 시작, macOS 숨김 플래그)은 `DirectoryListing` 규칙. 정렬·폴더 먼저는 설정.
/// - 항목: id "file:" + 경로 (Spotlight 결과와 같은 키라 사용 기록이 이어진다), 제목은 파일 이름, 부제는 `~` 로 줄인 전체 경로.
///   payload `autocomplete` = 질의와 같은 표기의 경로 (폴더는 끝에 `/`, ⇥ 로 채운다), 보통 폴더는 `FileBrowserPayload.folder` ("1", ↩ 로 들어간다).
///   심볼릭 링크는 가리키는 곳이 폴더면 폴더로 본다 (/tmp, /var). 앱 번들은 `.application` (↩ 로 실행).
///   로컬이 아닌 볼륨(SMB·외장 등)의 항목은 종류 기호 아이콘이다 (파일 아이콘은 그릴 때 메인 스레드에서 읽으므로).
/// - 빈 화면은 없다: 읽지 못한 폴더(없음·폴더 아님·권한), 빈 폴더, 조각과 맞는 항목 없음, 목록이 `limit` 를 넘어 잘림은 무효 안내 줄로 알린다.
/// - 폴더 읽기는 메인 스레드 밖에서, 새 검색이 오면 이전 읽기를 취소한다. 같은 폴더를 `cacheLifetime` 안에 다시 탐색하고(조각만 바뀜)
///   폴더가 바뀌지 않았으면 다시 읽지 않는다.
@MainActor
final class FileBrowserProvider: SearchProvider, PathBrowseProvider {
    let id = "fileBrowser"
    /// 마지막 탐색 폴더로 돌아가는 명령의 검색어 (Alfred 관례)
    static let previousCommandWord = "previous"
    /// `previous` 명령 줄이 나오는 최소 입력 길이 ("prev")
    static let previousMinimumPrefix = 4
    static let previousItemID = "fileBrowser:previous"
    /// 안내 줄 ID 접두 (뒤에 종류)
    static let hintIDPrefix = "fileBrowser:hint:"
    /// 같은 폴더의 읽기 결과를 다시 쓰는 시간 (조각을 치는 동안)
    static let cacheLifetime: TimeInterval = 2

    private let settings: FileBrowserSettings
    /// 진행 중인 폴더 읽기 (새 검색이 오면 취소)
    private var readTask: Task<FolderListing?, Never>?
    /// 마지막으로 읽은 폴더
    private var cache: FolderSnapshot?

    init(settings: FileBrowserSettings) {
        self.settings = settings
    }

    func warmUp() async {}

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard limit > 0, query.mode == .default else { return [] }
        guard SearchPolicy.isPathBrowseQuery(query), let path = PathQuery.parse(query.raw) else {
            return previousItem(matching: query.text).map { [$0] } ?? []
        }
        return await list(path, limit: limit)
    }

    // MARK: - 목록

    /// 폴더 하나의 항목 (거르기 전). 이름은 NFC.
    struct ListedEntry: Sendable {
        var entry: DirectoryEntry
        var path: String
        var contentType: String?
        var isApplication: Bool
    }

    /// 폴더를 읽은 결과
    struct FolderSnapshot: Sendable {
        var folder: String
        var modified: Date?
        var readAt: Date
        var isLocalVolume: Bool
        var entries: [ListedEntry]
    }

    /// 폴더를 읽지 못한 이유 (안내 줄 문구)
    enum ReadFailure: Error, Sendable, Equatable {
        case missing
        case notFolder
        case unreadable
    }

    /// 목록 한 번의 결과: 새로 읽은(또는 그대로 쓴) 폴더와 보일 항목
    struct FolderListing: Sendable {
        var snapshot: FolderSnapshot?
        var items: [SearchItem]
    }

    private func list(_ query: PathQuery, limit: Int) async -> [SearchItem] {
        let home = settings.homeDirectory
        let folder = query.folderPath(home: home)
        let options = ListingOptions(
            showsHidden: settings.showsHiddenFiles, order: settings.sortOrder, foldersFirst: settings.foldersFirst, limit: limit, home: home
        )
        let reusable = cache.flatMap { $0.folder == folder && Date().timeIntervalSince($0.readAt) < Self.cacheLifetime ? $0 : nil }
        readTask?.cancel()
        let task = Task.detached(priority: .userInitiated) { () -> FolderListing? in
            let read = Self.readFolder(folder, reusing: reusable)
            guard !Task.isCancelled else { return nil }
            switch read {
            case .success(let snapshot):
                return FolderListing(snapshot: snapshot, items: Self.items(from: snapshot, query: query, options: options))
            case .failure(let failure):
                return FolderListing(snapshot: nil, items: [Self.failureHint(failure, folder: folder, home: home)])
            }
        }
        readTask = task
        let listing = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, let listing else { return [] }
        cache = listing.snapshot ?? (cache?.folder == folder ? nil : cache)
        return listing.items
    }

    struct ListingOptions: Sendable {
        var showsHidden: Bool
        var order: DirectorySortOrder
        var foldersFirst: Bool
        var limit: Int
        var home: String
    }

    private nonisolated static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .creationDateKey, .contentModificationDateKey, .contentTypeKey,
    ]

    /// 취소를 확인하는 간격 (항목 수)
    private nonisolated static let cancellationCheckInterval = 64

    /// 폴더 내용을 읽는다. `reusing` 이 같은 폴더이고 그 뒤로 폴더가 바뀌지 않았으면 다시 읽지 않는다.
    /// URL 로 읽는 contentsOfDirectory 는 폴더를 가리키는 링크(/tmp, docs-link)를 따라가지 않아("Not a directory", 실측) 링크를 푼 곳을 읽고,
    /// 항목 경로는 입력한 폴더 아래로 적는다 (/tmp/ 를 탐색하면 /private/tmp/… 가 아니라 /tmp/…). 취소되면 읽다 만 목록을 돌려준다 (버려진다).
    nonisolated static func readFolder(_ folder: String, reusing cached: FolderSnapshot? = nil) -> Result<FolderSnapshot, ReadFailure> {
        let url = URL(fileURLWithPath: folder, isDirectory: true).resolvingSymlinksInPath()
        let folderValues = try? url.resourceValues(forKeys: [.contentModificationDateKey, .volumeIsLocalKey])
        if let cached, cached.folder == folder, folderValues?.contentModificationDate == cached.modified {
            return .success(cached)
        }
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: resourceKeys, options: [])
        } catch {
            return .failure(failure(for: folder))
        }
        let parent = folder == "/" ? "" : folder
        var entries: [ListedEntry] = []
        entries.reserveCapacity(urls.count)
        for (index, url) in urls.enumerated() {
            if index % cancellationCheckInterval == 0, Task.isCancelled { break }
            entries.append(listedEntry(url, parent: parent))
        }
        return .success(FolderSnapshot(
            folder: folder,
            modified: folderValues?.contentModificationDate,
            readAt: Date(),
            // /Volumes 자체는 시동 볼륨에 있지만 그 안의 항목은 마운트 지점이다 (응답 없는 네트워크 볼륨의 아이콘을 메인 스레드에서 읽지 않게)
            isLocalVolume: (folderValues?.volumeIsLocal ?? true) && folder != "/Volumes",
            entries: entries
        ))
    }

    private nonisolated static func listedEntry(_ url: URL, parent: String) -> ListedEntry {
        let values = try? url.resourceValues(forKeys: Set(resourceKeys))
        var isDirectory = values?.isDirectory ?? false
        var isPackage = values?.isPackage ?? false
        if values?.isSymbolicLink == true {
            // /tmp, /var 같은 링크는 가리키는 곳으로 판단한다 (경로·숨김 플래그는 링크 그대로)
            let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            isDirectory = target?.isDirectory ?? false
            isPackage = target?.isPackage ?? false
        }
        return ListedEntry(
            entry: DirectoryEntry(
                name: url.lastPathComponent.precomposedStringWithCanonicalMapping,
                isFolder: isDirectory && !isPackage,
                created: values?.creationDate,
                modified: values?.contentModificationDate,
                isHidden: values?.isHidden ?? false
            ),
            path: parent + "/" + url.lastPathComponent,
            contentType: values?.contentType?.identifier,
            isApplication: isPackage && url.pathExtension.lowercased() == "app"
        )
    }

    /// 읽지 못한 이유: 없음 / 폴더 아님 / 그 밖(권한 거부가 대부분)
    nonisolated static func failure(for folder: String) -> ReadFailure {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory) else { return .missing }
        return isDirectory.boolValue ? .unreadable : .notFolder
    }

    /// 거르고 정렬해 줄로 만든다. 빈 목록·잘린 목록은 안내 줄로 알린다 (안내 줄까지 `limit` 줄 안).
    nonisolated static func items(from snapshot: FolderSnapshot, query: PathQuery, options: ListingOptions) -> [SearchItem] {
        var byName: [String: ListedEntry] = [:]
        for listed in snapshot.entries { byName[listed.entry.name] = listed }
        let visible = DirectoryListing.entries(
            snapshot.entries.map(\.entry), matching: query, showsHidden: options.showsHidden, order: options.order, foldersFirst: options.foldersFirst
        )
        guard !visible.isEmpty else {
            return [emptyHint(
                query: query,
                hasHiddenEntries: !snapshot.entries.isEmpty,
                hasDotFiles: snapshot.entries.contains { $0.entry.name.hasPrefix(".") }
            )]
        }
        let truncated = visible.count > options.limit
        let shown = truncated ? Array(visible.prefix(max(options.limit - 1, 0))) : visible
        var items = shown.compactMap { byName[$0.name] }.map {
            makeItem($0, query: query, home: options.home, usesFileIcon: snapshot.isLocalVolume)
        }
        if truncated { items.append(truncationHint(remaining: visible.count - shown.count)) }
        return items
    }

    nonisolated static func makeItem(_ listed: ListedEntry, query: PathQuery, home: String, usesFileIcon: Bool = true) -> SearchItem {
        let name = listed.entry.name
        let isFolder = listed.entry.isFolder
        let kind: ItemKind = isFolder ? .folder
            : listed.isApplication ? .application
            : SpotlightProvider.kind(contentType: listed.contentType, fileName: name)
        var payload = [
            LauncherViewModel.autocompletePayloadKey: isFolder
                ? PathQuery.input(forFolder: listed.path, home: home, useHomeShorthand: query.usesHomeShorthand)
                : PathQuery.input(forFile: listed.path, home: home, useHomeShorthand: query.usesHomeShorthand),
        ]
        if isFolder { payload[FileBrowserPayload.folder] = "1" }
        return SearchItem(
            id: "file:" + listed.path,
            title: name,
            subtitle: PathQuery.input(forFile: listed.path, home: home, useHomeShorthand: true),
            kind: kind,
            path: listed.path,
            icon: usesFileIcon ? .fileAtPath(listed.path) : .systemSymbol(isFolder ? "folder" : listed.isApplication ? "app" : "doc"),
            payload: payload,
            kindPriority: isFolder ? 60 : 40
        )
    }

    // MARK: - 안내 줄

    /// ↩ 로 아무것도 하지 않는 안내 줄 (무효 항목)
    nonisolated static func hint(_ kind: String, title: String, subtitle: String, symbol: String) -> SearchItem {
        SearchItem(
            id: hintIDPrefix + kind,
            title: title,
            subtitle: subtitle,
            kind: .command,
            icon: .systemSymbol(symbol),
            payload: [LauncherViewModel.invalidPayloadKey: "1"]
        )
    }

    nonisolated static func failureHint(_ failure: ReadFailure, folder: String, home: String) -> SearchItem {
        let shown = PathQuery.input(forFolder: folder, home: home, useHomeShorthand: true)
        switch failure {
        case .missing:
            return hint("missing", title: "폴더가 없습니다", subtitle: shown, symbol: "questionmark.folder")
        case .notFolder:
            return hint("notFolder", title: "폴더가 아닙니다", subtitle: shown + " 은 파일입니다", symbol: "doc")
        case .unreadable:
            return hint(
                "unreadable", title: "이 폴더를 읽을 수 없습니다",
                subtitle: "시스템 설정 > 개인정보 보호 및 보안 > 파일 및 폴더(또는 전체 디스크 접근)에서 톡톡을 허용하세요",
                symbol: "lock"
            )
        }
    }

    /// - Parameter hasDotFiles: 숨김 항목 가운데 이름이 `.` 으로 시작하는 것이 있는지. 숨김 플래그만 붙은 항목(`.` 으로 시작하지 않음)은
    ///   `.` 조각으로 닿을 수 없고 이름을 쳐야 보이므로 안내 문구가 다르다.
    nonisolated static func emptyHint(query: PathQuery, hasHiddenEntries: Bool, hasDotFiles: Bool = true) -> SearchItem {
        if !query.fragment.isEmpty {
            return hint("noMatch", title: "‘\(query.fragment)’ 로 시작하는 항목이 없습니다", subtitle: query.folderInput, symbol: "magnifyingglass")
        }
        if hasHiddenEntries {
            let subtitle = hasDotFiles ? "‘.’ 을 치면 숨김 파일이 보입니다" : "이름을 치면 보입니다 (설정 > 검색 범위에서 숨김 파일 보기를 켤 수도 있습니다)"
            return hint("onlyHidden", title: "숨김 항목만 있습니다", subtitle: subtitle, symbol: "eye.slash")
        }
        return hint("empty", title: "빈 폴더", subtitle: query.folderInput, symbol: "folder")
    }

    nonisolated static func truncationHint(remaining: Int) -> SearchItem {
        hint("more", title: "항목 \(remaining)개 더", subtitle: "이름을 입력해 거르세요", symbol: "ellipsis")
    }

    // MARK: - previous

    /// `previous`(접두 4글자 이상)를 쳤을 때의 명령 줄: 마지막 탐색 폴더로 돌아간다. ↩ 는 실행하지 않고 그 입력을 검색창에 채운다
    /// (무효 항목 + 자동완성). 기록이 없거나 검색어가 맞지 않으면 nil.
    func previousItem(matching text: String) -> SearchItem? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard typed.count >= Self.previousMinimumPrefix, Self.previousCommandWord.hasPrefix(typed),
              let input = settings.lastBrowsedInput, let path = PathQuery.parse(input) else { return nil }
        let folder = path.folderPath(home: settings.homeDirectory)
        let title = "마지막 탐색 폴더로 돌아가기"
        return SearchItem(
            id: Self.previousItemID,
            title: title,
            subtitle: input,
            kind: .folder,
            path: folder,
            matchKeys: [Self.previousCommandWord, title],
            icon: .fileAtPath(folder),
            payload: [LauncherViewModel.invalidPayloadKey: "1", LauncherViewModel.autocompletePayloadKey: input],
            kindPriority: 85
        )
    }
}
