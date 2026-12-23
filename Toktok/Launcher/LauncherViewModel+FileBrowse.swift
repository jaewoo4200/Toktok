import Foundation
import ToktokCore

/// 파일 시스템 탐색(results-nav-6, alfred-5), 마지막 탐색 폴더(results-nav-11), 파일 버퍼(results-nav-8), 파일 모드 안내 줄의 키 처리.
/// 탐색 목록 자체는 FileBrowserProvider 가 만든다 (입력이 `/`·`~` 로 시작). 여기서는 키 → 새 입력 또는 버퍼 변경만 정한다.
///
/// 탐색 키:
/// - ↩ : 탐색 목록의 폴더면 안으로 ("~/Doc" 에서 Documents → "~/Documents/"). 파일·앱은 평소대로 연다.
/// - ⌘↓: 선택한 폴더의 탐색을 시작한다 (보통 결과의 폴더도). 폴더가 아니면(파일·앱·경로 없음) 맨 아래 줄(End 와 같다, 예전 ⌘↓).
/// - ⌘↑, ⌫(입력이 `/` 로 끝날 때): 상위 폴더. 루트에서는 평소대로 (⌘↑ 맨 위, ⌫ 지우기).
/// - ⇥ : 선택 항목의 경로로 채운다 (항목 payload 의 `autocomplete`, 기존 Tab 처리).
/// - ⌥⌘/, `previous`: 마지막으로 탐색한 폴더로 (탐색하는 폴더가 바뀔 때마다 기록한다).
extension LauncherViewModel {
    /// `~` 가 가리키는 폴더 (설정, 테스트는 임시 폴더)
    var homeDirectory: String { settings.fileBrowser.homeDirectory }

    /// 지금 입력이 경로 탐색이면 그 질의 (`SearchPolicy.isPathBrowseQuery`)
    var browseQuery: PathQuery? {
        let parsed = coordinator.query
        guard SearchPolicy.isPathBrowseQuery(parsed) else { return nil }
        return PathQuery.parse(parsed.raw)
    }

    /// 검색창의 모드 표시 ("탐색")
    var isBrowsing: Bool { browseQuery != nil }

    // MARK: - 탐색

    /// ↩: 탐색 목록의 폴더면 그 폴더로 들어간다. 해당 없으면 nil.
    func enterBrowsedFolder(_ item: SearchItem) -> LauncherEffect? {
        guard item.payload[FileBrowserPayload.folder] == "1", let input = item.payload[Self.autocompletePayloadKey] else { return nil }
        setQuery(input)
        return .handled
    }

    /// ⌘↓: 선택한 폴더의 탐색을 시작한다. 폴더가 아니면 nil (부르는 쪽이 맨 아래 줄로: 파일·앱이 많은 결과에서 예전 ⌘↓ 를 지킨다).
    func browseIntoSelected() -> LauncherEffect? {
        guard case .results = mode, coordinator.resultsAreCurrent, let item = selectedResult?.item,
              item.kind == .folder, let path = item.path, path.hasPrefix("/") else { return nil }
        if let entered = enterBrowsedFolder(item) { return entered }
        setQuery(PathQuery.input(forFolder: path, home: homeDirectory, useHomeShorthand: browseQuery?.usesHomeShorthand ?? true))
        return .handled
    }

    /// ⌘↑: 탐색 중이면 상위 폴더로. 해당 없으면 nil (부르는 쪽이 맨 위 줄로).
    func browseToParent() -> LauncherEffect? {
        guard case .results = mode, let browsing = browseQuery,
              let parent = browsing.parentInput(home: homeDirectory) else { return nil }
        setQuery(parent)
        return .handled
    }

    /// ⌫: 탐색 중이고 입력이 `/` 로 끝나면(조각이 빔) 상위 폴더로. 그 밖에는 nil (필드가 한 글자 지운다: "~" → "", "/" → "").
    func browseParentOnDelete() -> LauncherEffect? {
        guard query.hasSuffix("/") else { return nil }
        return browseToParent()
    }

    /// ⌥⌘/: 마지막 탐색 폴더로
    func browsePrevious() -> LauncherEffect {
        guard let input = settings.fileBrowser.lastBrowsedInput else {
            showError("아직 탐색한 폴더가 없습니다. / 나 ~ 로 시작해 보세요.")
            return .handled
        }
        setQuery(input)
        return .handled
    }

