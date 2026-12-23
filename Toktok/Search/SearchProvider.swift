import Foundation
import ToktokCore

/// 검색 소스 하나. 앱 색인, Spotlight, 연락처, 키워드 명령 등이 이 프로토콜로 들어온다.
///
/// 계약:
/// - `search` 는 지원하지 않는 모드면 빈 배열을 돌려준다 (예: 앱/파일 프로바이더는 `.keyword` 모드에서 빈 배열. AppIndexProvider 는 `.default` 와 `.files` 둘 다 응답한다).
/// - 긴 작업은 `Task.isCancelled` 를 주기적으로 확인하고 취소되면 빠르게 빈 배열을 돌려준다.
/// - 돌려주는 항목은 이미 프로바이더 기준으로 걸러진 후보다. 최종 점수와 순서는 SearchCoordinator 가 Core 의 FuzzyMatcher/Ranker 로 다시 매긴다
///   (`.keyword` 모드는 예외: 프로바이더가 돌려준 순서를 그대로 쓴다).
/// - `limit` 은 힌트. 그보다 조금 많아도 된다.
@MainActor
protocol SearchProvider: AnyObject {
    var id: String { get }
    /// 색인·캐시 준비. 앱 시작 직후 한 번 호출된다. 실패해도 throw 하지 말고 내부에서 처리.
    func warmUp() async
    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem]
    /// 이 길이(문자 수)보다 짧은 검색어에는 호출되지 않는다. 비싼 프로바이더(Spotlight)가 1글자 질의를 건너뛰는 데 쓴다. 기본 1.
    /// 키워드 프로바이더는 `.keyword` 모드에서 0 을 돌려줘야 `caf` 처럼 인자 없는 키워드에도 호출된다.
    func minimumQueryLength(for mode: QueryMode) -> Int
}

extension SearchProvider {
    func minimumQueryLength(for mode: QueryMode) -> Int { 1 }
}

/// 결과를 다 모으기 전에 중간 결과를 먼저 내놓을 수 있는 프로바이더 (Spotlight: 첫 수집이 끝나기 전 GatheringProgress 단계의 결과).
/// `partial` 은 메인 액터에서, 그때까지 모은 **전체** 스냅샷으로 부른다 (덧붙이기가 아니라 바꿔치기). 마지막 반환값이 최종 결과다.
/// 취소된 뒤에는 `partial` 을 부르지 않는다. SearchCoordinator 는 이 프로토콜을 채택한 프로바이더에만 `partial` 을 넘긴다.
@MainActor
protocol StreamingSearchProvider: SearchProvider {
    func search(_ query: ParsedQuery, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem]
}

/// 파일 시스템 탐색 프로바이더 표식 (FileBrowserProvider). 경로 탐색 질의(`/`·`~` 로 시작, `SearchPolicy.isPathBrowseQuery`)에는
/// SearchCoordinator 가 이 프로바이더만 부르고 돌려준 순서(정렬 설정)를 그대로 쓴다. 결과가 없어도 Fallback(웹 검색)을 보이지 않는다.
@MainActor
protocol PathBrowseProvider: SearchProvider {}

/// 파일 검색 프로바이더 표식 (Spotlight). 계산기 수식·키워드 명령처럼 파일이 무의미한 질의(`SearchPolicy.skipsFileSearch`)에서는
/// SearchCoordinator 가 이 프로바이더를 부르지 않는다.
@MainActor
protocol FileSearchProvider: SearchProvider {}

/// 키워드로 호출되는 프로바이더 (SPEC F-08 `caf`, F-09 `n`/`g`/`d` 등). `keywords` 는 SearchCoordinator 가 QueryParser 에 넘기는 집합에 자동으로 합쳐진다.
/// `.keyword(k)` 모드에서는 `keywords` 에 k 가 든 프로바이더만 호출된다. 키워드는 소문자.
@MainActor
protocol KeywordSearchProvider: SearchProvider {
    var keywords: Set<String> { get }
    /// 키워드 모드 밖(`.default`/`.files`)에서도 호출할지. 순수 키워드 명령(Caffeinate, 웹 검색)은 false(기본), 연락처처럼 기본 검색도 하는 프로바이더는 true.
    var respondsOutsideKeywordMode: Bool { get }
    /// 자기 키워드만 친 질의("na")에서 키워드 결과에 더해 그 글자로 보통 검색(`.default`)도 받을지. `respondsOutsideKeywordMode` 도 true 여야 한다.
    /// 워크플로(같은 글자로 시작하는 다른 키워드의 안내 줄 "nae", "naf" …)만 true. 기본 false.
    var searchesBareKeywordAsPlainQuery: Bool { get }
    /// 이 키워드 뒤에 글자나 공백이 붙은 질의("google chrome", "email 보고서.docx", "google ")에서도 원문 전체로 보통 검색을 함께 돌릴지.
    /// 낱말 키워드(google, youtube, email, music …)는 앱·파일 이름의 첫 낱말이기도 하다: 키워드 모드가 그 이름 검색을 삼키면
    /// "google chrome" 에서 Chrome 앱이 사라진다. true 면 SearchCoordinator 가 원문 전체(`.default`)로 보통 프로바이더도 부르고,
    /// 원문 전체가 이름의 앞부분과 맞은 보통 결과(정확·접두 일치)를 키워드 줄보다 위에, 나머지는 아래에 둔다.
    /// 짧은 키워드(g, n, caf)와 뷰어형 키워드(clip)는 false(기본): 키워드 결과만 보인다.
    func sharesQueryWithPlainSearch(keyword: String) -> Bool
    /// 자기 키워드 모드에서 보여 줄 결과 수 (기본은 설정의 결과 최대 수 `defaultLimit`). 클립보드 뷰어처럼 보관한 것을 모두 스크롤해야 하는 경우만 더 크게.
    func keywordModeResultLimit(defaultLimit: Int) -> Int
}

/// 앱·파일 이름의 첫 낱말이기 쉬운 '낱말 키워드': 글자만으로 된 네 글자 이상 (google, hide, define …).
/// 짧은 키워드(g, caf, 1p)와 기호 키워드(>, =)는 아니다. `sharesQueryWithPlainSearch` 를 정할 때 쓴다.
enum WordKeyword {
    static let minimumLength = 4

    static func matches(_ keyword: String) -> Bool {
        keyword.count >= minimumLength && keyword.allSatisfy(\.isLetter)
    }
}

extension KeywordSearchProvider {
    var respondsOutsideKeywordMode: Bool { false }
    var searchesBareKeywordAsPlainQuery: Bool { false }
    func sharesQueryWithPlainSearch(keyword: String) -> Bool { false }
    func keywordModeResultLimit(defaultLimit: Int) -> Int { defaultLimit }
}

/// 결과가 하나도 없을 때 대신 보여줄 항목 (SPEC F-09 Fallback, 3.3 설정 "결과가 없을 때만 표시").
/// `.default` 모드에서 모든 프로바이더가 끝났는데 결과가 비어 있으면 SearchCoordinator 가 한 번 호출한다. 순서는 돌려준 그대로.
@MainActor
protocol FallbackSearchProvider: SearchProvider {
    func fallbackItems(for query: ParsedQuery) -> [SearchItem]
}
