import Foundation
import ToktokCore

/// Universal Actions (alfred-8, results-nav-12): 핫키로 읽은 선택의 액션 목록을 바로 연다 (LauncherController.showUniversalActions).
/// - 파일 하나: 그 파일 항목의 액션 목록 (검색 결과의 → 와 같다 — 변환·도구·액션 묶음 모두. tangerine-7 의 키보드 경로)
/// - 파일 여럿: 파일 버퍼에 담아 버퍼 액션 목록 (여러 URL 을 받는 파일 액션)
/// - 글자: 복사·URL 열기·큰 글자·웹 검색 (UniversalTextActions)
/// - 없음: 안내 문구
extension LauncherViewModel {
    func showUniversalActions(_ selection: UniversalSelection) {
        defer { actionListClosesPanel = mode.isActions }
        switch selection {
        case .files(let urls) where urls.count == 1:
            let item = Self.universalFileItem(urls[0])
            let list = registry.actions(for: item)
            guard !list.isEmpty else {
                showError("이 항목에 실행할 동작이 없습니다.")
                return
            }
            showActionList(for: RankedSearchItem(item: item, score: 1, match: Self.universalMatch), list: list)
        case .files(let urls):
            guard !urls.isEmpty else {
                showError(UniversalSelectionReader.finderEmptyMessage)
                return
            }
            fileBuffer = urls.reduce(FileBuffer()) { $0.adding(Self.universalFileItem($1)) }
            _ = handleBuffer(.showActions)
        case .text(let text):
            let item = UniversalTextActions.item(for: text)
            // 긴 글자(문서 전체 선택)는 웹 검색 항목을 만들지 않는다 (UniversalTextActions.searchableCharacterLimit)
            let searches = UniversalTextActions.isSearchable(text) ? coordinator.fallbackItems(forText: text) : []
            let list = UniversalTextActions.actions(for: item, registry: registry, webSearches: searches)
            showActionList(for: RankedSearchItem(item: item, score: 1, match: Self.universalMatch), list: list)
        case .nothing(let message):
            showError(message)
        }
    }

    /// Finder 에서 고른 파일의 항목 (검색 결과와 같은 모양: id "file:" + 경로, 종류는 형식으로)
    static func universalFileItem(_ url: URL) -> SearchItem {
        var path = url.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.identifier
        return SpotlightProvider.makeItem(
            path: path, displayName: FileManager.default.displayName(atPath: path), fileName: url.lastPathComponent, contentType: contentType
        )
    }

    /// 선택 항목의 자리 표시 매칭 (하이라이트 없음)
    private static let universalMatch = MatchResult(kind: .exact, score: 1, ranges: [], keyIndex: 0)
}