    /// 입력이 바뀔 때(setQuery): 탐색 중이면 그 폴더를 마지막 탐색 폴더로 (폴더가 바뀔 때만 저장된다, FileBrowserSettings).
    /// 단, 지금 기록된 폴더의 조상은 기록하지 않는다: "~/Projects/" 를 보다가 ⌫ 로 입력을 지우면 "~/" → "/Users/" → "/" 를 차례로 지나는데,
    /// 그때마다 덮어쓰면 마지막 탐색 폴더가 "/" 가 된다. 조상 폴더에 머문 채 런처를 닫으면 그때 기록한다 (`recordLastBrowsedFolderOnClose`).
    func recordLastBrowsedFolder() {
        guard let browsing = browseQuery else { return }
        let input = browsing.folderInput
        if let recorded = settings.fileBrowser.lastBrowsedInput,
           Self.isStrictAncestor(input, of: recorded, home: settings.fileBrowser.homeDirectory) { return }
        settings.fileBrowser.lastBrowsedInput = input
    }

    /// 런처를 닫을 때(reset): 탐색 중이던 폴더가 마지막 탐색 폴더다 (상위 폴더로 올라가 머문 경우 포함)
    func recordLastBrowsedFolderOnClose() {
        guard let browsing = browseQuery else { return }
        settings.fileBrowser.lastBrowsedInput = browsing.folderInput
    }

    /// `ancestorInput` 이 가리키는 폴더가 `input` 폴더의 (자기 자신이 아닌) 조상인지. 탐색 입력이 아니면 false.
    static func isStrictAncestor(_ ancestorInput: String, of input: String, home: String) -> Bool {
        guard let ancestor = PathQuery.parse(ancestorInput)?.folderPath(home: home),
              let folder = PathQuery.parse(input)?.folderPath(home: home) else { return false }
        let ancestorPrefix = ancestor.hasSuffix("/") ? ancestor : ancestor + "/"
        let folderPrefix = folder.hasSuffix("/") ? folder : folder + "/"
        return ancestorPrefix != folderPrefix && folderPrefix.hasPrefix(ancestorPrefix)
    }

    // MARK: - 파일 버퍼

    /// ⌥ + ↑↓←→⌫. 결과 목록에서만. 할 일이 없으면(넣을 항목이 없음, 버퍼가 빔) `.ignored` 라 필드의 기본 동작이 이어진다.
    func handleBuffer(_ command: FileBufferCommand) -> LauncherEffect {
        guard case .results = mode else { return .ignored }
        switch command {
        case .toggle:
            guard let item = bufferableSelection else { return .ignored }
            fileBuffer = fileBuffer.toggling(item)
            return .handled
        case .addAndAdvance:
            guard let item = bufferableSelection else { return .ignored }
            fileBuffer = fileBuffer.adding(item)
            moveSelection(by: 1)
            return .handled
        case .removeLast:
            guard !fileBuffer.isEmpty else { return .ignored }
            fileBuffer = fileBuffer.removingLast()
            return .handled
        case .clear:
            guard !fileBuffer.isEmpty else { return .ignored }
            fileBuffer = FileBuffer()
            return .handled
        case .showActions:
            guard !fileBuffer.isEmpty else { return .ignored }
            let list = registry.bufferActions(for: fileBuffer.urls)
            guard !list.isEmpty else {
                showError("버퍼의 항목에 함께 실행할 동작이 없습니다.")
                return .handled
            }
            showActionList(for: RankedSearchItem(item: fileBuffer.item, score: 1, match: Self.bufferMatch), list: list)
            return .handled
        }
    }

    /// 버퍼에 넣을 수 있는 선택 항목 (지금 질의의 결과이고 경로가 있다)
    private var bufferableSelection: SearchItem? {
        guard coordinator.resultsAreCurrent, let item = selectedResult?.item, FileBuffer.canBuffer(item) else { return nil }
        return item
    }

    /// 버퍼 항목의 자리 표시 매칭 (하이라이트 없음)
    private static let bufferMatch = MatchResult(kind: .exact, score: 1, ranges: [], keyIndex: 0)

    // MARK: - 파일 모드 안내 줄

    /// 파일 모드에 막 들어갔을 때(검색어 없음)의 안내 줄 제목·부제: `find ` 는 Finder 에서 보기, `tags ` 는 태그, 그 밖에는 열기
    var fileModeHint: (title: String, subtitle: String) {
        let parsed = coordinator.query
        if parsed.fileMatch == .tags {
            return ("태그로 찾기…", "Finder 태그가 붙은 파일을 찾습니다. 이어서 태그 이름을 입력하세요.")
        }
        if parsed.fileIntent == .reveal {
            return ("Finder에서 찾기…", "찾은 파일을 Finder 에서 보여줍니다. 이어서 이름을 입력하세요.")
        }
        return ("파일 열기…", "Mac 의 모든 파일을 검색해서 엽니다. 이어서 이름을 입력하세요.")
    }
}
